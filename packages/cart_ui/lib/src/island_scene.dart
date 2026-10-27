import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'sky_art.dart';
import 'theme_pack.dart';
import 'tokens.dart';

/// The Island stage: sky over the sea, the cart on the sand. The sky
/// follows [light]'s sun elevation (night with stars, dawn pink, golden,
/// day blue, dusk purple); the sun sets into the sea and the moon shows its
/// phase at night. Colours are kept legible for the palette in scope: under
/// a day palette (dark ink) the sky never gets darker than a soft tint, and
/// under a night palette never brighter than a deep one.
///
/// Two layers, each its own repaint boundary: the sky, sea and sand
/// (repainted only when the light or palette changes, about once a minute)
/// and the motion on top (water glints, the sun's glitter path, the
/// shore's foam, twinkling stars). The motion runs from one clock at
/// [fps] frames a second, only while [animate] is on, the platform allows
/// motion (`MediaQuery.disableAnimations` off), tickers are enabled (the
/// dim saver turns them off) and the app is in front; otherwise it is drawn
/// still.
class IslandScene extends StatefulWidget {
  const IslandScene({
    super.key,
    required this.light,
    this.horizon = .6,
    this.animate = true,
  });

  final SceneLight light;

  /// The sea's horizon as a fraction of the height.
  final double horizon;
  final bool animate;

  /// Motion frames per second: a gentle shimmer needs no more, and the head
  /// unit draws a quarter of what a 60 Hz ticker would.
  static const int fps = 15;

  @override
  State<IslandScene> createState() => _IslandSceneState();
}

class _IslandSceneState extends State<IslandScene> {
  final ValueNotifier<int> _frame = ValueNotifier(0);
  Timer? _clock;
  late final AppLifecycleListener _life = AppLifecycleListener(
    onStateChange: (_) => _sync(),
  );
  bool _still = false;
  bool _tickers = true;

  bool get _visible => switch (SchedulerBinding.instance.lifecycleState) {
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached =>
          false,
        _ => true,
      };

  /// The motion clock is running (tests).
  @visibleForTesting
  bool get running => _clock != null;

  @override
  void initState() {
    super.initState();
    _life;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _tickers = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didUpdateWidget(IslandScene old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final run = widget.animate && !_still && _tickers && _visible;
    if (run && _clock == null) {
      _clock = Timer.periodic(
        const Duration(microseconds: 1000000 ~/ IslandScene.fps),
        (_) => _frame.value++,
      );
    } else if (!run && _clock != null) {
      _clock!.cancel();
      _clock = null;
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    _life.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = IslandLook.of(widget.light, context.palette);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            key: const Key('island.sky'),
            size: Size.infinite,
            painter: IslandSkyPainter(look: look, horizon: widget.horizon),
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            key: const Key('island.motion'),
            size: Size.infinite,
            painter: IslandMotionPainter(
              look: look,
              horizon: widget.horizon,
              frame: _frame,
            ),
          ),
        ),
      ],
    );
  }
}

