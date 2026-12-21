part of 'charts.dart';

const _defaultPalette = [
  Colors.blue,
  Colors.green,
  Colors.orange,
  Colors.purple,
  Colors.teal,
  Colors.red
];

Color _colorAt(List<Color> palette, int i) => palette.isEmpty
    ? _defaultPalette[i % _defaultPalette.length]
    : palette[i % palette.length];

/// A value as a number, or null when missing (React's `toChartNumber`,
/// utils/chartValue.ts, #1772): null, NaN, "" and non-numeric text are
/// missing; a literal 0 stays 0; booleans plot as 1/0; numeric strings
/// parse. (React also plots bigints and dates as numbers; Lang values
/// have neither.)
double? toChartNumber(Object? value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is bool) return value ? 1 : 0;
  if (value is String) {
    if (value.trim().isEmpty) return null;
    final n = double.tryParse(value.trim());
    return n == null || !n.isFinite ? null : n;
  }
  return null;
}

/// Tooltip/legend text for a missing value (React's
/// `MISSING_VALUE_LABEL`).
const String MISSING_VALUE_LABEL = 'No data';

/// A series' values with missing entries kept as null, so positions
/// still line up with the categories (React's `stackInputRows`).
List<double?> _seriesValues(ElementNode series) {
  return ((series.props['values'] as List?) ?? const [])
      .map(toChartNumber)
      .toList();
}

const _axisStyle = TextStyle(fontSize: 10, color: Colors.grey);

/// The colours a chart paints with, bridged from
/// [OpenUIColorScheme] by the renderer (axisText from textMuted,
/// grid from grid, border from border). Defaults reproduce the
/// previously hardcoded greys, so a widget built directly — no
/// renderer, no theme — looks exactly as before. [_axisStyle]
/// stays the measuring style (metrics don't depend on colour);
/// painters use [_axisLabelStyle] for the actual labels.
class ChartColors {
  const ChartColors(
      {this.axisText = const Color(0xFF9E9E9E),
      this.grid = const Color(0xFFEEEEEE),
      this.border = const Color(0xFFE0E0E0)});
  final Color axisText;
  final Color grid;
  final Color border;
}

/// The axis label style in a chart's colours.
TextStyle _axisLabelStyle(ChartColors colors) =>
    TextStyle(fontSize: 10, color: colors.axisText);

/// One share as a 1-decimal percentage string; a zero total reads 0.0%.
String _sharePct(double value, double total) =>
    total == 0 ? '0.0%' : '${(value / total * 100).toStringAsFixed(1)}%';

/// Legend used by the cartesian/radar/scatter widgets: a swatch
/// Container per series (the colour test in controller_theme_test
/// pins this exact shape) plus the series label. With [onToggle]
/// the rows become tappable (React parity: clicking a legend entry
/// hides its series) and hidden rows dim to 0.3. Like React's
/// DefaultLegend, items that don't fit the width collapse behind
/// a "N more" / "Show Less" toggle; when everything fits, the tree
/// is the old one, so the colour test still holds.
class ChartLegend extends StatefulWidget {
  const ChartLegend(
      {required this.labels,
      required this.palette,
      this.hidden = const {},
      this.onToggle});
  final List<String> labels;
  final List<Color> palette;
  final Set<int> hidden;
  final void Function(int index)? onToggle;
  @override
  State<ChartLegend> createState() => _ChartLegendState();
}

class _ChartLegendState extends State<ChartLegend> {
  bool _expanded = false;

  // Hiding the last visible item is refused, like React's
  // useSeriesVisibility ("at least one series stays visible").
  void _toggle(int i) {
    if (widget.onToggle == null) return;
    if (!widget.hidden.contains(i) &&
        widget.hidden.length >= widget.labels.length - 1) {
      return;
    }
    widget.onToggle!(i);
  }

