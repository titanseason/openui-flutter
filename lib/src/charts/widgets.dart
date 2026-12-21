part of 'charts.dart';

// ---------------- Widgets ----------------
//
// Every widget wraps its paint area in a [_HoverArea] (mouse hover
// + touch drag tooltip, React parity) and makes its legend
// tappable to hide/show series or slices — except the single
// stacked bar, whose React counterpart has no legend toggle.

class BarChartWidget extends StatefulWidget {
  const BarChartWidget(
      {required this.categories,
      required this.series,
      this.palette = _defaultPalette,
      this.height = 220,
      this.showLegend = true,
      this.horizontal = false,
      this.stacked = false,
      this.stackGroups,
      this.density = 'default',
      this.condensed = false,
      this.tickVariant,
      this.colors = const ChartColors(),
      this.onTap});
  final List<String> categories;
  final List<ElementNode> series;
  final List<Color> palette;
  final ChartColors colors;
  final double height;
  final bool showLegend;
  final bool horizontal;
  final bool stacked;
  // React #1956: series category -> stack id. Grouped vertical
  // charts only; ignored when stacked or horizontal, as in React.
  final Map<String, String>? stackGroups;
  // React's density (scroll mode only), condensed (fit mode),
  // tickVariant (singleLine/multiLine/angled; angled is
  // condensed-only). Inert for horizontal bars, as in React's
  // horizontal path, which never reaches the cartesian layout.
  final String density;
  final bool condensed;
  final String? tickVariant;
  // React's onClick: the tapped category index.
  final ValueChanged<int>? onTap;
  @override
  State<BarChartWidget> createState() => _BarChartWidgetState();
}

