import 'package:flutter/material.dart';

import 'cart_art.dart';
import 'island_scene.dart';
import 'stage.dart';
import 'synthwave_scene.dart';
import 'tokens.dart';

/// What a theme draws behind the dash: one entry of the scene library. A
/// theme names its scene by [id] (in Dart, or in a theme file, see
/// docs/themes.md); a new kind of scene is code, added here.
@immutable
abstract class StageScene {
  const StageScene();

  /// Stable id, used by theme files (`grid`, `island`, `synthwave`).
  String get id;

  /// Lit by the real sun and moon: the shell then passes a [SceneLight]
  /// and rebuilds as the sky changes. Other scenes get none.
  bool get followsSky => false;

  /// The scene filling its box. [frame] puts the cart; [wide] says it is
  /// behind the whole screen; [animate] false draws it still (previews).
  Widget build(BuildContext context,
      {SceneLight? light,
      required SceneFrame frame,
      required bool wide,
      required bool animate});

  /// The wireframe ground grid under a plain sky (Classic).
  static const StageScene grid = _GridScene();

  /// Sky, sea and sand lit by the sun ([IslandScene]).
  static const StageScene island = _IslandStage();

  /// Neon grid, striped sun and wireframe mountains ([SynthwaveScene]).
  static const StageScene synthwave = _SynthwaveStage();

  /// Every scene a theme can name.
  static const List<StageScene> library = [grid, island, synthwave];

  /// The scene with [id], or null.
  static StageScene? byId(String id) {
    for (final s in library) {
      if (s.id == id) return s;
    }
    return null;
  }

  @override
  String toString() => 'StageScene.$id';
}

class _GridScene extends StageScene {
  const _GridScene();
  @override
  String get id => 'grid';
  @override
  Widget build(BuildContext context,
          {SceneLight? light,
          required SceneFrame frame,
          required bool wide,
          required bool animate}) =>
      GroundGrid(
          horizon: frame.classicHorizon, focusX: frame.focusX, wide: wide);
}

class _IslandStage extends StageScene {
  const _IslandStage();
  @override
  String get id => 'island';
  @override
  bool get followsSky => true;
  @override
  Widget build(BuildContext context,
          {SceneLight? light,
          required SceneFrame frame,
          required bool wide,
          required bool animate}) =>
      IslandScene(
        light: light ?? SceneLight.fallback(night: context.palette.isNight),
        frame: frame,
        animate: animate,
      );
}

class _SynthwaveStage extends StageScene {
  const _SynthwaveStage();
  @override
  String get id => 'synthwave';
  @override
  Widget build(BuildContext context,
          {SceneLight? light,
          required SceneFrame frame,
          required bool wide,
          required bool animate}) =>
      SynthwaveScene(frame: frame, wide: wide, animate: animate);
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
    this.moonAltitudeDeg,
    this.moonAzimuthDeg = 180,
    this.moonLimbDeg,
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

  /// The moon's apparent altitude, degrees (package:sky's
  /// `MoonPosition.altitudeDeg`); below the horizon it is not drawn. Null
  /// when its position is unknown: the scene then shows it at night at a
  /// fixed spot high in the sky.
  final double? moonAltitudeDeg;

  /// Degrees from north, like [sunAzimuthDeg].
  final double moonAzimuthDeg;

  /// Where the moon's lit side faces, degrees clockwise from up
  /// (`MoonPosition.brightLimbScreenDeg`); null for the plain northern
  /// view (see `paintMoon`).
  final double? moonLimbDeg;

  @override
  bool operator ==(Object other) =>
      other is SceneLight &&
      other.sunElevationDeg == sunElevationDeg &&
      other.sunAzimuthDeg == sunAzimuthDeg &&
      other.rising == rising &&
      other.moonPhase == moonPhase &&
      other.moonIllumination == moonIllumination &&
      other.moonAltitudeDeg == moonAltitudeDeg &&
      other.moonAzimuthDeg == moonAzimuthDeg &&
      other.moonLimbDeg == moonLimbDeg;

  @override
  int get hashCode => Object.hash(
        sunElevationDeg,
        sunAzimuthDeg,
        rising,
        moonPhase,
        moonIllumination,
        moonAltitudeDeg,
        moonAzimuthDeg,
        moonLimbDeg,
      );
}

/// Where the cart stands in a scene, as fractions of the scene's size, so
/// a scene behind the whole screen lines its horizon and ground up with
/// the car stage (and a small preview scales the same picture down).
/// Scene details are sized for a 720 px tall screen ([designHeight]) and
/// scale with the height.
@immutable
class SceneFrame {
  const SceneFrame({this.focusX = .5, this.ground = 660 / 720});

  /// The cart's centre line (the grid's vanishing point), 0..1 of the
  /// width.
  final double focusX;

  /// Where the cart's wheels meet the ground, 0..1 of the height.
  final double ground;

  /// The screen height scene details are drawn for.
  static const double designHeight = 720;