  Widget _row(int i) {
    final row = Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 10, height: 10, color: _colorAt(widget.palette, i)),
      const SizedBox(width: 4),
      Text(widget.labels[i])
    ]);
    if (widget.onToggle == null) return row;
    return GestureDetector(
      onTap: () => _toggle(i),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Opacity(
          opacity: widget.hidden.contains(i) ? 0.3 : 1.0,
          child: row,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        var shown = widget.labels.length;
        var hasMore = false;
        var hiddenCount = 0;
        if (available.isFinite && widget.labels.length > 1) {
          // Greedy fit by measured width, exactly like React's
          // DefaultLegend: item widths plus the 12px gaps.
          final style = DefaultTextStyle.of(context).style;
          double itemW(int i) {
            final tp = TextPainter(
                text: TextSpan(text: widget.labels[i], style: style),
                textDirection: TextDirection.ltr)
              ..layout();
            return 10 + 4 + tp.width;
          }

          double buttonW(String text) {
            final tp = TextPainter(
                text: TextSpan(text: text, style: style),
                textDirection: TextDirection.ltr)
              ..layout();
            return tp.width + 2 + 16;
          }

          int fit(double width) {
            var count = 0;
            var used = 0.0;
            for (var i = 0; i < widget.labels.length; i++) {
              final w = itemW(i) + (count > 0 ? 12 : 0);
              if (used + w <= width) {
                used += w;
                count++;
              } else {
                break;
              }
            }
            return count;
          }

          shown = fit(available);
          if (shown < widget.labels.length) {
            // Reserve the toggle button, then refit (React measures
            // the rendered button; one refit pass is enough here).
            hiddenCount = widget.labels.length - shown;
            shown = fit(available - buttonW('$hiddenCount more') - 12);
            if (shown == 0) shown = 1;
            hiddenCount = widget.labels.length - shown;
            hasMore = true;
          }
        }
        final visible = _expanded ? widget.labels.length : shown;
        return Wrap(
          spacing: 12,
          children: [
            for (var i = 0; i < visible; i++) _row(i),
            if (hasMore)
              GestureDetector(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(_expanded ? 'Show Less' : '$hiddenCount more'),
                  const SizedBox(width: 2),
                  Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 16)
                ]),
              ),
          ],
        );
      },
    );
  }
}

/// React's stacked legend (the pie/radial default): one 32px row
/// per slice with the label on the left and the share on the right,
/// re-normalized over the visible slices at 1 decimal. Rows hover
/// (highlight in the chart) and tap (toggle); hidden rows dim to
/// 0.3. Past 6 items only the first 6 show until "Show more".
class _StackedLegend extends StatefulWidget {
  const _StackedLegend(
      {required this.labels,
      required this.values,
      required this.palette,
      this.hidden = const {},
      required this.onToggle,
      required this.onHover});
  final List<String> labels;
  final List<double?> values;
  final List<Color> palette;
  final Set<int> hidden;
  final void Function(int index) onToggle;
  final void Function(int? index) onHover;
  @override
  State<_StackedLegend> createState() => _StackedLegendState();
}

class _StackedLegendState extends State<_StackedLegend> {
  bool _expanded = false;

  // Same last-visible guard as [_ChartLegendState._toggle].
  void _toggle(int i) {
    if (!widget.hidden.contains(i) &&
        widget.hidden.length >= widget.labels.length - 1) {
      return;
    }
    widget.onToggle(i);
  }

  @override
  Widget build(BuildContext context) {
    // A label past the values is missing, like a null value: its
    // share reads "No data", not 0.0% (React #1772).
    final values = [
      for (var i = 0; i < widget.labels.length; i++)
        i < widget.values.length ? widget.values[i] : null
    ];
    final visibleTotal = [
      for (var i = 0; i < values.length; i++)
        if (!widget.hidden.contains(i)) values[i] ?? 0
    ].fold<double>(0, (a, b) => a + b);
    // Hidden rows keep their share of the original total, not the
    // visible total: re-normalizing a dimmed row misleads.
    final originalTotal = values.fold<double>(0, (a, b) => a + (b ?? 0));
    final showAll = _expanded || widget.labels.length <= 6;
    final shown = showAll ? widget.labels.length : 6;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < shown; i++)
          GestureDetector(
            onTap: () => _toggle(i),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => widget.onHover(i),
              onExit: (_) => widget.onHover(null),
              child: Opacity(
                opacity: widget.hidden.contains(i) ? 0.3 : 1.0,
                child: SizedBox(
                  height: 32,
                  child: Row(children: [
                    Container(
                        width: 10,
                        height: 10,
                        color: _colorAt(widget.palette, i)),
                    const SizedBox(width: 8),
                    Expanded(child: Text(widget.labels[i])),
                    values[i] == null
                        ? const Text(MISSING_VALUE_LABEL)
                        : Text(_sharePct(
                            values[i]!,
                            widget.hidden.contains(i)
                                ? originalTotal
                                : visibleTotal))
                  ]),
                ),
              ),
            ),
          ),
        if (widget.labels.length > 6)
          GestureDetector(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(_expanded ? 'Show less' : 'Show more'),
              const SizedBox(width: 2),
              Icon(
                  _expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 16)
            ]),
          ),
      ],
    );
  }
}

