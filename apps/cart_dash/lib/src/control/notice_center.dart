import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How much a notice matters (docs/specs/2026-10-26-control-center.md).
/// Only [safety] turns the top-bar badge red.
enum NoticeSeverity { info, attention, safety }

/// One of Cart Dash's own notifications (the Control Center's list).
///
/// [dedupeKey]: a second post with the same key replaces the first (a
/// weather alert re-posted each poll, a fault set then cleared) instead of
/// adding a row. [sticky]: cannot be dismissed while it is active (a
/// weather warning in force); producers unstick it when it ends.
@immutable
class CartNotice {
  const CartNotice({
    required this.id,
    required this.kind,
    required this.title,
    required this.at,
    this.severity = NoticeSeverity.info,
    this.body,
    this.route,
    this.sticky = false,
    this.dedupeKey,
    this.seen = false,
  });

  final String id;

  /// What posted it: `weather`, `fault`, `charge`, `trip`, `phone`, `wifi`.
  final String kind;
  final NoticeSeverity severity;
  final String title;
  final String? body;
  final DateTime at;

  /// Where tapping goes ([NoticeRoute]); null = nowhere.
  final String? route;
  final bool sticky;
  final String? dedupeKey;

  /// The owner has had the panel open since it was posted.
  final bool seen;

  CartNotice copyWith({
    String? id,
    NoticeSeverity? severity,
    String? title,
    String? body,
    DateTime? at,
    String? route,
    bool? sticky,
    bool? seen,
  }) =>
      CartNotice(
        id: id ?? this.id,
        kind: kind,
        severity: severity ?? this.severity,
        title: title ?? this.title,
        body: body ?? this.body,
        at: at ?? this.at,
        route: route ?? this.route,
        sticky: sticky ?? this.sticky,
        dedupeKey: dedupeKey,
        seen: seen ?? this.seen,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind,
        'severity': severity.name,
        'title': title,
        if (body != null) 'body': body,
        'at': at.toIso8601String(),
        if (route != null) 'route': route,
        if (sticky) 'sticky': true,
        if (dedupeKey != null) 'dedupeKey': dedupeKey,
        if (seen) 'seen': true,
      };

  static CartNotice? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], kind = j['kind'], title = j['title'];
    final at = DateTime.tryParse(j['at'] as String? ?? '');
    if (id is! String || kind is! String || title is! String || at == null) {
      return null;
    }
    return CartNotice(
      id: id,
      kind: kind,
      severity: NoticeSeverity.values.asNameMap()[j['severity']] ??
          NoticeSeverity.info,
      title: title,
      body: j['body'] as String?,
      at: at,
      route: j['route'] as String?,
      sticky: j['sticky'] == true,
      dedupeKey: j['dedupeKey'] as String?,
      seen: j['seen'] == true,
    );
  }

  @override
  String toString() => 'CartNotice($kind ${severity.name} "$title"'
      '${sticky ? ' sticky' : ''}${seen ? '' : ' unseen'})';
}

/// What the top-bar badge shows.
enum NoticeBadge { none, unseen, safety }

/// Cart Dash's own notifications: a persisted ring of the newest
/// [capacity] notices, newest first. Producers post
/// (notice_producers.dart); the Control Center lists, dismisses and routes
/// them, and marks them seen when it opens.
class NoticeCenter extends ChangeNotifier {
  NoticeCenter._(this._prefs,
      {this.capacity = kNoticeCapacity, DateTime Function()? clock})
      : _now = clock ?? DateTime.now;

  /// In memory only (tests, goldens).
  factory NoticeCenter.memory(
          {int capacity = kNoticeCapacity,
          DateTime Function()? clock,
          List<CartNotice> notices = const []}) =>
      NoticeCenter._(null, capacity: capacity, clock: clock)
        .._list.addAll(notices);

  /// Reads the saved ring (`notices.v1`); an unreadable one starts empty.
  static Future<NoticeCenter> load(SharedPreferencesAsync prefs,
      {int capacity = kNoticeCapacity, DateTime Function()? clock}) async {
    final c = NoticeCenter._(prefs, capacity: capacity, clock: clock);
    try {
      final raw = await prefs.getString(key);
      if (raw != null) {
        for (final j in (jsonDecode(raw) as List)) {
          final n = CartNotice.fromJson(j);
          if (n != null) c._list.add(n);
        }
        c._trim();
      }
    } on Object catch (e) {
      debugPrint('notices: ignoring unreadable $key: $e');
    }
    return c;
  }

  static const key = 'notices.v1';

  final SharedPreferencesAsync? _prefs;
  final int capacity;
  final DateTime Function() _now;
  final List<CartNotice> _list = [];
  int _seq = 0;
  bool _disposed = false;

  DateTime get now => _now();

