// The full-screen theme scenes: Island's geometry (the cart on sand, the
// moon where it is), and the contrast of card text over every scene.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// The shell's frames on a 1280 x 720 screen: the stage on the left and
/// on the right (its centre 272 px in; the cart's wheels at 660 px).
const kScreen = Size(1280, 720);
const kFrames = [
  SceneFrame(focusX: 272 / 1280),
  SceneFrame(focusX: 912 / 1280),
];

/// The cart render's box half-width on the stage (its wheels are inside).
const kCartHalf = 140.0;

double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + .05) / (math.min(la, lb) + .05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Island geometry', () {
    test('the cart stands on sand: the shoreline is well above its wheels', () {
      for (final f in kFrames) {
        final g = IslandGeometry(kScreen, f);
        expect(g.ground, 660);
        // The sea sits behind the cart's upper body (its render is 350 px
        // tall), never under its wheels.
        expect(g.horizon, lessThan(g.ground - 200));
        expect(g.horizon, greaterThan(g.ground - 350));
        for (var x = g.focusX - kCartHalf; x <= g.focusX + kCartHalf; x += 2) {
          // The foam washes up to [wash] px either way of the line.
          final wet = g.shoreAt(x) + IslandGeometry.wash * g.k;
          expect(wet, lessThan(g.ground - 120),
              reason: 'shore at x $x, focus ${g.focusX}');
          expect(g.shoreAt(x), greaterThan(g.horizon + 60));
          // No dune in front of the cart.
          expect(g.duneAt(x), greaterThan(g.ground));
        }
        expect(g.seaBottom, lessThan(g.ground - 60));
      }
    });

    test('a preview scales the same picture', () {
      final big = IslandGeometry(kScreen, kFrames.first);
      final small = IslandGeometry(kScreen / 8, kFrames.first);
      expect(small.horizon * 8, closeTo(big.horizon, .01));
      expect(small.shoreAt(small.focusX) * 8,
          closeTo(big.shoreAt(big.focusX), .01));
    });

    test('the moon is where it is: by azimuth and altitude, gone when set', () {
      final g = IslandGeometry(kScreen, kFrames.first);
      IslandLook look(double alt, double az) => IslandLook.of(
          SceneLight(
              sunElevationDeg: -30,
              moonIllumination: .7,
              moonAltitudeDeg: alt,
              moonAzimuthDeg: az),
          ThemePack.islandNight);
      expect(look(-4, 120).moonVisible, isFalse);
      expect(look(20, 120).moonVisible, isTrue);
      // East on the left, west on the right; higher is higher up.
      expect(look(20, 120).moonAt(g).dx, lessThan(look(20, 240).moonAt(g).dx));
      expect(look(60, 240).moonAt(g).dy, lessThan(look(20, 240).moonAt(g).dy));
      expect(look(1, 240).moonAt(g).dy, closeTo(g.horizon, 10));
      // Never behind the stage's speed and kW.
      for (var az = 60.0; az <= 300; az += 5) {
        for (var alt = 0.0; alt <= 80; alt += 5) {
          expect(g.readouts.contains(look(alt, az).moonAt(g)), isFalse,
              reason: 'alt $alt az $az');
        }
      }
      // Its tilt and phase are passed on (drawn by paintMoon).
      expect(
          const SceneLight(sunElevationDeg: -30, moonLimbDeg: 250).moonLimbDeg,
          250);
    });
  });

  // Text on a card over the scene keeps its contrast wherever the card is:
  // the scene is rendered (still and motion layers) at every light, and the
  // card's fill composited over its brightest and darkest pixels.
  group('card text over the scene', () {
    final lights = [
      for (final e in const <double>[-24, -12, -6, -3, 0, 2, 5, 10, 25, 60])
        for (final rising in [true, false])
          SceneLight(
              sunElevationDeg: e,
              sunAzimuthDeg: rising ? 110 : 250,
              rising: rising,
              moonIllumination: 1,
              moonAltitudeDeg: 35,
              moonAzimuthDeg: 200),
    ];

    // The scene's brightest and darkest pixels, and its brightest and
    // darkest regions (12 px blocks at half size: a line of text).
    Future<((Color, Color), (Color, Color))> extremes(
        CartPalette p, StageScene scene, SceneLight light) async {
      const size = Size(640, 360);
      const frame = SceneFrame(focusX: 272 / 1280);
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec)
        ..drawRect(Offset.zero & size, Paint()..color = p.background);
      if (scene == StageScene.grid) {
        GroundGridPainter(
                color: p.grid.withValues(alpha: p.isNight ? .55 : .7),
                horizon: frame.classicHorizon,
                focusX: frame.focusX,
                wide: true)
            .paint(canvas, size);
      } else {
        final look = IslandLook.of(light, p);
        IslandSkyPainter(look: look, frame: frame).paint(canvas, size);
        IslandMotionPainter(
                look: look, frame: frame, clock: ValueNotifier<int>(0))
            .paint(canvas, size);
      }
      final image = rec.endRecording().toImageSync(640, 360);
      final data = (await image.toByteData())!.buffer.asUint8List();
      image.dispose();
      return (_extremes(data, 640, 1), _extremes(data, 640, 12));
    }

    for (final pack in ThemePack.builtIn) {
      for (final night in [false, true]) {
        test('${pack.name} ${night ? 'night' : 'day'} palette', () async {
          final p = pack.palette(night: night);
          // Body text over any pixel (the moon's disc, the sun's core);
          // secondary text over any region.
          var worstText = double.infinity, worstDim = double.infinity;
          var worstHud = double.infinity, worstHudDim = double.infinity;
          for (final light in lights) {
            final (pixels, regions) = await extremes(p, pack.scene, light);
            for (final card in [p.glassTile, p.glassPane()]) {
              for (final under in [pixels.$1, pixels.$2]) {
                final fill = Color.alphaBlend(card, under);
                worstText = math.min(worstText, contrast(p.text, fill));
              }
              for (final under in [regions.$1, regions.$2]) {
                final fill = Color.alphaBlend(card, under);
                worstDim = math.min(worstDim, contrast(p.textDim, fill));
              }
            }
            // The driving HUD: frosted (blurred), so a region under it;
            // its speed in body ink, MPH in secondary.
            final hud = p.background.withValues(alpha: SceneGlass.hud);
            for (final under in [regions.$1, regions.$2]) {
              final fill = Color.alphaBlend(hud, under);
              worstHud = math.min(worstHud, contrast(p.text, fill));
              worstHudDim = math.min(worstHudDim, contrast(p.textDim, fill));
            }
            if (pack.scene == StageScene.grid) break;
          }
          expect(worstText, greaterThanOrEqualTo(7),
              reason: 'body text over the scene');
          expect(worstDim, greaterThanOrEqualTo(4.5),
              reason: 'secondary text over the scene');
          expect(worstHud, greaterThanOrEqualTo(7),
              reason: 'the HUD speed over the scene');
          expect(worstHudDim, greaterThanOrEqualTo(4.5),
              reason: 'the HUD unit over the scene');
        });
      }
    }
  });
}

