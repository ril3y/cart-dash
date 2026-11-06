import 'dart:async';
import 'dart:math' as math;

import 'package:vehicle_bus/vehicle_bus.dart';

/// The pack's chemistry, as the cart profile names it.
enum PackChemistry {
  flooded('Flooded lead-acid', chargeEfficiency: .85, selfDischargePerDay: .3),
  agm('AGM', chargeEfficiency: .90, selfDischargePerDay: .1),
  gel('Gel', chargeEfficiency: .90, selfDischargePerDay: .1),
  lithium('Lithium (LiFePO4)', chargeEfficiency: .99, selfDischargePerDay: .05);

  const PackChemistry(
    this.label, {
    required this.chargeEfficiency,
    required this.selfDischargePerDay,
  });

  final String label;

  /// Share of the charger's amp-hours that ends up stored (lead-acid
  /// gasses part of it away).
  final double chargeEfficiency;

  /// Self-discharge, % of rated capacity per day.
  final double selfDischargePerDay;

  bool get isLeadAcid => this != lithium;

  /// Never equalized or watered.
  bool get isSealed => this != flooded;

  /// The profile's `battery.chemistry` (`flooded` when missing or unknown).
  static PackChemistry parse(String? s) => switch (s?.toLowerCase()) {
        'agm' => agm,
        'gel' => gel,
        'lithium' || 'lifepo4' || 'li' => lithium,
        _ => flooded,
      };
}

/// The traction pack, from the cart profile's `battery` block.
class PackModel {
  const PackModel({
    this.chemistry = PackChemistry.flooded,
    this.nominalV = 48,
    this.ratedAh = 220,
    this.usableFraction = .5,
    this.invertCurrent = false,
  });

  final PackChemistry chemistry;
  final double nominalV;

  /// Rated capacity (20 h rate for lead-acid).
  final double ratedAh;

  /// Share of [ratedAh] between the dash's 100 % and 0 %.
  final double usableFraction;

  /// The controller's DCCurrent reads charge as positive on this cart (the
  /// profile's `invertPackCurrent`). Applied once, where the controller's
  /// readings enter the bus (`ExcarBusSource`); nothing after it flips.
  final bool invertCurrent;

  /// Amp-hours per 1 % on the dash's scale.
  double get ahPerPct => ratedAh * usableFraction / 100;

  /// Lead-acid cells in series (2 V each).
  int get cells => math.max(1, (nominalV / 2).round());

  /// The dash's SOC for a true (0–100 % of rated) state of charge.
  double dashFromTrue(double truePct) =>
      ((truePct - (100 - usableFraction * 100)) / usableFraction)
          .clamp(0, 100)
          .toDouble();
}

/// Resting (open-circuit) voltage per cell to true SOC, flooded lead-acid
/// at about 25 °C, from the usual 12 V table divided by 6.
const List<(double, double)> kFloodedRestVolts = [
  (1.893, 0),
  (1.918, 10),
  (1.943, 20),
  (1.968, 30),
  (1.993, 40),
  (2.017, 50),
  (2.040, 60),
  (2.062, 70),
  (2.083, 80),
  (2.103, 90),
  (2.122, 100),
];

/// True SOC (0–100) for a resting cell voltage, interpolated.
double restVoltsToTruePct(double cellVolts) {
  const t = kFloodedRestVolts;
  if (cellVolts <= t.first.$1) return 0;
  if (cellVolts >= t.last.$1) return 100;
  for (var i = 1; i < t.length; i++) {
    final (v1, p1) = t[i];
    if (cellVolts <= v1) {
      final (v0, p0) = t[i - 1];
      return p0 + (p1 - p0) * (cellVolts - v0) / (v1 - v0);
    }
  }
  return 100;
}

/// Where the estimate is kept between runs.
abstract interface class BatteryEstimateStore {
  Future<Map<String, Object?>?> read();
  Future<void> write(Map<String, Object?> state);
}

