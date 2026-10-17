import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A built-in app (and later a mini app): what the shell needs to place it.
///
/// - [pane]: the full view in the content pane (parked).
/// - [glance]: what the pane shows while moving; null hides the app while
///   moving (a placeholder takes its place). A glance keeps every text at
///   24 px or more, has no scrolling, and only big targets.
/// - [homeTile]: its tile on Home (null = not on Home).
/// - [status]: a small status-bar widget shown while the app itself is not
///   on screen (e.g. Media's now-playing glyph); return null to hide it.
/// - [rail]: has an icon on the right rail (Home, Media, Apps, Settings).
class AppEntry {
  const AppEntry({
    required this.id,
    required this.label,
    required this.icon,
    required this.pane,
    this.glance,
    this.homeTile,
    this.status,
    this.rail = false,
    this.locked = false,
  });

  /// Stable id, e.g. `builtin.media`.
  final String id;
  final String label;
  final IconData icon;
  final WidgetBuilder pane;
  final WidgetBuilder? glance;
  final HomeTile? homeTile;
  final Widget? Function(BuildContext context)? status;
  final bool rail;

  /// Cannot be disabled (Home, Apps and Settings, so the owner can't lock
  /// themselves out; Settings is also always on the rail).
  final bool locked;

  /// Spec 5.3 / 7.1: shown (as its glance) while moving.
  bool get showWhileMoving => glance != null;
}

/// An app's tile on Home. [wide] spans both columns. [builder] replaces
/// the default tile body (icon + label + [subtitle]).
class HomeTile {
  const HomeTile({this.wide = false, this.subtitle, this.builder});
  final bool wide;
  final String? Function(BuildContext context)? subtitle;
  final WidgetBuilder? builder;
}

/// Enabled flags and order for every registered app, persisted with
/// shared_preferences (`registry.v1`). Unknown ids in storage are kept
/// (a mini app may come back) but not shown.
class AppRegistry extends ChangeNotifier {
  AppRegistry._(this._prefs, List<AppEntry> apps)
      : _apps = {for (final a in apps) a.id: a},
        _order = [for (final a in apps) a.id];

  static const key = 'registry.v1';

  final SharedPreferencesAsync? _prefs;
  final Map<String, AppEntry> _apps;
  List<String> _order;
  final Set<String> _disabled = {};

  factory AppRegistry.memory(List<AppEntry> apps) => AppRegistry._(null, apps);

  static Future<AppRegistry> load(
      SharedPreferencesAsync prefs, List<AppEntry> apps) async {
    final r = AppRegistry._(prefs, apps);
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        r._fromJson(jsonDecode(raw) as List);
      } on Object catch (e) {
        debugPrint('registry: ignoring unreadable $key: $e');
      }
    }
    return r;
  }

  /// Every registered app in order, enabled or not.
  List<AppEntry> get all => [
        for (final id in _order)
          if (_apps[id] case final a?) a
      ];

  /// What Home, the rail and Apps show.
  List<AppEntry> get enabled => [
        for (final a in all)
          if (isEnabled(a.id)) a
      ];

  AppEntry? operator [](String id) => _apps[id];

  bool isEnabled(String id) =>
      (_apps[id]?.locked ?? false) || !_disabled.contains(id);

  void setEnabled(String id, bool on) {
    final a = _apps[id];
    if (a == null || a.locked) return;
    on ? _disabled.remove(id) : _disabled.add(id);
    _changed();
  }

  /// Moves [id] by [delta] places among the registered apps.
  void move(String id, int delta) {
    final ids = [for (final a in all) a.id];
    final i = ids.indexOf(id);
    if (i < 0) return;
    final j = (i + delta).clamp(0, ids.length - 1);
    if (i == j) return;
    ids.removeAt(i);
    ids.insert(j, id);
    final unknown = _order.where((x) => !_apps.containsKey(x));
    _order = [...ids, ...unknown];
    _changed();
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p != null) p.setString(key, jsonEncode(_toJson()));
  }

  List<Map<String, Object?>> _toJson() => [
        for (var i = 0; i < _order.length; i++)
          {
            'id': _order[i],
            'enabled': !_disabled.contains(_order[i]),
            'order': i
          },
      ];

  void _fromJson(List rows) {
    final stored = [
      for (final r in rows) (r as Map).cast<String, Object?>(),
    ]..sort((a, b) => (a['order'] as int).compareTo(b['order'] as int));
    final ids = [for (final r in stored) r['id'] as String];
    // New built-ins (not in storage yet) go after the stored ones.
    _order = [...ids, ..._order.where((id) => !ids.contains(id))];
    _disabled
      ..clear()
      ..addAll([
        for (final r in stored)
          if (r['enabled'] == false) r['id'] as String
      ]);
  }
}
