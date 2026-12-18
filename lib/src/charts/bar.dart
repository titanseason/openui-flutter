part of 'charts.dart';

// ---------------- Bar / horizontal bar ----------------

/// The fixed Y axis column beside a scrolling plot: axis line plus
/// right-aligned tick labels. The gridlines live in the plot
/// painter (they scroll with the content).
class _YAxisPainter extends CustomPainter {
  _YAxisPainter(
      {required this.domain,
      required this.plotH,
      this.colors = const ChartColors()});
  final YDomain domain;
  final double plotH;
  final ChartColors colors;
  @override
  void paint(Canvas canvas, Size size) {
    _paintYAxis(canvas, domain, size.width, plotH, colors: colors);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

class _BarPlotPainter extends CustomPainter {
  _BarPlotPainter(
      {required this.categories,
      required this.all,
      required this.palette,
      required this.stacked,
      required this.layout,
      this.hidden = const {},
      this.hoverPos,
      this.colors = const ChartColors()});
  final List<String> categories;
  final List<List<double?>> all;
  final List<Color> palette;
  final bool stacked;
  final CartesianLayout layout;
  final Set<int> hidden;
  final Offset? hoverPos;
  final ChartColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (categories.isEmpty || size.width <= 0 || size.height <= 0) return;
    final domain = layout.domain;
    final plotH = layout.plotH;
    final slot = layout.slotWidth;
    double y(double v) => yForValue(v, domain, plotH);
    final baseline = y(0);
    // Horizontal gridlines across the content width.
    final gridPaint = Paint()
      ..color = colors.grid
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final t in domain.ticks) {
      final gy = y(t);
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), gridPaint);
    }
    final n = categories.length;
    final m = all.length;
    for (var ci = 0; ci < n; ci++) {
      final x0 = ci * slot;
      // React's hovered-column highlight: a translucent rect over
      // the whole slot, under the bars.
      final hp = hoverPos;
      if (hp != null && _categoryAtX(hp.dx, 0, layout.contentWidth, n) == ci) {
        canvas.drawRect(Rect.fromLTWH(x0, 0, slot, plotH),
            Paint()..color = Colors.grey.withValues(alpha: 0.1));
      }
      if (stacked) {
        final rodW = math.min(16.0, slot);
        final cx = x0 + (slot - rodW) / 2;
        var runUp = 0.0;
        var runDown = 0.0;
        // Only the far ends get rounded corners: the topmost
        // positive segment on top, the bottommost negative one at
        // the bottom.
        var topSi = -1;
        var botSi = -1;
        for (var si = 0; si < m; si++) {
          if (hidden.contains(si) || ci >= all[si].length) continue;
          // A missing value has no end: it neither caps the stack
          // nor counts toward it (React #1772 keeps stacked bars
          // numerically the same).
          final vv = all[si][ci];
          if (vv == null) continue;
          if (vv > 0) topSi = si;
          if (vv < 0) botSi = si;
        }
        for (var si = 0; si < m; si++) {
          if (hidden.contains(si)) continue;
          // A missing value draws nothing but keeps its slot
          // (React #1772); a literal 0 still draws nothing — a
          // zero-height bar is invisible either way.
          final v = ci < all[si].length ? all[si][ci] : null;
          if (v == null || v == 0) continue;
          final paint = Paint()..color = _colorAt(palette, si);
          if (v > 0) {
            final rect =
                Rect.fromLTWH(cx, y(runUp + v), rodW, y(runUp) - y(runUp + v));
            if (si == topSi) {
              _drawBarTop(canvas, rect, paint);
            } else {
              canvas.drawRect(rect, paint);
            }
            runUp += v;
          } else {
            final rect = Rect.fromLTWH(
                cx, y(runDown), rodW, y(runDown + v) - y(runDown));
            if (si == botSi) {
              _drawBarTop(canvas, rect, paint, flip: true);
            } else {
              canvas.drawRect(rect, paint);
            }
            runDown += v;
          }
        }
      } else {
        // Hidden series leave no gap: positions pack by visible
        // index, while colours still use the original series index.
        final visible = [
          for (var si = 0; si < m; si++)
            if (!hidden.contains(si)) si
        ];
        final rodW =
            visible.isEmpty ? 0.0 : math.min(16.0, slot / visible.length);
        final startX = x0 + (slot - rodW * visible.length) / 2;
        for (var vi = 0; vi < visible.length; vi++) {
          final si = visible[vi];
          final v = ci < all[si].length ? all[si][ci] : null;
          if (v == null || v == 0) continue;
          final paint = Paint()..color = _colorAt(palette, si);
          if (v > 0) {
            _drawBarTop(
                canvas,
                Rect.fromLTWH(startX + vi * rodW, y(v), rodW, baseline - y(v)),
                paint);
          } else {
            _drawBarTop(
                canvas,
                Rect.fromLTWH(
                    startX + vi * rodW, baseline, rodW, y(v) - baseline),
                paint,
                flip: true);
          }
        }
      }
      if (ci % layout.labelInterval == 0) {
        _paintCategoryLabel(
            canvas, layout, categories[ci], x0 + slot / 2, plotH,
            colors: colors);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

class _HBarPlotPainter extends CustomPainter {
  _HBarPlotPainter(
      {required this.categories,
      required this.all,
      required this.palette,
      required this.stacked,
      required this.layout,
      this.hidden = const {},
      this.hoverPos,
      this.colors = const ChartColors()});
  final List<String> categories;
  final List<List<double?>> all;
  final List<Color> palette;
  final bool stacked;
  final HBarLayout layout;
  final Set<int> hidden;
  final Offset? hoverPos;
  final ChartColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (categories.isEmpty || size.width <= 0 || size.height <= 0) return;
    final domain = layout.domain;
    double x(double v) =>
        layout.barX +
        layout.barW * (v - domain.min) / (domain.max - domain.min);
    final baseline = x(0);
    // Vertical gridlines span the scrolled content height.
    final gridPaint = Paint()
      ..color = colors.grid
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final t in domain.ticks) {
      final gx = x(t);
      canvas.drawLine(Offset(gx, 0), Offset(gx, size.height), gridPaint);
    }
    final n = categories.length;
    final m = all.length;
    for (var ci = 0; ci < n; ci++) {
      final y0 = ci * layout.rowH;
      final hp = hoverPos;
      if (hp != null && _categoryAtY(hp.dy, layout.contentH, n) == ci) {
        canvas.drawRect(Rect.fromLTWH(0, y0, size.width, layout.rowH),
            Paint()..color = Colors.grey.withValues(alpha: 0.1));
      }
      final tp = TextPainter(
          text: TextSpan(text: categories[ci], style: _axisLabelStyle(colors)),
          textDirection: TextDirection.ltr,
          ellipsis: '…')
        ..layout(maxWidth: layout.labelArea);
      tp.paint(
          canvas,
          Offset(
              layout.barX - 8 - tp.width, y0 + (layout.rowH - tp.height) / 2));
      if (stacked) {
        final thick = math.min(16.0, layout.rowH);
        final cy = y0 + (layout.rowH - thick) / 2;
        var runRight = 0.0;
        var runLeft = 0.0;
        var endSi = -1;
        var startSi = -1;
        for (var si = 0; si < m; si++) {
          if (hidden.contains(si) || ci >= all[si].length) continue;
          final vv = all[si][ci];
          if (vv == null) continue;
          if (vv > 0) endSi = si;
          if (vv < 0) startSi = si;
        }
        for (var si = 0; si < m; si++) {
          if (hidden.contains(si)) continue;
          final v = ci < all[si].length ? all[si][ci] : null;
          if (v == null || v == 0) continue;
          final paint = Paint()..color = _colorAt(palette, si);
          if (v > 0) {
            final rect = Rect.fromLTWH(
                x(runRight), cy, x(runRight + v) - x(runRight), thick);
            if (si == endSi) {
              _drawBarTop(canvas, rect, paint, horizontal: true);
            } else {
              canvas.drawRect(rect, paint);
            }
            runRight += v;
          } else {
            final rect = Rect.fromLTWH(
                x(runLeft + v), cy, x(runLeft) - x(runLeft + v), thick);
            if (si == startSi) {
              _drawBarTop(canvas, rect, paint, horizontal: true, flip: true);
            } else {
              canvas.drawRect(rect, paint);
            }
            runLeft += v;
          }
        }
      } else {
        // Same packing as the vertical grouped branch: hidden rows
        // leave no gap, colours keep original indices.
        final visible = [
          for (var si = 0; si < m; si++)
            if (!hidden.contains(si)) si
        ];
        final thick = visible.isEmpty
            ? 0.0
            : math.min(16.0, layout.rowH / visible.length);
        final startY = y0 + (layout.rowH - thick * visible.length) / 2;
        for (var vi = 0; vi < visible.length; vi++) {
          final si = visible[vi];
          final v = ci < all[si].length ? all[si][ci] : null;
          if (v == null || v == 0) continue;
          final paint = Paint()..color = _colorAt(palette, si);
          if (v > 0) {
            _drawBarTop(
                canvas,
                Rect.fromLTWH(
                    baseline, startY + vi * thick, x(v) - baseline, thick),
                paint,
                horizontal: true);
          } else {
            _drawBarTop(
                canvas,
                Rect.fromLTWH(
                    x(v), startY + vi * thick, baseline - x(v), thick),
                paint,
                horizontal: true,
                flip: true);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

/// The fixed bottom value-axis strip for horizontal bars: tick
/// labels only (the gridlines scroll with the rows).
class _HBarAxisPainter extends CustomPainter {
  _HBarAxisPainter({required this.layout, this.colors = const ChartColors()});
  final HBarLayout layout;
  final ChartColors colors;
  @override
  void paint(Canvas canvas, Size size) {
    final domain = layout.domain;
    double x(double v) =>
        layout.barX +
        layout.barW * (v - domain.min) / (domain.max - domain.min);
    for (final t in domain.ticks) {
      _paintWrappedLabel(canvas, formatAxisTick(t), x(t), 0, 60, 1,
          colors: colors);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