double _smooth(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// One sky keyframe: zenith and horizon colours at an elevation.
typedef _Key = (double, Color, Color);

// Evening keys (degrees, zenith, horizon): night, dusk purple, rose,
// sunset orange, golden, day.
const List<_Key> _dusk = [
  (-18, Color(0xFF05080F), Color(0xFF0C1429)),
  (-10, Color(0xFF0A0F26), Color(0xFF1D2250)),
  (-6, Color(0xFF1A1946), Color(0xFF573D7A)),
  (-2, Color(0xFF2C3B76), Color(0xFFC0657A)),
  (1, Color(0xFF4A6CAC), Color(0xFFF08A5D)),
  (4, Color(0xFF6C9BD1), Color(0xFFF6B567)),
  (10, Color(0xFF5E9FDB), Color(0xFFDCE4D2)),
  (25, Color(0xFF3F8FD8), Color(0xFFC6E6F6)),
  (60, Color(0xFF2E83D3), Color(0xFFBDE2F7)),
];

// Morning keys: the same night and day, a pinker dawn in between.
const List<_Key> _dawn = [
  (-18, Color(0xFF05080F), Color(0xFF0C1429)),
  (-10, Color(0xFF0C1129), Color(0xFF242656)),
  (-6, Color(0xFF232452), Color(0xFF7C5A90)),
  (-2, Color(0xFF38467E), Color(0xFFE899A6)),
  (1, Color(0xFF5574B0), Color(0xFFF6B39B)),
  (4, Color(0xFF72A1D4), Color(0xFFF7CB8C)),
  (10, Color(0xFF5E9FDB), Color(0xFFDCE4D2)),
  (25, Color(0xFF3F8FD8), Color(0xFFC6E6F6)),
  (60, Color(0xFF2E83D3), Color(0xFFBDE2F7)),
];

(Color, Color) _skyAt(double e, bool rising) {
  final keys = rising ? _dawn : _dusk;
  if (e <= keys.first.$1) return (keys.first.$2, keys.first.$3);
  for (var i = 1; i < keys.length; i++) {
    final (e1, z1, h1) = keys[i];
    if (e <= e1) {
      final (e0, z0, h0) = keys[i - 1];
      final t = (e - e0) / (e1 - e0);
      return (Color.lerp(z0, z1, t)!, Color.lerp(h0, h1, t)!);
    }
  }
  return (keys.last.$2, keys.last.$3);
}

/// Moves [c] toward [to] until its luminance passes [limit] (up for a day
/// palette, down for a night one), so the stage's ink stays readable.
Color _legible(Color c, Color to, double limit, {required bool up}) {
  bool ok(Color x) =>
      up ? x.computeLuminance() >= limit : x.computeLuminance() <= limit;
  if (ok(c)) return c;
  for (var t = .05; t < 1; t += .05) {
    final x = Color.lerp(c, to, t)!;
    if (ok(x)) return x;
  }
  return to;
}

/// The Island scene's colours for one light and palette (computed once per
/// light change, not per frame).
@immutable
class IslandLook {
  const IslandLook._({
    required this.light,
    required this.night,
    required this.zenith,
    required this.skyMid,
    required this.skyHorizon,
    required this.seaFar,
    required this.seaNear,
    required this.sandTop,
    required this.sandBottom,
    required this.wetSand,
    required this.sunCore,
    required this.sunGlow,
    required this.foam,
    required this.glint,
    required this.lowSun,
    required this.daylight,
    required this.starAlpha,
    required this.moonLit,
    required this.moonDark,
  });

  factory IslandLook.of(SceneLight light, CartPalette p) {
    final e = light.sunElevationDeg;
    final (z, h) = _skyAt(e, light.rising);
    // 0 at night, 1 by day: how much the sea and sand take their daytime
    // colours.
    final daylight = _smooth(-10, 8, e);
    // 1 with the sun low (golden hour, sunset), 0 high or well down.
    final low = (1 - _smooth(2, 14, e)) * _smooth(-9, -1, e);
    final seaFar = Color.lerp(
      const Color(0xFF07111D),
      Color.lerp(h, const Color(0xFF0E6F86), .55)!,
      daylight,
    )!;
    final seaNear = Color.lerp(
      const Color(0xFF0A1A26),
      Color.lerp(z, const Color(0xFF2DB4AF), .6)!,
      daylight,
    )!;
    final sandTop = Color.lerp(
      const Color(0xFF1B1F25),
      Color.lerp(const Color(0xFFE8D8BA), h, .12 + .2 * low)!,
      daylight,
    )!;
    final sandBottom = Color.lerp(
      const Color(0xFF14171C),
      const Color(0xFFD9C49F),
      daylight,
    )!;
    final night = p.isNight;
    final white = const Color(0xFFFFFFFF);
    // Lifted (day palette) toward a pale tint of what it is, so a dusk
    // beach stays sand and a dusk sea stays sea, not grey.
    Color fit(Color c, double day, double dark,
            {Color lift = const Color(0xFFFFFFFF)}) =>
        night
            ? _legible(c, p.background, dark, up: false)
            : _legible(c, lift, day, up: true);
    const paleSea = Color(0xFFCFE6E8), paleSand = Color(0xFFF2E8D4);
    final sunCore = Color.lerp(
      const Color(0xFFFFF6DC),
      const Color(0xFFFF9A55),
      low,
    )!;
    return IslandLook._(
      light: light,
      night: night,
      zenith: fit(z, .40, .05),
      skyMid: fit(Color.lerp(z, h, .55)!, .45, .06),
      skyHorizon: fit(h, .50, .09),
      seaFar: fit(seaFar, .30, .045, lift: paleSea),
      seaNear: fit(seaNear, .34, .05, lift: paleSea),
      sandTop: fit(sandTop, .55, .04, lift: paleSand),
      sandBottom: fit(sandBottom, .50, .03, lift: paleSand),
      wetSand: fit(Color.lerp(sandTop, seaNear, .35)!, .42, .035,
          lift: Color.lerp(paleSand, paleSea, .4)!),
      sunCore: sunCore,
      sunGlow: Color.lerp(p.sun, const Color(0xFFFF8A4C), low)!,
      foam: night
          ? const Color(0xFFBFD8E0).withValues(alpha: .28)
          : white.withValues(alpha: .75),
      glint: night
          ? p.moon.withValues(alpha: .10 + .30 * light.moonIllumination)
          : white.withValues(alpha: .75),
      lowSun: low,
      daylight: daylight,
      starAlpha: night ? 1 - _smooth(-12, -4, e) : 0,
      moonLit: p.moon,
      moonDark: Color.lerp(z, const Color(0xFF000000), .35)!,
    );
  }

  final SceneLight light;
  final bool night;
  final Color zenith, skyMid, skyHorizon;
  final Color seaFar, seaNear;
  final Color sandTop, sandBottom, wetSand;
  final Color sunCore, sunGlow, foam, glint;
  final double lowSun, daylight, starAlpha;
  final Color moonLit, moonDark;

  /// The sun is up (its disc, glow and glitter path are drawn).
  bool get sunVisible => light.sunElevationDeg > -1.2;

  /// The sun's x on the stage (0..1): east on the left, west on the right,
  /// as looking south.
  double get sunX =>
      (.1 + .8 * ((light.sunAzimuthDeg - 90) / 180)).clamp(.04, .96);

  @override
  bool operator ==(Object other) =>
      other is IslandLook &&
      other.light == light &&
      other.night == night &&
      other.zenith == zenith &&
      other.moonLit == moonLit;

  @override
  int get hashCode => Object.hash(light, night, zenith, moonLit);
}

/// Where the shore is (as a fraction of the height) for a [horizon].
double islandShore(double horizon) => horizon + (1 - horizon) * .48;

/// The still layer: sky, sun or moon, sea, sand.
class IslandSkyPainter extends CustomPainter {
  IslandSkyPainter({required this.look, required this.horizon});
  final IslandLook look;
  final double horizon;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final hy = h * horizon;
    final shore = h * islandShore(horizon);
    final sky = Rect.fromLTRB(0, 0, w, hy);
    canvas.drawRect(
      sky,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.zenith, look.skyMid, look.skyHorizon],
          stops: const [0, .6, 1],
        ).createShader(sky),
    );

    final sx = w * look.sunX;
    final e = look.light.sunElevationDeg;
    // Sizes are for the 640 x 664 stage; a preview scales them down.
    final k = (h / 664).clamp(.3, 1.0);
    // A warm band along the horizon around the sun while it is low.
    if (look.lowSun > .01) {
      final band = Rect.fromCenter(
        center: Offset(sx, hy),
        width: w * 1.6,
        height: hy * .9,
      );
      canvas.save();
      canvas.clipRect(sky);
      canvas.drawOval(
        band,
        Paint()
          ..shader = RadialGradient(
            colors: [
              look.sunGlow.withValues(alpha: .45 * look.lowSun),
              look.sunGlow.withValues(alpha: 0),
            ],
          ).createShader(band),
      );
      canvas.restore();
    }

    if (look.sunVisible) {
      final sy = math.max(40 * k, hy - e / 70 * hy * .95);
      final r = (20 + 6 * look.lowSun) * k;
      final c = Offset(sx, sy);
      canvas.save();
      // The sun sets into the sea: nothing of it below the horizon.
      canvas.clipRect(sky);
      final glow = r * 6;
      canvas.drawCircle(
        c,
        glow,
        Paint()
          ..shader = RadialGradient(
            colors: [
              look.sunGlow.withValues(alpha: look.night ? .30 : .55),
              look.sunGlow.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: c, radius: glow)),
      );
      canvas.drawCircle(c, r, Paint()..color = look.sunCore);
      canvas.restore();
    } else if (look.starAlpha > .05 && look.light.moonIllumination > .02) {
      // The moon, high on the left, clear of the gear and the readouts.
      final c = Offset(w * .1, h * .12);
      final r = 15 * k;
      canvas.drawCircle(
        c,
        r * 3.2,
        Paint()
          ..shader = RadialGradient(
            colors: [
              look.moonLit.withValues(
                alpha: .16 * look.light.moonIllumination * look.starAlpha,
              ),
              look.moonLit.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: c, radius: r * 3.2)),
      );
      paintMoon(
        canvas,
        c,
        r,
        phase: look.light.moonPhase,
        illumination: look.light.moonIllumination,
        lit: look.moonLit.withValues(alpha: look.starAlpha),
        dark: look.moonDark.withValues(alpha: .6 * look.starAlpha),
      );
    }

    // The sea: darker and bluer far out, turquoise over the shallows.
    final sea = Rect.fromLTRB(0, hy, w, shore + 8);
    canvas.drawRect(
      sea,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.seaFar, look.seaNear],
        ).createShader(sea),
    );
    // The sky's light lying on the water near the horizon.
    final sheen = Rect.fromLTRB(0, hy, w, hy + (shore - hy) * .35);
    canvas.drawRect(
      sheen,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            look.skyHorizon.withValues(alpha: .45),
            look.skyHorizon.withValues(alpha: 0),
          ],
        ).createShader(sheen),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, hy - .5, w, 1),
      Paint()..color = look.skyHorizon.withValues(alpha: .8),
    );

    // The sand: a wet band at the waterline, dry sand below.
    final beach = _shorePath(size, shore, 0)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    final dry = Rect.fromLTRB(0, shore, w, h);
    canvas.drawPath(
      beach,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.wetSand, look.sandTop, look.sandBottom],
          stops: const [0, .18, 1],
        ).createShader(dry),
    );
  }

  @override
  bool shouldRepaint(IslandSkyPainter o) =>
      o.look != look || o.horizon != horizon;
}

