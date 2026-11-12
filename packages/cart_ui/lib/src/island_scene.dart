import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'cached_paint.dart';
import 'sky_art.dart';
import 'theme_pack.dart';
import 'tokens.dart';

/// The Island scene, behind the whole screen: sky over a layered sea, a
/// beach the cart stands on and a dune in front. The sky follows [light]'s
/// sun elevation (night with stars, dawn pink, golden, day blue, dusk
/// purple); the sun sets into the sea, and the moon is drawn where it
/// really is (azimuth and altitude, east on the left as looking south) at
/// its phase and tilt, with its light lying on the water. [frame] says
/// where the cart stands: the horizon sits behind the cart's upper body
/// and the shoreline well above its wheels ([IslandGeometry]). Colours are
/// kept legible for the palette in scope: under a day palette (dark ink)
/// the sky never gets darker than a soft tint, and under a night palette
/// never brighter than a deep one.
///
/// Two layers, each its own repaint boundary: the still picture (sky,
/// sun or moon, sea, sand, dune; repainted only when the light or palette
/// changes, about once a minute) and the motion on top (swells, glints,
/// the sun's or moon's glitter path, the shore's foam, twinkling stars).
/// The motion runs from one clock at [fps] frames a second, only while
/// [animate] is on, the platform allows motion
/// (`MediaQuery.disableAnimations` off), tickers are enabled (the dim
/// saver turns them off) and the app is in front; otherwise it is drawn
/// still.
class IslandScene extends StatefulWidget {
  const IslandScene({
    super.key,
    required this.light,
    this.frame = const SceneFrame(),
    this.animate = true,
  });

  final SceneLight light;

