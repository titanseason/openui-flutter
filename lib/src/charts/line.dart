part of 'charts.dart';

// ---------------- Line / area ----------------

class _LinePlotPainter extends CustomPainter {
  _LinePlotPainter(
      {required this.categories,
      required this.all,
      required this.palette,
      required this.area,
      required this.curved,
      required this.step,
      required this.layout,
      this.hidden = const {},
      this.hoverPos,
      this.showDots = false,
      this.colors = const ChartColors()});
  final List<String> categories;
  final List<List<double?>> all;
  final List<Color> palette;
  final bool area;
  final bool curved;
  final bool step;
  final CartesianLayout layout;
  final Set<int> hidden;
  final Offset? hoverPos;
  final ChartColors colors;
  // React's showDots (default false, dotRadius 3): static dots
  // are opt-in; the hovered active dot is separate and always on.
  final bool showDots;

  @override
  void paint(Canvas canvas, Size size) {
    // Like the bar painter: with no categories there is nothing to
    // draw, and without this the points collapse onto a degenerate
    // vertical line at x = 0.
    if (categories.isEmpty || size.width <= 0 || size.height <= 0) return;
    final domain = layout.domain;
    final plotH = layout.plotH;
    final n = categories.length;
    final denom = math.max(1, n - 1);
    double px(int ci) => layout.slotWidth * ci / denom;
    double py(double v) => yForValue(v, domain, plotH);
    // Horizontal gridlines across the content width.
    final gridPaint = Paint()
      ..color = colors.grid
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final t in domain.ticks) {
      final gy = py(t);
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), gridPaint);
    }
    final baseline = py(0);
    for (var si = 0; si < all.length; si++) {
      if (hidden.contains(si)) continue;
      final vals = all[si];
      if (vals.isEmpty) continue;
      // Points span the whole category in scroll mode: the first
      // point sits at the first slot's center, the last at the
      // last slot's center.
      Offset pt(int ci) => Offset(px(ci) + layout.slotWidth / 2, py(vals[ci]!));
      // A missing value breaks the line (React #1772: the path
      // breaks there, like d3 `.defined()`); each run of present
      // values draws its own line and area. A literal 0 still
      // plots at 0.
      final color = _colorAt(palette, si);
      var ci = 0;
      while (ci < vals.length) {
        if (vals[ci] == null) {
          ci++;
          continue;
        }
        var end = ci;
        while (end < vals.length && vals[end] != null) {
          end++;
        }
        final pts = [for (var i = ci; i < end; i++) pt(i)];
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        if (curved && pts.length > 2) {
          // Catmull-Rom to Bezier: a smooth curve through the points,
          // the same shape class as the old curved line chart.
          for (var i = 0; i < pts.length - 1; i++) {
            final p0 = i == 0 ? pts[i] : pts[i - 1];
            final p1 = pts[i];
            final p2 = pts[i + 1];
            final p3 = i + 2 < pts.length ? pts[i + 2] : pts[i + 1];
            path.cubicTo(
                p1.dx + (p2.dx - p0.dx) / 6,
                p1.dy + (p2.dy - p0.dy) / 6,
                p2.dx - (p3.dx - p1.dx) / 6,
                p2.dy - (p3.dy - p1.dy) / 6,
                p2.dx,
                p2.dy);
          }
        } else if (step) {
          for (var i = 1; i < pts.length; i++) {
            path.lineTo(pts[i].dx, pts[i - 1].dy);
            path.lineTo(pts[i].dx, pts[i].dy);
          }
        } else {
          for (var i = 1; i < pts.length; i++) {
            path.lineTo(pts[i].dx, pts[i].dy);
          }
        }
        if (area) {
          // Fill down to the zero baseline, not the plot bottom, so
          // negative areas hang below the axis like React's.
          final fill = Path.from(path)
            ..lineTo(pts.last.dx, baseline)
            ..lineTo(pts.first.dx, baseline)
            ..close();
          canvas.drawPath(fill, Paint()..color = color.withValues(alpha: 0.2));
        }
        canvas.drawPath(
            path,
            Paint()
              ..color = color
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2);
        ci = end;
      }
      // Dots: every present point with showDots, else only lone
      // points (no present neighbour on either side) so a point
      // left alone by gaps — or a series' single point — stays
      // visible. Never a dot at a missing point.
      final dotPaint = Paint()..color = color;
      for (var i = 0; i < vals.length; i++) {
        if (vals[i] == null) continue;
        final lone = (i == 0 || vals[i - 1] == null) &&
            (i == vals.length - 1 || vals[i + 1] == null);
        if (showDots || lone) {
          canvas.drawCircle(pt(i), 3, dotPaint);
        }
      }
      // React's activeDots (default on): the hovered point gets a
      // white ring so it reads as selected. Crosshair lines are
      // opt-in in React, so no vertical line here. No hover dot at
      // a missing point.
      final hp = hoverPos;
      if (hp != null) {
        // Points sit at slot centers, so the hovered point is the
        // hovered slot (React's scalePoint).
        final hci = _categoryAtX(hp.dx, 0, layout.contentWidth, n);
        if (hci >= 0 && hci < vals.length && vals[hci] != null) {
          canvas.drawCircle(pt(hci), 6, Paint()..color = Colors.white);
          canvas.drawCircle(pt(hci), 4, Paint()..color = color);
        }
      }
    }
    for (var ci = 0; ci < n; ci++) {
      if (ci % layout.labelInterval != 0) continue;
      _paintCategoryLabel(canvas, layout, categories[ci],
          ci * layout.slotWidth + layout.slotWidth / 2, plotH,
          colors: colors);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