/// The battery estimate for a pack with no monitor (no BMS, no shunt):
/// coulomb counting pinned to known points, published as `battery.*`
/// (docs/specs/2026-10-27-battery-sources.md, step 1).
///
/// - Counts `pack.current` (draw positive) every [countEvery] while not
///   charging, from the bus's latest reading (the bus only notifies on a
///   change, so a steady draw is never "sent" again); a reading older than
///   [maxGap] or stale is not counted; counts the charger's `charger.amp_hours` steps
///   while it charges, times the chemistry's charge efficiency, capped at
///   99 % until the charger says it is done.
/// - Full: the charger's equalize or balance stage, or its own 100 %.
/// - Rest voltage (lead-acid): after [restAfter] off, at under [restAmps],
///   not charging, and not within [surfaceCharge] of a full charge, the
///   first voltage that is plausible (within 30 % of nominal) and holds
///   within [restSpread] for [restSettle] moves the estimate half way to
///   the voltage's SOC (all the way from a `controller` seed). One reading
///   is not enough: the first one after the controller wakes can read
///   35-46 V on a pack that rests at 50 V (2026-11-06).
/// - First start with nothing saved: the charger's SOC; the controller's
///   BDI only after [bdiWait] with nothing else. A `controller` seed gives
///   way to the charger's SOC when it arrives. A BDI that has not moved
///   while more than [bdiFrozenAh] were counted out is stuck and never
///   seeds (the EXCAR's sits at 87.5 for good, 2026-11-06). Nothing is
///   published until a seed.
/// - Saved every [saveEvery] while it changes and on [stop]; a save older
///   than [maxSaveAge] is ignored. Self-discharge covers the time off.
class BatteryEstimator {
  BatteryEstimator({
    required VehicleBus bus,
    required BusWriter writer,
    required this.pack,
    this.store,
    this.quality = SignalQuality.live,
    DateTime Function()? clock,
    this.maxGap = const Duration(seconds: 5),
    this.countEvery = const Duration(milliseconds: 250),
    this.restAfter = const Duration(hours: 4),
    this.surfaceCharge = const Duration(hours: 12),
    this.restAmps = 2,
    this.restSpread = .3,
    this.restSettle = const Duration(seconds: 2),
    this.bdiWait = const Duration(seconds: 30),
    this.bdiFrozenAh = .5,
    this.saveEvery = const Duration(seconds: 30),
    this.publishEvery = const Duration(seconds: 5),
    this.maxSaveAge = const Duration(days: 14),
  })  : _bus = bus,
        _writer = writer,
        _now = clock ?? DateTime.now;

  final PackModel pack;
  final BatteryEstimateStore? store;

  /// `live` on the cart, `sim` with simulated inputs.
  final SignalQuality quality;
  final Duration maxGap,
      countEvery,
      restAfter,
      surfaceCharge,
      saveEvery,
      publishEvery,
      restSettle,
      bdiWait;
  final Duration maxSaveAge;
  final double restAmps, restSpread, bdiFrozenAh;

  static const source = 'battery.estimate';
  static const storeVersion = 1;

  final VehicleBus _bus;
  final BusWriter _writer;
  final DateTime Function() _now;

  BusSubscription? _sub;
  Timer? _tick, _count;
  bool _started = false;

  // The estimate.
  double? _soc;
  double _ahSinceFull = 0;
  String? _anchor;
  DateTime? _lastFull;

  // Counting state.
  DateTime? _countedTo;
  double? _chargerAh;
  bool _restCheck = false;
  (double, DateTime)? _restFirst;
  bool _dirty = false;
  DateTime? _startedAt;

  // The controller's BDI: the last value, the Ah counted out since it
  // last moved, and whether it is stuck.
  double? _bdi;
  double _ahOutSinceBdi = 0;
  bool _bdiFrozen = false;
  DateTime? _savedAt;

  /// The current estimate (null until seeded).
  double? get soc => _soc;
  double get ahSinceFull => _ahSinceFull;
  String? get anchor => _anchor;

  static const _keys = [
    Keys.packCurrent,
    Keys.packVoltage,
    Keys.packSocPct,
    Keys.chargerCharging,
    Keys.chargerAcPresent,
    Keys.chargerStage,
    Keys.chargerSocPct,
    Keys.chargerAmpHours,
  ];

  Future<void> start() async {
    if (_started) return;
    _started = true;
    _startedAt = _now();
    await _restore();
    _sub = _bus.subscribe(_keys);
    _sub!.signals.listen(_onSignal);
    _count = Timer.periodic(countEvery, (_) {
      _countAmps();
      _checkRest();
    });
    _tick = Timer.periodic(publishEvery, (_) {
      _seedFromBdi();
      _publish();
      final saved = _savedAt;
      if (_dirty && (saved == null || _now().difference(saved) >= saveEvery)) {
        unawaited(_save());
      }
    });
    _publish();
  }

