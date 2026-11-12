import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'cached_paint.dart';
import 'tokens.dart';

/// The wireframe perspective ground the cart stands on (painted, no image):
/// a square grid on a plane seen from cart height, flat under the cart and
/// rolling gently to the sides, fading out toward the horizon and the
/// edges. [horizon] is the horizon's y as a fraction of the height and
/// [focusX] the cart's centre line (the vanishing point) as a fraction of
/// the width. [wide] spreads the fade over the whole screen (the shell's
/// full-screen backdrop) instead of the stage panel.
class GroundGrid extends StatelessWidget {
  const GroundGrid({
    super.key,
    this.horizon = .6,
    this.focusX = .5,
    this.wide = false,
    this.color,
  });
  final double horizon;
  final double focusX;
  final bool wide;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    // Drawn once into an image: the floor costs one quad a frame.
    return CachedPaint(
      painter: GroundGridPainter(
        color: color ?? p.grid.withValues(alpha: p.isNight ? .55 : .7),
        horizon: horizon,
        focusX: focusX,
        wide: wide,
      ),
    );
  }
}

class GroundGridPainter extends CustomPainter {
  GroundGridPainter({
    required this.color,
    this.horizon = .6,
    this.focusX = .5,
    this.wide = false,
  });
  final Color color;
  final double horizon;
  final double focusX;
  final bool wide;

  /// World cell size (camera height = 1).
  static const double cell = .16;
  static const double nearZ = .9, farZ = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width * focusX;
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

