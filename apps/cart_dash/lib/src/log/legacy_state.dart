import 'dart:convert';

import 'package:cart_log/sqlite.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../battery/battery_store.dart';
import '../settings.dart';
import '../trip/trip_tracker.dart';

/// Takes the preference snapshot used only when publishing the first log
/// file. The log decides what can be adopted from its migration origin.
Future<LegacyLogState> readLegacyState(
    SharedPreferencesAsync prefs, TripConfig config) async {
  final pack = <String, String?>{}, cart = <String, String?>{};
  double? odometer;
  final values = await prefs
      .getAll(allowList: {'battery.estimate.v1', 'trip.v2', DashSettings.key});
  void read(String key, void Function(Map<String, dynamic>) parse) {
    final raw = values[key];
    if (raw is! String) return;
    try {
      parse(jsonDecode(raw) as Map<String, dynamic>);
    } on Object catch (e) {
      debugPrint('Ignoring invalid legacy data for $key: $e');
    }
  }

  read('battery.estimate.v1', (state) {
    if ((state['v'] == 1 || state['v'] == 2) &&
        DateTime.tryParse('${state['at']}') != null &&
        state['soc'] is num &&
        (state['soc'] as num).isFinite &&
        (state['ahSinceFull'] == null || state['ahSinceFull'] is num) &&
        (state['chargerAh'] == null || state['chargerAh'] is num) &&
        (state['anchor'] == null || state['anchor'] is String) &&
        (state['chargeAhSource'] == null ||
            state['chargeAhSource'] is String)) {
      pack.addAll(LogBatteryStore.encode(state));
    }
  });
  read('trip.v2', (trip) {
    if (trip['v'] != TripMeter.version) return;
    final total = trip['total'];
    final km = total is Map ? total['km'] : null;
    if (km is num && km.isFinite && km >= 0) odometer = km.toDouble();
    final snapshot = TripMeter.fromJson(config, trip).toJson();
    pack.addAll(TripTracker.encodeFields(snapshot, TripTracker.packKeys));
    cart.addAll(TripTracker.encodeFields(snapshot, TripTracker.cartKeys));
  });
  read(DashSettings.key, (settings) {
    final rows = settings['watering'];
    if (rows is List &&
        rows.every((w) =>
            w is Map &&
            w['at'] is String &&
            DateTime.tryParse(w['at'] as String) != null &&
            (w['chargeCount'] == null || w['chargeCount'] is int))) {
      pack['watering'] = jsonEncode(rows);
    }
  });
  return LegacyLogState(pack: pack, cart: cart, odometerKm: odometer);
}