  Future<void> stop() async {
    _tick?.cancel();
    _tick = null;
    _count?.cancel();
    _count = null;
    await _sub?.cancel();
    _sub = null;
    if (_dirty) await _save();
  }

  // ---- inputs ---------------------------------------------------------

  bool get _charging => _flag(Keys.chargerCharging);
  bool get _plugged => _charging || _flag(Keys.chargerAcPresent);

  bool _flag(String key) {
    final s = _bus.latest(key);
    return s != null && s.isFresh && (s.asBool ?? false);
  }

  /// Draw now (positive), from a fresh reading no older than [maxGap].
  double? get _amps {
    final s = _bus.latest(Keys.packCurrent);
    final raw = s?.asDouble;
    if (s == null || !s.isFresh || raw == null) return null;
    if (_now().difference(s.timestamp) > maxGap) return null;
    return raw;
  }

  void _onSignal(Signal s) {
    if (!s.isFresh) return;
    switch (s.key) {
      case Keys.packVoltage:
        _onVolts(s);
      case Keys.packSocPct:
        _onBdi(s.asDouble);
      case Keys.chargerSocPct:
        final v = s.asDouble;
        _seed(v, 'charger');
        if (v != null && v >= 100 && _plugged) _full(s.timestamp);
      case Keys.chargerStage:
        final stage = s.value;
        if ((stage == 'equalize' || stage == 'balance') && _plugged) {
          _full(s.timestamp);
        }
      case Keys.chargerAmpHours:
        _onChargerAh(s.asDouble);
    }
  }

  void _countAmps() {
    final now = _now(), from = _countedTo, a = _amps;
    // The charger counts while it charges; the controller's current then
    // is only its own idle draw.
    _countedTo = a == null || _charging ? null : now;
    if (from == null || a == null || _charging) return;
    final dt = now.difference(from);
    if (dt <= Duration.zero || dt > maxGap) return;
    final ah = a * dt.inMicroseconds / Duration.microsecondsPerHour;
    if (ah > 0 && _bdi != null) {
      _ahOutSinceBdi += ah;
      if (_ahOutSinceBdi > bdiFrozenAh) _bdiFrozen = true;
    }
    _apply(-ah);
  }

  void _onBdi(double? v) {
    if (v == null) return;
    // A move proves it live again (it also freezes during a charge and
    // jumps afterwards, 2026-10-26).
    if (v != _bdi) {
      _bdi = v;
      _ahOutSinceBdi = 0;
      _bdiFrozen = false;
    }
    _seedFromBdi();
  }

  /// The BDI is the seed of last resort: only after [bdiWait] with nothing
  /// else, and never once it is stuck.
  void _seedFromBdi() {
    final bdi = _bdi, at = _startedAt;
    if (_soc != null || bdi == null || _bdiFrozen || at == null) return;
    if (_now().difference(at) < bdiWait) return;
    _seed(bdi, 'controller');
  }

  void _onChargerAh(double? v) {
    if (v == null) return;
    final last = _chargerAh;
    _chargerAh = v;
    _dirty = true;
    // A lower count is a new charge, counted from zero.
    final step = last == null ? 0.0 : (v >= last ? v - last : v);
    if (step <= 0) return;
    _apply(step * pack.chemistry.chargeEfficiency, charging: true);
    _publish();
  }

  bool _plausibleVolts(double v) =>
      (v - pack.nominalV).abs() <= pack.nominalV * .3;

  void _onVolts(Signal s) {
    final v = s.asDouble;
    if (!_restCheck || v == null || !pack.chemistry.isLeadAcid) return;
    final first = _restFirst;
    if (first == null || (v - first.$1).abs() > restSpread) {
      _restFirst = _plausibleVolts(v) ? (v, s.timestamp) : null;
    }
    _checkRest();
  }

