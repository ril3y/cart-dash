/// Which edge of the screen the driver info sits on (Settings › Display ›
/// "Driver info side"): the car stage on Home, the compact cluster beside
/// a focused app, and the gear and telltales in the status bar. The pane
/// takes the rest; the icon rail stays at the far right either way (see
/// ShellScaffold).
///
/// Only [left] and [right] exist today. The layout code switches on the
/// side exhaustively (no `if (left) ... else ...`), so adding `top` or
/// `bottom` later is a compile error at every place that has to decide
/// how to arrange it, not a silent fall-through.
enum InfoSide {
  left('Left'),
  right('Right');

  const InfoSide(this.label);

  /// The Settings label.
  final String label;

  /// A saved or profile value: unknown or missing is [left], the layout
  /// every build before this one had.
  static InfoSide parse(Object? s) =>
      InfoSide.values
          .asNameMap()[s is String ? s.trim().toLowerCase() : null] ??
      InfoSide.left;
}
