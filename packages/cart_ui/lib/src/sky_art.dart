import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// Paints the moon at [phase] (0 new, 0.5 full) with [illumination] lit
/// (0..1). Without [limbDeg] it is drawn as from mid-northern latitudes
/// with the moon due south: waxing lit on the right, waning on the left.
/// With [limbDeg] the lit side faces that way, degrees clockwise from
/// straight up (package:sky's `MoonPosition.brightLimbScreenDeg`), so the
/// crescent tilts as it really does for the observer's latitude and time
/// (a "boat" in the tropics, lit on the left in the southern hemisphere).
/// The dark part is [dark] (earthshine); the terminator is the ellipse a
/// lit hemisphere projects to.
void paintMoon(
  Canvas canvas,
  Offset c,
  double r, {
  required double phase,
  required double illumination,
  required Color lit,
  required Color dark,
  double? limbDeg,
}) {
  canvas.drawCircle(c, r, Paint()..color = dark);
  final k = illumination.clamp(0.0, 1.0);
  if (k < .01) return;
  if (k > .99) {
    canvas.drawCircle(c, r, Paint()..color = lit);
    return;
  }
  if (limbDeg != null) {
    // Draw it lit on the right (90°), turned to face [limbDeg].
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate((limbDeg - 90) * math.pi / 180);
    canvas.translate(-c.dx, -c.dy);
    _paintLit(canvas, c, r, k, waxing: true, lit: lit);
    canvas.restore();
    return;
  }
  _paintLit(canvas, c, r, k, waxing: (phase % 1) < .5, lit: lit);
}

void _paintLit(
  Canvas canvas,
  Offset c,
  double r,
  double k, {
  required bool waxing,
  required Color lit,
}) {
  final top = Offset(c.dx, c.dy - r), bottom = Offset(c.dx, c.dy + r);
  final w = r * (2 * k - 1).abs();
  final gibbous = k > .5;
  // The lit half (right while waxing), then back up along the terminator:
  // through the dark half when gibbous, through the lit half when a
  // crescent.
  final path = Path()
    ..moveTo(top.dx, top.dy)
    ..arcToPoint(bottom, radius: Radius.circular(r), clockwise: waxing);
  if (w < .5) {
    path.lineTo(top.dx, top.dy);
  } else {
    path.arcToPoint(
      top,
      radius: Radius.elliptical(w, r),
      clockwise: waxing == gibbous,
    );
  }
  path.close();
  canvas.drawPath(path, Paint()..color = lit);
}

/// The moon's phase as a small disc ([size] across), in the palette's
/// moon colour with a faint earthshine, tilted to [limbDeg] when given
/// (see [paintMoon]). The one moon painter for every surface:
///
/// The Island scene's moon passes the real phase, position and `limbDeg`
/// (via `SceneLight`).
///
/// TODO(moon): the weather night icon (apps/cart_dash
/// lib/src/weather/weather_art.dart, `_body`'s crescent) should pass the
/// real phase and `limbDeg` from `DashController.sky.moon` once its owner
/// picks this up; not wired yet.
class MoonGlyph extends StatelessWidget {
  const MoonGlyph({
    super.key,
    required this.phase,
    required this.illumination,
    this.size = 32,
    this.limbDeg,
    this.semanticLabel,
  });
  final double phase;
  final double illumination;
  final double size;

  /// Where the lit side faces, degrees clockwise from up; null for the
  /// plain northern view.
  final double? limbDeg;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: semanticLabel,
      image: true,
      child: CustomPaint(
        size: Size.square(size),
        painter: _MoonPainter(
          phase: phase,
          illumination: illumination,
          limbDeg: limbDeg,
          // On a light tile a pale moon needs a warmer face and a rim.
          lit: p.isNight ? p.moon : Color.lerp(p.moon, p.sun, .3)!,
          dark: p.isNight
              ? p.surfaceHigh
              : Color.lerp(p.surfaceHigh, p.textFaint, .35)!,
          rim: p.isNight ? null : p.textFaint,
        ),
      ),
    );
  }
}

class _MoonPainter extends CustomPainter {
  _MoonPainter({
    required this.phase,
    required this.illumination,
    this.limbDeg,
    required this.lit,
    required this.dark,
    this.rim,
  });
  final double phase, illumination;
  final double? limbDeg;
  final Color lit, dark;
  final Color? rim;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    if (lit.computeLuminance() > .6) {
      // A soft halo, so a pale moon still reads on a light tile.
      canvas.drawCircle(
        c,
        r * 1.35,
        Paint()
          ..shader = RadialGradient(
            colors: [lit.withValues(alpha: .35), lit.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: c, radius: r * 1.35)),
      );
    }
    paintMoon(
      canvas,
      c,
      r,
      phase: phase,
      illumination: illumination,
      lit: lit,
      dark: dark,
      limbDeg: limbDeg,
    );
    if (rim != null) {
      canvas.drawCircle(
        c,
        r - .5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = rim!.withValues(alpha: .8),
      );
    }
  }

  @override
  bool shouldRepaint(_MoonPainter o) =>
      o.phase != phase ||
      o.illumination != illumination ||
      o.limbDeg != limbDeg ||
      o.lit != lit ||
      o.dark != dark ||
      o.rim != rim;
}

