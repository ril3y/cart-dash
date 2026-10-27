import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The battery estimate kept between runs in the app's preferences
/// (`battery.estimate.v1`). Only the real cart's estimate is kept: a
/// simulated drive must never move the owner's pack.
class PrefsBatteryStore implements BatteryEstimateStore {
  PrefsBatteryStore(this._prefs);

  static const key = 'battery.estimate.v1';

  final SharedPreferencesAsync _prefs;

  @override
  Future<Map<String, Object?>?> read() async {
    final s = await _prefs.getString(key);
    if (s == null) return null;
    try {
      return (jsonDecode(s) as Map).cast<String, Object?>();
    } on Object catch (e) {
      debugPrint('battery: saved estimate unreadable ($e); starting over');
      return null;
    }
  }

  @override
  Future<void> write(Map<String, Object?> state) =>
      _prefs.setString(key, jsonEncode(state));
}
