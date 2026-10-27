import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import 'weather_model.dart';

/// The weather drawn, not an icon font: sun or moon, clouds, rain, snow,
/// fog, wind, and a storm with a lightning flicker.
///
/// [animate]: one repeating controller drives a [CustomPainter] through
/// `repaint`, inside a [RepaintBoundary], so a frame repaints only the art
/// (never layout, never the pane). Reduced motion
/// (`MediaQuery.disableAnimations`) and [animate] false draw one still
/// frame with no ticker at all (Home widgets, the 7-day list).
class WeatherArt extends StatefulWidget {
  const WeatherArt({
    super.key,
    required this.condition,
    required this.isDay,
    this.size = 120,
    this.animate = false,
  });

  final WeatherCondition condition;
  final bool isDay;
  final double size;
  final bool animate;

  /// One loop of every motion (rain falls several times per loop).
  static const Duration period = Duration(seconds: 6);

  @override
  State<WeatherArt> createState() => _WeatherArtState();
}

class _WeatherArtState extends State<WeatherArt>
    with SingleTickerProviderStateMixin {
  AnimationController? _c;

  bool _wantsMotion(BuildContext context) =>
      widget.animate &&
      !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(WeatherArt old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_wantsMotion(context)) {
      _c ??= AnimationController(vsync: this, duration: WeatherArt.period)
        ..repeat();
    } else {
      _c?.dispose();
      _c = null;
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = _c;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: WeatherPainter(
            condition: widget.condition,
            isDay: widget.isDay,
            night: p.isNight,
            progress: c ?? const AlwaysStoppedAnimation(.3),
          ),
        ),
      ),
    );
  }
}

/// Paints [condition] in a square, at [progress] (0-1) through the loop.
class WeatherPainter extends CustomPainter {
  WeatherPainter({
    required this.condition,
    required this.isDay,
    required this.night,
    required this.progress,
  }) : super(repaint: progress);

  final WeatherCondition condition;

  /// Daylight at the place (sun or moon).
  final bool isDay;

  /// The night palette (darker clouds).
  final bool night;
  final Animation<double> progress;

