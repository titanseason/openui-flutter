part of 'charts.dart';

// ---------------- Pie ----------------

class _PiePainter extends CustomPainter {
  _PiePainter(
      {required this.labels,
      required this.values,
      required this.variant,
      required this.appearance,
      required this.palette,
      this.hidden = const {},
      this.hovered});
  final List<String> labels;
  final List<double?> values;
  final String variant;
  final String appearance;
  final List<Color> palette;
  final Set<int> hidden;
  // Legend or slice hover: the hovered slice stays full, the rest
  // dim, like React's stacked-legend linking.
  final int? hovered;

  @override
  void paint(Canvas canvas, Size size) {
    // Hidden slices drop out and the rest re-normalize over the
    // visible values, like React's legend toggle.
    final visible = <int>[];
    var total = 0.0;
    for (var i = 0; i < labels.length; i++) {
      if (hidden.contains(i)) continue;
      visible.add(i);
      // A missing value contributes nothing to the total
      // (React #1772); its legend row reads "No data".
      total += (i < values.length ? values[i] : null) ?? 0;
    }
    if (total <= 0 || labels.isEmpty) return;
    final center = Offset(size.width / 2, size.height / 2);
    final outerR = math.min(size.width, size.height) / 2 - 4;
    if (outerR <= 0) return;
    final donut = variant == 'donut';
    final semi = appearance == 'semiCircular';
    // Circular starts at 3 o'clock, semi-circular at 9 o'clock so
    // the real sections cover exactly the top half.
    final fullSweep = semi ? math.pi : math.pi * 2;
    var angle = semi ? math.pi : 0.0;
    final gap = 2 / outerR; // ~2px arc gap between sections.
    for (final i in visible) {
      final v = (i < values.length ? values[i] : null) ?? 0;
      final sweep = v / total * fullSweep;
      if (sweep <= 0) continue;
      final inset = math.min(gap / 2, sweep / 2);
      final a0 = angle + inset;
      final a1 = angle + sweep - inset;
      if (a1 > a0) {
        final color = _colorAt(palette, i);
        final paint = Paint()
          ..color = (hovered != null && hovered != i)
              ? color.withValues(alpha: 0.4)
              : color;
        if (donut && outerR > 42) {
          final midR = (outerR + 40) / 2;
          canvas.drawArc(
              Rect.fromCircle(center: center, radius: midR),
              a0,
              a1 - a0,
              false,
              paint
                ..style = PaintingStyle.stroke
                ..strokeWidth = outerR - 40);
        } else {
          final path = Path()
            ..moveTo(center.dx, center.dy)
            ..arcTo(Rect.fromCircle(center: center, radius: outerR), a0,
                a1 - a0, false)
            ..close();
          canvas.drawPath(path, paint);
        }
      }
      // React draws no text on the slices: labels live in the
      // legend (and the tooltip), never on the pie itself.
      angle += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