  /// Where the cart stands.
  final SceneFrame frame;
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
  late final AppLifecycleListener _life;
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
    _life = AppLifecycleListener(onStateChange: (_) => _sync());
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
        // Painted once into an image (per light change, about once a
        // minute), drawn as one quad a frame under the motion.
        CachedPaint(
          key: const Key('island.sky'),
          painter: IslandSkyPainter(look: look, frame: widget.frame),
        ),
        RepaintBoundary(
          child: CustomPaint(
            key: const Key('island.motion'),
            size: Size.infinite,
            painter: IslandMotionPainter(
              look: look,
              frame: widget.frame,
              clock: _frame,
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

/// Where things are in the Island scene for one size and [SceneFrame], in
/// pixels. Sizes are for a 720 px tall screen and scale with the height
/// ([k]).
///
/// - The horizon is [horizonRise] above the cart's ground line, so the
///   sea sits behind the cart's upper body.
/// - The shoreline is [shoreRise] above the ground line under the cart
///   (a sandy point the cart stands on) and curves down toward the
///   viewer away from it, so the cart's wheels are always on sand.
/// - A dune rises in front at the far sides ([duneAt]), with dune grass.
@immutable
class IslandGeometry {
  IslandGeometry(this.size, this.frame)
      : k = size.height / SceneFrame.designHeight,
        focusX = size.width * frame.focusX,
        ground = size.height * frame.ground;

  final Size size;
  final SceneFrame frame;

  /// Scale from the 720 px design height.
  final double k;

  /// The cart's centre line and ground contact, px.
  final double focusX, ground;

  /// Design px from the ground line up to the horizon and, under the
  /// cart, to the shoreline.
  static const double horizonRise = 268, shoreRise = 160;

  /// How far the foam washes up and back (design px).
  static const double wash = 6;

  double get width => size.width;
  double get height => size.height;

  /// The horizon's y.
  double get horizon => ground - horizonRise * k;

  /// The waterline's y at [x] (the foam washes [wash] either side).
  double shoreAt(double x) {
    final d = (x - focusX).abs();
    return ground -
        shoreRise * k +
        64 * k * _smooth(170 * k, 640 * k, d) +
        4 * k * math.sin(x / (140 * k) + .6);
  }

  /// The top of the dune in front at [x] (below the screen's bottom edge
  /// near the cart, rising at the far sides).
  double duneAt(double x) {
    final d = (x - focusX).abs();
    return ground +
        46 * k -
        168 * k * _smooth(300 * k, 820 * k, d) +
        5 * k * math.sin(x / (53 * k));
  }

  /// The stage's readouts over the sky (SOC, speed, kW inside the arch):
  /// the moon keeps out of this box.
  Rect get readouts => Rect.fromLTRB(
      focusX - 220 * k, ground - 610 * k, focusX + 220 * k, ground - 330 * k);

  /// The lowest the waterline gets (the sea's bottom edge).
  double get seaBottom => ground - (shoreRise - 64 - 4 - wash) * k;

  /// x for a compass bearing: east on the left, west on the right, as
  /// looking south.
  double azimuthX(double azimuthDeg) =>
      width * (.1 + .8 * ((azimuthDeg - 90) / 180)).clamp(.04, .96);

  /// y in the sky for an altitude (0 on the horizon, 70° and up near the
  /// top).
  double altitudeY(double deg) =>
      math.max(46 * k, horizon - deg / 70 * (horizon - 46 * k));

  @override
  bool operator ==(Object other) =>
      other is IslandGeometry && other.size == size && other.frame == frame;

  @override
  int get hashCode => Object.hash(size, frame);
}

/// One sky keyframe: zenith and horizon colours at an elevation.
typedef _Key = (double, Color, Color);

// Evening keys (degrees, zenith, horizon): night, dusk purple, rose,
// sunset orange, golden, day.
const List<_Key> _dusk = [
  (-18, Color(0xFF04070E), Color(0xFF0B1328)),
  (-10, Color(0xFF090E25), Color(0xFF1C2150)),
  (-6, Color(0xFF19184A), Color(0xFF5A3C7C)),
  (-2, Color(0xFF2B3A78), Color(0xFFC6647A)),
  (1, Color(0xFF486BAE), Color(0xFFF2895A)),
  (4, Color(0xFF6A9AD2), Color(0xFFF7B565)),
  (10, Color(0xFF5B9DDC), Color(0xFFE2E2C8)),
  (25, Color(0xFF3B8CD9), Color(0xFFC4E6F7)),
  (60, Color(0xFF2A80D4), Color(0xFFBBE1F8)),
];

// Morning keys: the same night and day, a pinker dawn in between.
const List<_Key> _dawn = [
  (-18, Color(0xFF04070E), Color(0xFF0B1328)),
  (-10, Color(0xFF0B1029), Color(0xFF232557)),
  (-6, Color(0xFF222354), Color(0xFF7D5892)),
  (-2, Color(0xFF37457F), Color(0xFFEA97A6)),
  (1, Color(0xFF5373B1), Color(0xFFF7B19A)),
  (4, Color(0xFF70A0D5), Color(0xFFF8CA8B)),
  (10, Color(0xFF5B9DDC), Color(0xFFE2E2C8)),
  (25, Color(0xFF3B8CD9), Color(0xFFC4E6F7)),
  (60, Color(0xFF2A80D4), Color(0xFFBBE1F8)),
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
/// palette, down for a night one), so the ink over it stays readable.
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
    required this.seaMid,
    required this.seaNear,
    required this.sandTop,
    required this.sandBottom,
    required this.wetSand,
    required this.dune,
    required this.duneDeep,
    required this.grass,
    required this.farLand,
    required this.sunCore,
    required this.sunGlow,
    required this.foam,
    required this.glint,
    required this.swell,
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
    final night = p.isNight;
    // Moonlight on the sand: a moon up and well lit brightens the beach.
    final alt = light.moonAltitudeDeg;
    final moonlight = (1 - daylight) *
        light.moonIllumination *
        (alt == null ? .5 : _smooth(-1, 12, alt));
    final seaFar = Color.lerp(
      const Color(0xFF060F1B),
      Color.lerp(h, const Color(0xFF0B6680), .6)!,
      daylight,
    )!;
    final seaMid = Color.lerp(
      const Color(0xFF081522),
      Color.lerp(z, const Color(0xFF14889A), .62)!,
      daylight,
    )!;
    final seaNear = Color.lerp(
      const Color(0xFF0B1B27),
      Color.lerp(z, const Color(0xFF35BDB4), .62)!,
      daylight,
    )!;
    final sandTop = Color.lerp(
      Color.lerp(
          const Color(0xFF292822), const Color(0xFF3C3A33), moonlight * .8)!,
      Color.lerp(const Color(0xFFEBDCBE), h, .1 + .22 * low)!,
      daylight,
    )!;
    final sandBottom = Color.lerp(
      Color.lerp(
          const Color(0xFF1E1D19), const Color(0xFF2C2A25), moonlight * .8)!,
      Color.lerp(const Color(0xFFDCC7A2), h, .08 * low)!,
      daylight,
    )!;
    final duneLit = Color.lerp(
      const Color(0xFF17171A),
      Color.lerp(const Color(0xFFCDB48C), h, .12 * low)!,
      daylight,
    )!;
    const white = Color(0xFFFFFFFF);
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
    final zen = fit(z, .40, .05);
    final fitSandTop = fit(sandTop, .55, .04, lift: paleSand);
    final fitSeaFar = fit(seaFar, .30, .045, lift: paleSea);
    return IslandLook._(
      light: light,
      night: night,
      zenith: zen,
      skyMid: fit(Color.lerp(z, h, .55)!, .45, .06),
      skyHorizon: fit(h, .50, .09),
      seaFar: fitSeaFar,
      seaMid: fit(seaMid, .32, .045, lift: paleSea),
      seaNear: fit(seaNear, .36, .05, lift: paleSea),
      sandTop: fitSandTop,
      sandBottom: fit(sandBottom, .50, .03, lift: paleSand),
      wetSand: fit(Color.lerp(sandTop, seaNear, .4)!, .42, .035,
          lift: Color.lerp(paleSand, paleSea, .4)!),
      dune: fit(duneLit, .42, .03, lift: paleSand),
      duneDeep: fit(
          Color.lerp(duneLit, const Color(0xFF000000), .14)!, .34, .025,
          lift: paleSand),
      grass: night
          ? const Color(0xFF0A0D10).withValues(alpha: .9)
          : Color.lerp(
              const Color(0xFF7E8A55),
              const Color(0xFF5A4A3A),
              low,
            )!
              .withValues(alpha: .7),
      farLand: Color.lerp(
          fitSeaFar, night ? const Color(0xFF000000) : zen, night ? .45 : .35)!,
      sunCore: sunCore,
      sunGlow: Color.lerp(p.sun, const Color(0xFFFF8A4C), low)!,
      foam: night
          ? const Color(0xFFC8DCE2).withValues(alpha: .22 + .2 * moonlight)
          : white.withValues(alpha: .8),
      glint: night
          ? p.moon.withValues(alpha: .08 + .3 * light.moonIllumination)
          : white.withValues(alpha: .75),
      swell: white.withValues(alpha: night ? .05 + .06 * moonlight : .16),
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
  final Color seaFar, seaMid, seaNear;
  final Color sandTop, sandBottom, wetSand;
  final Color dune, duneDeep, grass, farLand;
  final Color sunCore, sunGlow, foam, glint, swell;
  final double lowSun, daylight, starAlpha;
  final Color moonLit, moonDark;

  /// The sun is up (its disc, glow and glitter path are drawn).
  bool get sunVisible => light.sunElevationDeg > -1.2;

  /// The sun's x (0..1): east on the left, west on the right, as looking
  /// south.
  double get sunX =>
      (.1 + .8 * ((light.sunAzimuthDeg - 90) / 180)).clamp(.04, .96);

  /// The moon is drawn: lit enough, above the horizon (or, with no
  /// position known, at night).
  bool get moonVisible {
    if (light.moonIllumination <= .02) return false;
    final alt = light.moonAltitudeDeg;
    if (alt == null) return starAlpha > .05 && !sunVisible;
    return alt > -1;
  }

  /// The moon lays a path of light on the sea (night, the moon up).
  bool get moonPath =>
      moonVisible &&
      !sunVisible &&
      night &&
      light.moonIllumination > .15 &&
      (light.moonAltitudeDeg ?? 30) > 1;

  /// The moon's centre for [g]: where it is in the sky, except that it is
  /// moved sideways out from behind the stage's readouts
  /// ([IslandGeometry.readouts]) so it never sits under the speed or kW.
  Offset moonAt(IslandGeometry g) {
    final alt = light.moonAltitudeDeg;
    final at = alt == null
        ? Offset(g.focusX - 200 * g.k, g.altitudeY(48))
        : Offset(g.azimuthX(light.moonAzimuthDeg), g.altitudeY(alt));
    final keep = g.readouts.inflate(24 * g.k);
    if (!keep.contains(at)) return at;
    final margin = 24 * g.k;
    final toLeft = at.dx - keep.left < keep.right - at.dx;
    final x = (toLeft && keep.left > margin) || keep.right > g.width - margin
        ? keep.left
        : keep.right;
    return Offset(x, at.dy);
  }

  /// The sun's centre for [g].
  Offset sunAt(IslandGeometry g) =>
      Offset(g.width * sunX, g.altitudeY(light.sunElevationDeg));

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

/// The still layer: sky, sun or moon, the far land, the sea and its
/// light path, sand and the dune in front.
class IslandSkyPainter extends CustomPainter {
  IslandSkyPainter({required this.look, required this.frame});
  final IslandLook look;
  final SceneFrame frame;

  /// How many times the still layer has painted (tests: the widgets over
  /// the scene must never repaint it).
  @visibleForTesting
  static int paints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    final g = IslandGeometry(size, frame);
    final w = size.width, h = size.height, k = g.k;
    final hy = g.horizon;
    final sky = Rect.fromLTRB(0, 0, w, hy);
    canvas.drawRect(
      sky,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.zenith, look.skyMid, look.skyHorizon],
          stops: const [0, .62, 1],
        ).createShader(sky),
    );

    final sun = look.sunAt(g);
    // A warm band along the horizon around the sun while it is low.
    if (look.lowSun > .01) {
      final band = Rect.fromCenter(
        center: Offset(sun.dx, hy),
        width: w * 1.3,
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

    canvas.save();
    // The sun and the moon set into the sea: nothing below the horizon.
    canvas.clipRect(sky);
    if (look.moonVisible) _moon(canvas, g);
    if (look.sunVisible) {
      final r = (20 + 6 * look.lowSun) * k;
      final glow = r * 6;
      canvas.drawCircle(
        sun,
        glow,
        Paint()
          ..shader = RadialGradient(
            colors: [
              look.sunGlow.withValues(alpha: look.night ? .30 : .55),
              look.sunGlow.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: sun, radius: glow)),
      );
      canvas.drawCircle(sun, r, Paint()..color = look.sunCore);
    }
    canvas.restore();

    // A far island low on the horizon, beside the cart: depth.
    _farLand(canvas, g);

    // The sea, in layers: dark and blue far out, turquoise over the
    // shallows.
    final sea = Rect.fromLTRB(0, hy, w, g.seaBottom + 2);
    canvas.drawRect(
      sea,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.seaFar, look.seaMid, look.seaNear],
          stops: const [0, .45, 1],
        ).createShader(sea),
    );
    // The sky's light lying on the water near the horizon.
    final sheen = Rect.fromLTRB(0, hy, w, hy + (g.seaBottom - hy) * .3);
    canvas.drawRect(
      sheen,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            look.skyHorizon.withValues(alpha: .4),
            look.skyHorizon.withValues(alpha: 0),
          ],
        ).createShader(sheen),
    );
    // Still wave rows, closer together toward the horizon.
    final crest = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final step = 24 * k;
    for (var i = 1; i <= 7; i++) {
      final v = math.pow(i / 8, 1.6).toDouble();
      final y0 = hy + (g.seaBottom - hy) * v;
      final path = Path()..moveTo(0, y0);
      for (var x = step; x <= w + step; x += step) {
        path.lineTo(x, y0 + 1.5 * k * v * math.sin(x / (31 * k) + i * 1.7));
      }
      crest.color = look.swell.withValues(alpha: look.swell.a * (.4 + .6 * v));
      canvas.drawPath(path, crest);
    }
    canvas.drawRect(
      Rect.fromLTWH(0, hy - .5, w, 1),
      Paint()..color = look.skyHorizon.withValues(alpha: .8),
    );

    // The path of light on the water under a low sun or the moon.
    final (sx, strength, tint) = look.sunVisible
        ? (
            sun.dx,
            look.light.sunElevationDeg < 50 ? .1 + .4 * look.lowSun : 0.0,
            look.sunGlow
          )
        : (
            look.moonAt(g).dx,
            look.moonPath ? .26 * look.light.moonIllumination : 0.0,
            look.moonLit
          );
    if (strength > .01) {
      const rows = 14;
      for (var i = 0; i < rows; i++) {
        final v0 = i / rows, v1 = (i + 1) / rows;
        final y0 = hy + (g.seaBottom - hy) * v0;
        final y1 = hy + (g.seaBottom - hy) * v1;
        final half = (8 + 120 * v1) * k;
        final r = Rect.fromLTRB(sx - half, y0, sx + half, y1);
        canvas.drawRect(
          r,
          Paint()
            ..shader = LinearGradient(colors: [
              tint.withValues(alpha: 0),
              tint.withValues(alpha: strength * (1 - .5 * v0)),
              tint.withValues(alpha: 0),
            ]).createShader(r),
        );
      }
    }

    // The beach: a wet band at the waterline, dry sand below.
    final beach = _shorePath(g, 0)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    final dry = Rect.fromLTRB(0, g.ground - IslandGeometry.shoreRise * k, w, h);
    canvas.drawPath(
      beach,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.wetSand, look.sandTop, look.sandBottom],
          stops: const [0, .14, 1],
        ).createShader(dry),
    );
    // The wet sand mirrors the sky.
    final wet = Path.from(_shorePath(g, 0));
    for (var x = w; x >= -8; x -= 16 * k) {
      wet.lineTo(x, g.shoreAt(x) + 18 * k);
    }
    wet.close();
    canvas.drawPath(
      wet,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            look.skyHorizon.withValues(alpha: look.night ? .10 : .28),
            look.skyHorizon.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromLTRB(
            0, g.shoreAt(g.focusX), w, g.shoreAt(g.focusX) + 18 * k)),
    );

    _dune(canvas, g);
  }

  void _moon(Canvas canvas, IslandGeometry g) {
    final c = look.moonAt(g);
    final r = 15 * g.k;
    final il = look.light.moonIllumination;
    // A pale day moon; at night lit as the sky darkens.
    final a = look.night ? .55 + .45 * look.starAlpha : .6;
    if (look.night) {
      canvas.drawCircle(
        c,
        r * 3.4,
        Paint()
          ..shader = RadialGradient(
            colors: [
              look.moonLit.withValues(alpha: .18 * il * a),
              look.moonLit.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: c, radius: r * 3.4)),
      );
    }
    paintMoon(
      canvas,
      c,
      r,
      phase: look.light.moonPhase,
      illumination: il,
      limbDeg: look.light.moonLimbDeg,
      lit: look.moonLit.withValues(alpha: a),
      dark: look.night
          ? look.moonDark.withValues(alpha: .6 * a)
          : const Color(0x00000000),
    );
  }

  void _farLand(Canvas canvas, IslandGeometry g) {
    final k = g.k, hy = g.horizon;
    final cx = g.focusX - 175 * k;
    final half = 62 * k;
    final land = Path()..moveTo(cx - half, hy + .5);
    for (var t = -1.0; t <= 1.0001; t += .1) {
      final bump = math.pow(1 - t * t, 1.4).toDouble();
      land.lineTo(
          cx + half * t, hy - 11 * k * bump - 3 * k * math.sin(t * 5.1) * bump);
    }
    land.close();
    final ink = Paint()..color = look.farLand;
    canvas.drawPath(land, ink);
    // Two small palms on it.
    final stem = Paint()
      ..color = look.farLand
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.2 * k;
    for (final (dx, lean, tall) in [(-14.0, 3.0, 17.0), (9.0, -2.0, 13.0)]) {
      final base = Offset(cx + dx * k, hy - 9 * k);
      final top = base + Offset(lean * k, -tall * k);
      canvas.drawPath(
          Path()
            ..moveTo(base.dx, base.dy)
            ..quadraticBezierTo(base.dx + lean * k * .2,
                base.dy - tall * k * .6, top.dx, top.dy),
          stem);
      for (final ang in [-2.6, -2.0, -1.1, -.5, .2]) {
        final tip = top + Offset(math.cos(ang) * 7 * k, math.sin(ang) * 4 * k);
        final droop = tip + Offset(0, 2.5 * k);
        canvas.drawPath(
            Path()
              ..moveTo(top.dx, top.dy)
              ..quadraticBezierTo(tip.dx, tip.dy, droop.dx, droop.dy),
            stem);
      }
    }
  }

  void _dune(Canvas canvas, IslandGeometry g) {
    final w = g.width, h = g.height, k = g.k;
    final ridge = Path()..moveTo(-8, g.duneAt(-8));
    for (var x = 0.0; x <= w + 8; x += 8 * k) {
      ridge.lineTo(x, g.duneAt(x));
    }
    final fill = Path.from(ridge)
      ..lineTo(w + 8, h)
      ..lineTo(-8, h)
      ..close();
    final top = g.ground - 130 * k;
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [look.dune, look.duneDeep],
        ).createShader(Rect.fromLTRB(0, top, w, h)),
    );
    canvas.drawPath(
      ridge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 * k
        ..color = look.sandTop.withValues(alpha: look.night ? .25 : .55),
    );
    // Dune grass along the ridge where it stands up off the beach: thin
    // blades leaning with the wind, never a cartoon.
    final blade = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.3 * k
      ..color = look.grass;
    final rnd = math.Random(7);
    for (var x = 4.0 * k; x < w; x += 9 * k + rnd.nextDouble() * 22 * k) {
      final y = g.duneAt(x);
      final rise = g.ground + 46 * k - y;
      final n = rnd.nextInt(4) + 2;
      final tall = (rnd.nextDouble() * 18 + 10) * k;
      if (rise < 48 * k) continue;
      for (var j = 0; j < n; j++) {
        final lean = (rnd.nextDouble() * 14 - 4) * k;
        final hgt = tall * (.55 + .45 * rnd.nextDouble());
        final bx = x + (j - n / 2) * 2.2 * k;
        canvas.drawPath(
            Path()
              ..moveTo(bx, y + 2 * k)
              ..quadraticBezierTo(
                  bx + lean * .2, y - hgt * .6, bx + lean, y - hgt),
            blade);
      }
    }
  }

  @override
  bool shouldRepaint(IslandSkyPainter o) => o.look != look || o.frame != frame;
}

