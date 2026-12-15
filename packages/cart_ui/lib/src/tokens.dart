import 'package:flutter/material.dart';

import 'theme_pack.dart';

/// Colour tokens. Light first (the Atlas look: light grey, near-black ink,
/// one blue accent); night is the same layout on charcoal. Green only for
/// charging and regen, amber/red only for real warnings and faults.
@immutable
class CartPalette {
  const CartPalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceHigh,
    required this.line,
    required this.grid,
    required this.text,
    required this.textDim,
    required this.textFaint,
    required this.accent,
    required this.charge,
    required this.warn,
    required this.fault,
    required this.archFill,
    required this.shadow,
    this.sun = const Color(0xFFF6B73C),
    this.moon = const Color(0xFFECE8DC),
    this.glow = 0,
  });

  final Brightness brightness;

  /// Page background: the car stage, the panes and the bars share it.
  final Color background;

  /// Soft tiles and buttons (tappable things only).
  final Color surface;

  /// A pressed or selected tile.
  final Color surfaceHigh;

  /// Hairlines: rail separator, list dividers, slider tracks.
  final Color line;

  /// The wireframe ground grid under the cart.
  final Color grid;

  final Color text;
  final Color textDim;

  /// Also used for stale values.
  final Color textFaint;

  /// The one accent (Atlas blue): the arch, active rail icon, sliders.
  final Color accent;

  /// Charging and regen.
  final Color charge;

  /// Real warnings and alarms.
  final Color warn;

  /// Faults only.
  final Color fault;

  /// The soft glow inside the arch (fades downward).
  final Color archFill;

  /// Tile and car contact shadows.
  final Color shadow;

  /// The sun dot and its path (sun arc, scenes): a soft gold, kept clear of
  /// [warn] so the sun never reads as a warning.
  final Color sun;

  /// The lit part of the moon.
  final Color moon;

  /// Neon glow on the still hero figures (the charge % on the arch, big
  /// pane numbers), 0 (none, the default) to 1. A theme's effect, not a
  /// colour: it costs a blurred text shadow, so only a few large figures
  /// that rarely change carry it.
  final double glow;

  bool get isNight => brightness == Brightness.dark;

  /// The glow under a hero figure drawn in [c]: none when [glow] is 0.
  List<Shadow>? glowFor(Color c) => glow <= 0
      ? null
      : [
          Shadow(color: c.withValues(alpha: .55 * glow), blurRadius: 18),
          Shadow(color: accent.withValues(alpha: .45 * glow), blurRadius: 36),
        ];

  static const day = CartPalette(
    brightness: Brightness.light,
    background: Color(0xFFECECEC),
    surface: Color(0xFFE2E2E3),
    surfaceHigh: Color(0xFFD6D7D9),
    line: Color(0xFFD2D3D5),
    grid: Color(0xFF8E9196),
    text: Color(0xFF111214),
    textDim: Color(0xFF5F6368),
    textFaint: Color(0xFF9A9DA2),
    accent: Color(0xFF4BB3E6),
    charge: Color(0xFF23A061),
    warn: Color(0xFFC36F12),
    fault: Color(0xFFD23C3C),
    archFill: Color(0xFFFFFFFF),
    shadow: Color(0xFF000000),
  );

  static const night = CartPalette(
    brightness: Brightness.dark,
    background: Color(0xFF111315),
    surface: Color(0xFF1C1F22),
    surfaceHigh: Color(0xFF272B2F),
    line: Color(0xFF2C3035),
    grid: Color(0xFF6C737C),
    text: Color(0xFFF1F2F4),
    textDim: Color(0xFFA0A6AE),
    textFaint: Color(0xFF636A73),
    accent: Color(0xFF4BB3E6),
    charge: Color(0xFF3DD68C),
    warn: Color(0xFFF2A93B),
    fault: Color(0xFFFF5C5F),
    archFill: Color(0xFF4BB3E6),
    shadow: Color(0xFF000000),
  );
}

/// Montserrat, tabular lining figures. Sizes are logical pixels at ratio
/// 1.0. Everything that can be on screen while moving uses 24 px or more
/// ([speed], [numberXL], [numberL], [numberM], [title], [label], [unit]);
/// [body], [small] and [caption] are for parked-only panes.
@immutable
class CartType {
  const CartType(this.p);
  final CartPalette p;

  static const String family = 'Montserrat';
  static const String package = 'cart_ui';
  static const List<FontFeature> tabular = [
    FontFeature.tabularFigures(),
    FontFeature.liningFigures(),
  ];

  TextStyle _t(double size, FontWeight w, Color c,
          {double? height, double? spacing}) =>
      TextStyle(
        fontFamily: family,
        package: package,
        fontSize: size,
        fontWeight: w,
        color: c,
        height: height,
        letterSpacing: spacing,
        fontFeatures: tabular,
      );

