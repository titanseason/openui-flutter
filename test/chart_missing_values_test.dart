import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart';

/// Local copies of the chart test helpers in
/// test/charts/chart_tooltips_test.dart (test files are
/// self-contained).
({Offset topLeft, Size size}) paintArea(WidgetTester tester) {
  final keyed = find.byKey(const Key('chart-plot'));
  final finder = keyed.evaluate().isNotEmpty ? keyed : find.byType(CustomPaint);
  expect(finder, findsOneWidget);
  return (topLeft: tester.getTopLeft(finder), size: tester.getSize(finder));
}

Future<void> pumpChart(WidgetTester tester, String response) async {
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: OpenUIRenderer(
          library: openUIStandardLibrary(),
          response: response,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// A mouse hover at [point]; returns the gesture so the caller can
/// move it again or drop it.
Future<TestGesture> hoverAt(WidgetTester tester, Offset point) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: Offset.zero);
  await gesture.moveTo(point);
  await tester.pump();
  return gesture;
}

String tipTitle(WidgetTester tester) {
  return tester.widget<Text>(find.byKey(const Key('chart-tip-title'))).data!;
}

/// The value cell of the tooltip's [rowIndex]th row (rows are
/// swatch + label + value, so the last Text in the row is the
/// value).
String tipRowValue(WidgetTester tester, int rowIndex) {
  final row = find.byKey(Key('chart-tip-row-$rowIndex'));
  final texts = tester
      .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)));
  return texts.last.data!;
}

