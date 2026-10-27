import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart' show sanitizeMessage;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The quick replies a new install starts with (messages spec §5).
const List<String> kDefaultQuickReplies = [
  'On my way',
  'Be there in 5',
  "Can't talk, driving",
  'OK',
  'Yes',
  'No',
  'Call me later',
  'Where are you?',
];

/// At most this many quick replies ...
const int kMaxQuickReplies = 12;

/// ... each 1-60 printable ASCII bytes.
const int kMaxQuickReplyBytes = 60;

/// Messages › Settings (messages spec §5, §7.2): the owner's quick replies,
/// the DM chime and whether a DM wakes a dimmed screen. Its own preferences
/// key (`messages.v1`), so the app's settings file is not touched.
class MessageSettings extends ChangeNotifier {
  MessageSettings._(this._prefs);

  /// In memory only (tests, goldens).
  factory MessageSettings.memory(
          {List<String> quickReplies = kDefaultQuickReplies,
          bool chime = true,
          bool wake = true}) =>
      MessageSettings._(null)
        .._replies = _clean(quickReplies)
        .._chime = chime
        .._wake = wake;

  static const key = 'messages.v1';

  static Future<MessageSettings> load(SharedPreferencesAsync prefs) async {
    final s = MessageSettings._(prefs);
    try {
      final raw = await prefs.getString(key);
      if (raw != null) s._fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object catch (e) {
      debugPrint('messages: ignoring saved settings: $e');
    }
    return s;
  }

  final SharedPreferencesAsync? _prefs;
  List<String> _replies = kDefaultQuickReplies;
  bool _chime = true;
  bool _wake = true;

  /// The quick-reply chips, in order.
  List<String> get quickReplies => _replies;
  set quickReplies(List<String> r) {
    _replies = _clean(r);
    _changed();
  }

  /// Chime for a DM (default on); broadcasts never chime.
  bool get chime => _chime;
  set chime(bool on) {
    _chime = on;
    _changed();
  }

  /// A DM wakes a dimmed screen (default on).
  bool get wake => _wake;
  set wake(bool on) {
    _wake = on;
    _changed();
  }

  /// Printable ASCII, trimmed, 1-60 bytes, no duplicates, at most 12.
  static List<String> _clean(List<String> r) {
    final out = <String>[];
    for (final q in r) {
      var t = sanitizeMessage(q).text.trim();
      if (t.length > kMaxQuickReplyBytes) {
        t = t.substring(0, kMaxQuickReplyBytes).trim();
      }
      if (t.isEmpty || out.contains(t)) continue;
      out.add(t);
      if (out.length == kMaxQuickReplies) break;
    }
    return List.unmodifiable(out);
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p != null) unawaited(p.setString(key, jsonEncode(_toJson())));
  }

  Map<String, Object?> _toJson() =>
      {'quickReplies': _replies, 'chime': _chime, 'wake': _wake};

  void _fromJson(Map<String, dynamic> j) {
    if (j['quickReplies'] case final List<dynamic> r) {
      _replies = _clean(r.whereType<String>().toList());
    }
    _chime = j['chime'] != false;
    _wake = j['wake'] != false;
  }
}