/// The waterline: a long, low curve with a gentle wobble that [phase]
/// (0..1) slides along.
Path _shorePath(Size size, double shore, double phase) {
  final path = Path()..moveTo(0, shore);
  for (var x = 0.0; x <= size.width + 8; x += 8) {
    final y = shore +
        6 * math.sin(x / size.width * math.pi * 1.4 + .6) +
        2.2 * math.sin(x / 47 + phase * 2 * math.pi);
    path.lineTo(x, y);
  }
  return path;
}

/// The moving layer: glints on the water, the sun's glitter path, foam
/// at the shore and twinkling stars. Repaints from [frame] alone.
class IslandMotionPainter extends CustomPainter {
  IslandMotionPainter({
    required this.look,
    required this.horizon,
    required this.frame,
  }) : super(repaint: frame);

  final IslandLook look;
  final double horizon;
  final ValueListenable<int> frame;

  /// Seconds per shimmer cycle and per foam wash.
  static const double shimmerPeriod = 6, washPeriod = 9;

  static final List<(double, double, double, double)> _glints = () {
    final r = math.Random(11);
    return [
      for (var i = 0; i < 54; i++)
        (r.nextDouble(), r.nextDouble(), r.nextDouble(), .6 + r.nextDouble()),
    ];
  }();

