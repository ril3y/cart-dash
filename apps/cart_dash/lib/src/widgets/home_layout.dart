import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../registry.dart';
import 'widget_spec.dart';

/// One widget the owner put on Home: its page, its top-left cell and how
/// many cells it covers.
@immutable
class Placement {
  const Placement(this.widgetId,
      {this.page = 0, this.col = 0, this.row = 0, this.span = GridSpan.small});
  final String widgetId;
  final int page;
  final int col;
  final int row;
  final GridSpan span;

  Placement copyWith({int? page, int? col, int? row, GridSpan? span}) =>
      Placement(widgetId,
          page: page ?? this.page,
          col: col ?? this.col,
          row: row ?? this.row,
          span: span ?? this.span);

  /// True if both are on the same page and share a cell.
  bool overlaps(Placement o) =>
      page == o.page &&
      col < o.col + o.span.cols &&
      o.col < col + span.cols &&
      row < o.row + o.span.rows &&
      o.row < row + span.rows;

  @override
  bool operator ==(Object other) =>
      other is Placement &&
      other.widgetId == widgetId &&
      other.page == page &&
      other.col == col &&
      other.row == row &&
      other.span == span;

  @override
  int get hashCode => Object.hash(widgetId, page, col, row, span);

  @override
  String toString() => 'Placement($widgetId, p$page $col,$row $span)';
}

/// A widget resolved for drawing: its app, its spec and where it sits.
class PlacedWidget {
  const PlacedWidget(this.app, this.spec, this.placement);
  final AppEntry app;
  final WidgetSpec spec;
  final Placement placement;

  GridSpan get span => placement.span;
}

/// A page of Home as drawn: its stored [index] and its widgets in reading
/// order.
class HomePage {
  const HomePage(this.index, this.widgets);
  final int index;
  final List<PlacedWidget> widgets;
}

/// The owner's Home: which widgets, on which page, in which cells. Persisted
/// with shared_preferences (`home.v2`; an old `home.v1` list is migrated on
/// first load and left as it was), separate from the app order in
/// `registry.v1`.
///
/// Visible widgets never overlap: a widget that is moved, resized or added
/// keeps the cells it asked for, and any widget it lands on moves to the
/// next free cell (the same page first, then the pages after it, then a new
/// page). Pages with nothing on them close up. A disabled app's widgets are
/// hidden, take no room and keep their placement; when the app comes back
/// they return to their cells, or the next free cell if those were taken.
/// Unknown ids (an app that went away) are kept but not shown. A new app's
/// widgets are not placed; they are [isNew] until the picker is opened
/// ([markSeen]).
class HomeLayout extends ChangeNotifier {
  HomeLayout._(
      this._prefs, this._registry, List<Placement> placements, Set<String> seen)
      : _placements = [...placements],
        _seen = {...seen} {
    _settle();
    _registry.addListener(_registryChanged);
  }

  static const key = 'home.v2';

  /// The two-size list Home used before pages (read once, to migrate).
  static const legacyKey = 'home.v1';

  final SharedPreferencesAsync? _prefs;
  final AppRegistry _registry;
  List<Placement> _placements;
  final Set<String> _seen;
  // An unreadable owner's document survives passive changes to the fallback.
  bool _autoSave = true;

  /// Ids drawn at the last settle: they keep their cells over ones that
  /// just came back.
  Set<String> _shown = {};

  /// [seen] defaults to every widget that exists now (nothing is New).
  factory HomeLayout.memory(AppRegistry registry, List<Placement> defaults,
          {Set<String>? seen}) =>
      HomeLayout._(null, registry, defaults, seen ?? _allIds(registry));