/// A day's sun path over a thin horizon: [samples] are the sun's elevation
/// (degrees) at even steps across the window drawn, left to right. The
/// part already travelled (up to [progress], 0..1) is solid gold, the rest
/// a dashed trace; under the horizon it is a faint line that fades out. A
/// glowing dot rides it at [now] (0..1 of the window, null for none),
/// hollow while the sun is down. [rise] and [set] (0..1) tick the horizon.
/// The horizon sits at [horizon] of the height; the noon peak touches the
/// top.
class SunArc extends StatelessWidget {
  const SunArc({
    super.key,
    required this.samples,
    this.now,
    double? progress,
    this.rise,
    this.set,
    this.horizon = .72,
    this.dot = 7,
    this.color,
    this.moon,
  }) : progress = progress ?? now ?? 0;

  final List<double> samples;
  final double? now;

  /// How much of the path is travelled (defaults to [now]).
  final double progress;
  final double? rise;
  final double? set;
  final double horizon;

  /// The sun dot's radius.
  final double dot;

  /// The path's colour (the palette's sun by default).
  final Color? color;

  /// Ride a moon of this phase instead of the sun ([MoonArc]).
  final MoonMark? moon;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: SunArcPainter(
          samples: samples,
          now: now,
          progress: progress,
          rise: rise,
          set: set,
          horizon: horizon,
          dot: dot,
          sun: color ?? p.sun,
          line: p.textFaint,
          night: p.isNight,
          moon: moon,
          moonDark: p.isNight
              ? p.surfaceHigh
              : Color.lerp(p.surfaceHigh, p.textFaint, .35)!,
        ),
      ),
    );
  }
}

class SunArcPainter extends CustomPainter {
  SunArcPainter({
    required this.samples,
    required this.now,
    this.progress = 0,
    required this.rise,
    required this.set,
    required this.horizon,
    required this.dot,
    required this.sun,
    required this.line,
    required this.night,
    this.moon,
    this.moonDark = const Color(0xFF2A2F38),
  });

  final List<double> samples;
  final double? now, rise, set;
  final double progress;
  final double horizon, dot;
  final Color sun, line;
  final bool night;
  final MoonMark? moon;
  final Color moonDark;

  /// How far under the horizon the bottom edge is, degrees.
  static const double depth = 30;

  /// The elevation at [x] (0..1) along the samples.
  double elevationAt(double x) {
    if (samples.isEmpty) return 0;
    final f = (x.clamp(0.0, 1.0)) * (samples.length - 1);
    final i = f.floor().clamp(0, samples.length - 1);
    final j = math.min(i + 1, samples.length - 1);
    return ui.lerpDouble(samples[i], samples[j], f - i)!;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2 || size.isEmpty) return;
    final pad = dot + 3;
    final left = pad, right = size.width - pad;
    final hy = size.height * horizon;
    final peak = math.max(10.0, samples.reduce(math.max));
    double y(double e) => e >= 0
        ? hy - e / peak * (hy - pad)
        : math.min(size.height - 2, hy + (-e) / depth * (size.height - hy));
    double x(double f) => left + (right - left) * f;
    Offset at(int i) => Offset(x(i / (samples.length - 1)), y(samples[i]));

