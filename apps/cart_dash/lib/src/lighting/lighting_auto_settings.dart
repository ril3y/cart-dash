import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Lighting › Automatic (`lighting.auto.v1`). Daytime running lights is
/// null until the owner sets it, and then defaults to on when running
/// lights are mapped to a relay. (No auto headlights: the cart's own hand
/// control switches the headlights; owner, 2026-10-27.)
class LightingAutoSettings extends ChangeNotifier {
  LightingAutoSettings._(this._prefs);

  /// In memory only (tests, goldens).
  factory LightingAutoSettings.memory({bool? runningLights}) =>
      LightingAutoSettings._(null).._drl = runningLights;

  static const key = 'lighting.auto.v1';

  static Future<LightingAutoSettings> load(SharedPreferencesAsync prefs) async {
    final s = LightingAutoSettings._(prefs);
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        s._drl = j['runningLights'] as bool?;
      } on Object catch (e) {
        debugPrint('lighting: ignoring unreadable $key: $e');
      }
    }
    return s;
  }

  final SharedPreferencesAsync? _prefs;
  bool? _drl;

  /// Daytime running lights: on while the key is on. Null = the default.
  bool? get runningLights => _drl;
  set runningLights(bool? v) {
    _drl = v;
    notifyListeners();
    final p = _prefs;
    if (p == null) return;
    unawaited(p.setString(
        key, jsonEncode({if (_drl != null) 'runningLights': _drl})));
  }
}