  static final List<(double, double, double, double)> _stars = () {
    final r = math.Random(5);
    return [
      for (var i = 0; i < 70; i++)
        (r.nextDouble(), r.nextDouble(), .5 + r.nextDouble(), r.nextDouble()),
    ];
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final hy = h * horizon;
    final shore = h * islandShore(horizon);
    final s = frame.value / IslandScene.fps;
    final shimmer = (s / shimmerPeriod) % 1;
    final wash = (s / washPeriod) % 1;

    // Stars, above the haze near the horizon.
    if (look.starAlpha > .02) {
      final dot = Paint();
      for (final (x, y, size, seed) in _stars) {
        final tw = .65 + .35 * math.sin(2 * math.pi * (shimmer * 2 + seed));
        final a = look.starAlpha * (.35 + .45 * seed) * tw;
        dot.color = const Color(0xFFFFFFFF).withValues(alpha: a.clamp(0, 1));
        canvas.drawCircle(Offset(x * w, y * hy * .78), size * .9, dot);
      }
    }

    // Glints: short bright dashes that come and go, longer and further
    // apart toward the shore (perspective).
    final pen = Paint()..strokeCap = StrokeCap.round;
    final band = shore - hy;
    for (final (x, v, seed, speed) in _glints) {
      final depth = math.pow(v, 1.7).toDouble();
      final y = hy + 3 + (band - 10) * depth;
      final len = 5 + 20 * depth;
      final a =
          math.max(0.0, math.sin(2 * math.pi * (shimmer * speed + seed))) *
              look.glint.a;
      if (a < .02) continue;
      final gx = (x * w + 6 * math.sin(2 * math.pi * (shimmer + seed))) % w;
      canvas.drawLine(
        Offset(gx - len / 2, y),
        Offset(gx + len / 2, y),
        pen
          ..strokeWidth = 1 + 1.2 * depth
          ..color = look.glint.withValues(alpha: a),
      );
    }

    // The sun's glitter path: a column of warm glints under a low sun.
    if (look.sunVisible && look.light.sunElevationDeg < 35) {
      final sx = w * look.sunX;
      final strength = .35 + .65 * look.lowSun;
      for (var i = 0; i < 26; i++) {
        final v = i / 26;
        final depth = math.pow(v, 1.3).toDouble();
        final y = hy + 2 + (band - 8) * depth;
        final spread = 6 + 70 * depth;
        final seed = (i * 0.618) % 1;
        final a =
            math.max(0.0, math.sin(2 * math.pi * (shimmer * 1.7 + seed))) *
                strength *
                (look.night ? .4 : .85);
        if (a < .02) continue;
        final gx = sx + spread * math.sin(i * 2.3 + shimmer * 2 * math.pi);
        final len = 4 + 16 * depth;
        canvas.drawLine(
          Offset(gx - len / 2, y),
          Offset(gx + len / 2, y),
          pen
            ..strokeWidth = 1.2 + depth
            ..color = Color.lerp(
              look.sunCore,
              const Color(0xFFFFFFFF),
              .4,
            )!
                .withValues(alpha: a),
        );
      }
    }

    // Foam at the waterline, washing up and back.
    final up = math.sin(wash * 2 * math.pi);
    final edge = _shorePath(size, shore + 3 + 3 * up, wash);
    canvas.drawPath(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeJoin = StrokeJoin.round
        ..color = look.foam,
    );
    final film = Path.from(edge)
      ..lineTo(w, shore - 10)
      ..lineTo(0, shore - 10)
      ..close();
    canvas.drawPath(
      film,
      Paint()..color = look.foam.withValues(alpha: look.foam.a * .25),
    );
  }

  @override
  bool shouldRepaint(IslandMotionPainter o) =>
      o.look != look || o.horizon != horizon || o.frame != frame;
}