void main() {
  group('toChartNumber (React #1772)', () {
    test('null, NaN, infinity and non-numeric text are missing', () {
      expect(toChartNumber(null), isNull);
      expect(toChartNumber(double.nan), isNull);
      expect(toChartNumber(double.infinity), isNull);
      expect(toChartNumber(''), isNull);
      expect(toChartNumber('   '), isNull);
      expect(toChartNumber('abc'), isNull);
      expect(toChartNumber('NaN'), isNull);
    });

    test('a literal 0 stays 0; numeric strings and booleans plot', () {
      expect(toChartNumber(0), 0.0);
      expect(toChartNumber(0.0), 0.0);
      expect(toChartNumber('0'), 0.0);
      expect(toChartNumber('42'), 42.0);
      expect(toChartNumber(' 3.5 '), 3.5);
      expect(toChartNumber(true), 1.0);
      expect(toChartNumber(false), 0.0);
    });

    test('axis bounds count drawn values only', () {
      expect(
          minMaxOf(const [
            [10.0, null, 30.0]
          ]),
          (min: 10.0, max: 30.0));
      expect(
          minMaxOf(const [
            [null]
          ]),
          (min: 0.0, max: 0.0));
      expect(
          stackedMinMax(const [
            [10.0, null],
            [5.0, 7.0]
          ], 2),
          (min: 0.0, max: 15.0));
    });
  });

  group('line and area charts leave gaps', () {
    testWidgets(
        'a null value breaks the line and reads "No data" in the tooltip',
        (tester) async {
      await pumpChart(tester,
          'root = LineChart(["A", "B", "C", "D"], [Series("S", [10, null, 30, 40])])');
      final area = paintArea(tester);
      // Slot B (the missing point): no dot, no hover dot, tooltip
      // says "No data" instead of 0.
      final gesture = await hoverAt(
          tester,
          area.topLeft +
              Offset(area.size.width * 0.375, area.size.height * 0.5));
      expect(find.byKey(const Key('chart-tip-title')), findsOneWidget);
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      // The neighbours still plot at their values.
      await gesture.moveTo(area.topLeft +
          Offset(area.size.width * 0.125, area.size.height * 0.5));
      await tester.pump();
      expect(tipTitle(tester), 'A');
      expect(tipRowValue(tester, 0), '10');
      await gesture.moveTo(area.topLeft +
          Offset(area.size.width * 0.625, area.size.height * 0.5));
      await tester.pump();
      expect(tipTitle(tester), 'C');
      expect(tipRowValue(tester, 0), '30');
      await gesture.removePointer();
    });

    testWidgets('a null value breaks the painted line into two paths',
        (tester) async {
      await pumpChart(tester,
          'root = LineChart(["A", "B", "C", "D"], [Series("S", [10, null, 30, 40])])');
      // Replay the plot painter onto a recording canvas and read back
      // what was actually drawn: the line must break at the gap
      // (React #1772, d3 `.defined()`), not bridge it.
      final plot = find.byKey(const Key('chart-plot'));
      final painter = tester.widget<CustomPaint>(plot).painter!;
      final canvas = TestRecordingCanvas();
      painter.paint(canvas, tester.getSize(plot));
      final strokes = [
        for (final call in canvas.invocations)
          if (call.invocation.memberName == #drawPath &&
              (call.invocation.positionalArguments[1] as Paint).style ==
                  PaintingStyle.stroke)
            (call.invocation.positionalArguments[0] as Path).getBounds(),
      ];
      final dots = [
        for (final call in canvas.invocations)
          if (call.invocation.memberName == #drawCircle)
            call.invocation.positionalArguments[0] as Offset,
      ];
      // One stroke path per run of present values: the lone point A
      // (a moveTo-only path) and the C-D line. If the line bridged
      // the gap there would be a single path spanning A to D.
      expect(strokes, hasLength(2));
      final lone = strokes.firstWhere((r) => r.width == 0 && r.height == 0);
      final drawn = strokes.firstWhere((r) => r.width > 0);
      // The drawn line starts at C, right of the lone dot at A.
      expect(drawn.left, greaterThan(lone.left));
      // Exactly one dot: the lone point. No dot at the missing B.
      expect(dots, hasLength(1));
      expect(dots.single, lone.topLeft);
    });

    testWidgets('a null value splits the area fill into two paths',
        (tester) async {
      await pumpChart(tester,
          'root = AreaChart(["A", "B", "C"], [Series("S", [10, null, 30])])');
      final plot = find.byKey(const Key('chart-plot'));
      final painter = tester.widget<CustomPaint>(plot).painter!;
      final canvas = TestRecordingCanvas();
      painter.paint(canvas, tester.getSize(plot));
      var fills = 0;
      var strokes = 0;
      for (final call in canvas.invocations) {
        if (call.invocation.memberName != #drawPath) continue;
        if ((call.invocation.positionalArguments[1] as Paint).style ==
            PaintingStyle.stroke) {
          strokes++;
        } else {
          fills++;
        }
      }
      // One fill and one stroke path per run of present values.
      expect(fills, 2);
      expect(strokes, 2);
    });

    testWidgets('a missing value breaks an area chart too', (tester) async {
      await pumpChart(tester,
          'root = AreaChart(["A", "B", "C"], [Series("S", [10, null, 30])])');
      final area = paintArea(tester);
      final gesture = await hoverAt(tester,
          area.topLeft + Offset(area.size.width * 0.5, area.size.height * 0.5));
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });

    testWidgets('a missing value breaks a step chart too', (tester) async {
      await pumpChart(tester,
          'root = LineChart(["A", "B", "C"], [Series("S", [10, null, 30])], "step")');
      final area = paintArea(tester);
      final gesture = await hoverAt(tester,
          area.topLeft + Offset(area.size.width * 0.5, area.size.height * 0.5));
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });

    testWidgets(
        'empty and non-numeric values are missing, a real 0 still plots',
        (tester) async {
      await pumpChart(tester,
          'root = LineChart(["A", "B", "C", "D"], [Series("S", [0, "", "abc", 5])])');
      final area = paintArea(tester);
      final gesture = await hoverAt(
          tester,
          area.topLeft +
              Offset(area.size.width * 0.125, area.size.height * 0.5));
      expect(tipTitle(tester), 'A');
      expect(tipRowValue(tester, 0), '0');
      await gesture.moveTo(area.topLeft +
          Offset(area.size.width * 0.375, area.size.height * 0.5));
      await tester.pump();
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.moveTo(area.topLeft +
          Offset(area.size.width * 0.625, area.size.height * 0.5));
      await tester.pump();
      expect(tipTitle(tester), 'C');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });

    testWidgets(
        'a series shorter than the categories reads "No data" past its end',
        (tester) async {
      await pumpChart(
          tester, 'root = LineChart(["A", "B", "C"], [Series("S", [10])])');
      final area = paintArea(tester);
      final gesture = await hoverAt(
          tester,
          area.topLeft +
              Offset(area.size.width * 0.833, area.size.height * 0.5));
      expect(tipTitle(tester), 'C');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });
  });

  group('bar charts skip missing values', () {
    testWidgets('a null bar reads "No data", a real 0 reads 0', (tester) async {
      await pumpChart(tester,
          'root = BarChart(["A", "B", "C"], [Series("S", [10, null, 0])])');
      final area = paintArea(tester);
      final gesture = await hoverAt(tester,
          area.topLeft + Offset(area.size.width * 0.5, area.size.height * 0.5));
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.moveTo(area.topLeft +
          Offset(area.size.width * 0.833, area.size.height * 0.5));
      await tester.pump();
      expect(tipTitle(tester), 'C');
      expect(tipRowValue(tester, 0), '0');
      await gesture.removePointer();
    });

    testWidgets('a null horizontal bar reads "No data"', (tester) async {
      await pumpChart(tester,
          'root = HorizontalBarChart(["A", "B"], [Series("S", [10, null])])');
      final area = paintArea(tester);
      final gesture = await hoverAt(
          tester,
          area.topLeft +
              Offset(area.size.width * 0.5, area.size.height * 0.75));
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });

    testWidgets('a missing stacked value adds nothing to the stack',
        (tester) async {
      await pumpChart(tester,
          'root = BarChart(["A", "B"], [Series("S1", [10, null]), Series("S2", [5, 7])], "stacked")');
      final area = paintArea(tester);
      // Slot B: S1 is missing, S2 still shows its own value.
      final gesture = await hoverAt(
          tester,
          area.topLeft +
              Offset(area.size.width * 0.75, area.size.height * 0.5));
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      expect(tipRowValue(tester, 1), '7');
      await gesture.removePointer();
    });
  });

  group('pie and radial show "No data"', () {
    testWidgets(
        'a missing pie slice contributes nothing and its legend row reads "No data"',
        (tester) async {
      await pumpChart(tester, 'root = PieChart(["A", "B", "C"], [1, null, 3])');
      // Present shares still sum to 100% (1/4, 3/4).
      expect(find.text('25.0%'), findsOneWidget);
      expect(find.text('75.0%'), findsOneWidget);
      expect(find.text('No data'), findsOneWidget);
    });

    testWidgets(
        'a missing radial ring reads "No data" in its legend and tooltip',
        (tester) async {
      await pumpChart(tester, 'root = RadialChart(["A", "B"], [1, null])');
      // The total counts present values only, so A is 100%.
      expect(find.text('100.0%'), findsOneWidget);
      expect(find.text('No data'), findsOneWidget);
      // The missing ring still has its track: hovering it shows
      // the tooltip with "No data".
      final area = paintArea(tester);
      final center =
          area.topLeft + Offset(area.size.width / 2, area.size.height / 2);
      final outerR = area.size.height / 2 - 8;
      final gesture = await hoverAt(tester, center + Offset(outerR - 16, 0));
      expect(find.byKey(const Key('chart-tip-title')), findsOneWidget);
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });
  });

  group('segmented bar drops missing segments', () {
    testWidgets(
        'a missing segment has no bar and its legend row reads "No data"',
        (tester) async {
      await pumpChart(tester,
          'root = SingleStackedBarChart(["A", "B", "C", "D"], [420, null, 250, 0])');
      // React's pinned case: the missing item drops out, the real
      // 0 keeps its segment (and its 0.0% share).
      expect(find.text('62.7%'), findsOneWidget);
      expect(find.text('37.3%'), findsOneWidget);
      expect(find.text('0.0%'), findsOneWidget);
      expect(find.text('No data'), findsOneWidget);
    });

    testWidgets('the segments close the gap left by a missing value',
        (tester) async {
      await pumpChart(tester,
          'root = SingleStackedBarChart(["A", "B", "C", "D"], [420, null, 250, 0])');
      final area = paintArea(tester);
      // The first segment starts at the track's left edge.
      final gesture = await hoverAt(tester, area.topLeft + Offset(10, 10));
      expect(tipTitle(tester), 'A');
      expect(tipRowValue(tester, 0), '420');
      expect(tipRowValue(tester, 1), '62.7%');
      // The last segment (a real 0) sits at the track's right edge,
      // right after the 250 segment: no gap where B was.
      await gesture.moveTo(area.topLeft + Offset(area.size.width - 3, 10));
      await tester.pump();
      expect(tipTitle(tester), 'D');
      expect(tipRowValue(tester, 0), '0');
      expect(tipRowValue(tester, 1), '0.0%');
      await gesture.removePointer();
    });
  });

  group('radar breaks at missing axes', () {
    testWidgets('a missing axis reads "No data" in the tooltip',
        (tester) async {
      await pumpChart(tester,
          'root = RadarChart(["A", "B", "C"], [Series("S", [10, null, 30])])');
      final area = paintArea(tester);
      final center =
          area.topLeft + Offset(area.size.width / 2, area.size.height / 2);
      // Axis B sits at 30 degrees from the center (nearest-angle
      // hit test, no distance gate).
      final gesture = await hoverAt(tester, center + const Offset(40, 23));
      expect(find.byKey(const Key('chart-tip-title')), findsOneWidget);
      expect(tipTitle(tester), 'B');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });
  });

  group('scatter skips unplaceable points', () {
    test('layout drops points missing x or y and keeps original indexes', () {
      final series = [
        ElementNode(
            'ScatterSeries',
            {
              'name': 'S',
              'points': [
                ElementNode('Point', <String, Object?>{'x': 1, 'y': 2}, ''),
                ElementNode('Point', <String, Object?>{'x': null, 'y': 4}, ''),
                ElementNode('Point', <String, Object?>{'x': 3, 'y': null}, ''),
                ElementNode(
                    'Point', <String, Object?>{'x': 'nope', 'y': 5}, ''),
                ElementNode(
                    'Point', <String, Object?>{'x': 5, 'y': 6, 'z': 'bad'}, ''),
              ],
            },
            ''),
      ];
      final layout = computeScatterLayout(series);
      expect(layout.dots.length, 2);
      expect(layout.dots[0].pointIndex, 0);
      expect(layout.dots[1].pointIndex, 4);
      // A non-numeric z neither drops the point nor becomes NaN:
      // the point keeps the default radius.
      expect(layout.dots[1].radius, 6);
      expect(layout.dots[1].z, isNull);
    });

    testWidgets(
        'a tap reports the point’s original index, not its placed index',
        (tester) async {
      int? tappedSeries;
      int? tappedPoint;
      final series = [
        ElementNode(
            'ScatterSeries',
            {
              'name': 'S',
              'points': [
                ElementNode('Point', <String, Object?>{'x': 1, 'y': 2}, ''),
                ElementNode('Point', <String, Object?>{'x': null, 'y': 3}, ''),
                ElementNode('Point', <String, Object?>{'x': 4, 'y': 5}, ''),
                ElementNode('Point', <String, Object?>{'x': 6, 'y': 7}, ''),
              ],
            },
            ''),
      ];
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: ScatterChartWidget(
              series: series,
              onTap: (si, pi) {
                tappedSeries = si;
                tappedPoint = pi;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The (4, 5) point is the second placed dot but the third
      // input point: the tap must report index 2.
      final area = paintArea(tester);
      final layout = computeScatterLayout(series);
      final plot = scatterPlotFor(layout, area.size);
      final dot = layout.dots[1];
      final px = plot.left +
          plot.plotW *
              (dot.x - plot.xDomain.min) /
              (plot.xDomain.max - plot.xDomain.min);
      final py = plot.plotH -
          (dot.y - plot.yDomain.min) /
              (plot.yDomain.max - plot.yDomain.min) *
              plot.plotH;
      await tester.tapAt(area.topLeft + Offset(px, py));
      await tester.pump();
      expect(tappedSeries, 0);
      expect(tappedPoint, 2);
    });
  });

  group('null data shows "No data available"', () {
    testWidgets('every chart type shows the empty state instead of crashing',
        (tester) async {
      await pumpChart(tester, 'root = BarChart([], [])');
      expect(find.text('No data available'), findsOneWidget);
      await pumpChart(tester, 'root = PieChart([], [])');
      expect(find.text('No data available'), findsOneWidget);
      await pumpChart(tester, 'root = RadialChart([], [])');
      expect(find.text('No data available'), findsOneWidget);
      await pumpChart(tester, 'root = SingleStackedBarChart([], [])');
      expect(find.text('No data available'), findsOneWidget);
      await pumpChart(tester, 'root = RadarChart([], [])');
      expect(find.text('No data available'), findsOneWidget);
      await pumpChart(tester, 'root = ScatterChart([])');
      expect(find.text('No data available'), findsOneWidget);
    });

    testWidgets('labels with only missing values are not the empty state',
        (tester) async {
      await pumpChart(tester, 'root = PieChart(["A"], [null])');
      expect(find.text('No data available'), findsNothing);
      expect(find.text('No data'), findsOneWidget);
      await pumpChart(
          tester, 'root = LineChart(["A", "B"], [Series("S", [null, null])])');
      expect(find.text('No data available'), findsNothing);
      final area = paintArea(tester);
      final gesture = await hoverAt(
          tester,
          area.topLeft +
              Offset(area.size.width * 0.25, area.size.height * 0.5));
      expect(tipTitle(tester), 'A');
      expect(tipRowValue(tester, 0), 'No data');
      await gesture.removePointer();
    });
  });
}