class _BarChartWidgetState extends State<BarChartWidget>
    with _LegendToggle<BarChartWidget>, _ScrollControls<BarChartWidget> {
  @override
  Widget build(BuildContext context) {
    // No data at all (a Query returning nothing): the empty state,
    // not an empty plot (React #1772).
    if (widget.categories.isEmpty) {
      return _chartEmptyBox(height: widget.height, colors: widget.colors);
    }
    final all = [for (final s in widget.series) _seriesValues(s)];
    TipData? tooltipFor(int ci) {
      if (ci < 0) return null;
      final rows = <TipRow>[];
      for (var si = 0; si < widget.series.length; si++) {
        if (hidden.contains(si)) continue;
        // A series past its end, or a missing value, reads
        // "No data" (React #1772).
        rows.add((
          label: widget.series[si].stringOf('category'),
          value: _tooltipValue(ci < all[si].length ? all[si][ci] : null),
          color: _colorAt(widget.palette, si)
        ));
      }
      return (title: widget.categories[ci], rows: rows);
    }

    if (widget.horizontal) return _buildHorizontal(all, tooltipFor);
    // Stack groups apply to grouped vertical bars only (React
    // #1956); the stacked variant ignores them.
    final slots = barSlots(
        [for (final s in widget.series) s.stringOf('category')],
        widget.stacked ? null : widget.stackGroups);
    return _chartBox(
      colors: widget.colors,
      height: widget.height,
      chart: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = Size(constraints.maxWidth, constraints.maxHeight);
          final layout = cartesianLayout(
              categories: widget.categories,
              all: all,
              stacked: widget.stacked,
              viewport: viewport,
              density: widget.density,
              condensed: widget.condensed,
              tickVariant: widget.tickVariant,
              slots: (!widget.stacked && widget.stackGroups != null)
                  ? slots
                  : null);
          final chartH = layout.plotH + layout.labelH;
          // Hover positions arrive in row coordinates (axis + plot
          // viewport); the plot painter works in content
          // coordinates, so the axis width comes off and the
          // scroll offset goes on.
          Offset? toContent(Offset? pos) => pos == null
              ? null
              : Offset(
                  pos.dx -
                      layout.axisW +
                      (scrollController.hasClients
                          ? scrollController.offset
                          : 0),
                  pos.dy);
          return Column(
            children: [
              Expanded(
                child: _HoverArea(
                  colors: widget.colors,
                  onHover: (pos, area) {
                    final content = toContent(pos)!;
                    return tooltipFor(_categoryAtX(content.dx, 0,
                        layout.contentWidth, widget.categories.length));
                  },
                  onTap: (pos, area) {
                    final content = toContent(pos)!;
                    final ci = _categoryAtX(content.dx, 0, layout.contentWidth,
                        widget.categories.length);
                    if (ci >= 0) widget.onTap?.call(ci);
                  },
                  builder: (context, hoverPos, area) {
                    final plot = SizedBox(
                      width: layout.contentWidth,
                      height: chartH,
                      child: CustomPaint(
                          key: const Key('chart-plot'),
                          painter: _BarPlotPainter(
                              categories: widget.categories,
                              all: all,
                              palette: widget.palette,
                              stacked: widget.stacked,
                              layout: layout,
                              slots: slots,
                              hidden: hidden,
                              hoverPos: toContent(hoverPos),
                              colors: widget.colors)),
                    );
                    return Row(
                      children: [
                        SizedBox(
                            width: layout.axisW,
                            height: chartH,
                            child: CustomPaint(
                                painter: _YAxisPainter(
                                    domain: layout.domain,
                                    plotH: layout.plotH,
                                    colors: widget.colors))),
                        Expanded(
                            child: layout.needsScroll
                                ? SingleChildScrollView(
                                    controller: scrollController,
                                    scrollDirection: Axis.horizontal,
                                    child: plot)
                                : plot),
                      ],
                    );
                  },
                ),
              ),
              if (layout.needsScroll)
                _scrollButtons(
                    canBack: canScrollBack,
                    canForward: canScrollForward,
                    onBack: () => scrollSnap(
                        false, layout.slotWidth, widget.categories.length),
                    onForward: () => scrollSnap(
                        true, layout.slotWidth, widget.categories.length),
                    direction: Axis.horizontal),
            ],
          );
        },
      ),
      legend: widget.showLegend
          ? ChartLegend(
              labels: [for (final s in widget.series) s.stringOf('category')],
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend)
          : null,
    );
  }

  Widget _buildHorizontal(
      List<List<double?>> all, TipData? Function(int ci) tooltipFor) {
    return _chartBox(
      colors: widget.colors,
      height: widget.height,
      chart: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = Size(constraints.maxWidth, constraints.maxHeight);
          final layout = hbarLayout(
              categories: widget.categories,
              all: all,
              stacked: widget.stacked,
              viewport: viewport);
          Offset? toContent(Offset? pos) => pos == null
              ? null
              : Offset(
                  pos.dx,
                  pos.dy +
                      (scrollController.hasClients
                          ? scrollController.offset
                          : 0));
          return Column(
            children: [
              Expanded(
                child: _HoverArea(
                  colors: widget.colors,
                  onHover: (pos, area) {
                    final content = toContent(pos)!;
                    return tooltipFor(_categoryAtY(
                        content.dy, layout.contentH, widget.categories.length));
                  },
                  onTap: (pos, area) {
                    final content = toContent(pos)!;
                    final ci = _categoryAtY(
                        content.dy, layout.contentH, widget.categories.length);
                    if (ci >= 0) widget.onTap?.call(ci);
                  },
                  builder: (context, hoverPos, area) {
                    // The painter needs the content-space hover; the
                    // plot widget is rebuilt here so it follows.
                    final contentHover = toContent(hoverPos);
                    final paint = SizedBox(
                      width: viewport.width,
                      height: layout.contentH,
                      child: CustomPaint(
                          key: const Key('chart-plot'),
                          painter: _HBarPlotPainter(
                              categories: widget.categories,
                              all: all,
                              palette: widget.palette,
                              stacked: widget.stacked,
                              layout: layout,
                              hidden: hidden,
                              hoverPos: contentHover,
                              colors: widget.colors)),
                    );
                    if (!layout.needsScroll) return paint;
                    return SingleChildScrollView(
                        controller: scrollController, child: paint);
                  },
                ),
              ),
              // Fixed bottom value axis (labels only; the gridlines
              // scroll with the rows).
              SizedBox(
                  width: double.infinity,
                  height: layout.stripH,
                  child: CustomPaint(
                      painter: _HBarAxisPainter(
                          layout: layout, colors: widget.colors))),
              if (layout.needsScroll)
                _scrollButtons(
                    canBack: canScrollBack,
                    canForward: canScrollForward,
                    onBack: () => scrollSnap(
                        false, layout.rowH, widget.categories.length),
                    onForward: () =>
                        scrollSnap(true, layout.rowH, widget.categories.length),
                    direction: Axis.vertical),
            ],
          );
        },
      ),
      legend: widget.showLegend
          ? ChartLegend(
              labels: [for (final s in widget.series) s.stringOf('category')],
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend)
          : null,
    );
  }
}

