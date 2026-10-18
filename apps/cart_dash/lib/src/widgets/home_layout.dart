import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../registry.dart';
import 'widget_spec.dart';

/// One widget the owner put on Home, at a size.
@immutable
class Placement {
  const Placement(this.widgetId, this.size);
  final String widgetId;
  final WidgetSize size;

  @override
  bool operator ==(Object other) =>
      other is Placement && other.widgetId == widgetId && other.size == size;

  @override
  int get hashCode => Object.hash(widgetId, size);

  @override
  String toString() => 'Placement($widgetId, ${size.name})';
}

/// A widget resolved for drawing: its app, its spec and the size to use.
class PlacedWidget {
  const PlacedWidget(this.app, this.spec, this.size);
  final AppEntry app;
  final WidgetSpec spec;
  final WidgetSize size;
}

/// The owner's Home: which widgets, in what order, at what size. Persisted
/// with shared_preferences (`home.v1`), separate from the app order in
/// `registry.v1`. A disabled app's widgets are hidden but keep their
/// placement; unknown ids (an app that went away) are kept but not shown.
/// A new app's widgets are not placed; they are [isNew] until the picker
/// is opened ([markSeen]).
class HomeLayout extends ChangeNotifier {
  HomeLayout._(
      this._prefs, this._registry, List<Placement> placements, Set<String> seen)
      : _placements = [...placements],
        _seen = {...seen} {
    _registry.addListener(notifyListeners);
  }

  static const key = 'home.v1';

  final SharedPreferencesAsync? _prefs;
  final AppRegistry _registry;
  List<Placement> _placements;
  final Set<String> _seen;

  /// [seen] defaults to every widget that exists now (nothing is New).
  factory HomeLayout.memory(AppRegistry registry, List<Placement> defaults,
          {Set<String>? seen}) =>
      HomeLayout._(null, registry, defaults, seen ?? _allIds(registry));

  static Future<HomeLayout> load(SharedPreferencesAsync prefs,
      AppRegistry registry, List<Placement> defaults) async {
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        final j = (jsonDecode(raw) as Map).cast<String, Object?>();
        final sizes = WidgetSize.values.asNameMap();
        final placements = <Placement>[];
        for (final r in j['placements'] as List) {
          final id = (r as Map)['widget'] as String;
          // An unknown stored size is the widget's default size (small for
          // an id that is not registered right now).
          final spec = _findIn(registry, id)?.spec;
          placements.add(Placement(
              id, sizes[r['size']] ?? spec?.defaultSize ?? WidgetSize.small));
        }
        final seen = {
          for (final s in (j['seen'] as List?) ?? const []) s as String
        };
        return HomeLayout._(prefs, registry, placements, seen);
      } on Object catch (e) {
        debugPrint('home: ignoring unreadable $key: $e');
      }
    }
    // First run: the defaults, and every widget that exists now counts as
    // seen. Saved at once so a later app's widgets show as New.
    final l = HomeLayout._(prefs, registry, defaults, _allIds(registry));
    await prefs.setString(key, jsonEncode(l._toJson()));
    return l;
  }

  static Set<String> _allIds(AppRegistry r) => {
        for (final a in r.all)
          for (final w in a.widgets) w.id
      };

  ({AppEntry app, WidgetSpec spec})? _find(String id) => _findIn(_registry, id);

  static ({AppEntry app, WidgetSpec spec})? _findIn(
      AppRegistry registry, String id) {
    for (final a in registry.all) {
      for (final w in a.widgets) {
        if (w.id == id) return (app: a, spec: w);
      }
    }
    return null;
  }

  static WidgetSize _fit(WidgetSpec s, WidgetSize want) {
    if (s.sizes.contains(want)) return want;
    if (s.sizes.contains(s.defaultSize)) return s.defaultSize;
    return s.sizes.first;
  }

  /// Every stored placement, hidden ones included.
  List<Placement> get placements => List.unmodifiable(_placements);

  /// What Home draws, in order: placements whose app is registered and
  /// enabled, at a size the widget supports.
  List<PlacedWidget> get visible => [
        for (final p in _placements)
          if (_find(p.widgetId) case final f?
              when _registry.isEnabled(f.app.id))
            PlacedWidget(f.app, f.spec, _fit(f.spec, p.size)),
      ];

  /// The picker: enabled apps' widgets that are not on Home, in app order.
  List<PlacedWidget> get available => [
        for (final a in _registry.enabled)
          for (final w in a.widgets)
            if (!isPlaced(w.id)) PlacedWidget(a, w, _fit(w, w.defaultSize)),
      ];

  bool isPlaced(String id) => _placements.any((p) => p.widgetId == id);

  bool isNew(String id) => !_seen.contains(id);

  /// The picker was opened: nothing in it is new any more.
  void markSeen() {
    final all = _allIds(_registry);
    if (_seen.containsAll(all)) return;
    _seen.addAll(all);
    _changed();
  }

  /// Adds [id] at the end, at its default size. No-op if unknown or placed.
  void add(String id) {
    final f = _find(id);
    if (f == null || isPlaced(id)) return;
    _placements.add(Placement(id, _fit(f.spec, f.spec.defaultSize)));
    _changed();
  }

  void remove(String id) {
    final before = _placements.length;
    _placements.removeWhere((p) => p.widgetId == id);
    if (_placements.length != before) _changed();
  }

  /// Ignored if the widget does not support [size].
  void resize(String id, WidgetSize size) {
    final f = _find(id);
    final i = _placements.indexWhere((p) => p.widgetId == id);
    if (f == null || i < 0) return;
    if (!f.spec.sizes.contains(size) || _placements[i].size == size) return;
    _placements[i] = Placement(id, size);
    _changed();
  }

  /// Moves [id] to position [to] among the visible widgets (clamped).
  /// Hidden placements go after the visible ones.
  void move(String id, int to) {
    final vis = [for (final w in visible) w.spec.id];
    final from = vis.indexOf(id);
    if (from < 0) return;
    final j = to.clamp(0, vis.length - 1);
    if (from == j) return;
    vis
      ..removeAt(from)
      ..insert(j, id);
    final byId = {for (final p in _placements) p.widgetId: p};
    _placements = [
      for (final v in vis) byId[v]!,
      for (final p in _placements)
        if (!vis.contains(p.widgetId)) p,
    ];
    _changed();
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p != null) p.setString(key, jsonEncode(_toJson()));
  }

  Map<String, Object?> _toJson() => {
        'placements': [
          for (final p in _placements)
            {'widget': p.widgetId, 'size': p.size.name}
        ],
        'seen': _seen.toList()..sort(),
      };

  @override
  void dispose() {
    _registry.removeListener(notifyListeners);
    super.dispose();
  }
}
