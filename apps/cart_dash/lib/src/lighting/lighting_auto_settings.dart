import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Lighting › Automatic (`lighting.auto.v1`). Each switch is null until the
/// owner sets it: daytime running lights and auto headlights then default
/// to on when their function is mapped to a relay; "off at sunrise"
/// defaults to on.
class LightingAutoSettings extends ChangeNotifier {
  LightingAutoSettings._(this._prefs);

  /// In memory only (tests, goldens).
  factory LightingAutoSettings.memory(
          {bool? runningLights,
          bool? autoHeadlights,
          bool offAtSunrise = true}) =>
      LightingAutoSettings._(null)
        .._drl = runningLights
        .._auto = autoHeadlights
        .._offAtSunrise = offAtSunrise;

  static const key = 'lighting.auto.v1';

  static Future<LightingAutoSettings> load(SharedPreferencesAsync prefs) async {
    final s = LightingAutoSettings._(prefs);
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        s
          .._drl = j['runningLights'] as bool?
          .._auto = j['autoHeadlights'] as bool?
          .._offAtSunrise = j['offAtSunrise'] as bool? ?? true;
      } on Object catch (e) {
        debugPrint('lighting: ignoring unreadable $key: $e');
      }
    }
    return s;
  }

  final SharedPreferencesAsync? _prefs;
  bool? _drl;
  bool? _auto;
  bool _offAtSunrise = true;

  /// Daytime running lights: on while the key is on. Null = the default.
  bool? get runningLights => _drl;
  set runningLights(bool? v) {
    _drl = v;
    _changed();
  }

  /// Low beams from civil dusk to dawn. Null = the default.
  bool? get autoHeadlights => _auto;
  set autoHeadlights(bool? v) {
    _auto = v;
    _changed();
  }

  /// Auto headlights also turn the low beams off at dawn.
  bool get offAtSunrise => _offAtSunrise;
  set offAtSunrise(bool v) {
    _offAtSunrise = v;
    _changed();
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p == null) return;
    unawaited(p.setString(
        key,
        jsonEncode({
          if (_drl != null) 'runningLights': _drl,
          if (_auto != null) 'autoHeadlights': _auto,
          'offAtSunrise': _offAtSunrise,
        })));
  }
}