class LineChartWidget extends StatefulWidget {
  const LineChartWidget(
      {required this.categories,
      required this.series,
      this.palette = _defaultPalette,
      this.height = 220,
      this.showLegend = true,
      this.area = false,
      this.curved = true,
      this.step = false,
      this.showDots = false,
      this.density = 'default',
      this.condensed = false,
      this.tickVariant,
      this.colors = const ChartColors(),
      this.onTap});
  final List<String> categories;
  final List<ElementNode> series;
  final List<Color> palette;
  final ChartColors colors;
  final double height;
  final bool showLegend;
  // React's density / condensed / tickVariant, as on BarChartWidget.
  final String density;
  final bool condensed;
  final String? tickVariant;
  final bool area;
  // React's variant default is natural (curved), not linear.
  final bool curved;
  final bool step;
  // React's showDots default is false.
  final bool showDots;
  // React's onClick: the tapped category index.
  final ValueChanged<int>? onTap;
  @override
  State<LineChartWidget> createState() => _LineChartWidgetState();
}

class _LineChartWidgetState extends State<LineChartWidget>
    with _LegendToggle<LineChartWidget>, _ScrollControls<LineChartWidget> {
  @override
  Widget build(BuildContext context) {
    // No data at all (a Query returning nothing): the empty state,
    // not an empty plot (React #1772).
    if (widget.categories.isEmpty) {
      return _chartEmptyBox(height: widget.height, colors: widget.colors);
    }
    final all = [for (final s in widget.series) _seriesValues(s)];
    return _chartBox(
      colors: widget.colors,
      height: widget.height,
      chart: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = Size(constraints.maxWidth, constraints.maxHeight);
          final layout = cartesianLayout(
              categories: widget.categories,
              all: all,
              stacked: false,
              viewport: viewport,
              density: widget.density,
              condensed: widget.condensed,
              tickVariant: widget.tickVariant);
          final chartH = layout.plotH + layout.labelH;
          // Hover positions arrive in row coordinates (axis + plot
          // viewport); the plot painter works in content
          // coordinates, so the axis width comes off and the
          // scroll offset goes on.
          Offset? toContent(Offset? pos) => pos == null
              ? null
              : Offset(
                  pos.dx -
                      layout.axisW +
                      (scrollController.hasClients
                          ? scrollController.offset
                          : 0),
                  pos.dy);
          return Column(
            children: [
              Expanded(
                child: _HoverArea(
                  colors: widget.colors,
                  onHover: (pos, area) {
                    final content = toContent(pos)!;
                    // Points sit at slot centers (React's
                    // scalePoint), so the hovered point is the
                    // hovered slot.
                    final ci = _categoryAtX(content.dx, 0, layout.contentWidth,
                        widget.categories.length);
                    if (ci < 0) return null;
                    final rows = <TipRow>[];
                    for (var si = 0; si < widget.series.length; si++) {
                      if (hidden.contains(si)) continue;
                      rows.add((
                        label: widget.series[si].stringOf('category'),
                        value: _tooltipValue(
                            ci < all[si].length ? all[si][ci] : null),
                        color: _colorAt(widget.palette, si)
                      ));
                    }
                    return (title: widget.categories[ci], rows: rows);
                  },
                  onTap: (pos, area) {
                    final content = toContent(pos)!;
                    final ci = _categoryAtX(content.dx, 0, layout.contentWidth,
                        widget.categories.length);
                    if (ci >= 0) widget.onTap?.call(ci);
                  },
                  builder: (context, hoverPos, area) {
                    final plot = SizedBox(
                      width: layout.contentWidth,
                      height: chartH,
                      child: CustomPaint(
                          key: const Key('chart-plot'),
                          painter: _LinePlotPainter(
                              categories: widget.categories,
                              all: all,
                              palette: widget.palette,
                              area: widget.area,
                              curved: widget.curved,
                              step: widget.step,
                              layout: layout,
                              hidden: hidden,
                              hoverPos: toContent(hoverPos),
                              showDots: widget.showDots,
                              colors: widget.colors)),
                    );
                    return Row(
                      children: [
                        SizedBox(
                            width: layout.axisW,
                            height: chartH,
                            child: CustomPaint(
                                painter: _YAxisPainter(
                                    domain: layout.domain,
                                    plotH: layout.plotH,
                                    colors: widget.colors))),
                        Expanded(
                            child: layout.needsScroll
                                ? SingleChildScrollView(
                                    controller: scrollController,
                                    scrollDirection: Axis.horizontal,
                                    child: plot)
                                : plot),
                      ],
                    );
                  },
                ),
              ),
              if (layout.needsScroll)
                _scrollButtons(
                    canBack: canScrollBack,
                    canForward: canScrollForward,
                    onBack: () => scrollSnap(
                        false, layout.slotWidth, widget.categories.length),
                    onForward: () => scrollSnap(
                        true, layout.slotWidth, widget.categories.length),
                    direction: Axis.horizontal),
            ],
          );
        },
      ),
      legend: widget.showLegend
          ? ChartLegend(
              labels: [for (final s in widget.series) s.stringOf('category')],
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend)
          : null,
    );
  }
}