  /// Newest first. Every notice, hidden ones too (producers keep their
  /// bookkeeping on it); the Control Center lists [shown].
  List<CartNotice> get notices => List.unmodifiable(_list);

  /// Notices kept but not shown: the shell hides those from a turned-off
  /// app. They come back when the app is turned on again.
  bool Function(CartNotice n) hide = _showAll;
  static bool _showAll(CartNotice n) => false;

  /// What the Control Center lists and badges, newest first.
  List<CartNotice> get shown => [
        for (final n in _list)
          if (!hide(n)) n
      ];

  /// [hide]'s answer changed (an app was turned on or off).
  void visibilityChanged() {
    if (!_disposed) notifyListeners();
  }

  CartNotice? byKey(String dedupeKey) {
    for (final n in _list) {
      if (n.dedupeKey == dedupeKey) return n;
    }
    return null;
  }

  int get unseenCount => shown.where((n) => !n.seen).length;

  NoticeBadge get badge {
    var any = false;
    for (final n in shown) {
      if (n.seen) continue;
      if (n.severity == NoticeSeverity.safety) return NoticeBadge.safety;
      any = true;
    }
    return any ? NoticeBadge.unseen : NoticeBadge.none;
  }

  /// Adds a notice on top. With a [dedupeKey] already listed, that one is
  /// replaced (moved to the top); it stays seen when nothing the owner
  /// reads changed. Returns what is listed.
  CartNotice post({
    required String kind,
    required String title,
    String? body,
    NoticeSeverity severity = NoticeSeverity.info,
    String? route,
    bool sticky = false,
    String? dedupeKey,
    DateTime? at,
  }) {
    final when = at ?? _now();
    final old = dedupeKey == null ? null : byKey(dedupeKey);
    final same = old != null &&
        old.title == title &&
        old.body == body &&
        old.severity == severity &&
        old.sticky == sticky &&
        old.route == route;
    if (same) return old;
    final n = CartNotice(
      id: old?.id ?? '${when.microsecondsSinceEpoch}.${_seq++}',
      kind: kind,
      severity: severity,
      title: title,
      body: body,
      at: when,
      route: route,
      sticky: sticky,
      dedupeKey: dedupeKey,
      // Unsticking or a quieter update is not news.
      seen: old != null &&
          old.seen &&
          old.title == title &&
          severity.index <= old.severity.index,
    );
    if (old != null) _list.remove(old);
    _list.insert(0, n);
    _trim();
    _changed();
    return n;
  }

  /// The notice keyed [dedupeKey] can be dismissed again (its alert or
  /// fault ended). Nothing else changes.
  void unstick(String dedupeKey) {
    final i = _list.indexWhere((n) => n.dedupeKey == dedupeKey && n.sticky);
    if (i < 0) return;
    _list[i] = _list[i].copyWith(sticky: false);
    _changed();
  }

  /// Drops the notice keyed [dedupeKey] (a condition that went away by
  /// itself, like "alerts unavailable").
  void removeKey(String dedupeKey) {
    final before = _list.length;
    _list.removeWhere((n) => n.dedupeKey == dedupeKey);
    if (_list.length != before) _changed();
  }

  /// Swipe to dismiss. A sticky notice stays (returns false).
  bool dismiss(String id) {
    final i = _list.indexWhere((n) => n.id == id);
    if (i < 0 || _list[i].sticky) return false;
    _list.removeAt(i);
    _changed();
    return true;
  }

  /// "Clear all": everything but the sticky ones.
  void clearAll() {
    final before = _list.length;
    // Only what the panel lists: a turned-off app's notices stay.
    _list.removeWhere((n) => !n.sticky && !hide(n));
    if (_list.length != before) _changed();
  }

  /// The panel opened: every listed notice has been seen.
  void markAllSeen() {
    // Only what the panel lists: a turned-off app's stay new for when it
    // is turned on again.
    if (_list.every((n) => n.seen || hide(n))) return;
    for (var i = 0; i < _list.length; i++) {
      if (!_list[i].seen && !hide(_list[i])) {
        _list[i] = _list[i].copyWith(seen: true);
      }
    }
    _changed();
  }

  /// Keeps the newest [capacity]; the oldest non-sticky go first.
  void _trim() {
    while (_list.length > capacity) {
      final i = _list.lastIndexWhere((n) => !n.sticky);
      _list.removeAt(i < 0 ? _list.length - 1 : i);
    }
  }

  void _changed() {
    if (_disposed) return;
    notifyListeners();
    final p = _prefs;
    if (p != null) {
      final raw = jsonEncode([for (final n in _list) n.toJson()]);
      unawaited(p.setString(key, raw).catchError((Object e) {
        debugPrint('notices: save failed: $e');
      }));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The ring's size: about a week of a busy cart.
const int kNoticeCapacity = 100;
