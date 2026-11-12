import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// The one generic battery "pack" slab drawn in the see-through side view
/// (never real batteries; chemistry-agnostic). Fills with [soc] (0..100):
/// green while charging or healthy, amber when low; [pulse] animates a
/// breathing glow for equalize / balance.
class PackSlab extends StatefulWidget {
  const PackSlab({
    super.key,
    required this.soc,
    this.charging = false,
    this.pulse = false,
    this.stale = false,
  });

  final double? soc;
  final bool charging;
  final bool pulse;
  final bool stale;

  @override
  State<PackSlab> createState() => _PackSlabState();
}

class _PackSlabState extends State<PackSlab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600));

  @override
  void initState() {
    super.initState();
    if (widget.pulse) _c.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(PackSlab old) {
    super.didUpdateWidget(old);
    if (widget.pulse && !_c.isAnimating) {
      _c.repeat(reverse: true);
    } else if (!widget.pulse && _c.isAnimating) {
      _c
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final soc = widget.soc;
    final low = soc != null && soc < 20 && !widget.charging;
    final fill = widget.stale ? p.textFaint : (low ? p.warn : p.charge);
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => CustomPaint(
        size: Size.infinite,
        painter: _SlabPainter(
          level: soc == null ? 0 : (soc / 100).clamp(0.0, 1.0),
          fill: fill,
          pulse: widget.pulse ? _c.value : null,
        ),
      ),
    );
  }
}

class _SlabPainter extends CustomPainter {
  _SlabPainter({required this.level, required this.fill, this.pulse});
  final double level;
  final Color fill;
  final double? pulse;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(math.min(size.height * .28, 14));
    final box = RRect.fromRectAndRadius(Offset.zero & size, r);
    final glow = pulse;
    if (glow != null) {
      canvas.drawRRect(
          box.inflate(4 + 8 * glow),
          Paint()
            ..color = fill.withValues(alpha: .18 + .30 * glow)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, 10 + 8 * glow));
    }
    canvas.drawRRect(box, Paint()..color = const Color(0xE6101214));
    canvas.save();
    canvas.clipRRect(box);
    final w = size.width * level;
    canvas.drawRect(
        Rect.fromLTWH(0, 0, w, size.height),
        Paint()
          ..shader = LinearGradient(colors: [
            fill.withValues(alpha: .55),
            fill.withValues(alpha: .95),
          ]).createShader(Rect.fromLTWH(0, 0, math.max(w, 1), size.height)));
    // Cell seams: purely decorative, not a battery count.
    final seam = Paint()..color = const Color(0x33000000);
    for (var i = 1; i < 8; i++) {
      final x = size.width * i / 8;
      canvas.drawRect(Rect.fromLTWH(x - .75, 0, 1.5, size.height), seam);
    }
    canvas.restore();
    canvas.drawRRect(
        box,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = fill.withValues(alpha: .9));
  }

  @override
  bool shouldRepaint(_SlabPainter o) =>
      o.level != level || o.fill != fill || o.pulse != pulse;
}
