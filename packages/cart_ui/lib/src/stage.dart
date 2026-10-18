import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// The wireframe perspective ground the cart stands on (painted, no image):
/// a square grid on a plane seen from cart height, flat under the cart and
/// rolling gently to the sides, fading out toward the horizon and the
/// edges. [horizon] is the horizon's y as a fraction of the height.
class GroundGrid extends StatelessWidget {
  const GroundGrid({super.key, this.horizon = .6, this.color});
  final double horizon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: GroundGridPainter(
          color: color ?? p.grid.withValues(alpha: p.isNight ? .55 : .7),
          horizon: horizon,
        ),
      ),
    );
  }
}

class GroundGridPainter extends CustomPainter {
  GroundGridPainter({required this.color, this.horizon = .6});
  final Color color;
  final double horizon;

  /// World cell size (camera height = 1).
  static const double cell = .16;
  static const double nearZ = .9, farZ = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final hy = size.height * horizon;
    // Focal length: z = 1 lands on the bottom edge.
    final f = size.height - hy;
    // Flat under the cart, rolling dunes to the sides.
    double lift(double x, double z) {
      final ax = x.abs();
      final t = ((ax - .9) / 2.4).clamp(0.0, 1.0);
      final amp = .55 * t * t * (3 - 2 * t);
      return amp *
          (.55 + .45 * math.sin(z * .9 + x * 1.3)) *
          (.75 + .25 * math.cos(z * 1.7 - x * .6));
    }

    Offset project(double x, double z) =>
        Offset(cx + x * f / z, hy + (1 - lift(x, z)) * f / z);

    final rect = Offset.zero & size;
    canvas.saveLayer(rect, Paint());
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    final halfX = (size.width / 2 + 40) * farZ / f;
    // Lines of constant depth.
    for (var z = nearZ; z <= farZ; z += cell * (z < 3 ? 1 : 2)) {
      final path = Path();
      var first = true;
      final span = (size.width / 2 + 40) * z / f;
      for (var x = -span; x <= span; x += cell / 2) {
        final o = project(x, z);
        first ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
        first = false;
      }
      canvas.drawPath(path, pen);
    }
    // Lines of constant x, toward the vanishing point.
    for (var x = -halfX; x <= halfX; x += cell) {
      final path = Path();
      var first = true;
      for (var z = nearZ; z <= farZ; z *= 1.06) {
        final o = project(x, z);
        if (o.dx < -60 || o.dx > size.width + 60) {
          first = true;
          continue;
        }
        first ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
        first = false;
      }
      canvas.drawPath(path, pen);
    }

    // Fade: out toward the sides and bottom corners ...
    canvas.drawRect(
        rect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = RadialGradient(
            center: const Alignment(0, .9),
            radius: .95,
            colors: const [
              Color(0xFF000000),
              Color(0xFF000000),
              Color(0x00000000)
            ],
            stops: const [0, .45, 1],
          ).createShader(Rect.fromCenter(
              center: Offset(cx, size.height * .95),
              width: size.width * 1.1,
              height: size.height * 1.1)));
    // ... and toward the horizon, where the lines crowd.
    canvas.drawRect(
        rect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [
              Color(0x00000000),
              Color(0x00000000),
              Color(0xFF000000)
            ],
            stops: [0, horizon - .1, horizon + .22],
          ).createShader(rect));
    canvas.restore();
  }

  @override
  bool shouldRepaint(GroundGridPainter o) =>
      o.color != color || o.horizon != horizon;
}

/// The arch frame around the speed: a rounded-top frame whose stroke fades
/// out downward, with a soft glow inside and a gap in the top edge for the
/// label that sits on it ([gap] px wide, centred).
///
/// [fill] (0..1, null = none) draws a rising level inside the arch in
/// [fillColor] (charging: SOC); [pulse] (0..1) breathes its opacity.
class StageArch extends StatelessWidget {
  const StageArch({
    super.key,
    required this.color,
    this.gap = 0,
    this.fill,
    this.fillColor,
    this.pulse = 1,
    this.radius = 64,
    this.stroke = 4,
  });

  final Color color;
  final double gap;
  final double? fill;
  final Color? fillColor;
  final double pulse;
  final double radius;
  final double stroke;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return CustomPaint(
      size: Size.infinite,
      painter: StageArchPainter(
        color: color,
        glow: p.archFill.withValues(alpha: p.isNight ? .07 : .6),
        gap: gap,
        fill: fill,
        fillColor: fillColor ?? color,
        pulse: pulse,
        radius: radius,
        stroke: stroke,
      ),
    );
  }
}

class StageArchPainter extends CustomPainter {
  StageArchPainter({
    required this.color,
    required this.glow,
    required this.gap,
    required this.fill,
    required this.fillColor,
    required this.pulse,
    required this.radius,
    required this.stroke,
  });

  final Color color, glow, fillColor;
  final double gap, radius, stroke, pulse;
  final double? fill;

