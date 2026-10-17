import 'package:flutter/material.dart';

/// Colour tokens. "Tesla-like, not Tesla": charcoal surfaces at night, a
/// high-contrast light theme for sun in an open cart, one cool accent,
/// green for charge/regen, amber for derate/alarms, red only for faults.
@immutable
class CartPalette {
  const CartPalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceHigh,
    required this.line,
    required this.text,
    required this.textDim,
    required this.textFaint,
    required this.accent,
    required this.charge,
    required this.warn,
    required this.fault,
  });

  final Brightness brightness;

  /// Page background (#0E0F11 at night).
  final Color background;

  /// Panels, one step lighter (#16181B at night).
  final Color surface;
  final Color surfaceHigh;
  final Color line;
  final Color text;
  final Color textDim;

  /// Also used for stale values.
  final Color textFaint;

  /// The one cool accent.
  final Color accent;

  /// Charging and regen.
  final Color charge;

  /// Derate, limits, alarms.
  final Color warn;

  /// Faults only.
  final Color fault;

  /// The art stage behind cart renders: always charcoal, in both themes,
  /// because the renders are lit on a dark studio backdrop.
  static const Color stage = Color(0xFF0E0F11);
  static const Color stageHigh = Color(0xFF16181B);

  bool get isNight => brightness == Brightness.dark;

  static const night = CartPalette(
    brightness: Brightness.dark,
    background: Color(0xFF0E0F11),
    surface: Color(0xFF16181B),
    surfaceHigh: Color(0xFF1F2226),
    line: Color(0xFF2B2F35),
    text: Color(0xFFF2F4F7),
    textDim: Color(0xFFA3AAB4),
    textFaint: Color(0xFF5E656F),
    accent: Color(0xFF5CB8FF),
    charge: Color(0xFF3DD68C),
    warn: Color(0xFFFFB547),
    fault: Color(0xFFFF5A5F),
  );

  static const day = CartPalette(
    brightness: Brightness.light,
    background: Color(0xFFEDEEF1),
    surface: Color(0xFFFFFFFF),
    surfaceHigh: Color(0xFFE3E6EA),
    line: Color(0xFFCDD2D8),
    text: Color(0xFF0E0F11),
    textDim: Color(0xFF454B54),
    textFaint: Color(0xFF8D949E),
    accent: Color(0xFF0A72CC),
    charge: Color(0xFF0E9A55),
    warn: Color(0xFFB86E00),
    fault: Color(0xFFD12A30),
  );
}

/// Inter with tabular figures. Sizes are logical pixels at ratio 1.0.
@immutable
class CartType {
  const CartType(this.p);
  final CartPalette p;

  static const String family = 'Inter';
  static const String displayFamily = 'InterDisplay';
  static const String package = 'cart_ui';
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  TextStyle _t(double size, FontWeight w, Color c,
          {String f = family, double? height, double? spacing}) =>
      TextStyle(
        fontFamily: f,
        package: package,
        fontSize: size,
        fontWeight: w,
        color: c,
        height: height,
        letterSpacing: spacing,
        fontFeatures: tabular,
      );

  /// Drive speed digits.
  TextStyle get speed => _t(168, FontWeight.w300, p.text,
      f: displayFamily, height: 1.0, spacing: -4);

  /// CarCard speed digits (spec 6.3: >= 120 px).
  TextStyle get cardSpeed => _t(120, FontWeight.w300, p.text,
      f: displayFamily, height: 1.0, spacing: -3);
  TextStyle get numberXL =>
      _t(72, FontWeight.w300, p.text, f: displayFamily, height: 1.0);
  TextStyle get numberL =>
      _t(48, FontWeight.w500, p.text, f: displayFamily, height: 1.05);
  TextStyle get numberM => _t(32, FontWeight.w500, p.text, height: 1.1);
  TextStyle get title => _t(28, FontWeight.w600, p.text, height: 1.2);
  TextStyle get body => _t(24, FontWeight.w400, p.text, height: 1.25);
  TextStyle get label => _t(24, FontWeight.w500, p.textDim, height: 1.2);

  /// Off the Drive screen only (Drive keeps text >= 24 px).
  TextStyle get small => _t(20, FontWeight.w400, p.textDim, height: 1.3);
  TextStyle get caption => _t(18, FontWeight.w500, p.textDim, height: 1.3);
}

/// Palette + type for a subtree.
class CartTheme extends InheritedWidget {
  CartTheme({super.key, required this.palette, required super.child})
      : type = CartType(palette);

  final CartPalette palette;
  final CartType type;

  static CartTheme of(BuildContext context) {
    final t = context.dependOnInheritedWidgetOfExactType<CartTheme>();
    assert(t != null, 'no CartTheme above this widget');
    return t!;
  }

  @override
  bool updateShouldNotify(CartTheme old) => old.palette != palette;
}

extension CartThemeX on BuildContext {
  CartPalette get palette => CartTheme.of(this).palette;
  CartType get type => CartTheme.of(this).type;
}

/// Material theme matching [p] (for switches, dialogs, pickers).
ThemeData cartMaterialTheme(CartPalette p) {
  final scheme = ColorScheme.fromSeed(
    seedColor: p.accent,
    brightness: p.brightness,
  ).copyWith(
    primary: p.accent,
    surface: p.surface,
    onSurface: p.text,
    error: p.fault,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.background,
    fontFamily: 'packages/${CartType.package}/${CartType.family}',
    dividerColor: p.line,
    splashFactory: NoSplash.splashFactory,
  );
}