  /// Classic's horizon over the ground line (the grid as it was on the
  /// stage: 206 px above the cart's contact).
  static const double classicHorizonRise = 206;

  /// Classic's horizon, 0..1 of the height.
  double get classicHorizon => ground - classicHorizonRise / designHeight;

  @override
  bool operator ==(Object other) =>
      other is SceneFrame && other.focusX == focusX && other.ground == ground;

  @override
  int get hashCode => Object.hash(focusX, ground);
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
    textDim: Color(0xFF475A60),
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

  /// The themes compiled in. More come from theme files ([ThemeRegistry],
  /// docs/themes.md).
  static const List<ThemePack> builtIn = [classic, island];

  @override
  String toString() => 'ThemePack($id)';
}

/// The theme's scene for the theme in scope: Classic's [GroundGrid] under
/// its plain sky, or the Island scene lit by [light] (a stand-in light
/// when null). [frame] puts the cart (the shell passes where the car stage
/// is on the full screen); [wide] says the scene is behind the whole
/// screen (the grid then runs on to the edges). [animate] false draws the
/// scene still (previews).
class StageBackdrop extends StatelessWidget {
  const StageBackdrop({
    super.key,
    this.light,
    this.frame = const SceneFrame(),
    this.wide = true,
    this.animate = true,
  });
  final SceneLight? light;
  final SceneFrame frame;
  final bool wide;
  final bool animate;

  @override
  Widget build(BuildContext context) => context.themePack.scene
      .build(context, light: light, frame: frame, wide: wide, animate: animate);
}

/// How see-through the cards floating over the theme scene are: enough
/// for the sky, sea and floor to read through, opaque enough that text
/// keeps its contrast over the scene's brightest part (tested). A tinted
/// fill, not a backdrop blur: a blur under every card re-runs on each
/// motion frame, which the head unit's GPU cannot spare.
abstract final class SceneGlass {
  /// Home widgets ([CartPalette.surface]).
  static const double tile = .84;

  /// An app's pane ([CartPalette.background]).
  static const double pane = .86;

  /// Data-heavy panes (tables): nearly solid.
  static const double dense = .94;

  /// The driving HUD over a focused pane ([CartPalette.background]): a
  /// small card, so it alone also blurs what is behind it.
  static const double hud = .78;
}

/// The see-through fills for cards over the scene.
extension SceneGlassColors on CartPalette {
  /// A Home widget's fill over the scene.
  Color get glassTile => surface.withValues(alpha: SceneGlass.tile);

  /// An app pane's fill over the scene ([dense] for tables).
  Color glassPane({bool dense = false}) =>
      background.withValues(alpha: dense ? SceneGlass.dense : SceneGlass.pane);
}

/// A small still picture of a theme for the picker: the whole screen in
/// miniature, as the shell draws it. Its scene behind everything, lit by
/// [light]; on the stage a little arch in its accent and the cart
/// silhouette in [cartColor]; beside it Home's widgets as see-through
/// cards over the scene. Draws in the [CartTheme] around it (the caller
/// wraps it in the pack's palette).
class ThemePreview extends StatelessWidget {
  const ThemePreview(
      {super.key, this.light, this.cartColor = const Color(0xFFF4F5F7)});
  final SceneLight? light;
  final Color cartColor;

  /// The screen it shows: 1280 x 720 with the stage on the left (its
  /// centre at 272 px).
  static const Size screen = Size(1280, 720);
  static const SceneFrame frame = SceneFrame(focusX: 272 / 1280);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ground = screen.height * frame.ground;
    const cartW = 460.0;
    const cartH = cartW / CartSilhouette.aspect;
    final glass = p.glassTile;
    Widget card(double l, double t, double w, double h) => Positioned(
          left: l,
          top: t,
          width: w,
          height: h,
          child: DecoratedBox(
              decoration: BoxDecoration(
                  color: glass,
                  borderRadius: BorderRadius.circular(CartMetrics.tileRadius))),
        );
    // The screen drawn at its real size and scaled down to cover the box
    // from the left: the stage whole, the first of Home's cards beside it.
    return ClipRect(
      child: ColoredBox(
        color: p.background,
        child: FittedBox(
          fit: BoxFit.cover,
          alignment: Alignment.centerLeft,
          child: SizedBox.fromSize(
            size: screen,
            child: Stack(children: [
              Positioned.fill(
                  child: StageBackdrop(
                      light: light, frame: frame, animate: false)),
              // Home's widgets beside the stage, the scene between them.
              card(560, 76, 604, 290),
              card(560, 386, 292, 290),
              card(872, 386, 292, 290),
              Positioned(
                left: 272 - 220,
                top: 108,
                width: 440,
                height: 560,
                child: StageArch(color: p.accent, radius: 64, stroke: 12),
              ),
              Positioned(
                left: 272 - cartW / 2,
                top: ground - cartH,
                width: cartW,
                height: cartH,
                child: CartSilhouette(body: cartColor),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