  static Future<HomeLayout> load(SharedPreferencesAsync prefs,
      AppRegistry registry, List<Placement> defaults) async {
    final current = await prefs.getString(key);
    final raw = current ?? await prefs.getString(legacyKey);
    if (raw == null) {
      final first = HomeLayout._(prefs, registry, defaults, _allIds(registry));
      await first._save();
      return first;
    }

    HomeLayout fallback() =>
        HomeLayout._(prefs, registry, defaults, _allIds(registry))
          .._autoSave = false;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return fallback();
    }
    if (decoded is! Map || decoded['placements'] is! List) {
      return fallback();
    }
    final stored = decoded['placements'] as List;
    final ids = <String>{};
    final rows = [
      for (final row in stored)
        if (row case {'widget': final String id}
            when id.trim().isNotEmpty && ids.add(id))
          row,
    ];
    if (rows.isEmpty && stored.isNotEmpty) {
      return fallback();
    }
    int n(Object? v, int d) => v is int ? v : d;
    final placements = current == null
        ? migrate([
            for (final r in rows)
              (
                id: r['widget'] as String,
                size: r['size'] is String ? r['size'] as String : null
              )
          ], registry)
        : [
            for (final r in rows)
              Placement(r['widget'] as String,
                  page: max(0, n(r['page'], 0)),
                  col: n(r['col'], 0),
                  row: n(r['row'], 0),
                  span: GridSpan(n(r['cols'], 1).clamp(1, kHomeCols),
                      n(r['rows'], 1).clamp(1, kHomeRows))),
          ];
    final seen = decoded['seen'];
    final layout = HomeLayout._(prefs, registry, placements,
        seen is List ? seen.whereType<String>().toSet() : {});
    if (current != jsonEncode(layout._toJson())) await layout._save();
    return layout;
  }

  /// `home.v1` was an ordered list of `{widget, size: small|wide}` drawn two
  /// to a row (a wide one alone, closing a half-filled row), three rows a
  /// page. The same widgets land on the same pages and cells: small is 1x1,
  /// wide 2x1, an unknown size the widget's default. Hidden ones (a
  /// disabled app, an unknown id) took no room then, so they follow the
  /// visible ones.
  static List<Placement> migrate(
      List<({String id, String? size})> old, AppRegistry registry) {
    bool shown(String id) {
      final f = _findIn(registry, id);
      return f != null && registry.isEnabled(f.app.id);
    }

    final ordered = [
      ...old.where((e) => shown(e.id)),
      ...old.where((e) => !shown(e.id)),
    ];
    var page = 0, row = 0, col = 0;
    void nextRow() {
      col = 0;
      if (++row == kHomeRows) {
        row = 0;
        page++;
      }
    }

    final out = <Placement>[];
    for (final e in ordered) {
      final spec = _findIn(registry, e.id)?.spec;
      var span = switch (e.size) {
        'small' => GridSpan.small,
        'wide' => GridSpan.wide,
        _ => spec?.defaultSpan ?? GridSpan.small,
      };
      if (spec != null && !spec.spans.contains(span)) span = spec.defaultSpan;
      if (span.cols == kHomeCols) {
        if (col != 0) nextRow();
        out.add(Placement(e.id, page: page, row: row, span: GridSpan.wide));
        nextRow();
      } else {
        out.add(Placement(e.id, page: page, row: row, col: col));
        if (++col == kHomeCols) nextRow();
      }
      // The span may differ from the 1-row slot it was packed in (a
      // default that is taller); store the real one and let the settle
      // move what it then covers.
      out.last = out.last.copyWith(span: span);
    }
    return out;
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

  static GridSpan _fit(WidgetSpec s, GridSpan want) {
    if (s.spans.contains(want)) return want;
    if (s.spans.contains(s.defaultSpan)) return s.defaultSpan;
    return s.spans.first;
  }

  /// [p] moved inside the grid, keeping its page and span.
  static Placement _clamp(Placement p) => p.copyWith(
      col: p.col.clamp(0, kHomeCols - p.span.cols),
      row: p.row.clamp(0, kHomeRows - p.span.rows));

  /// [p] at the first cell (reading order) where it overlaps nothing in
  /// [among], on its own page or a later one; a new page after the last if
  /// none has room.
  static Placement _free(Placement p, List<Placement> among) {
    final last = among.fold(p.page, (m, o) => max(m, o.page));
    for (var pg = p.page; pg <= last; pg++) {
      final q = _freeOn(p.copyWith(page: pg), among);
      if (q != null) return q;
    }
    return p.copyWith(page: last + 1, col: 0, row: 0);
  }

  /// [p] at the first free cell of its own page, or null if it is full.
  static Placement? _freeOn(Placement p, List<Placement> among) {
    for (var r = 0; r + p.span.rows <= kHomeRows; r++) {
      for (var c = 0; c + p.span.cols <= kHomeCols; c++) {
        final q = p.copyWith(col: c, row: r);
        if (!among.any(q.overlaps)) return q;
      }
    }
    return null;
  }

  static int _reading(Placement a, Placement b) => a.page != b.page
      ? a.page - b.page
      : a.row != b.row
          ? a.row - b.row
          : a.col - b.col;

  bool _isShown(Placement p) {
    final f = _find(p.widgetId);
    return f != null && _registry.isEnabled(f.app.id);
  }

  /// Indexes into [_placements] of the widgets Home draws.
  List<int> get _shownIndexes => [
        for (final (i, p) in _placements.indexed)
          if (_isShown(p)) i
      ];

  /// Every stored placement, hidden ones included.
  List<Placement> get placements => List.unmodifiable(_placements);

  /// What Home draws, in page and reading order: placements whose app is
  /// registered and enabled.
  List<PlacedWidget> get visible {
    final out = [
      for (final p in _placements)
        if (_find(p.widgetId) case final f? when _registry.isEnabled(f.app.id))
          PlacedWidget(f.app, f.spec, p),
    ];
    out.sort((a, b) => _reading(a.placement, b.placement));
    return out;
  }

  /// The pages Home draws: those with a visible widget, in order.
  List<HomePage> get pages {
    final out = <HomePage>[];
    for (final w in visible) {
      if (out.isEmpty || out.last.index != w.placement.page) {
        out.add(HomePage(w.placement.page, []));
      }
      out.last.widgets.add(w);
    }
    return out;
  }

  /// The index a page added after every other one gets.
  int get newPage => _placements.fold(-1, (m, p) => max(m, p.page)) + 1;

  /// The picker: enabled apps' widgets that are not on Home, in app order.
  List<PlacedWidget> get available => [
        for (final a in _registry.enabled)
          for (final w in a.widgets)
            if (!isPlaced(w.id))
              PlacedWidget(a, w, Placement(w.id, span: _fit(w, w.defaultSpan))),
      ];

  bool isPlaced(String id) => _placements.any((p) => p.widgetId == id);

  bool isNew(String id) => !_seen.contains(id);

  /// The picker was opened: nothing in it is new any more.
  void markSeen() {
    final all = _allIds(_registry);
    if (_seen.containsAll(all)) return;
    _seen.addAll(all);
    notifyListeners();
    if (_autoSave) unawaited(_save());
  }

  /// Adds [id] at its default span in the first free cell of [page] (the
  /// last page if null). If that page is full it gets a new page of its own
  /// right after. No-op if unknown or placed.
  void add(String id, {int? page}) {
    final f = _find(id);
    if (f == null || isPlaced(id)) return;
    final shown = [for (final i in _shownIndexes) _placements[i]];
    final pg = (page ?? shown.fold<int>(0, (m, p) => max(m, p.page)))
        .clamp(0, newPage);
    final p = Placement(id, page: pg, span: _fit(f.spec, f.spec.defaultSpan));
    final spot = _freeOn(p, shown);
    if (spot != null) {
      _placements.add(spot);
    } else {
      _placements = [
        for (final q in _placements)
          q.page > pg ? q.copyWith(page: q.page + 1) : q,
        p.copyWith(page: pg + 1),
      ];
    }
    _compact();
    _changed();
  }

  void remove(String id) {
    final before = _placements.length;
    _placements.removeWhere((p) => p.widgetId == id);
    if (_placements.length == before) return;
    _compact();
    _changed();
  }

  /// Resizes [id] to [span], with its top-left cell at [col], [row] if
  /// given (a widget grown up or left moves its corner). Ignored if the
  /// widget does not support [span].
  void resize(String id, GridSpan span, {int? col, int? row}) {
    final i = _indexOfShown(id);
    if (i < 0 || !_find(id)!.spec.spans.contains(span)) return;
    final p = _placements[i];
    _put(i, p.copyWith(span: span, col: col ?? p.col, row: row ?? p.row));
  }

  /// Moves [id] so its top-left cell is [col], [row] on [page] ([newPage]
  /// starts a page).
  void move(String id,
      {required int page, required int col, required int row}) {
    final i = _indexOfShown(id);
    if (i < 0) return;
    _put(i, _placements[i].copyWith(page: page, col: col, row: row));
  }

  int _indexOfShown(String id) {
    final i = _placements.indexWhere((p) => p.widgetId == id);
    return i >= 0 && _isShown(_placements[i]) ? i : -1;
  }

  /// Puts placement [i] at [want] (kept inside the grid); the visible
  /// widgets it lands on move to the next free cell, in reading order.
  void _put(int i, Placement want) {
    final p = _clamp(want.copyWith(page: want.page.clamp(0, newPage)));
    if (p == _placements[i]) return;
    _placements[i] = p;
    final others = [
      for (final j in _shownIndexes)
        if (j != i) j
    ];
    final hit = others.where((j) => _placements[j].overlaps(p)).toList()
      ..sort((a, b) => _reading(_placements[a], _placements[b]));
    final settled = [
      p,
      for (final j in others)
        if (!hit.contains(j)) _placements[j]
    ];
    for (final j in hit) {
      final q = _free(_placements[j], settled);
      _placements[j] = q;
      settled.add(q);
    }
    _compact();
    _changed();
  }

  /// Renumbers pages so there are no empty ones.
  void _compact() {
    final used = {for (final p in _placements) p.page}.toList()..sort();
    final to = {for (final (i, pg) in used.indexed) pg: i};
    _placements = [
      for (final p in _placements)
        p.page == to[p.page] ? p : p.copyWith(page: to[p.page])
    ];
  }

  /// Makes the visible placements valid: a span the widget supports, inside
  /// the grid, no overlaps. Widgets already drawn keep their cells; one
  /// that just came back (its app re-enabled) or was stored overlapping
  /// moves to the next free cell. True if anything changed.
  bool _settle() {
    final before = [..._placements];
    final idx = _shownIndexes
      ..sort((a, b) {
        final sa = _shown.contains(_placements[a].widgetId) ? 0 : 1;
        final sb = _shown.contains(_placements[b].widgetId) ? 0 : 1;
        return sa != sb ? sa - sb : _reading(_placements[a], _placements[b]);
      });
    final done = <Placement>[];
    for (final i in idx) {
      final f = _find(_placements[i].widgetId)!;
      var p = _placements[i];
      p = _clamp(p.copyWith(span: _fit(f.spec, p.span)));
      if (done.any(p.overlaps)) p = _free(p, done);
      _placements[i] = p;
      done.add(p);
    }
    _shown = {for (final p in done) p.widgetId};
    _compact();
    return !listEquals(before, _placements);
  }

  void _registryChanged() {
    if (_settle() && _autoSave) unawaited(_save());
    notifyListeners();
  }

  void _changed() {
    _autoSave = true;
    _shown = {for (final i in _shownIndexes) _placements[i].widgetId};
    notifyListeners();
    unawaited(_save());
  }

  Future<void> _save() async => _prefs?.setString(key, jsonEncode(_toJson()));

  Map<String, Object?> _toJson() => {
        'placements': [
          for (final p in _placements)
            {
              'widget': p.widgetId,
              'page': p.page,
              'col': p.col,
              'row': p.row,
              'cols': p.span.cols,
              'rows': p.span.rows,
            }
        ],
        'seen': _seen.toList()..sort(),
      };

  @override
  void dispose() {
    _registry.removeListener(_registryChanged);
    super.dispose();
  }
}
