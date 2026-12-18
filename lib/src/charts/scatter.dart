part of 'charts.dart';

// ---------------- Scatter ----------------

/// One scatter dot in data coordinates, with its bubble radius
/// already resolved. [z] is the raw bubble value, if any, so the
/// tooltip can name it (React has no z concept). [pointIndex] is
/// the point's original index in its series' input, so onTap
/// reports the input index (React #1772: `pointIndexes`).
typedef ScatterDot = ({
  double x,
  double y,
  double radius,
  double? z,
  int seriesIndex,
  int pointIndex
});

/// The scatter layout in data coordinates: dots plus the axis
/// bounds the painter maps from.
typedef ScatterLayout = ({
  List<ScatterDot> dots,
  double minX,
  double maxX,
  double minY,
  double maxY
});

/// Pure data step of the scatter chart, kept separate from the
/// painter so tests can pin the bubble radii without a widget.
/// A point's z scales its bubble (area proportional to z, as in a
/// bubble chart); points without z keep the default radius.
ScatterLayout computeScatterLayout(List<ElementNode> series) {
  final raw = <({double x, double y, double? z, int si, int pi})>[];
  var minX = double.infinity,
      maxX = -double.infinity,
      minY = double.infinity,
      maxY = -double.infinity,
      maxZ = 0.0;
  for (var si = 0; si < series.length; si++) {
    final points = series[si].nodesOf('points');
    for (var pi = 0; pi < points.length; pi++) {
      final p = points[pi];
      // A point missing x or y is left out entirely (React #1772:
      // toPlottableScatterData); [pi] is its original index.
      final x = toChartNumber(p.props['x']);
      final y = toChartNumber(p.props['y']);
      if (x == null || y == null) continue;
      // A missing or non-numeric z neither drops the point nor
      // becomes NaN: the point keeps the default radius.
      final z = toChartNumber(p.props['z']);
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
      if (z != null) maxZ = math.max(maxZ, z);
      raw.add((x: x, y: y, z: z, si: si, pi: pi));
    }
  }
  final dots = <ScatterDot>[
    for (final p in raw)
      (
        x: p.x,
        y: p.y,
        radius:
            p.z == null ? 6 : (maxZ > 0 ? 4 + 8 * math.sqrt(p.z! / maxZ) : 4),
        z: p.z,
        seriesIndex: p.si,
        pointIndex: p.pi
      ),
  ];
  if (dots.isEmpty) {
    minX = 0;
    maxX = 1;
    minY = 0;
    maxY = 1;
  }
  return (
    dots: dots,
    minX: minX,
    maxX: maxX == minX ? minX + 1 : maxX,
    minY: minY,
    maxY: maxY == minY ? minY + 1 : maxY
  );
}

/// Plot geometry for a scatter chart, shared by the painter and
/// the tooltip hit test. Both axes are numeric (React's scatter
/// axes): nice domains without zero anchoring, Y on the left with
/// horizontal gridlines, X at the bottom with vertical gridlines.
typedef ScatterPlot = ({
  YDomain xDomain,
  YDomain yDomain,
  double left,
  double plotW,
  double plotH
});

ScatterPlot scatterPlotFor(ScatterLayout layout, Size area) {
  final plotH = math.max(0.0, area.height - _singleLineBand());
  final yDomain =
      niceDomain(layout.minY, layout.maxY, plotH, throughZero: false);
  final left = axisWidthForTicks(yDomain.ticks);
  final plotW = math.max(0.0, area.width - left);
  final xDomain = niceDomain(layout.minX, layout.maxX, plotW,
      throughZero: false, pixelsPerTick: 60);
  return (
    xDomain: xDomain,
    yDomain: yDomain,
    left: left,
    plotW: plotW,
    plotH: plotH
  );
}

class _ScatterPainter extends CustomPainter {
  _ScatterPainter(
      {required this.layout,
      required this.palette,
      this.colors = const ChartColors()});
  final ScatterLayout layout;
  final List<Color> palette;
  final ChartColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final plot = scatterPlotFor(layout, size);
    _paintAxisTicks(canvas, plot.yDomain, plot.left, plot.plotW, plot.plotH,
        colors: colors);
    _paintValueTicksBottom(
        canvas, plot.xDomain, plot.left, plot.plotW, plot.plotH,
        colors: colors);
    final spanX = plot.xDomain.max - plot.xDomain.min;
    final spanY = plot.yDomain.max - plot.yDomain.min;
    if (spanX <= 0 || spanY <= 0) return;
    for (final d in layout.dots) {
      final px = plot.left + plot.plotW * (d.x - plot.xDomain.min) / spanX;
      final py = plot.plotH - (d.y - plot.yDomain.min) / spanY * plot.plotH;
      canvas.drawCircle(Offset(px, py), d.radius,
          Paint()..color = _colorAt(palette, d.seriesIndex));
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