/// Shared legend-toggle state for the chart widgets: tapping a
/// legend entry hides/shows its series (React parity). The
/// painters keep their original indices, so colours never shift
/// when a series is hidden.
mixin _LegendToggle<T extends StatefulWidget> on State<T> {
  final Set<int> hidden = {};
  void toggleLegend(int i) {
    setState(() {
      if (hidden.contains(i)) {
        hidden.remove(i);
      } else {
        hidden.add(i);
      }
    });
  }
}

/// React's chart empty state ("No data available", #1772/#355): the
/// bordered chart box with the text centered, in place of the plot
/// (and legend) when the chart has no data at all.
Widget _chartEmptyBox(
    {required double height, ChartColors colors = const ChartColors()}) {
  return Container(
    height: height,
    margin: const EdgeInsets.symmetric(vertical: 8),
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(8)),
    child: const Center(child: Text('No data available')),
  );
}

Widget _chartBox(
    {required double height,
    required Widget chart,
    Widget? legend,
    ChartColors colors = const ChartColors()}) {
  return Container(
    height: height,
    margin: const EdgeInsets.symmetric(vertical: 8),
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(8)),
    child: Column(
      children: [
        // SizedBox.expand: a bare CustomPaint sizes to zero under the
        // Column's loose cross-axis constraints; the old fl_chart
        // widgets expanded on their own, so this was never needed.
        Expanded(child: SizedBox.expand(child: chart)),
        if (legend != null) legend,
      ],
    ),
  );
}

void _paintCenteredText(Canvas canvas, String text, Offset center,
    {double fontSize = 10, ChartColors colors = const ChartColors()}) {
  final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(fontSize: fontSize, color: colors.axisText)),
      textDirection: TextDirection.ltr)
    ..layout();
  tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
}

/// A bottom-axis category label, centered on [centerX] and centered
/// vertically in a 22px-tall label area starting at [areaTop].
/// A bar rect with the far end rounded (React's barRadius = 4):
/// the top for positive vertical bars, the bottom for negative
/// ones ([flip]); the right end for positive horizontal bars,
/// the left end for negative ones. The radius caps at half the
/// bar thickness.
void _drawBarTop(Canvas canvas, Rect rect, Paint paint,
    {bool horizontal = false, bool flip = false}) {
  const radius = 4.0;
  final r = horizontal
      ? math.min(radius, rect.height / 2)
      : math.min(radius, rect.width / 2);
  final corners = horizontal
      ? (flip
          ? RRect.fromRectAndCorners(rect,
              topLeft: Radius.circular(r), bottomLeft: Radius.circular(r))
          : RRect.fromRectAndCorners(rect,
              topRight: Radius.circular(r), bottomRight: Radius.circular(r)))
      : (flip
          ? RRect.fromRectAndCorners(rect,
              bottomLeft: Radius.circular(r), bottomRight: Radius.circular(r))
          : RRect.fromRectAndCorners(rect,
              topLeft: Radius.circular(r), topRight: Radius.circular(r)));
  canvas.drawRRect(corners, paint);
}

