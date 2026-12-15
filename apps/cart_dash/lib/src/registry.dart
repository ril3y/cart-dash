import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'shell/top_bar_stats.dart';
import 'widgets/widget_spec.dart';

/// A built-in app (and later a mini app): what the shell needs to place it.
///
/// - [pane]: the view in the content pane (the same parked or moving).
/// - [widgets]: the live glances it offers for Home (the owner places them).
/// - [status]: a small status-bar widget shown while the app itself is not
///   on screen (e.g. Media's now-playing glyph); return null to hide it.
///   The bar makes it a tap target that opens the app.
/// - [topBarStats]: live figures the owner can pin to the status bar
///   (Settings › Display › Top bar); a tap on one opens the app.
/// - [rail]: has an icon on the right rail (Home, Media, Apps, Settings);
///   [railWhen], when set, keeps it off the rail until it returns true
///   (Messages: once a relay box is bound), and [badge] draws over the icon
///   (Messages' unread count).
/// - [focus]: opens full width (the focus layout): the car stage gives way
///   to the driving HUD while the app is open. The owner can flip it per
///   app (Apps › Edit); this is the default.
class AppEntry {
  const AppEntry({
    required this.id,
    required this.label,
    required this.icon,
    required this.pane,
    this.widgets = const [],
    this.status,
    this.topBarStats = const [],
    this.rail = false,
    this.railWhen,
    this.badge,
    this.focus = false,
    this.fullScreen = false,
    this.locked = false,
  });

  /// Stable id, e.g. `builtin.media`.
  final String id;
  final String label;
  final IconData icon;
  final WidgetBuilder pane;
  final List<WidgetSpec> widgets;
  final Widget? Function(BuildContext context)? status;
  final List<TopBarStat> topBarStats;
  final bool rail;

  /// On the rail only while this says so (Lighting and Messages: once a
  /// relay box is bound); null = always, when [rail] is set.
  final bool Function(BuildContext context)? railWhen;

  /// A badge over the rail icon (Messages: the unread count); null = none.
  final Widget? Function(BuildContext context)? badge;
  final bool focus;

  /// Takes the whole screen while the cart is stopped: no top bar, rail,
  /// stage or driving HUD, only the pane and a Home button (Charging: you
  /// aren't driving while it charges). Moving falls back to the focus
  /// layout, HUD and all.
  final bool fullScreen;

  /// Cannot be disabled (Home, Apps and Settings, so the owner can't lock
  /// themselves out; Settings is also always on the rail).
  final bool locked;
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

  /// The owner's focus choices that differ from the app's default.
  final Map<String, bool> _focus = {};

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

  /// Whether [id] opens in the focus layout: the owner's choice, else the
  /// app's own default ([AppEntry.focus]). Home never does.
  bool wantsFocus(String id) {
    final a = _apps[id];
    if (a == null || id == 'builtin.home') return false;
    return _focus[id] ?? a.focus;
  }

  /// [AppEntry.fullScreen] for [id] (false for unknown ids).
  bool wantsFullScreen(String id) => _apps[id]?.fullScreen ?? false;

  void setFocus(String id, bool on) {
    final a = _apps[id];
    if (a == null || id == 'builtin.home') return;
    on == a.focus ? _focus.remove(id) : _focus[id] = on;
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
    _setOrder(ids);
  }

  /// Swaps adjacent visible entries while preserving hidden apps' slots.
  void swap(String first, String second) {
    final ids = [for (final a in all) a.id];
    final i = ids.indexOf(first), j = ids.indexOf(second);
    if (i < 0 || j < 0 || i == j) return;
    ids[i] = second;
    ids[j] = first;
    _setOrder(ids);
  }

  void _setOrder(List<String> ids) {
    final unknown = _order.where((x) => !_apps.containsKey(x));
    _order = [...ids, ...unknown];
    _changed();
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p != null) unawaited(p.setString(key, jsonEncode(_toJson())));
  }

  List<Map<String, Object?>> _toJson() => [
        for (var i = 0; i < _order.length; i++)
          {
            'id': _order[i],
            'enabled': !_disabled.contains(_order[i]),
            'order': i,
            if (_focus[_order[i]] case final f?) 'focus': f,
          },
      ];

  void _fromJson(List<Object?> rows) {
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
    _focus
      ..clear()
      ..addAll({
        for (final r in stored)
          if (r['focus'] case final bool f) r['id'] as String: f
      });
  }
}