class PieChartWidget extends StatefulWidget {
  const PieChartWidget(
      {required this.labels,
      required this.values,
      this.variant = 'pie',
      this.appearance = 'circular',
      this.palette = _defaultPalette,
      this.colors = const ChartColors(),
      this.onTap});
  final List<String> labels;
  final List<double?> values;
  final String variant;
  final String appearance;
  final List<Color> palette;
  final ChartColors colors;
  // React's onClick: the tapped slice index.
  final ValueChanged<int>? onTap;
  @override
  State<PieChartWidget> createState() => _PieChartWidgetState();
}

class _PieChartWidgetState extends State<PieChartWidget>
    with _LegendToggle<PieChartWidget> {
  int? _legendHovered;

  @override
  Widget build(BuildContext context) {
    // No data at all: the empty state, not an empty circle
    // (React #1772).
    if (widget.labels.isEmpty) {
      return _chartEmptyBox(height: 180, colors: widget.colors);
    }
    // Shared by the tooltip hit test and the hover dim: the painter
    // re-normalizes over the visible slices, so the hit test runs
    // on the same filtered values.
    int? pieHit(Offset pos, Size area) {
      final visible = <int>[
        for (var i = 0; i < widget.labels.length; i++)
          if (!hidden.contains(i)) i
      ];
      final vals = [
        for (final i in visible)
          i < widget.values.length ? widget.values[i] ?? 0.0 : 0.0
      ];
      // A donut's hole is empty (see _pieSliceAt); other variants
      // have no hole.
      final innerR = widget.variant == 'donut' ? 40.0 : 0.0;
      final hit = widget.appearance == 'semiCircular'
          ? _semiPieSliceAt(pos, area, vals, innerR: innerR)
          : _pieSliceAt(pos, area, vals, innerR: innerR);
      if (hit < 0) return null;
      return visible[hit];
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
          border: Border.all(color: widget.colors.border),
          borderRadius: BorderRadius.circular(8)),
      child: Column(
        children: [
          SizedBox(
            height: 180,
            width: double.infinity,
            child: _HoverArea(
              colors: widget.colors,
              onHover: (pos, area) {
                final i = pieHit(pos, area);
                if (i == null) return null;
                final v = i < widget.values.length ? widget.values[i] : null;
                return (
                  title: widget.labels[i],
                  rows: [
                    (
                      label: widget.labels[i],
                      value: _tooltipValue(v),
                      color: _colorAt(widget.palette, i)
                    )
                  ],
                );
              },
              onTap: (pos, area) {
                final i = pieHit(pos, area);
                if (i != null) widget.onTap?.call(i);
              },
              builder: (context, hoverPos, area) => CustomPaint(
                  painter: _PiePainter(
                      labels: widget.labels,
                      values: widget.values,
                      variant: widget.variant,
                      appearance: widget.appearance,
                      palette: widget.palette,
                      hidden: hidden,
                      hovered: _legendHovered ??
                          (hoverPos == null ? null : pieHit(hoverPos, area)))),
            ),
          ),
          _StackedLegend(
              labels: widget.labels,
              values: widget.values,
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend,
              onHover: (i) => setState(() => _legendHovered = i)),
        ],
      ),
    );
  }
}