  @override
  void paint(Canvas canvas, Size size) {
    final s = stroke / 2;
    final l = s, t = s, r = size.width - s, b = size.height;
    final rad = math.min(radius, (r - l) / 2);
    final inside = Path()
      ..moveTo(l, b)
      ..lineTo(l, t + rad)
      ..arcToPoint(Offset(l + rad, t), radius: Radius.circular(rad))
      ..lineTo(r - rad, t)
      ..arcToPoint(Offset(r, t + rad), radius: Radius.circular(rad))
      ..lineTo(r, b)
      ..close();
    final box = Offset.zero & size;

    // Soft glow inside, fading down.
    canvas.drawPath(
        inside,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [glow, glow.withValues(alpha: 0)],
            stops: const [0, .75],
          ).createShader(box));

    final level = fill;
    if (level != null && level > 0) {
      final top = t + (b - t) * (1 - level.clamp(0.0, 1.0));
      canvas.save();
      canvas.clipPath(inside);
      final a = .07 + .11 * pulse;
      canvas.drawRect(
          Rect.fromLTRB(0, top, size.width, b),
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                fillColor.withValues(alpha: a),
                fillColor.withValues(alpha: 0),
              ],
            ).createShader(Rect.fromLTRB(0, top, size.width, b)));
      canvas.drawRect(
          Rect.fromLTRB(0, top, size.width, top + 2.5),
          Paint()..color = fillColor.withValues(alpha: .35 + .4 * pulse));
      canvas.restore();
    }

    // The frame, open at the top for the label. A gap wider than the flat
    // top starts each side on its corner curve (not on a straight stub
    // drawn back over the curve).
    final cx = size.width / 2;
    final edge = Path();
    final xl = math.max(l, cx - gap / 2), xr = math.min(r, cx + gap / 2);
    if (xl <= l + rad) {
      final dx = xl - (l + rad);
      edge
        ..moveTo(xl, t + rad - math.sqrt(math.max(0, rad * rad - dx * dx)))
        ..arcToPoint(Offset(l, t + rad),
            radius: Radius.circular(rad), clockwise: false);
    } else {
      edge
        ..moveTo(xl, t)
        ..lineTo(l + rad, t)
        ..arcToPoint(Offset(l, t + rad),
            radius: Radius.circular(rad), clockwise: false);
    }
    edge.lineTo(l, b);
    if (xr >= r - rad) {
      final dx = xr - (r - rad);
      edge
        ..moveTo(xr, t + rad - math.sqrt(math.max(0, rad * rad - dx * dx)))
        ..arcToPoint(Offset(r, t + rad), radius: Radius.circular(rad));
    } else {
      edge
        ..moveTo(xr, t)
        ..lineTo(r - rad, t)
        ..arcToPoint(Offset(r, t + rad), radius: Radius.circular(rad));
    }
    edge.lineTo(r, b);
    canvas.drawPath(
        edge,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color, color, color.withValues(alpha: 0)],
            stops: const [0, .4, .95],
          ).createShader(box));
  }

  @override
  bool shouldRepaint(StageArchPainter o) =>
      o.color != color ||
      o.glow != glow ||
      o.gap != gap ||
      o.fill != fill ||
      o.fillColor != fillColor ||
      o.pulse != pulse ||
      o.radius != radius ||
      o.stroke != stroke;
}

/// A soft elliptical contact shadow that seats the cart on the grid.
class ContactShadow extends StatelessWidget {
  const ContactShadow({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          colors: [
            p.shadow.withValues(alpha: p.isNight ? .6 : .34),
            p.shadow.withValues(alpha: 0),
          ],
        ),
      ),
    );
  }
}

/// Vertical volume slider for the rail: the number on top, a rounded track
/// that fills from the bottom, drag or tap to set. 0..[max].
class VolumeSlider extends StatelessWidget {
  const VolumeSlider({
    super.key,
    required this.value,
    required this.max,
    required this.onChanged,
    this.trackHeight = 170,
    this.muted = false,
  });

  final int value;
  final int max;
  final ValueChanged<int> onChanged;
  final double trackHeight;
  final bool muted;

  void _set(double dy) {
    final v = ((1 - dy / trackHeight) * max).round().clamp(0, max);
    if (v != value) onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final frac = max == 0 ? 0.0 : (value / max).clamp(0.0, 1.0);
    return Semantics(
      slider: true,
      label: 'Volume',
      value: '$value',
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('$value',
            key: const Key('volume.value'),
            style: context.type.numberM
                .copyWith(color: muted ? p.textFaint : p.text)),
        const SizedBox(height: 12),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => _set(d.localPosition.dy),
          onVerticalDragUpdate: (d) => _set(d.localPosition.dy),
          child: SizedBox(
            width: 64,
            height: trackHeight,
            child: Center(
              child: Container(
                width: 10,
                height: trackHeight,
                decoration: BoxDecoration(
                  color: p.line,
                  borderRadius: BorderRadius.circular(5),
                ),
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  heightFactor: frac,
                  widthFactor: 1,
                  child: Container(
                    decoration: BoxDecoration(
                      color: muted ? p.textFaint : p.text,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}
