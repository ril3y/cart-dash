import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import '../bus_model.dart';
import '../cart_profile.dart';
import 'trip_meter.dart';

export 'trip_meter.dart';

/// The trip config for [profile]'s pack.
TripConfig tripConfigFor(CartProfile profile) => TripConfig(
    usableWh: profile.battery.usableWh,
    defaultWhPerMile: profile.battery.defaultWhPerMile);

/// What the [TripMeter] sees of [bus] at [at]: fresh values only, the pack
/// from the pack model (`battery.*`, current as draw positive).
TripSample tripSampleFrom(BusModel bus, CartProfile profile, DateTime at) {
  double? n(String k) => bus.stale(k) ? null : bus.number(k);
  bool? f(String k) => bus.stale(k) ? null : bus.flag(k);
  final soc = bus.displaySoc;
  return TripSample(
    at: at,
    speedMph: n(Keys.speedMph),
    odometerKm: n(Keys.ctrlOdometerKm),
    packVolts: n(Keys.batteryVoltage),
    packAmps: bus.stale(Keys.batteryCurrent) ? null : bus.drawAmps,
    socPct: soc.stale ? null : soc.value,
    charging: bus.stale(Keys.batteryState)
        ? null
        : switch (bus.text(Keys.batteryState)) {
            null => null,
            final s => s == 'charging',
          },
    pluggedIn: f(Keys.batteryPlugged),
    chargeCompletedAt: switch (bus[Keys.batteryChargeOutcome]) {
      final o? when o.value == 'complete' => o.timestamp,
      _ => null,
    },
  );
}

/// Feeds the [TripMeter] from the dash's [BusModel] every [sampleEvery]
/// and keeps it in shared_preferences (`trip.v2`): at most every
/// [saveEvery], at once after a reset, and on dispose. Display/accounting
/// only.
///
/// Sampled on a timer, not on bus batches: the bus publishes only changes,
/// so a steady cruise (same speed, same current) sends nothing for seconds,
/// which the meter would see as a gap. The model's latest values are held
/// until they change or the bus marks them stale.
class TripTracker extends ChangeNotifier {
  TripTracker._(this._prefs, this.meter, this._now, this.saveEvery);

  static const Duration sampleEvery = Duration(milliseconds: 100);

  /// v2 (2026-10-18): only real cart data. v1 mixed simulator and real
  /// samples (258 simulated miles), so it is dropped, not migrated.
  static const key = 'trip.v2';
  static const _droppedKeys = ['trip.v1'];

  final SharedPreferencesAsync? _prefs;
  final TripMeter meter;
  final DateTime Function() _now;
  final Duration saveEvery;
  BusModel? _bus;
  CartProfile? _profile;
  Timer? _timer;
  DateTime? _savedAt;
  int _savedResets = 0;
  bool _dirty = false;

  /// In memory only (tests, goldens); [meter] seeds the state.
  factory TripTracker.memory(TripConfig config,
          {TripMeter? meter, DateTime Function()? clock}) =>
      TripTracker._(null, meter ?? TripMeter(config), clock ?? DateTime.now,
          Duration.zero);

  static Future<TripTracker> load(
      SharedPreferencesAsync prefs, TripConfig config,
      {DateTime Function()? clock,
      Duration saveEvery = const Duration(seconds: 30)}) async {
    var meter = TripMeter(config, startedAt: (clock ?? DateTime.now)());
    for (final k in _droppedKeys) {
      await prefs.remove(k);
    }
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        meter = TripMeter.fromJson(
            config, (jsonDecode(raw) as Map).cast<String, Object?>());
      } on Object catch (e) {
        debugPrint('trip: ignoring unreadable $key: $e');
      }
    }
    final t = TripTracker._(prefs, meter, clock ?? DateTime.now, saveEvery);
    t._savedResets = meter.resets;
    return t;
  }

  /// Follows [bus] (again after a source switch).
  void attach(BusModel bus, CartProfile profile) {
    _bus = bus;
    _profile = profile;
    _timer ??= Timer.periodic(sampleEvery, (_) => _sample());
  }

  /// Stops sampling (the dash switched to the other trip) and saves.
  void detach() {
    _timer?.cancel();
    _timer = null;
    _bus = null;
    unawaited(save());
  }

  void _sample() {
    final bus = _bus, profile = _profile;
    if (bus == null || profile == null) return;
    final now = _now();
    meter.add(tripSampleFrom(bus, profile, now));
    _dirty = true;
    final saved = _savedAt;
    if (meter.resets != _savedResets ||
        saved == null ||
        now.difference(saved) >= saveEvery) {
      unawaited(save());
    }
    notifyListeners();
  }

  /// Starts "This drive" over and saves.
  void resetDrive() {
    meter.resetDrive(_now());
    _dirty = true;
    unawaited(save());
    notifyListeners();
  }

  Future<void> save() async {
    _savedAt = _now();
    _savedResets = meter.resets;
    final p = _prefs;
    if (p == null || !_dirty) return;
    _dirty = false;
    await p.setString(key, jsonEncode(meter.toJson()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _bus = null;
    unawaited(save());
    super.dispose();
  }
}