class RadarChartWidget extends StatefulWidget {
  const RadarChartWidget(
      {required this.categories,
      required this.series,
      this.palette = _defaultPalette,
      this.area = false,
      this.colors = const ChartColors(),
      this.onTap});
  final List<String> categories;
  final List<ElementNode> series;
  final List<Color> palette;
  final ChartColors colors;
  // React's radar variant: line (the default, outline only) or
  // area (filled). Lang's RadarChart exposes no variant, so the
  // renderer always gets the line default.
  final bool area;
  // React's onClick: the tapped axis index.
  final ValueChanged<int>? onTap;
  @override
  State<RadarChartWidget> createState() => _RadarChartWidgetState();
}

class _RadarChartWidgetState extends State<RadarChartWidget>
    with _LegendToggle<RadarChartWidget> {
  @override
  Widget build(BuildContext context) {
    // No data at all: the empty state, not an empty web
    // (React #1772).
    if (widget.categories.isEmpty) {
      return _chartEmptyBox(height: 240, colors: widget.colors);
    }
    // An empty series list (e.g. a Query returning nothing) renders
    // the bordered empty box instead of crashing the whole render.
    if (widget.series.isEmpty) {
      return _chartBox(
          colors: widget.colors, height: 240, chart: const SizedBox.shrink());
    }
    final all = [for (final s in widget.series) _seriesValues(s)];
    var maxV = 0.0;
    for (final list in all) {
      for (final v in list) {
        // Missing values don't set the scale.
        if (v != null) maxV = math.max(maxV, v);
      }
    }
    return Container(
      height: 240,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
          border: Border.all(color: widget.colors.border),
          borderRadius: BorderRadius.circular(8)),
      child: Column(
        children: [
          Expanded(
            child: SizedBox.expand(
              child: _HoverArea(
                colors: widget.colors,
                onHover: (pos, area) {
                  final axis =
                      _radarAxisAt(pos, area, widget.categories.length);
                  if (axis < 0) return null;
                  final rows = <TipRow>[];
                  for (var si = 0; si < widget.series.length; si++) {
                    if (hidden.contains(si)) continue;
                    rows.add((
                      label: widget.series[si].stringOf('category'),
                      value: _tooltipValue(
                          axis < all[si].length ? all[si][axis] : null),
                      color: _colorAt(widget.palette, si)
                    ));
                  }
                  return (title: widget.categories[axis], rows: rows);
                },
                onTap: (pos, area) {
                  final axis =
                      _radarAxisAt(pos, area, widget.categories.length);
                  if (axis >= 0) widget.onTap?.call(axis);
                },
                builder: (context, _, __) => CustomPaint(
                    painter: _RadarPainter(
                        categories: widget.categories,
                        all: all,
                        palette: widget.palette,
                        maxV: maxV,
                        hidden: hidden,
                        area: widget.area,
                        colors: widget.colors)),
              ),
            ),
          ),
          ChartLegend(
              labels: [for (final s in widget.series) s.stringOf('category')],
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend),
        ],
      ),
    );
  }
}

class RadialChartWidget extends StatefulWidget {
  const RadialChartWidget(
      {required this.labels,
      required this.values,
      this.palette = _defaultPalette,
      this.colors = const ChartColors(),
      this.onTap});
  final List<String> labels;
  final List<double?> values;
  final List<Color> palette;
  final ChartColors colors;
  // React's onClick: the tapped ring index.
  final ValueChanged<int>? onTap;
  @override
  State<RadialChartWidget> createState() => _RadialChartWidgetState();
}