  /// The speed inside the arch (~130 px). It does not glow: it changes
  /// several times a second, and a blurred shadow on it is unmeasured on
  /// the head unit. Still hero figures add [CartPalette.glowFor].
  TextStyle get speed =>
      _t(132, FontWeight.w800, p.text, height: 1.0, spacing: -3);

  /// Big pane numbers (battery grade). Glows when the theme does.
  TextStyle get numberXL => _t(64, FontWeight.w700, p.text, height: 1.0)
      .copyWith(shadows: p.glowFor(p.text));

  /// The SOC on the arch, stage readouts.
  TextStyle get numberL => _t(28, FontWeight.w700, p.text, height: 1.1);
  TextStyle get numberM => _t(24, FontWeight.w600, p.text, height: 1.15);

  /// Pane titles.
  TextStyle get title => _t(28, FontWeight.w700, p.text, height: 1.15);

  /// The smallest moving-safe text (24 px).
  TextStyle get label => _t(24, FontWeight.w500, p.textDim, height: 1.2);

  /// "MPH", "%": letter-spaced units.
  TextStyle get unit =>
      _t(24, FontWeight.w600, p.textDim, height: 1.1, spacing: 2.5);

  /// Parked-only panes.
  TextStyle get body => _t(21, FontWeight.w500, p.text, height: 1.3);
  TextStyle get small => _t(18, FontWeight.w500, p.textDim, height: 1.35);
  TextStyle get caption => _t(16, FontWeight.w500, p.textDim, height: 1.35);
}

/// Shared radii and sizes.
abstract final class CartMetrics {
  /// Soft tiles (home tiles, buttons, list tiles).
  static const double tileRadius = 20;

  /// Minimum touch target.
  static const double touch = 64;
}

/// Palette + type (and the theme pack they came from) for a subtree.
class CartTheme extends InheritedWidget {
  CartTheme(
      {super.key,
      required this.palette,
      this.pack = ThemePack.classic,
      required super.child})
      : type = CartType(palette);

  final CartPalette palette;
  final CartType type;

  /// The owner's theme: its stage scene ([palette] is already its day or
  /// night palette).
  final ThemePack pack;

  static CartTheme of(BuildContext context) {
    final t = context.dependOnInheritedWidgetOfExactType<CartTheme>();
    assert(t != null, 'no CartTheme above this widget');
    return t!;
  }

  @override
  bool updateShouldNotify(CartTheme old) =>
      old.palette != palette || old.pack != pack;
}

extension CartThemeX on BuildContext {
  CartPalette get palette => CartTheme.of(this).palette;
  CartType get type => CartTheme.of(this).type;
  ThemePack get themePack => CartTheme.of(this).pack;
}

/// Material theme matching [p] (for switches, dialogs, pickers).
ThemeData cartMaterialTheme(CartPalette p) {
  final scheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: p.brightness,
  ).copyWith(
    primary: p.accent,
    onPrimary: Colors.white,
    surface: p.background,
    onSurface: p.text,
    surfaceContainerHighest: p.surface,
    secondaryContainer: p.surfaceHigh,
    onSecondaryContainer: p.text,
    outline: p.line,
    outlineVariant: p.line,
    error: p.fault,
  );
  const font = TextStyle(
      fontFamily: CartType.family,
      package: CartType.package,
      fontSize: 17,
      fontWeight: FontWeight.w600);
  return ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.background,
    fontFamily: 'packages/${CartType.package}/${CartType.family}',
    dividerColor: p.line,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    dialogTheme: DialogThemeData(
      backgroundColor: p.background,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(CartMetrics.tileRadius)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
          minimumSize: const Size(CartMetrics.touch, CartMetrics.touch)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.white : p.textFaint),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? p.accent : p.surfaceHigh),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: p.accent,
      inactiveTrackColor: p.line,
      thumbColor: p.accent,
      overlayShape: SliderComponentShape.noOverlay,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        // Segments take padding and density from here, not min/fixed size:
        // 22 px top and bottom around 17 px text gives a 64 px target.
        padding: WidgetStateProperty.all(
            const EdgeInsets.symmetric(horizontal: 12, vertical: 22)),
        side: WidgetStateProperty.all(BorderSide(color: p.line)),
        backgroundColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? p.surfaceHigh : p.background),
        foregroundColor: WidgetStateProperty.all(p.text),
        textStyle: WidgetStateProperty.all(font),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(CartMetrics.touch, CartMetrics.touch),
        backgroundColor: p.surface,
        foregroundColor: p.text,
        disabledBackgroundColor: p.surface.withValues(alpha: .5),
        textStyle: font,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CartMetrics.tileRadius)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(CartMetrics.touch, CartMetrics.touch),
        foregroundColor: p.text,
        textStyle: font,
      ),
    ),
  );
}