/// A bottom-axis label, anchored on [centerX] and top-aligned
/// 4px below the plot (React's X_AXIS_TOP_GAP), wrapped to at
/// most [maxLines] lines with an ellipsis. [anchor] is the
/// fraction of the label width left of [centerX]: 0.5 centers
/// it, 0 left-aligns it at [centerX], 1 right-aligns it there.
void _paintWrappedLabel(Canvas canvas, String text, double centerX,
    double areaTop, double maxWidth, int maxLines,
    {ChartColors colors = const ChartColors(), double anchor = 0.5}) {
  final tp = TextPainter(
      text: TextSpan(text: text, style: _axisLabelStyle(colors)),
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…')
    ..layout(maxWidth: maxWidth);
  tp.paint(canvas, Offset(centerX - anchor * tp.width, areaTop + 4));
}

/// A condensed angled label: end-anchored at the tick, rotated
/// -45° (React's ANGLED_LABEL_ROTATION), truncated so it stays
/// inside the chart — the reach includes the axis column to the
/// left of the plot.
void _paintAngledLabel(Canvas canvas, String text, double centerX,
    double areaTop, double axisW, double maxWidth,
    {ChartColors colors = const ChartColors()}) {
  const sin45 = 0.7071067811865476;
  final reach = (centerX + axisW) / sin45;
  final tp = TextPainter(
      text: TextSpan(text: text, style: _axisLabelStyle(colors)),
      textDirection: TextDirection.ltr,
      ellipsis: '…')
    ..layout(maxWidth: math.max(0.0, math.min(maxWidth, reach)));
  canvas.save();
  canvas.translate(centerX, areaTop + 4);
  canvas.rotate(-math.pi / 4);
  tp.paint(canvas, Offset(-tp.width, 0));
  canvas.restore();
}

/// A condensed horizontal label: its box is clamped to the plot
/// width, so the first and last boxes are cut at the ends, never
/// shifted into their neighbours (React's CondensedXAxis).
void _paintCondensedLabel(Canvas canvas, String text, double centerX,
    double areaTop, double labelWidth, int maxLines, double contentWidth,
    {ChartColors colors = const ChartColors()}) {
  final left = math.max(0.0, centerX - labelWidth / 2);
  final right = math.min(contentWidth, centerX + labelWidth / 2);
  final boxW = right - left;
  if (boxW <= 0) return;
  final tp = TextPainter(
      text: TextSpan(text: text, style: _axisLabelStyle(colors)),
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: '…')
    ..layout(maxWidth: boxW);
  tp.paint(canvas, Offset((left + right) / 2 - tp.width / 2, areaTop + 4));
}

/// One category label for a vertical cartesian chart, following
/// the layout: angled labels rotate, condensed horizontal labels
/// clamp to the plot, scroll labels wrap at the slot width.
/// Thinning (labelInterval) is the caller's job.
void _paintCategoryLabel(Canvas canvas, CartesianLayout layout, String text,
    double centerX, double plotH,
    {ChartColors colors = const ChartColors()}) {
  if (layout.labelAngle != 0) {
    _paintAngledLabel(
        canvas, text, centerX, plotH, layout.axisW, layout.labelWidth,
        colors: colors);
  } else if (layout.condensed) {
    _paintCondensedLabel(canvas, text, centerX, plotH, layout.labelWidth,
        layout.lineCap, layout.contentWidth,
        colors: colors);
  } else {
    _paintWrappedLabel(
        canvas, text, centerX, plotH, layout.slotWidth, layout.lineCap,
        colors: colors);
  }
}

/// Scroll controls for the scroll-mode chart widgets: the
/// controller, button enable state, and a post-frame refresh so
/// the buttons are correct once the scroll view attaches (and
/// after data changes). States using this define no lifecycle
/// methods of their own.
mixin _ScrollControls<T extends StatefulWidget> on State<T> {
  final ScrollController scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    scrollController.addListener(_refreshButtons);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    scrollController.dispose();
    super.dispose();
  }

  void _refreshButtons() {
    if (mounted) setState(() {});
  }

  bool get canScrollBack =>
      scrollController.hasClients && scrollController.offset > 0;
  bool get canScrollForward =>
      scrollController.hasClients &&
      scrollController.offset < scrollController.position.maxScrollExtent - 1;

  /// One snap step (a category slot, or a row) in [forward]
  /// direction, like React's snap scroll buttons.
  void scrollSnap(bool forward, double step, int count) {
    if (!scrollController.hasClients || count <= 0) return;
    final pos = scrollController.offset;
    var idx = 0;
    for (var i = 0; i < count; i++) {
      if (pos >= i * step) {
        idx = i;
      } else {
        break;
      }
    }
    final target =
        forward ? math.min(count - 1, idx + 1) : math.max(0, idx - 1);
    final offset =
        (target * step).clamp(0.0, scrollController.position.maxScrollExtent);
    scrollController.animateTo(offset,
        duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }
}

/// React's scroll buttons: a centered row of small chevrons below
/// the plot, disabled at the ends. Only rendered when scrolling.
Widget _scrollButtons(
    {required bool canBack,
    required bool canForward,
    required VoidCallback onBack,
    required VoidCallback onForward,
    required Axis direction}) {
  return SizedBox(
    height: 36,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
            icon: Icon(
                direction == Axis.horizontal
                    ? Icons.chevron_left
                    : Icons.keyboard_arrow_up,
                size: 18),
            onPressed: canBack ? onBack : null),
        IconButton(
            icon: Icon(
                direction == Axis.horizontal
                    ? Icons.chevron_right
                    : Icons.keyboard_arrow_down,
                size: 18),
            onPressed: canForward ? onForward : null),
      ],
    ),
  );
}