class _RadialChartWidgetState extends State<RadialChartWidget>
    with _LegendToggle<RadialChartWidget> {
  int? _legendHovered;

  @override
  Widget build(BuildContext context) {
    // No data at all: the empty state, not empty rings
    // (React #1772).
    if (widget.labels.isEmpty) {
      return _chartEmptyBox(height: 180, colors: widget.colors);
    }
    final maxV =
        widget.values.fold<double>(1, (m, v) => v == null ? m : math.max(m, v));
    // Rings keep their index-based radii when hidden, so the hit
    // index is already the original one.
    int? ringHit(Offset pos, Size area) {
      // The painter draws values.length rings; labels alone would
      // admit ghost rings past the last value.
      final hit = _radialRingAt(
          pos, area, math.min(widget.labels.length, widget.values.length));
      if (hit < 0 || hidden.contains(hit)) return null;
      return hit;
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
          border: Border.all(color: widget.colors.border),
          borderRadius: BorderRadius.circular(8)),
      child: Column(
        children: [
          SizedBox(
            height: 180,
            width: double.infinity,
            child: _HoverArea(
              colors: widget.colors,
              onHover: (pos, area) {
                final hit = ringHit(pos, area);
                if (hit == null) return null;
                final v =
                    hit < widget.values.length ? widget.values[hit] : null;
                return (
                  title: widget.labels[hit],
                  rows: [
                    (
                      label: widget.labels[hit],
                      value: _tooltipValue(v),
                      color: _colorAt(widget.palette, hit)
                    )
                  ],
                );
              },
              onTap: (pos, area) {
                final hit = ringHit(pos, area);
                if (hit != null) widget.onTap?.call(hit);
              },
              builder: (context, hoverPos, area) => CustomPaint(
                  painter: _RadialPainter(
                      values: widget.values,
                      palette: widget.palette,
                      maxV: maxV,
                      hidden: hidden,
                      hovered: _legendHovered ??
                          (hoverPos == null ? null : ringHit(hoverPos, area)),
                      colors: widget.colors)),
            ),
          ),
          _StackedLegend(
              labels: widget.labels,
              values: widget.values,
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend,
              onHover: (i) => setState(() => _legendHovered = i)),
        ],
      ),
    );
  }
}

class SingleStackedBarWidget extends StatefulWidget {
  const SingleStackedBarWidget(
      {required this.labels,
      required this.values,
      this.palette = _defaultPalette,
      this.colors = const ChartColors(),
      this.onTap});
  final List<String> labels;
  final List<double?> values;
  final List<Color> palette;
  final ChartColors colors;
  // React's onClick: the tapped segment index.
  final ValueChanged<int>? onTap;
  @override
  State<SingleStackedBarWidget> createState() => _SingleStackedBarWidgetState();
}

class _SingleStackedBarWidgetState extends State<SingleStackedBarWidget> {
  // Hovering a legend row highlights its segment and dims the rest,
  // like React's SegmentedBar. (Track hover comes through the
  // _HoverArea builder, so the two never fight.)
  int? _legendHovered;

  @override
  Widget build(BuildContext context) {
    // No data at all: the empty state, not an empty track
    // (React #1772).
    if (widget.labels.isEmpty) {
      return _chartEmptyBox(height: 64, colors: widget.colors);
    }
    final total = widget.values.fold<double>(0, (a, b) => a + (b ?? 0));
    final padded = [
      for (var i = 0; i < widget.labels.length; i++)
        i < widget.values.length ? widget.values[i] : null
    ];
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 20,
            child: _HoverArea(
              colors: widget.colors,
              onHover: (pos, area) {
                final seg =
                    _stackedSegmentAtX(pos.dx, area.width, padded, total);
                if (seg < 0) return null;
                final v = padded[seg];
                final pct = v == null || total == 0 ? null : v / total * 100;
                final color = _colorAt(widget.palette, seg);
                return (
                  title: widget.labels[seg],
                  rows: [
                    (
                      label: widget.labels[seg],
                      value: _tooltipValue(v),
                      color: color
                    ),
                    (
                      label: 'Percentage',
                      value: pct == null ? '—' : '${pct.toStringAsFixed(1)}%',
                      color: color
                    )
                  ],
                );
              },
              onTap: (pos, area) {
                final seg =
                    _stackedSegmentAtX(pos.dx, area.width, padded, total);
                if (seg >= 0) widget.onTap?.call(seg);
              },
              builder: (context, hoverPos, area) {
                final trackHovered = hoverPos == null
                    ? null
                    : _stackedSegmentAtX(
                        hoverPos.dx, area.width, padded, total);
                return CustomPaint(
                    painter: _StackedBarPainter(
                        values: padded,
                        palette: widget.palette,
                        total: total,
                        hoveredSegment: _legendHovered ?? trackHovered,
                        colors: widget.colors));
              },
            ),
          ),
          // React's gap between the bar and the DefaultLegend.
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            children: [
              for (var i = 0; i < widget.labels.length; i++)
                MouseRegion(
                  onEnter: (_) => setState(() => _legendHovered = i),
                  onExit: (_) => setState(() => _legendHovered = null),
                  // No toggle and no dim on the row itself: React's
                  // SegmentedBar only hover-highlights.
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                        width: 10,
                        height: 10,
                        color: _colorAt(widget.palette, i)),
                    const SizedBox(width: 4),
                    Text(widget.labels[i]),
                    const SizedBox(width: 6),
                    Text(padded[i] == null
                        ? MISSING_VALUE_LABEL
                        : total == 0
                            ? '0.0%'
                            : '${(padded[i]! / total * 100).toStringAsFixed(1)}%')
                  ]),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class ScatterChartWidget extends StatefulWidget {
  const ScatterChartWidget(
      {required this.series,
      this.palette = _defaultPalette,
      this.colors = const ChartColors(),
      this.onTap});
  final List<ElementNode> series;
  final List<Color> palette;
  final ChartColors colors;
  // React's onClick: the tapped point, as (series index, point
  // index within that series).
  final void Function(int seriesIndex, int pointIndex)? onTap;
  @override
  State<ScatterChartWidget> createState() => _ScatterChartWidgetState();
}