    // The whole path, and the part above the horizon closed along it.
    final path = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < samples.length; i++) {
      final o = at(i);
      path.lineTo(o.dx, o.dy);
    }
    final day = Rect.fromLTRB(0, 0, size.width, hy);
    canvas.save();
    canvas.clipRect(day);
    final fill = Path.from(path)
      ..lineTo(right, hy)
      ..lineTo(left, hy)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            sun.withValues(alpha: night ? .20 : .28),
            sun.withValues(alpha: 0),
          ],
        ).createShader(day),
    );
    canvas.restore();

    // Under the horizon: a faint thin trace, fading as it goes down.
    final under = Rect.fromLTRB(0, hy, size.width, size.height);
    canvas.save();
    canvas.clipRect(under);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [line.withValues(alpha: .5), line.withValues(alpha: 0)],
        ).createShader(under),
    );
    canvas.restore();

    // Above it: travelled solid, still to come dashed.
    final split = x(progress.clamp(0.0, 1.0));
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, split, hy));
    canvas.drawPath(
      path,
      stroke
        ..strokeWidth = 3
        ..color = sun,
    );
    canvas.restore();
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(split, 0, size.width, hy));
    final dash = Path();
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        dash.addPath(
          m.extractPath(d, math.min(d + 4.5, m.length)),
          Offset.zero,
        );
      }
    }
    canvas.drawPath(
      dash,
      stroke
        ..strokeWidth = 2
        ..color = sun.withValues(alpha: .7),
    );
    canvas.restore();

    // The horizon, fading at both ends, and the rise/set ticks.
    canvas.drawRect(
      Rect.fromLTWH(0, hy - .75, size.width, 1.5),
      Paint()
        ..shader = LinearGradient(
          colors: [
            line.withValues(alpha: 0),
            line,
            line,
            line.withValues(alpha: 0),
          ],
          stops: const [0, .12, .88, 1],
        ).createShader(Rect.fromLTWH(0, hy - 1, size.width, 2)),
    );
    for (final t in [rise, set]) {
      if (t == null) continue;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x(t), hy), width: 2.5, height: 9),
          const Radius.circular(1.25),
        ),
        Paint()..color = line,
      );
    }

    // The sun.
    final n = now;
    if (n == null) return;
    final e = elevationAt(n);
    final c = Offset(x(n.clamp(0.0, 1.0)), y(e));
    final m = moon;
    if (m != null) {
      // The moon: a soft glow while up, its phase tilted as it is now,
      // dimmed under the horizon.
      final up = e >= -0.833;
      if (up) {
        final glow = dot * 2.6;
        canvas.drawCircle(
          c,
          glow,
          Paint()
            ..shader = RadialGradient(
              colors: [sun.withValues(alpha: .35), sun.withValues(alpha: 0)],
            ).createShader(Rect.fromCircle(center: c, radius: glow)),
        );
      }
      paintMoon(
        canvas,
        c,
        dot,
        phase: m.phase,
        illumination: m.illumination,
        limbDeg: m.limbDeg,
        lit: up ? sun : sun.withValues(alpha: .45),
        dark: up ? moonDark : moonDark.withValues(alpha: .45),
      );
      return;
    }
    if (e >= -0.833) {
      final glow = dot * 3.2;
      canvas.drawCircle(
        c,
        glow,
        Paint()
          ..shader = RadialGradient(
            colors: [sun.withValues(alpha: .55), sun.withValues(alpha: 0)],
          ).createShader(Rect.fromCircle(center: c, radius: glow)),
      );
      canvas.drawCircle(c, dot, Paint()..color = sun);
      canvas.drawCircle(
        c,
        dot * .45,
        Paint()..color = Color.lerp(sun, const Color(0xFFFFFFFF), .7)!,
      );
    } else {
      canvas.drawCircle(
        c,
        dot * .8,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = sun.withValues(alpha: .6),
      );
    }
  }

  @override
  bool shouldRepaint(SunArcPainter o) =>
      !identical(o.samples, samples) ||
      o.now != now ||
      o.progress != progress ||
      o.rise != rise ||
      o.set != set ||
      o.horizon != horizon ||
      o.dot != dot ||
      o.sun != sun ||
      o.line != line ||
      o.night != night ||
      o.moon != moon ||
      o.moonDark != moonDark;
}

/// The moon to ride a [SunArc] (see [MoonArc]).
@immutable
class MoonMark {
  const MoonMark({
    required this.phase,
    required this.illumination,
    this.limbDeg,
  });
  final double phase, illumination;
  final double? limbDeg;

  @override
  bool operator ==(Object other) =>
      other is MoonMark &&
      other.phase == phase &&
      other.illumination == illumination &&
      other.limbDeg == limbDeg;

  @override
  int get hashCode => Object.hash(phase, illumination, limbDeg);
}

/// The moon's path across the sky: a [SunArc] in the palette's moon
/// colour with the moon itself, at its phase and tilt, riding it.
/// [samples] are the moon's altitudes (degrees) across the window drawn.
class MoonArc extends StatelessWidget {
  const MoonArc({
    super.key,
    required this.samples,
    required this.moon,
    this.now,
    this.rise,
    this.set,
    this.horizon = .72,
    this.dot = 7,
  });

  final List<double> samples;
  final MoonMark moon;
  final double? now, rise, set;
  final double horizon, dot;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SunArc(
      samples: samples,
      now: now,
      progress: (now ?? 0).clamp(0.0, 1.0),
      rise: rise,
      set: set,
      horizon: horizon,
      dot: dot,
      color: p.isNight ? p.moon : Color.lerp(p.moon, p.sun, .3)!,
      moon: moon,
    );
  }
}