/// The waterline (no wash), [lift] px toward the sea, from the left edge
/// to the right.
Path _shorePath(IslandGeometry g, double lift) {
  final step = 8 * g.k;
  final path = Path()..moveTo(-8, g.shoreAt(-8) - lift);
  for (var x = 0.0; x <= g.width + step; x += step) {
    path.lineTo(x, g.shoreAt(x) - lift);
  }
  return path;
}

/// The moving layer: stars twinkling (more as the sky darkens), swells
/// rolling in, glints on the water, the sun's or moon's glitter path and
/// foam washing at the shore. Repaints from [clock] alone.
class IslandMotionPainter extends CustomPainter {
  IslandMotionPainter({
    required this.look,
    required this.frame,
    required this.clock,
  }) : super(repaint: clock);

  final IslandLook look;
  final SceneFrame frame;
  final ValueListenable<int> clock;

  /// Seconds per shimmer cycle, per foam wash and per swell.
  static const double shimmerPeriod = 6, washPeriod = 9, swellPeriod = 14;

  static final List<(double, double, double, double)> _glints = () {
    final r = math.Random(11);
    return [
      for (var i = 0; i < 90; i++)
        (r.nextDouble(), r.nextDouble(), r.nextDouble(), .6 + r.nextDouble()),
    ];
  }();