  static const _sun = Color(0xFFFFB020);
  static const _sunCore = Color(0xFFFFD45C);
  static const _moonNight = Color(0xFFEDE6C8);
  static const _moonDay = Color(0xFFD9BE6A);
  static const _rain = Color(0xFF4BB3E6);
  static const _bolt = Color(0xFFFFD23F);

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final t = progress.value;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    switch (condition) {
      case WeatherCondition.clear:
        _body(canvas, s, t, Offset(s * .5, s * .5), s * .24);
      case WeatherCondition.partlyCloudy:
        _body(canvas, s, t, Offset(s * .38, s * .38), s * .19);
        _cloud(canvas, s, t, Offset(s * .58, s * .62), s * .62, _cloudLight);
      case WeatherCondition.cloudy:
        _cloud(canvas, s, t * -1, Offset(s * .38, s * .42), s * .5, _cloudBack);
        _cloud(canvas, s, t, Offset(s * .56, s * .6), s * .66, _cloudLight);
      case WeatherCondition.fog:
        _cloud(canvas, s, t, Offset(s * .5, s * .42), s * .6, _cloudBack);
        _fog(canvas, s, t);
      case WeatherCondition.drizzle:
        _cloud(canvas, s, t, Offset(s * .5, s * .4), s * .66, _cloudLight);
        _drops(canvas, s, t, count: 5, length: .05, speed: 2);
      case WeatherCondition.rain:
        _cloud(canvas, s, t, Offset(s * .5, s * .38), s * .7, _cloudGrey);
        _drops(canvas, s, t, count: 8, length: .11, speed: 3);
      case WeatherCondition.storm:
        _cloud(canvas, s, t, Offset(s * .5, s * .36), s * .74, _cloudStorm);
        _drops(canvas, s, t, count: 7, length: .11, speed: 3.5);
        _lightning(canvas, s, t);
      case WeatherCondition.snow:
        _cloud(canvas, s, t, Offset(s * .5, s * .38), s * .68, _cloudLight);
        _flakes(canvas, s, t);
      case WeatherCondition.windy:
        _wind(canvas, s, t);
    }
    canvas.restore();
  }

  Color get _cloudLight =>
      night ? const Color(0xFFB9C1CC) : const Color(0xFFFFFFFF);
  Color get _cloudBack =>
      night ? const Color(0xFF7D8794) : const Color(0xFFC9CED6);
  Color get _cloudGrey =>
      night ? const Color(0xFF8F98A4) : const Color(0xFFAEB5BF);
  Color get _cloudStorm =>
      night ? const Color(0xFF59616C) : const Color(0xFF6E7681);

  /// The sun (slowly turning rays) or the moon (a crescent).
  // TODO(moon): draw the real phase and tilt with cart_ui's `paintMoon`
  // (phase, illumination, limbDeg from DashController.sky.moon) instead
  // of this fixed crescent; not wired yet (see MoonGlyph).
  void _body(Canvas c, double s, double t, Offset at, double r) {
    if (!isDay) {
      final moon = Path()..addOval(Rect.fromCircle(center: at, radius: r));
      final bite = Path()
        ..addOval(Rect.fromCircle(
            center: at + Offset(r * .55, -r * .35), radius: r * .88));
      final crescent = Path.combine(PathOperation.difference, moon, bite);
      final tone = night ? _moonNight : _moonDay;
      // A soft glow, then the crescent.
      c.drawPath(
          crescent,
          Paint()
            ..color = tone.withValues(alpha: .45)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * .03));
      c.drawPath(crescent, Paint()..color = tone);
      // Clear nights: three small stars that twinkle out of step.
      if (condition == WeatherCondition.clear) {
        for (final (i, (dx, dy, k)) in const [
          (.78, .24, .07),
          (.86, .52, .05),
          (.66, .12, .045),
        ].indexed) {
          final a =
              .45 + .55 * (0.5 + 0.5 * math.sin((t + i / 3) * 2 * math.pi));
          _star(c, Offset(s * dx, s * dy), s * k, tone.withValues(alpha: a));
        }
      }
      return;
    }
    final rays = Paint()
      ..color = _sun
      ..strokeWidth = s * .035
      ..strokeCap = StrokeCap.round;
    final turn = t * 2 * math.pi / 8;
    for (var i = 0; i < 8; i++) {
      final a = turn + i * math.pi / 4;
      final d = Offset(math.cos(a), math.sin(a));
      c.drawLine(at + d * (r * 1.32), at + d * (r * 1.62), rays);
    }
    c.drawCircle(
        at,
        r,
        Paint()
          ..shader = const RadialGradient(colors: [_sunCore, _sun])
              .createShader(Rect.fromCircle(center: at, radius: r)));
  }

  /// A four-pointed star of radius [r].
  void _star(Canvas c, Offset at, double r, Color color) {
    final path = Path()
      ..moveTo(at.dx, at.dy - r)
      ..quadraticBezierTo(at.dx, at.dy, at.dx + r, at.dy)
      ..quadraticBezierTo(at.dx, at.dy, at.dx, at.dy + r)
      ..quadraticBezierTo(at.dx, at.dy, at.dx - r, at.dy)
      ..quadraticBezierTo(at.dx, at.dy, at.dx, at.dy - r)
      ..close();
    c.drawPath(path, Paint()..color = color);
  }

  /// A cloud [w] wide centred on [at], drifting a little with [t].
  void _cloud(Canvas c, double s, double t, Offset at, double w, Color color) {
    final dx = math.sin(t * 2 * math.pi) * s * .025;
    final o = at + Offset(dx, 0);
    final h = w * .42;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
          Rect.fromCenter(
              center: o + Offset(0, h * .22), width: w, height: h * .56),
          Radius.circular(h * .28)))
      ..addOval(
          Rect.fromCircle(center: o + Offset(-w * .18, 0), radius: h * .36))
      ..addOval(Rect.fromCircle(
          center: o + Offset(w * .1, -h * .14), radius: h * .48));
    // A soft drop shadow, then the cloud with light from above.
    c.drawPath(
        path.shift(Offset(0, s * .02)),
        Paint()
          ..color = Colors.black.withValues(alpha: night ? .25 : .10)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * .02));
    final b = path.getBounds();
    c.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color, Color.lerp(color, Colors.black, .12)!],
          ).createShader(b));
  }

  void _drops(Canvas c, double s, double t,
      {required int count, required double length, required double speed}) {
    final paint = Paint()
      ..color = _rain
      ..strokeWidth = s * .03
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < count; i++) {
      final x = s * (.24 + .52 * ((i * 0.618) % 1));
      final y0 = ((t * speed + i * .37) % 1);
      final y = s * (.58 + .36 * y0);
      final fade = 1 - y0;
      paint.color = _rain.withValues(alpha: .35 + .65 * fade);
      c.drawLine(Offset(x, y), Offset(x - s * .03, y + s * length), paint);
    }
  }

  void _flakes(Canvas c, double s, double t) {
    final paint = Paint()
      ..color = night ? const Color(0xFFE6EEF7) : const Color(0xFF9FB4C8);
    for (var i = 0; i < 7; i++) {
      final y0 = ((t * 1.2 + i * .29) % 1);
      final x = s * (.26 + .5 * ((i * 0.618) % 1)) +
          math.sin((t * 2 + i) * math.pi) * s * .03;
      c.drawCircle(Offset(x, s * (.6 + .34 * y0)), s * .028, paint);
    }
  }

  void _fog(Canvas c, double s, double t) {
    final paint = Paint()
      ..color = (night ? const Color(0xFFAEB6C1) : const Color(0xFF9AA2AD))
      ..strokeWidth = s * .045
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final y = s * (.66 + i * .1);
      final dx = math.sin((t + i * .3) * 2 * math.pi) * s * .05;
      c.drawLine(Offset(s * (.18 + i * .05) + dx, y),
          Offset(s * (.82 - i * .04) + dx, y), paint);
    }
  }

  void _wind(Canvas c, double s, double t) {
    final paint = Paint()
      ..color = night ? const Color(0xFFB9C1CC) : const Color(0xFF8E96A1)
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * .04
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final y = s * (.32 + i * .17);
      final shift = ((t + i * .33) % 1) * s * .12;
      final len = s * (.6 - i * .1);
      final x0 = s * .14 + shift;
      final path = Path()
        ..moveTo(x0, y)
        ..lineTo(x0 + len, y)
        ..arcToPoint(Offset(x0 + len, y - s * .1),
            radius: Radius.circular(s * .05), clockwise: false);
      c.drawPath(path, paint);
    }
  }

  /// A bolt that flickers twice per loop (about a tenth of the time lit).
  void _lightning(Canvas c, double s, double t) {
    final lit = (t > .62 && t < .66) || (t > .70 && t < .73);
    final still = progress is AlwaysStoppedAnimation;
    if (!lit && !still) return;
    final bolt = Path()
      ..moveTo(s * .52, s * .5)
      ..lineTo(s * .4, s * .72)
      ..lineTo(s * .5, s * .72)
      ..lineTo(s * .42, s * .94)
      ..lineTo(s * .64, s * .64)
      ..lineTo(s * .53, s * .64)
      ..lineTo(s * .62, s * .5)
      ..close();
    if (lit) {
      c.drawPath(
          bolt,
          Paint()
            ..color = _bolt.withValues(alpha: .5)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * .04));
    }
    c.drawPath(bolt, Paint()..color = _bolt);
  }

  @override
  bool shouldRepaint(WeatherPainter old) =>
      old.condition != condition ||
      old.isDay != isDay ||
      old.night != night ||
      old.progress != progress;
}
