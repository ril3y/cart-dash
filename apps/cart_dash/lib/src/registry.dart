import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One app the shell can show: a built-in now, a mini app later (M6, same
/// registry shape: id, enabled, order).
class AppEntry {
  const AppEntry({
    required this.id,
    required this.label,
    required this.icon,
    required this.builder,
    this.locked = false,
    this.showWhileMoving = true,
  });

  /// Stable id, e.g. `builtin.drive`.
  final String id;
  final String label;
  final IconData icon;
  final WidgetBuilder builder;

  /// Cannot be disabled (Apps and Settings, so the owner can't lock
  /// themselves out).
  final bool locked;

  /// Spec 5.3 / 7.1: apps not marked safe are replaced by a placeholder
  /// above 2 mph (either direction). Only apps whose moving view keeps all
  /// text >= 24 px with no scrolling may set this (Drive, and Charging with
  /// its glance view); Battery, Faults, Apps and Settings do not.
  final bool showWhileMoving;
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

  /// What the dock shows.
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
