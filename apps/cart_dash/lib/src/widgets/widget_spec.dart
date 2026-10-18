import 'package:flutter/widgets.dart';

/// How much of a Home row a widget takes: half (small) or all of it (wide).
enum WidgetSize { small, wide }

/// A live glance an app offers for Home. It shows data (never just an icon
/// and a label) and tapping it opens its app. See
/// docs/specs/2026-10-17-home-widgets-design.md.
class WidgetSpec {
  const WidgetSpec({
    required this.id,
    required this.title,
    required this.builder,
    this.sizes = const {WidgetSize.small},
    this.defaultSize = WidgetSize.small,
  });

  /// Stable id, persisted in `home.v1`, e.g. `builtin.trip.summary`.
  final String id;

  /// Shown in the Add widget picker.
  final String title;
  final Set<WidgetSize> sizes;
  final WidgetSize defaultSize;
  final Widget Function(BuildContext context, WidgetSize size) builder;
}
