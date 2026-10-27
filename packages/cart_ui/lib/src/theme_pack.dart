import 'package:flutter/material.dart';

import 'cart_art.dart';
import 'island_scene.dart';
import 'stage.dart';
import 'tokens.dart';

/// What is behind the cart on the stage.
enum StageScene {
  /// The wireframe ground grid (Classic).
  grid,

  /// Sky, sea and sand lit by the sun ([IslandScene]).
  island,
}

/// The light a scene draws: plain values the app takes from its sun and
/// moon context (see docs/specs/2026-10-26-location-and-ambient-design.md).
/// A scene never computes the sun; the sun code never picks colours.
@immutable
class SceneLight {
  const SceneLight({
    required this.sunElevationDeg,
    this.sunAzimuthDeg = 180,
    this.rising = false,
    this.moonPhase = .5,
    this.moonIllumination = 1,
  });

  /// A stand-in while there is no sun data (no fix yet, none saved): high
  /// sun by day, a dark sky by night, so the scene still matches the
  /// palette.
  factory SceneLight.fallback({required bool night}) => night
      ? const SceneLight(sunElevationDeg: -24, moonIllumination: 0)
      : const SceneLight(sunElevationDeg: 42);

  /// Apparent elevation, degrees (negative below the horizon).
  final double sunElevationDeg;

  /// Degrees from north: east puts the sun left on the stage, west right.
  final double sunAzimuthDeg;

  /// Before solar noon (dawn colours rather than dusk ones).
  final bool rising;

  /// 0 new, 0.5 full (see package:sky's `MoonPhase`).
  final double moonPhase;
  final double moonIllumination;

  @override
  bool operator ==(Object other) =>
      other is SceneLight &&
      other.sunElevationDeg == sunElevationDeg &&
      other.sunAzimuthDeg == sunAzimuthDeg &&
      other.rising == rising &&
      other.moonPhase == moonPhase &&
      other.moonIllumination == moonIllumination;

  @override
  int get hashCode => Object.hash(
        sunElevationDeg,
        sunAzimuthDeg,
        rising,
        moonPhase,
        moonIllumination,
      );
}

/// A theme: how the dash looks, as data. Day and night palettes and the
/// stage scene. Which palette is on (day/night/auto) and what the sun is
/// doing come from the app; a pack only decides how they look.
@immutable
class ThemePack {
  const ThemePack({
    required this.id,
    required this.name,
    required this.blurb,
    required this.day,
    required this.night,
    required this.scene,
  });

  /// Stable id, persisted in the settings (`classic`, `island`).
  final String id;
  final String name;

  /// One line for the picker.
  final String blurb;
  final CartPalette day;
  final CartPalette night;
  final StageScene scene;

  CartPalette palette({required bool night}) => night ? this.night : day;

  /// Today's look, unchanged: grey and charcoal, the blue accent, the grid
  /// floor.
  static const classic = ThemePack(
    id: 'classic',
    name: 'Classic',
    blurb: 'Grid floor, Atlas blue',
    day: CartPalette.day,
    night: CartPalette.night,
    scene: StageScene.grid,
  );

  /// Sea glass and sand: a lagoon-teal accent, and the cart on a beach
  /// under a sky that follows the sun.
  static const island = ThemePack(
    id: 'island',
    name: 'Island',
    blurb: 'Sky, sea and sand that follow the sun',
    day: islandDay,
    night: islandNight,
    scene: StageScene.island,
  );

  /// Island by day: cool sea-glass greys with a sandy warmth, teal accent
  /// (kept bluer than the charge green so the two never blur).
  static const islandDay = CartPalette(
    brightness: Brightness.light,
    background: Color(0xFFEDF0EE),
    surface: Color(0xFFE0E6E4),
    surfaceHigh: Color(0xFFD2DBD9),
    line: Color(0xFFCAD4D2),
    grid: Color(0xFF7F9499),
    text: Color(0xFF0E1A1F),
    textDim: Color(0xFF52656B),
    textFaint: Color(0xFF91A2A7),
    accent: Color(0xFF0E9FB5),
    charge: Color(0xFF23A061),
    warn: Color(0xFFC36F12),
    fault: Color(0xFFD23C3C),
    archFill: Color(0xFFFFFFFF),
    shadow: Color(0xFF0A2630),
    sun: Color(0xFFF5B43A),
    moon: Color(0xFFECE8DC),
  );

  /// Island by night: deep sea blue rather than charcoal.
  static const islandNight = CartPalette(
    brightness: Brightness.dark,
    background: Color(0xFF0B141A),
    surface: Color(0xFF15212A),
    surfaceHigh: Color(0xFF1E2D37),
    line: Color(0xFF24343E),
    grid: Color(0xFF5D7380),
    text: Color(0xFFEFF4F5),
    textDim: Color(0xFF9EB0B6),
    textFaint: Color(0xFF5C6E76),
    accent: Color(0xFF35C6CF),
    charge: Color(0xFF3DD68C),
    warn: Color(0xFFF2A93B),
    fault: Color(0xFFFF5C5F),
    archFill: Color(0xFF35C6CF),
    shadow: Color(0xFF000000),
    sun: Color(0xFFF7C04A),
    moon: Color(0xFFF1EEE4),
  );

  static const List<ThemePack> all = [classic, island];

  /// The pack with [id]; Classic for null or an unknown id.
  static ThemePack byId(String? id) =>
      all.firstWhere((t) => t.id == id, orElse: () => classic);
}

/// The stage background for the theme in scope: Classic's [GroundGrid], or
/// the Island scene lit by [light] (a stand-in light when null).
/// [animate] false draws the scene still (previews).
class StageBackdrop extends StatelessWidget {
  const StageBackdrop({
    super.key,
    this.light,
    this.horizon = .6,
    this.animate = true,
  });
  final SceneLight? light;
  final double horizon;
  final bool animate;

  @override
  Widget build(BuildContext context) => switch (context.themePack.scene) {
        StageScene.grid => GroundGrid(horizon: horizon),
        StageScene.island => IslandScene(
            light: light ?? SceneLight.fallback(night: context.palette.isNight),
            horizon: horizon,
            animate: animate,
          ),
      };
}

/// A small still picture of a theme for the picker: its scene lit by
/// [light], a little arch in its accent and the cart silhouette in
/// [cartColor]. Draws in the [CartTheme] around it (the caller wraps it in
/// the pack's palette).
class ThemePreview extends StatelessWidget {
  const ThemePreview(
      {super.key, this.light, this.cartColor = const Color(0xFFF4F5F7)});
  final SceneLight? light;
  final Color cartColor;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ColoredBox(
      color: p.background,
      child: LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth, h = box.maxHeight;
        final archW = w * .42;
        return Stack(children: [
          Positioned.fill(
              child: StageBackdrop(light: light, horizon: .6, animate: false)),
          Positioned(
            left: (w - archW) / 2,
            top: h * .1,
            width: archW,
            height: h * .82,
            child: StageArch(color: p.accent, radius: 16, stroke: 2.5),
          ),
          Positioned(
            left: (w - archW * .78) / 2,
            top: h * .4,
            width: archW * .78,
            height: h * .52,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AspectRatio(
                  aspectRatio: CartSilhouette.aspect,
                  child: CartSilhouette(body: cartColor)),
            ),
          ),
        ]);
      }),
    );
  }
}
