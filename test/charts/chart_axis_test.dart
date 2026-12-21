import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart';

void main() {
  test('niceDomain widens to round ticks and runs through zero', () {
    final d = niceDomain(0, 24, 180);
    expect(d.min, 0);
    expect(d.max, 25);
    expect(d.ticks, [0, 5, 10, 15, 20, 25]);
  });

  test('niceDomain covers negatives with a zero line', () {
    // Target 4 ticks: d3 step logic lands on 10, not 5.
    final d = niceDomain(-10, 20, 180);
    expect(d.min, -10);
    expect(d.max, 20);
    expect(d.ticks, [-10, 0, 10, 20]);
    // Target 5 ticks: step 5.
    final e = niceDomain(-10, 20, 200);
    expect(e.ticks, [-10, -5, 0, 5, 10, 15, 20]);
  });

  test('niceDomain handles all-zero and all-equal data', () {
    final zero = niceDomain(0, 0, 180);
    expect(zero.min, 0);
    expect(zero.max, 1);
    expect(zero.ticks.length, 6);
    expect(zero.ticks.first, 0);
    expect(zero.ticks.last, 1);
    expect(zero.ticks[3], closeTo(0.6, 1e-9));
    final equal = niceDomain(5, 5, 180);
    expect(equal.min, 0);
    expect(equal.max, 5);
    expect(equal.ticks, [0, 1, 2, 3, 4, 5]);
  });

  test('niceDomain without zero anchoring is for data axes', () {
    final d = niceDomain(2, 4, 200, throughZero: false);
    expect(d.min, 2);
    expect(d.max, 4);
    expect(d.ticks, [2, 2.5, 3, 3.5, 4]);
    final wide = niceDomain(0, 100, 600, throughZero: false, pixelsPerTick: 60);
    expect(wide.ticks, [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100]);
  });

  test('niceDomain floors the tick target at 2', () {
    final d = niceDomain(0, 100, 10);
    expect(d.ticks.length, greaterThanOrEqualTo(2));
    expect(d.min, 0);
    expect(d.max, 100);
  });

  test('minMaxOf and stackedMinMax', () {
    expect(
        minMaxOf(const [
          [1.0, 2.0],
          [3.0]
        ]),
        (min: 1.0, max: 3.0));
    expect(minMaxOf(const <List<double>>[]), (min: 0.0, max: 0.0));
    expect(
      stackedMinMax(const [
        [10.0, -5.0],
        [20.0, 3.0]
      ], 2),
      (min: -5.0, max: 30.0),
    );
  });

  test('barSlots groups series by stack id (React #1956)', () {
    expect(barSlots(['A', 'B', 'C']), [
      [0],
      [1],
      [2]
    ]);
    // Same id shares a slot at the first member's position;
    // unmapped series stay standalone beside the stack.
    expect(barSlots(['A', 'B', 'C', 'D'], {'A': 'g', 'C': 'g', 'D': 'h'}), [
      [0, 2],
      [1],
      [3]
    ]);
    // Unknown names in the map are inert.
    expect(barSlots(['A'], {'Z': 'g'}), [
      [0]
    ]);
  });

  test('slotMinMax covers the tallest slot stack, by sign', () {
    const all = [
      [10.0, -4.0],
      [20.0, 6.0],
      [5.0, -9.0]
    ];
    // Slot [0,1] stacks to 30 / 2; slot [2] stands at 5 / -9.
    expect(
        slotMinMax(
            all,
            const [
              [0, 1],
              [2]
            ],
            2),
        (min: -9.0, max: 30.0));
    // Missing values add nothing to a slot.
    expect(
        slotMinMax(const [
          [10.0, null],
          [null, 5.0]
        ], const [
          [0, 1]
        ], 2),
        (min: 0.0, max: 10.0));
  });

  test('cartesianLayout domain follows slot stacks when slots given', () {
    const all = [
      [10.0],
      [20.0],
      [5.0]
    ];
    final grouped = cartesianLayout(
        categories: const ['A'],
        all: all,
        stacked: false,
        viewport: const Size(300, 220));
    expect(grouped.domain.max, lessThan(30));
    final slotted = cartesianLayout(
        categories: const ['A'],
        all: all,
        stacked: false,
        viewport: const Size(300, 220),
        slots: const [
          [0, 1],
          [2]
        ]);
    expect(slotted.domain.max, greaterThanOrEqualTo(30));
  });

  testWidgets('BarChart stackGroups renders from Lang, null variant grouped',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OpenUIRenderer(
            library: openUIStandardLibrary(),
            response:
                'root = BarChart(["A", "B"], [Series("S1", [10, 20]), Series("S2", [5, -5]), Series("S3", [7, 7])], null, null, null, null, {"S1": "g", "S2": "g"})',
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(BarChartWidget), findsOneWidget);
  });

  testWidgets('stackGroups slot paints sign-stacked segments (React #1956)',
      (tester) async {
    ElementNode series(String name, List<Object?> values) =>
        ElementNode('Series', {'category': name, 'values': values}, '');
    // One distinct colour per series so segment draws identify
    // their series.
    const palette = [
      Color(0xFF100000),
      Color(0xFF200000),
      Color(0xFF300000),
      Color(0xFF400000),
      Color(0xFF500000),
      Color(0xFF600000),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: BarChartWidget(
              categories: const ['A', 'B'],
              series: [
                series('S1', [10, null]),
                series('S2', [-4, null]),
                series('S3', [5, 3]),
                series('S4', [-6, null]),
                series('S5', [null, null]),
                series('S6', [0, 0]),
              ],
              palette: palette,
              stackGroups: const {
                'S1': 'g',
                'S2': 'g',
                'S3': 'g',
                'S4': 'g',
                'S5': 'g',
                'S6': 'g',
              },
              showLegend: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // Replay the plot painter onto a recording canvas and read
    // back the segment draws (gridlines and labels use other
    // colours and draw calls).
    final plot = find.byKey(const Key('chart-plot'));
    final painter = tester.widget<CustomPaint>(plot).painter!;
    final canvas = TestRecordingCanvas();
    painter.paint(canvas, tester.getSize(plot));
    // Paint colours read back with float error, so series are
    // identified by ARGB value, not Color equality.
    final paletteArgb = [for (final c in palette) c.toARGB32()];
    final segments = <({int series, Rect rect, RRect? rrect})>[];
    for (final call in canvas.invocations) {
      final name = call.invocation.memberName;
      if (name != #drawRect && name != #drawRRect) {
        continue;
      }
      final paint = call.invocation.positionalArguments[1] as Paint;
      final si = paletteArgb.indexOf(paint.color.toARGB32());
      if (si < 0) {
        continue;
      }
      if (name == #drawRRect) {
        final rrect = call.invocation.positionalArguments[0] as RRect;
        segments.add((series: si, rect: rrect.outerRect, rrect: rrect));
      } else {
        segments.add((
          series: si,
          rect: call.invocation.positionalArguments[0] as Rect,
          rrect: null
        ));
      }
    }
    // Category A draws S1..S4 in series order; category B draws
    // only S3. The missing S5 and the zero S6 draw no segment.
    expect(segments, hasLength(5));
    expect([for (final s in segments) s.series], [0, 1, 2, 3, 2]);
    final s1 = segments[0];
    final s2 = segments[1];
    final s3 = segments[2];
    final s4 = segments[3];
    final s3b = segments[4];
    // Sign stacking: S1 and S2 meet at the baseline, S3 stacks
    // on S1, S4 stacks under S2, all in one slot of one width.
    expect(s1.rect.left, s2.rect.left);
    expect(s1.rect.left, s3.rect.left);
    expect(s1.rect.left, s4.rect.left);
    expect(s1.rect.width, s3.rect.width);
    expect(s1.rect.bottom, closeTo(s2.rect.top, 0.01));
    expect(s3.rect.bottom, closeTo(s1.rect.top, 0.01));
    expect(s4.rect.top, closeTo(s2.rect.bottom, 0.01));
    // Heights follow the values: 10 over 5, -6 under -4.
    expect(s1.rect.height, closeTo(2 * s3.rect.height, 0.01));
    expect(s4.rect.height, closeTo(1.5 * s2.rect.height, 0.01));
    // Only the far ends are rounded: the topmost positive (S3)
    // on top, the bottommost negative (S4) at the bottom; the
    // inner segments are plain rects.
    expect(s1.rrect, isNull);
    expect(s2.rrect, isNull);
    expect(s3.rrect!.tlRadius.x, greaterThan(0));
    expect(s3.rrect!.blRadius, Radius.zero);
    expect(s4.rrect!.blRadius.x, greaterThan(0));
    expect(s4.rrect!.tlRadius, Radius.zero);
    // Category B is its own slot to the right; its lone positive
    // segment is the rounded top and sits on the baseline.
    expect(s3b.rect.left, greaterThan(s1.rect.left));
    expect(s3b.rect.width, s1.rect.width);
    expect(s3b.rect.bottom, closeTo(s1.rect.bottom, 0.01));
    expect(s3b.rect.height, closeTo(0.6 * s3.rect.height, 0.01));
    expect(s3b.rrect!.tlRadius.x, greaterThan(0));
    expect(s3b.rrect!.blRadius, Radius.zero);
  });

  test('formatAxisTick abbreviates like React numberTickFormatter', () {
    expect(formatAxisTick(0), '0');
    expect(formatAxisTick(999), '999');
    expect(formatAxisTick(1000), '1.0K');
    expect(formatAxisTick(1500), '1.5K');
    expect(formatAxisTick(10000), '10K');
    expect(formatAxisTick(12000), '12K');
    expect(formatAxisTick(2500000), '2.5M');
    expect(formatAxisTick(1000000000), '1.0B');
    expect(formatAxisTick(1000000000000), '1.0T');
    expect(formatAxisTick(15000000000000), '15T');
    expect(formatAxisTick(-2500), '-2.5K');
    expect(formatAxisTick(0.6), '0.60');
    expect(formatAxisTick(2.5), '2.50');
  });

  test('axisTickFormatter derives precision from the tick gap (React #1948)',
      () {
    List<String> labels(List<double> ticks) =>
        ticks.map(axisTickFormatter(ticks)).toList();
    // Small decimals no longer repeat.
    expect(labels([0, 0.005, 0.01, 0.015, 0.02]),
        ['0', '0.005', '0.010', '0.015', '0.020']);
    expect(labels([-0.5, 0, 0.5, 1]), ['-0.5', '0', '0.5', '1.0']);
    expect(labels([0.3, 0.2, 0.1]), ['0.3', '0.2', '0.1']);
    expect(labels([5, 10, 15, 20]), ['5', '10', '15', '20']);
    // Compact labels for large values are unchanged.
    expect(labels([2000, 4000, 6000, 8000, 10000]),
        ['2.0K', '4.0K', '6.0K', '8.0K', '10K']);
    // No gap to infer precision from: plain formatter.
    expect(labels([0.125]), ['0.13']);
    expect(labels(const []), isEmpty);
  });

  test('yForValue maps the domain onto the plot', () {
    const domain = (min: 0.0, max: 25.0, ticks: <double>[0, 5, 10, 15, 20, 25]);
    expect(yForValue(0, domain, 100), 100);
    expect(yForValue(25, domain, 100), 0);
    expect(yForValue(12.5, domain, 100), 50);
  });

  test('cartesianLayout fits short labels without scrolling', () {
    final layout = cartesianLayout(categories: const [
      'A',
      'B'
    ], all: const [
      [22.0, 24.0]
    ], stacked: false, viewport: const Size(200, 200));
    expect(layout.domain.max, 25);
    expect(layout.labelH, 30);
    expect(layout.plotH, 170);
    expect(layout.needsScroll, isFalse);
    expect(layout.contentWidth + layout.axisW, 200);
  });

  test('cartesianLayout widens slots and grows the label band for a long label',
      () {
    final layout = cartesianLayout(categories: const [
      'A very long category label here',
      'B'
    ], all: const [
      [22.0, 24.0]
    ], stacked: false, viewport: const Size(400, 200));
    expect(layout.slotWidth, greaterThan(72));
    expect(layout.labelH, greaterThan(30));
    expect(layout.needsScroll, isFalse);
  });

  test('cartesianLayout scrolls at the default slot width for many categories',
      () {
    final layout = cartesianLayout(categories: const [
      'A',
      'B',
      'C',
      'D',
      'E',
      'F',
      'G',
      'H',
      'I',
      'J',
      'K',
      'L'
    ], all: const [
      [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0]
    ], stacked: false, viewport: const Size(400, 200));
    expect(layout.needsScroll, isTrue);
    expect(layout.slotWidth, 72);
  });

  test('cartesianLayout density moves the scroll slot width', () {
    const cats = ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L'];
    const values = [
      [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0]
    ];
    final compact = cartesianLayout(
        categories: cats,
        all: values,
        stacked: false,
        viewport: const Size(400, 200),
        density: 'compact');
    expect(compact.needsScroll, isTrue);
    expect(compact.slotWidth, 48);
    final spacious = cartesianLayout(
        categories: cats,
        all: values,
        stacked: false,
        viewport: const Size(400, 200),
        density: 'spacious');
    expect(spacious.needsScroll, isTrue);
    expect(spacious.slotWidth, 96);
    final unknown = cartesianLayout(
        categories: cats,
        all: values,
        stacked: false,
        viewport: const Size(400, 200),
        density: 'huge');
    expect(unknown.slotWidth, 72);
  });

  test('cartesianLayout condensed fits every category without scrolling', () {
    final layout = cartesianLayout(categories: const [
      'A',
      'B',
      'C',
      'D',
      'E',
      'F',
      'G',
      'H',
      'I',
      'J',
      'K',
      'L'
    ], all: const [
      [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0, 11.0, 12.0]
    ], stacked: false, viewport: const Size(400, 200), condensed: true);
    expect(layout.needsScroll, isFalse);
    expect(layout.condensed, isTrue);
    expect(layout.contentWidth + layout.axisW, 400);
    expect(layout.slotWidth, (400 - layout.axisW) / 12);
  });

  test('cartesianLayout singleLine keeps a one-line band for a long label', () {
    final layout = cartesianLayout(
        categories: const [
          'A very long category label here',
          'B'
        ],
        all: const [
          [22.0, 24.0]
        ],
        stacked: false,
        viewport: const Size(400, 200),
        tickVariant: 'singleLine');
    expect(layout.labelH, 30);
    expect(layout.lineCap, 1);
  });

  test('cartesianLayout angled falls back to singleLine in scroll mode', () {
    final layout = cartesianLayout(categories: const [
      'A very long category label here',
      'B'
    ], all: const [
      [22.0, 24.0]
    ], stacked: false, viewport: const Size(400, 200), tickVariant: 'angled');
    expect(layout.labelAngle, 0);
    expect(layout.labelH, 30);
  });

  test('cartesianLayout condensed angled rotates long labels', () {
    final layout = cartesianLayout(
        categories: const [
          'A very long category label here',
          'B'
        ],
        all: const [
          [22.0, 24.0]
        ],
        stacked: false,
        viewport: const Size(400, 200),
        condensed: true,
        tickVariant: 'angled');
    expect(layout.needsScroll, isFalse);
    expect(layout.labelAngle, -math.pi / 4);
    expect(layout.labelH, greaterThan(30));
    expect(layout.labelH, lessThanOrEqualTo(100));
  });

  test('cartesianLayout condensed defaults to singleLine and multiLine wraps',
      () {
    final single = cartesianLayout(categories: const [
      'A very long category label here',
      'B'
    ], all: const [
      [22.0, 24.0]
    ], stacked: false, viewport: const Size(400, 200), condensed: true);
    expect(single.labelAngle, 0);
    expect(single.labelH, 30);
    final multi = cartesianLayout(
        categories: const [
          'A very long category label here',
          'B'
        ],
        all: const [
          [22.0, 24.0]
        ],
        stacked: false,
        viewport: const Size(400, 200),
        condensed: true,
        tickVariant: 'multiLine');
    expect(multi.needsScroll, isFalse);
    expect(multi.labelH, greaterThan(30));
  });
}
