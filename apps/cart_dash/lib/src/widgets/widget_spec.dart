import 'package:flutter/widgets.dart';

/// Home's grid, per page: two columns by three rows. A cell is about 248 px
/// wide and 165-190 px tall in the 512 px pane, the smallest that still
/// holds a glance (label, a 48 px figure, two lines) and a 64 px control. See
/// docs/specs/2026-10-26-home-grid-pages.md.
const int kHomeCols = 2;
const int kHomeRows = 3;

/// How many grid cells a widget covers: [cols] x [rows].
@immutable
class GridSpan {
  const GridSpan(this.cols, this.rows);
  final int cols;
  final int rows;

  /// One cell.
  static const small = GridSpan(1, 1);

  /// A whole row.
  static const wide = GridSpan(2, 1);

  /// One column, two rows.
  static const tall = GridSpan(1, 2);

  /// Two rows of the full width: two thirds of a page.
  static const large = GridSpan(2, 2);

  /// The whole page.
  static const full = GridSpan(kHomeCols, kHomeRows);

  /// More than one cell: room for a widget's extra figures.
  bool get detailed => cols > 1 || rows > 1;

  @override
  bool operator ==(Object other) =>
      other is GridSpan && other.cols == cols && other.rows == rows;

  @override
  int get hashCode => Object.hash(cols, rows);

  @override
  String toString() => '${cols}x$rows';
}

/// A live glance an app offers for Home. It shows data (never just an icon
/// and a label) and tapping it opens its app. See
/// docs/specs/2026-10-17-home-widgets-design.md.
class WidgetSpec {
  const WidgetSpec({
    required this.id,
    required this.title,
    required this.builder,
    this.spans = const [GridSpan.small],
    this.defaultSpan = GridSpan.small,
  });

  /// Stable id, persisted in `home.v2`, e.g. `builtin.trip.summary`.
  final String id;

  /// Shown in the Add widget picker.
  final String title;

  /// The spans the owner can resize it to (a list: a const set cannot hold
  /// a class with its own ==).
  final List<GridSpan> spans;
  final GridSpan defaultSpan;

  /// Draws the widget at [span]; a bigger span may show more.
  final Widget Function(BuildContext context, GridSpan span) builder;
}