    // The grid's reach either side of the vanishing point.
    final reach = math.max(cx, size.width - cx) + 40;
    final rect = Offset.zero & size;
    canvas.saveLayer(rect, Paint());
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    final halfX = reach * farZ / f;
    // Lines of constant depth.
    for (var z = nearZ; z <= farZ; z += cell * (z < 3 ? 1 : 2)) {
      final path = Path();
      var first = true;
      final span = reach * z / f;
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

    // Fade: out toward the sides and bottom corners (on the full screen,
    // only gently: the floor runs on behind the cards) ...
    canvas.drawRect(
        rect,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = (wide
                  ? const RadialGradient(
                      colors: [
                        Color(0xFF000000),
                        Color(0xFF000000),
                        Color(0x66000000)
                      ],
                      stops: [0, .4, 1],
                    )
                  : const RadialGradient(
                      center: Alignment(0, .9),
                      radius: .95,
                      colors: [
                        Color(0xFF000000),
                        Color(0xFF000000),
                        Color(0x00000000)
                      ],
                      stops: [0, .45, 1],
                    ))
              .createShader(wide
                  ? Rect.fromCenter(
                      center: Offset(cx, size.height),
                      width: reach * 2.4,
                      height: (size.height - hy) * 2.6)
                  : Rect.fromCenter(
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
      o.color != color ||
      o.horizon != horizon ||
      o.focusX != focusX ||
      o.wide != wide;
}

/// The arch frame around the speed: a rounded-top frame whose stroke fades
/// out downward, with a soft glow inside and a gap in the top edge for the
/// label that sits on it ([gap] px wide, centred).
///
/// [fill] (0..1, null = none) draws a rising level inside the arch in
/// [fillColor] (charging: SOC). The level is painted by a
/// [StageFillPainter] in its own repaint boundary, so the frame is painted
/// once and only the level repaints while [phase] runs:
///
/// - [surge]: soft bands rise from the bottom of the arch up to the level
///   (or, below 45 %, a little past it, fading), one after another;
/// - [breathe]: the level's opacity breathes;
/// - [phase] null (not charging, reduced motion, app hidden): the static
///   level at [pulse].
class StageArch extends StatelessWidget {
  const StageArch({
    super.key,
    required this.color,
    this.gap = 0,
    this.fill,
    this.fillColor,
    this.pulse = 1,
    this.phase,
    this.surge = false,
    this.breathe = false,
    this.fillKey,
    this.radius = 64,
    this.stroke = 4,
  });

  final Color color;
  final double gap;
  final double? fill;
  final Color? fillColor;

  /// The level's opacity (0..1) while [phase] is null.
  final double pulse;

  /// A repeating 0..1 phase (one surge period); null = static.
  final Animation<double>? phase;
  final bool surge;
  final bool breathe;

  /// Key for the level's [CustomPaint] (tests).
  final Key? fillKey;
  final double radius;
  final double stroke;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final level = fill;
    return CustomPaint(
      painter: StageArchPainter(
        color: color,
        glow: p.archFill.withValues(alpha: p.isNight ? .07 : .6),
        gap: gap,
        radius: radius,
        stroke: stroke,
      ),
      child: level == null
          ? const SizedBox.expand()
          : RepaintBoundary(
              child: CustomPaint(
                key: fillKey,
                size: Size.infinite,
                painter: StageFillPainter(
                  level: level,
                  color: fillColor ?? color,
                  night: p.isNight,
                  pulse: pulse,
                  phase: phase,
                  surge: surge,
                  breathe: breathe,
                  radius: radius,
                  stroke: stroke,
                ),
              ),
            ),
    );
  }
}

/// The inside of the arch (rounded top, open bottom) for a frame of
/// [stroke] and corner [radius].
Path stageArchInside(Size size, double stroke, double radius) {
  final s = stroke / 2;
  final l = s, t = s, r = size.width - s, b = size.height;
  final rad = math.min(radius, (r - l) / 2);
  return Path()
    ..moveTo(l, b)
    ..lineTo(l, t + rad)
    ..arcToPoint(Offset(l + rad, t), radius: Radius.circular(rad))
    ..lineTo(r - rad, t)
    ..arcToPoint(Offset(r, t + rad), radius: Radius.circular(rad))
    ..lineTo(r, b)
    ..close();
}

/// The arch's frame and glow (static: no level).
class StageArchPainter extends CustomPainter {
  StageArchPainter({
    required this.color,
    required this.glow,
    required this.gap,
    required this.radius,
    required this.stroke,
  });

  final Color color, glow;
  final double gap, radius, stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final s = stroke / 2;
    final l = s, t = s, r = size.width - s, b = size.height;
    final rad = math.min(radius, (r - l) / 2);
    final inside = stageArchInside(size, stroke, radius);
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
      o.radius != radius ||
      o.stroke != stroke;
}

/// The charge level inside the arch, and while [phase] runs the rising
/// surge bands and/or breathing (see [StageArch]). Repaints from [phase]
/// alone: no widget rebuilds per frame.
class StageFillPainter extends CustomPainter {
  StageFillPainter({
    required this.level,
    required this.color,
    this.night = false,
    this.pulse = 1,
    this.phase,
    this.surge = false,
    this.breathe = false,
    this.radius = 64,
    this.stroke = 4,
  }) : super(repaint: phase);

  final double level;
  final Color color;
  final bool night;
  final double pulse;
  final Animation<double>? phase;
  final bool surge;
  final bool breathe;
  final double radius;
  final double stroke;

  /// Bands in flight at once.
  static const int bands = 2;

  /// Below this level the bands rise past it (fading) to this height.
  static const double minReach = .45;

  /// Whether this paints motion (the phase drives it).
  bool get animated => phase != null && (surge || breathe);

  @override
  void paint(Canvas canvas, Size size) {
    final v = level.clamp(0.0, 1.0);
    final t = stroke / 2, b = size.height;
    final top = t + (b - t) * (1 - v);
    final ph = phase?.value;
    final glow = ph != null && breathe
        ? .5 - .5 * math.cos(2 * math.pi * ph)
        : (ph != null ? 1.0 : pulse);
    canvas.save();
    canvas.clipPath(stageArchInside(size, stroke, radius));
    if (v > 0) {
      final a = .07 + .11 * glow;
      final rect = Rect.fromLTRB(0, top, size.width, b);
      canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [color.withValues(alpha: a), color.withValues(alpha: 0)],
            ).createShader(rect));
    }
    if (ph != null && surge) {
      // Each band: a bright front with a soft tail below it, rising from
      // the bottom to the level, fading in and out on the way.
      final end = math.min(top, b - (b - t) * minReach);
      final travel = b - end;
      final tail = math.max(56.0, size.height * .2);
      final peak = night ? .30 : .26;
      for (var k = 0; k < bands; k++) {
        final q = (ph + k / bands) % 1;
        final y = b - travel * Curves.easeOut.transform(q);
        final a = peak * math.sin(math.pi * q);
        if (a <= .004) continue;
        final rect = Rect.fromLTRB(0, y, size.width, y + tail);
        canvas.drawRect(
            rect,
            Paint()
              ..shader = LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  color.withValues(alpha: 0),
                  color.withValues(alpha: a),
                  color.withValues(alpha: 0),
                ],
                stops: const [0, .12, 1],
              ).createShader(rect));
      }
    }
    if (v > 0) {
      canvas.drawRect(Rect.fromLTRB(0, top, size.width, top + 2.5),
          Paint()..color = color.withValues(alpha: .35 + .4 * glow));
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(StageFillPainter o) =>
      o.level != level ||
      o.color != color ||
      o.night != night ||
      o.pulse != pulse ||
      o.phase != phase ||
      o.surge != surge ||
      o.breathe != breathe ||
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