  /// Takes the rest voltage once a later reading has held within
  /// [restSpread] of the first for [restSettle]. The bus only notifies on a
  /// change, so the steady reading is read back from [VehicleBus.latest].
  void _checkRest() {
    final first = _restFirst;
    if (!_restCheck || first == null) return;
    final a = _amps;
    if (_charging || a == null) return;
    if (a.abs() >= restAmps) {
      // Driving already: the voltage sags, so no reading this time.
      _restCheck = false;
      _restFirst = null;
      return;
    }
    final s = _bus.latest(Keys.packVoltage);
    final v = s?.asDouble;
    if (s == null || !s.isFresh || v == null) return;
    if ((v - first.$1).abs() > restSpread ||
        s.timestamp.difference(first.$2) < restSettle) {
      return;
    }
    _restCheck = false;
    _restFirst = null;
    final target = pack.dashFromTrue(restVoltsToTruePct(v / pack.cells));
    final soc = _soc;
    // A BDI seed is a guess; the rest voltage replaces it.
    _soc = soc == null || _anchor == 'controller' ? target : (soc + target) / 2;
    _anchor = 'rest_voltage';
    _dirty = true;
    _publish();
  }

  // ---- the estimate ---------------------------------------------------

  void _seed(double? pct, String anchor) {
    if (pct == null) return;
    // The charger's SOC outranks a BDI seed (but not anything since).
    final replace = anchor == 'charger' && _anchor == 'controller';
    if (_soc != null && !replace) return;
    _soc = pct.clamp(0, 100).toDouble();
    _anchor = anchor;
    _ahSinceFull = (100 - _soc!) * pack.ahPerPct;
    _dirty = true;
    _publish();
  }

  void _full(DateTime at) {
    _soc = 100;
    _ahSinceFull = 0;
    _anchor = 'full';
    _lastFull = at;
    _restCheck = false;
    _dirty = true;
    _publish();
  }

  /// [ah] into the pack (negative = out).
  void _apply(double ah, {bool charging = false}) {
    final soc = _soc;
    if (soc == null) return;
    final cap = charging || _charging ? math.max(99.0, soc) : 100.0;
    final next = soc + ah / pack.ahPerPct;
    _soc = next.clamp(0, cap).toDouble();
    _ahSinceFull = math.max(0, _ahSinceFull - ah);
    _dirty = true;
  }

  void _publish() {
    final soc = _soc;
    if (soc == null) return;
    final at = _now();
    void put(String k, Object? v) =>
        _writer.put(k, v, quality: quality, source: source, at: at);
    put(Keys.batterySocPct, (soc * 10).round() / 10);
    put(Keys.batterySocSource, 'estimate');
    put(Keys.batterySocAnchor, _anchor);
    put(Keys.batteryAhSinceFull, (_ahSinceFull * 10).round() / 10);
  }

  // ---- saving ---------------------------------------------------------

  Future<void> _restore() async {
    final Map<String, Object?>? m;
    try {
      m = await store?.read();
    } on Object {
      return;
    }
    if (m == null || m['v'] != storeVersion) return;
    final at = DateTime.tryParse('${m['at']}');
    final soc = (m['soc'] as num?)?.toDouble();
    if (at == null || soc == null) return;
    final now = _now();
    final off = now.difference(at);
    if (off > maxSaveAge || off.isNegative) return;
    final lastFull = DateTime.tryParse('${m['lastFull']}');
    final days = off.inMinutes / (60 * 24);
    final lostPctRated = pack.chemistry.selfDischargePerDay * days;
    _soc = (soc - lostPctRated / pack.usableFraction).clamp(0, 100).toDouble();
    _ahSinceFull = ((m['ahSinceFull'] as num?)?.toDouble() ?? 0) +
        lostPctRated / 100 * pack.ratedAh;
    _anchor = m['anchor'] as String?;
    _lastFull = lastFull;
    _chargerAh = (m['chargerAh'] as num?)?.toDouble();
    _restCheck = off >= restAfter &&
        (lastFull == null || now.difference(lastFull) >= surfaceCharge);
    _dirty = days > 0;
  }

  Future<void> _save() async {
    final soc = _soc, s = store;
    if (soc == null || s == null) return;
    _savedAt = _now();
    _dirty = false;
    try {
      await s.write({
        'v': storeVersion,
        'at': _savedAt!.toIso8601String(),
        'soc': soc,
        'ahSinceFull': _ahSinceFull,
        'anchor': _anchor,
        'lastFull': _lastFull?.toIso8601String(),
        'chargerAh': _chargerAh,
      });
    } on Object {
      _dirty = true;
    }
  }
}