class _ScatterChartWidgetState extends State<ScatterChartWidget>
    with _LegendToggle<ScatterChartWidget> {
  @override
  Widget build(BuildContext context) {
    final full = computeScatterLayout(widget.series);
    // No placeable point at all: the empty state, not empty axes
    // (React #1772). Legend-hidden dots don't count: hiding a
    // series is not missing data.
    if (full.dots.isEmpty) {
      return _chartEmptyBox(height: 240, colors: widget.colors);
    }
    // Filter dots, not series: colours come from seriesIndex, so
    // they never shift when a dataset is hidden.
    final layout = (
      dots: [
        for (final d in full.dots)
          if (!hidden.contains(d.seriesIndex)) d
      ],
      minX: full.minX,
      maxX: full.maxX,
      minY: full.minY,
      maxY: full.maxY
    );
    return Container(
      height: 240,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
          border: Border.all(color: widget.colors.border),
          borderRadius: BorderRadius.circular(8)),
      child: Column(
        children: [
          Expanded(
            child: SizedBox.expand(
              child: _HoverArea(
                colors: widget.colors,
                onHover: (pos, area) {
                  final plot = scatterPlotFor(layout, area);
                  final hit = _scatterDotAt(pos, plot, layout.dots);
                  if (hit < 0) return null;
                  final d = layout.dots[hit];
                  final color = _colorAt(widget.palette, d.seriesIndex);
                  final rows = <TipRow>[
                    (label: 'x', value: _fmtGrouped(d.x), color: color),
                    (label: 'y', value: _fmtGrouped(d.y), color: color)
                  ];
                  // Bubble size is encoded by z, so a dot with z
                  // names it in the tooltip.
                  if (d.z != null) {
                    rows.add(
                        (label: 'z', value: _fmtGrouped(d.z!), color: color));
                  }
                  return (
                    title: widget.series[d.seriesIndex].stringOf('name'),
                    rows: rows,
                  );
                },
                onTap: (pos, area) {
                  final plot = scatterPlotFor(layout, area);
                  final hit = _scatterDotAt(pos, plot, layout.dots);
                  if (hit < 0) return;
                  final d = layout.dots[hit];
                  // The point's original index in its series'
                  // input, not its position among the placed dots
                  // (React #1772: `pointIndexes`).
                  widget.onTap?.call(d.seriesIndex, d.pointIndex);
                },
                builder: (context, _, __) => CustomPaint(
                    painter: _ScatterPainter(
                        layout: layout,
                        palette: widget.palette,
                        colors: widget.colors)),
              ),
            ),
          ),
          ChartLegend(
              labels: [for (final s in widget.series) s.stringOf('name')],
              palette: widget.palette,
              hidden: hidden,
              onToggle: toggleLegend),
        ],
      ),
    );
  }
}
