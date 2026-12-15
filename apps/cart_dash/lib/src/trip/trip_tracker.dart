import 'dart:async';
import 'dart:convert';

import 'package:cart_log/cart_log.dart';
import 'package:flutter/foundation.dart';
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
/// and checkpoints it in the session log: at most every
/// [saveEvery], at once after a reset, and on dispose. Display/accounting
/// only.
///
/// Sampled on a timer, not on bus batches: the bus publishes only changes,
/// so a steady cruise (same speed, same current) sends nothing for seconds,
/// which the meter would see as a gap. The model's latest values are held
/// until they change or the bus marks them stale.
class TripTracker extends ChangeNotifier {
  TripTracker._(this._writer, this.meter, this._now, this.saveEvery);

  static const Duration sampleEvery = Duration(milliseconds: 100);

  final LeasedLogStore? _writer;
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

  /// Cart totals and the current drive survive a pack replacement.
  /// Each remaining field belongs to the active projection. An absent field
  /// is explicitly cleared on save (for instance after a charge reset).
  static const cartKeys = {'total', 'drive', 'lastDataAt'};
  static const packKeys = {
    'sinceCharge',
    'lastSoc',
    'completionTaken',
    'whPerMile',
    'learnedMiles',
    'chargeSeen',
    'chargeInferred',
  };

  static Map<String, String?> encodeFields(
          Map<String, Object?> snapshot, Set<String> keys) =>
      {
        for (final key in keys)
          key: snapshot[key] == null ? null : jsonEncode(snapshot[key])
      };

  static TripTracker load(LeasedLogStore writer, TripConfig config,
      {DateTime Function()? clock,
      Duration saveEvery = const Duration(seconds: 30)}) {
    final now = clock ?? DateTime.now;
    final cart = writer.cartState(), pack = writer.packState();
    final seed = TripMeter(config, startedAt: now()).toJson();
    final total = cart['total'];
    if (total != null) {
      final totals = jsonDecode(total) as Map<String, dynamic>;
      seed['total'] = totals;
      // A new trip starts at the existing odometer and energy counters.
      final base = {'startedAt': now().toIso8601String(), 'base': totals};
      seed['drive'] = base;
      seed['sinceCharge'] = base;
    }
    for (final key in cartKeys) {
      if (cart[key] case final raw?) seed[key] = jsonDecode(raw);
    }
    for (final key in packKeys) {
      if (pack[key] case final raw?) seed[key] = jsonDecode(raw);
    }
    final meter = TripMeter.fromJson(config, seed);
    return TripTracker._(writer, meter, now, saveEvery)
      .._savedResets = meter.resets;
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

  void updateConfig(CartProfile profile) {
    meter.config = tripConfigFor(profile);
    if (_bus != null) _profile = profile;
  }

  /// Apply needs to see a failed write before it can change generations.
  void checkpointForSetup() {
    final writer = _writer;
    if (writer != null) writer.checkLease(writer.held);
    _checkpoint();
  }

  Future<void> save() async {
    try {
      _checkpoint();
    } on StaleLease {
      _timer?.cancel();
      _timer = null;
      _dirty = false;
    }
  }

  void _checkpoint() {
    _savedAt = _now();
    _savedResets = meter.resets;
    final writer = _writer;
    if (writer == null || !_dirty) return;
    final snapshot = meter.toJson();
    writer.writeUnder(writer.held, () {
      writer.putCartState(encodeFields(snapshot, cartKeys));
      writer.putPackState(encodeFields(snapshot, packKeys));
    });
    _dirty = false;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _bus = null;
    unawaited(save());
    super.dispose();
  }
}