/// The brightest and darkest colours (by luminance) of the [block] x
/// [block] averages of an RGBA image [width] px wide ([data]).
(Color, Color) _extremes(Uint8List data, int width, int block) {
  final lin = List<double>.generate(256, (i) {
    final c = i / 255;
    return c <= .04045 ? c / 12.92 : math.pow((c + .055) / 1.055, 2.4) * 1.0;
  });
  final height = data.length ~/ 4 ~/ width;
  var hi = -1.0, lo = 2.0;
  var hiC = const Color(0xFF000000), loC = hiC;
  for (var by = 0; by + block <= height; by += block) {
    for (var bx = 0; bx + block <= width; bx += block) {
      var r = 0, g = 0, b = 0;
      for (var y = by; y < by + block; y++) {
        for (var x = bx; x < bx + block; x++) {
          final i = (y * width + x) * 4;
          r += data[i];
          g += data[i + 1];
          b += data[i + 2];
        }
      }
      final n = block * block;
      final (cr, cg, cb) = (r ~/ n, g ~/ n, b ~/ n);
      final l = .2126 * lin[cr] + .7152 * lin[cg] + .0722 * lin[cb];
      if (l > hi) {
        hi = l;
        hiC = Color.fromARGB(255, cr, cg, cb);
      }
      if (l < lo) {
        lo = l;
        loC = Color.fromARGB(255, cr, cg, cb);
      }
    }
  }
  return (hiC, loC);
}