  /// x, y (0..1 of the sky), size, twinkle seed, rank (0 brightest: the
  /// first to show as the sky darkens).
  static final List<(double, double, double, double, double)> _stars = () {
    final r = math.Random(5);
    return [
      for (var i = 0; i < 190; i++)
        (
          r.nextDouble(),
          math.pow(r.nextDouble(), 1.25).toDouble(),
          .45 + r.nextDouble() * r.nextDouble() * 1.3,
          r.nextDouble(),
          r.nextDouble(),
        ),
    ];
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final g = IslandGeometry(size, frame);
    final w = size.width, k = g.k;
    final hy = g.horizon;
    final s = clock.value / IslandScene.fps;
    final shimmer = (s / shimmerPeriod) % 1;
    final wash = (s / washPeriod) % 1;

    // Stars above the haze near the horizon: more of them the darker the
    // sky, each twinkling a little; none in the moon's glow.
    if (look.starAlpha > .02) {
      final dot = Paint();
      final density = .25 + .75 * look.starAlpha;
      final moon = look.moonVisible ? look.moonAt(g) : null;
      final clear = 52 * k;
      for (final (x, y, r, seed, rank) in _stars) {
        if (rank > density) continue;
        final o = Offset(x * w, y * hy * .86);
        if (moon != null && (o - moon).distanceSquared < clear * clear) {
          continue;
        }
        final tw = .78 + .22 * math.sin(2 * math.pi * (shimmer * 2 + seed));
        final a = look.starAlpha * (.3 + .6 * (1 - rank)) * tw;
        dot.color = const Color(0xFFFFFFFF).withValues(alpha: a.clamp(0, 1));
        canvas.drawCircle(o, r * k, dot);
      }
    }

    final band = g.seaBottom - hy;
    // The water's moving parts stay on the water: the shore rises toward
    // the cart, so rows spaced down to its lowest point would cross the
    // sand. Clipped above the foam's highest reach.
    canvas.save();
    canvas.clipPath(_shorePath(g, IslandGeometry.wash * k * .5 + 3 * k)
      ..lineTo(w + 8, hy - 2)
      ..lineTo(-8, hy - 2)
      ..close());
    // Swells rolling in: faint crests that grow toward the shore.
    final crest = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4 * k;
    final step = 20 * k;
    for (var i = 0; i < 4; i++) {
      final v = ((i + s / swellPeriod) / 4) % 1;
      final depth = math.pow(v, 1.5).toDouble();
      final y0 = hy + 4 * k + (band - 10 * k) * depth;
      final a = look.swell.a * math.sin(math.pi * v) * 1.4;
      if (a < .01) continue;
      final path = Path()..moveTo(0, y0);
      for (var x = step; x <= w + step; x += step) {
        path.lineTo(
            x, y0 + 2.4 * k * depth * math.sin(x / (44 * k) + i * 2.1 + v * 3));
      }
      crest.color = look.swell.withValues(alpha: a.clamp(0, 1));
      canvas.drawPath(path, crest);
    }

    // Glints: short bright dashes that come and go, longer and further
    // apart toward the shore (perspective).
    final pen = Paint()..strokeCap = StrokeCap.round;
    for (final (x, v, seed, speed) in _glints) {
      final depth = math.pow(v, 1.7).toDouble();
      final y = hy + 3 * k + (band - 10 * k) * depth;
      final len = (5 + 20 * depth) * k;
      final a =
          math.max(0.0, math.sin(2 * math.pi * (shimmer * speed + seed))) *
              look.glint.a;
      if (a < .02) continue;
      final gx = (x * w + 6 * k * math.sin(2 * math.pi * (shimmer + seed))) % w;
      canvas.drawLine(
        Offset(gx - len / 2, y),
        Offset(gx + len / 2, y),
        pen
          ..strokeWidth = (1 + 1.2 * depth) * k
          ..color = look.glint.withValues(alpha: a),
      );
    }

    // The glitter path: a column of glints under a low sun, or under the
    // moon at night.
    final sunPath = look.sunVisible && look.light.sunElevationDeg < 35;
    if (sunPath || look.moonPath) {
      final sx = sunPath ? look.sunAt(g).dx : look.moonAt(g).dx;
      final strength = sunPath
          ? (.35 + .65 * look.lowSun) * (look.night ? .4 : .85)
          : .25 + .55 * look.light.moonIllumination;
      final tint = sunPath
          ? Color.lerp(look.sunCore, const Color(0xFFFFFFFF), .4)!
          : look.moonLit;
      for (var i = 0; i < 30; i++) {
        final v = i / 30;
        final depth = math.pow(v, 1.3).toDouble();
        final y = hy + 2 * k + (band - 8 * k) * depth;
        final spread = (6 + 80 * depth) * k;
        final seed = (i * 0.618) % 1;
        final a =
            math.max(0.0, math.sin(2 * math.pi * (shimmer * 1.7 + seed))) *
                strength;
        if (a < .02) continue;
        final gx = sx + spread * math.sin(i * 2.3 + shimmer * 2 * math.pi);
        final len = (4 + 16 * depth) * k;
        canvas.drawLine(
          Offset(gx - len / 2, y),
          Offset(gx + len / 2, y),
          pen
            ..strokeWidth = (1.2 + depth) * k
            ..color = tint.withValues(alpha: a.clamp(0, 1)),
        );
      }
    }
    canvas.restore();

    // Foam at the waterline, washing up and back (hidden behind the dune
    // where it stands higher than the shore).
    final up = math.sin(wash * 2 * math.pi);
    final edge = Path();
    var open = false;
    final fstep = 8 * k;
    for (var x = -8.0; x <= w + fstep; x += fstep) {
      final y = g.shoreAt(x) -
          IslandGeometry.wash * k * .5 * up +
          2.2 * k * math.sin(x / (47 * k) + wash * 2 * math.pi);
      if (y > g.duneAt(x) - 3 * k) {
        open = false;
        continue;
      }
      if (open) {
        edge.lineTo(x, y);
      } else {
        edge.moveTo(x, y);
        open = true;
      }
    }
    // A thin film of spent foam just seaward of the line.
    canvas.drawPath(
      edge.shift(Offset(0, -4 * k)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8 * k
        ..strokeJoin = StrokeJoin.round
        ..color = look.foam.withValues(alpha: look.foam.a * .22),
    );
    canvas.drawPath(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4 * k
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = look.foam,
    );
  }

  @override
  bool shouldRepaint(IslandMotionPainter o) =>
      o.look != look || o.frame != frame || o.clock != clock;
}
