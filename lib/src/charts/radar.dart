part of 'charts.dart';

// ---------------- Radar ----------------

/// Runs of present axes, starting just after the first missing
/// axis so no run wraps (React's `radarPresentRuns`, polarUtils.ts);
/// null when every axis is present.
List<List<int>>? _radarRuns(List<bool> present) {
  final firstMissing = present.indexOf(false);
  if (firstMissing == -1) return null;
  final runs = <List<int>>[];
  var run = <int>[];
  final n = present.length;
  for (var step = 1; step <= n; step++) {
    final i = (firstMissing + step) % n;
    if (present[i]) {
      run.add(i);
    } else if (run.isNotEmpty) {
      runs.add(run);
      run = [];
    }
  }
  if (run.isNotEmpty) runs.add(run);
  return runs;
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(
      {required this.categories,
      required this.all,
      required this.palette,
      required this.maxV,
      this.hidden = const {},
      this.area = false,
      this.colors = const ChartColors()});
  final List<String> categories;
  final List<List<double?>> all;
  final List<Color> palette;
  final double maxV;
  final ChartColors colors;
  final Set<int> hidden;
  // React's radar variant: line (the default) draws only the
  // outline, area fills it.
  final bool area;

  @override
  void paint(Canvas canvas, Size size) {
    final n = categories.length;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 24;
    if (n == 0 || radius <= 0) return;
    Offset vertex(int i, double r) {
      final angle = -math.pi / 2 + i * math.pi * 2 / n;
      return center + Offset(math.cos(angle) * r, math.sin(angle) * r);
    }

    final gridPaint = Paint()
      ..color = colors.border
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    if (n >= 3) {
      // React's gridLevels = 5: five concentric polygons.
      for (final f in [0.2, 0.4, 0.6, 0.8, 1.0]) {
        final path = Path();
        for (var i = 0; i < n; i++) {
          final p = vertex(i, radius * f);
          if (i == 0) {
            path.moveTo(p.dx, p.dy);
          } else {
            path.lineTo(p.dx, p.dy);
          }
        }
        path.close();
        canvas.drawPath(path, gridPaint);
      }
    }
    for (var i = 0; i < n; i++) {
      canvas.drawLine(center, vertex(i, radius), gridPaint);
    }
    for (var i = 0; i < n; i++) {
      _paintCenteredText(canvas, categories[i], vertex(i, radius + 14),
          fontSize: 11, colors: colors);
    }
    // Values scale relative to the largest entry, so the biggest
    // value always reaches the outer ring; all-zero data sits at
    // the center. All-negative data collapses the same way (maxV
    // starts at 0, so the scale is 0): React mirrors negative
    // values out into a flipped polygon, but collapsing is the
    // deliberate, more graceful behaviour here.
    final scale = maxV > 0 ? radius / maxV : 0.0;
    for (var si = 0; si < all.length; si++) {
      if (hidden.contains(si)) continue;
      final vals = all[si];
      // A missing axis has no vertex (React #1772): the polygon
      // breaks there instead of collapsing to the center.
      double? val(int i) => i < vals.length ? vals[i] : null;
      final color = _colorAt(palette, si);
      final dotPaint = Paint()..color = color;
      if (n == 1) {
        final v = val(0);
        if (v != null) canvas.drawCircle(vertex(0, v * scale), 3, dotPaint);
      } else if (n == 2) {
        // Geometrically degenerate: a line between the two values,
        // not a padded triangle; a single present value is a dot.
        final a = val(0), b = val(1);
        if (a != null && b != null) {
          final pa = vertex(0, a * scale);
          final pb = vertex(1, b * scale);
          canvas.drawLine(
              pa,
              pb,
              Paint()
                ..color = color
                ..strokeWidth = 2);
          canvas.drawCircle(pa, 3, dotPaint);
          canvas.drawCircle(pb, 3, dotPaint);
        } else if (a != null) {
          canvas.drawCircle(vertex(0, a * scale), 3, dotPaint);
        } else if (b != null) {
          canvas.drawCircle(vertex(1, b * scale), 3, dotPaint);
        }
      } else {
        final runs = _radarRuns([for (var i = 0; i < n; i++) val(i) != null]);
        if (runs == null) {
          final path = Path();
          for (var i = 0; i < n; i++) {
            final p = vertex(i, val(i)! * scale);
            if (i == 0) {
              path.moveTo(p.dx, p.dy);
            } else {
              path.lineTo(p.dx, p.dy);
            }
          }
          path.close();
          if (area) {
            canvas.drawPath(
                path, Paint()..color = color.withValues(alpha: 0.25));
          }
          canvas.drawPath(
              path,
              Paint()
                ..color = color
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2);
        } else {
          for (final run in runs) {
            if (run.length == 1) {
              canvas.drawCircle(
                  vertex(run.first, val(run.first)! * scale), 3, dotPaint);
            } else {
              final pts = [for (final i in run) vertex(i, val(i)! * scale)];
              if (area) {
                final fan = Path()..moveTo(center.dx, center.dy);
                for (final p in pts) {
                  fan.lineTo(p.dx, p.dy);
                }
                fan.close();
                canvas.drawPath(
                    fan, Paint()..color = color.withValues(alpha: 0.25));
              }
              final line = Path();
              for (var k = 0; k < pts.length; k++) {
                if (k == 0) {
                  line.moveTo(pts[k].dx, pts[k].dy);
                } else {
                  line.lineTo(pts[k].dx, pts[k].dy);
                }
              }
              canvas.drawPath(
                  line,
                  Paint()
                    ..color = color
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = 2);
            }
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
