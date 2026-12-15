import 'dart:async';
import 'dart:math' as math;

import 'package:vehicle_bus/vehicle_bus.dart';

/// The pack's chemistry, as the cart profile names it.
enum PackChemistry {
  flooded('Flooded lead-acid',
      chargeEfficiency: .85,
      selfDischargePerDay: .3,
      cellVolts: 2,
      taperCellVolts: 2.40,
      taperC: .02),
  agm('AGM',
      chargeEfficiency: .90,
      selfDischargePerDay: .1,
      cellVolts: 2,
      taperCellVolts: 2.35,
      taperC: .02),
  gel('Gel',
      chargeEfficiency: .90,
      selfDischargePerDay: .1,
      cellVolts: 2,
      taperCellVolts: 2.35,
      taperC: .02),
  lithium('Lithium (LiFePO4)',
      chargeEfficiency: .99,
      selfDischargePerDay: .05,
      cellVolts: 3.2,
      taperCellVolts: 3.45,
      taperC: .05),

  /// Not known: every chemistry-dependent inference is off (no rest
  /// voltage, absorption, taper, self-discharge, charge efficiency, health
  /// or maintenance). Only a measured SOC (a BMS) is passed through; the
  /// dash estimates nothing, so its charge level and range show as
  /// unavailable rather than guessed.
  unknown('Unknown',
      chargeEfficiency: null,
      selfDischargePerDay: null,
      cellVolts: null,
      taperCellVolts: null,
      taperC: null);

  const PackChemistry(
    this.label, {
    required this.chargeEfficiency,
    required this.selfDischargePerDay,
    required this.cellVolts,
    required this.taperCellVolts,
    required this.taperC,
  });

  /// Nominal volts per cell (cells in series = nominal pack volts / this).
  /// Null (with every other constant here) for [unknown].
  final double? cellVolts;

  /// Full by taper (a charge with no stages to say so): the charge current
  /// has fallen to [taperC] × the rated Ah or less while the pack is at
  /// [taperCellVolts] per cell or more (the absorption voltage).
  final double? taperCellVolts;
  final double? taperC;

  final String label;

  /// Share of the charger's amp-hours that ends up stored (lead-acid
  /// gasses part of it away).
  final double? chargeEfficiency;

  /// Self-discharge, % of rated capacity per day.
  final double? selfDischargePerDay;

  /// The dash knows this chemistry's constants.
  bool get isKnown => this != unknown;

  bool get isLeadAcid => this == flooded || this == agm || this == gel;

  /// Never equalized or watered. Unknown is neither sealed nor flooded:
  /// no maintenance advice either way.
  bool get isSealed => this == agm || this == gel || this == lithium;

  /// The profile's `battery.chemistry`: `flooded` when missing (what older
  /// builds assumed, so an existing cart keeps it); a value the dash does
  /// not know is [unknown], never a guess.
  static PackChemistry parse(String? s) => switch (s?.toLowerCase()) {
        null => flooded,
        'flooded' => flooded,
        'agm' => agm,
        'gel' => gel,
        'lithium' || 'lifepo4' || 'li' => lithium,
        _ => unknown,
      };
}

/// The traction pack, from the cart profile's `battery` block.
class PackModel {
  const PackModel({
    this.chemistry = PackChemistry.flooded,
    this.nominalV = 48,
    this.seriesCells,
    this.ratedAh = 220,
    this.usableFraction = .5,
    this.invertCurrent = false,
  });

  final PackChemistry chemistry;
  final double nominalV;
  final int? seriesCells;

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

  /// Configured cells in series, or a count inferred from known chemistry.
  /// Unknown chemistry alone supplies no count.
  int? get cells {
    final per = chemistry.cellVolts;
    return seriesCells ??
        (per == null ? null : math.max(1, (nominalV / per).round()));
  }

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

/// A store that can durably write the last estimate in the same synchronous
/// turn as a pack cutover. The caller receives every write failure.
abstract interface class BatteryCheckpointStore
    implements BatteryEstimateStore {
  void writeCheckpoint(Map<String, Object?> state);
}

/// The dash's state of charge (`battery.soc_pct`), from the pack model
/// only (`battery.*`, docs/specs/2026-10-27-pack-data-model.md): it never
/// names a device. A measured SOC (a BMS, a shunt) is passed through as it
/// is; otherwise coulomb counting pinned to known points
/// (docs/specs/2026-10-27-battery-sources.md, step 1).
///
/// - Counts `battery.current` (draw is negative) every [countEvery] while
///   not charging, from the bus's latest reading (the bus only notifies on
///   a change, so a steady draw is never "sent" again); a reading older
///   than [maxGap] or stale is not counted. While `battery.state` is
///   `charging` it counts the `battery.charge_ah` steps instead (a device's
///   counter, or the charge current counted by the pack model), times the
///   chemistry's charge efficiency, capped at 99 % until the charge is
///   known to be done.
/// - Full: a measured SOC of 100; a charge seen on this plug-in that its
///   device says ended `complete` (`battery.charge_outcome`) with the pack
///   seen at the chemistry's `taperCellVolts` within [absorbedWithin] of
///   the end, while topping (or charging, from a device without phases):
///   the device's algorithm finishing is not by itself a full pack; or,
///   on a cart with no device that can report charge phases
///   ([phaseCapable] false), the taper: the charge current at or
///   under the chemistry's `taperC` × rated Ah while the voltage is at its
///   `taperCellVolts`, for [taperHold]. No device name or stage name is
///   read here. A device's own estimated SOC is never "full" by itself
///   (a charger said 100 at plug-in and through bulk on an 82 % pack,
///   2026-12-14), so a 100 neither seeds nor fills.
/// - Rest voltage (lead-acid): after [restAfter] off, at under [restAmps],
///   not charging, and not within [surfaceCharge] of a full charge, the
///   first voltage that is plausible (within 30 % of nominal) and holds
///   within [restSpread] for [restSettle] moves the estimate half way to
///   the voltage's SOC (all the way from a `controller` seed). One reading
///   is not enough: the first one after the controller wakes can read
///   35-46 V on a pack that rests at 50 V (2026-11-06).
/// - First start with nothing saved: a device's SOC (`battery.device_soc_*`;
///   the charger's while plugged in); the controller's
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
    this.taperHold = const Duration(minutes: 5),
    this.absorbedWithin = const Duration(minutes: 30),
    this.phaseCapable = false,
    this.saveEvery = const Duration(seconds: 30),
    this.publishEvery = const Duration(seconds: 5),
    this.maxSaveAge = const Duration(days: 14),
    this.measuredHold = const Duration(minutes: 2),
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
      bdiWait,
      taperHold,
      absorbedWithin;

  /// A device on this cart can report charge phases (it will say when its
  /// charge is done), so the taper rule is off even while it is silent.
  final bool phaseCapable;
  final Duration maxSaveAge;

  /// Unknown chemistry: how long a measured SOC stands with no newer
  /// measurement. Nothing carries it forward (no counting, no model), so
  /// after this it is withdrawn rather than shown as if current.
  final Duration measuredHold;
  final double restAmps, restSpread, bdiFrozenAh;

  static const source = 'battery.estimate';

  /// 2: since 2026-12-14. A version-1 "full" or "charger" anchor may be
  /// the charger's false 100 %; it is restored as `unverified`.
  static const storeVersion = 2;

  final VehicleBus _bus;
  final BusWriter _writer;
  final DateTime Function() _now;

  BusSubscription? _sub;
  Timer? _tick, _count;
  bool _started = false;
  bool _stopped = false;
  Future<void>? _saving;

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

  // The charge Ah counter's source (a new source is a new baseline), and
  // since when the charge has tapered.
  String? _chargeAhSource;
  DateTime? _taperSince;

  // This plug-in: a charge was seen, when the pack was last seen at the
  // absorption voltage while topping, and the time of the last charge
  // outcome taken (each is taken once).
  bool _chargedThisPlug = false;
  DateTime? _absorbedAt;
  DateTime? _outcomeTaken;

  /// The current estimate (null until seeded).
  double? get soc => _soc;
  double get ahSinceFull => _ahSinceFull;
  String? get anchor => _anchor;

  static const _keys = [
    Keys.batteryCurrent,
    Keys.batteryVoltage,
    Keys.batteryState,
    Keys.batteryPlugged,
    Keys.batteryChargeOutcome,
    Keys.batteryChargeAh,
    Keys.batteryDeviceSocPct,
    Keys.batteryDeviceSocKind,
    Keys.batteryDeviceSocRole,
  ];

  Future<void> start() async {
    if (_started) return;
    _started = true;
    _startedAt = _now();
    await _restore();
    if (_stopped) return;
    _sub = _bus.subscribe(_keys);
    _sub!.signals.listen(_onSignal);
    _count = Timer.periodic(countEvery, (_) {
      _countAmps();
      _checkRest();
    });
    _tick = Timer.periodic(publishEvery, (_) {
      _seedFromBdi();
      _expireMeasured();
      _publish();
      final saved = _savedAt;
      if (_dirty && (saved == null || _now().difference(saved) >= saveEvery)) {
        unawaited(_save());
      }
    });
    _publish();
  }

  Future<void> stop() async {
    _stopped = true;
    _tick?.cancel();
    _tick = null;
    _count?.cancel();
    _count = null;
    await _sub?.cancel();
    _sub = null;
    await _saving;
    if (_dirty) await _save();
  }

  // ---- inputs ---------------------------------------------------------

  bool get _charging {
    final s = _bus.latest(Keys.batteryState);
    return s != null && s.isFresh && s.value == 'charging';
  }

  bool get _plugged {
    final s = _bus.latest(Keys.batteryPlugged);
    return _charging || (s != null && s.isFresh && (s.asBool ?? false));
  }

  /// Draw now (positive), from a fresh reading no older than [maxGap].
  double? get _amps {
    final s = _bus.latest(Keys.batteryCurrent);
    final into = s?.asDouble;
    if (s == null || !s.isFresh || into == null) return null;
    if (_now().difference(s.timestamp) > maxGap) return null;
    return -into;
  }

  String? _text(String key) {
    final s = _bus.latest(key);
    return s != null && s.isFresh ? s.asString : null;
  }

  void _onSignal(Signal s) {
    if (!s.isFresh) return;
    switch (s.key) {
      case Keys.batteryVoltage:
        _checkAbsorbed(s);
        _onVolts(s);
      case Keys.batteryDeviceSocPct:
        _relayOnly ? _reconcileMeasured() : _onDeviceSoc(s);
      case Keys.batteryDeviceSocKind:
      case Keys.batteryDeviceSocRole:
        // A reading can turn measured (or change device) at the same
        // percentage: the bus sends no new value event for that.
        if (_relayOnly) _reconcileMeasured();
      case Keys.batteryChargeOutcome:
        _onOutcome(s);
      case Keys.batteryState:
        if (s.value == 'charging') {
          _chargedThisPlug = true;
        } else {
          _taperSince = null;
        }
      case Keys.batteryPlugged:
        if (s.value == false) _resetPlug();
      case Keys.batteryChargeAh:
        _onChargeAh(s);
    }
  }

  /// A device's SOC: a measured one is the SOC; an estimated one seeds
  /// (the charger's outranks the controller's BDI) and, at 100 while
  /// plugged in, is a full charge.
  void _onDeviceSoc(Signal s) {
    final v = s.asDouble;
    if (v == null) return;
    final role = _text(Keys.batteryDeviceSocRole);
    if (_text(Keys.batteryDeviceSocKind) == 'measured') {
      _measured = role ?? 'bms';
      _measuredAt = s.timestamp;
      if (v >= 100) {
        _full(s.timestamp);
      } else {
        _soc = v.clamp(0, 100).toDouble();
        _ahSinceFull = (100 - _soc!) * pack.ahPerPct;
        _anchor = 'measured';
        _dirty = true;
      }
      _publish();
      return;
    }
    _measured = null;
    if (role == 'controller') {
      _onBdi(v);
      return;
    }
    // A 100 never seeds and never fills: it is the charger's leftover
    // figure (it says 100 at plug-in and through bulk), not the pack.
    if (v < 100) _seed(v, role ?? 'charger');
  }

  /// A charge outcome (each one once, by its time): `complete`, after a
  /// charge seen on this plug-in that took the pack to the chemistry's
  /// absorption voltage, is a full charge. Anything else leaves the
  /// counted estimate as it is.
  void _onOutcome(Signal s) {
    final now = _now();
    // Each outcome is taken once, within a charge episode and a clock era:
    // a cleared outcome starts a new episode, and a watermark the dash
    // clock has gone back past belongs to the old era.
    if (s.value == null || (_outcomeTaken?.isAfter(now) ?? false)) {
      _outcomeTaken = null;
    }
    if (s.value == null) return;
    // An outcome dated in the future is not believed (nor remembered).
    if (s.timestamp.isAfter(now)) return;
    if (_relayOnly) _reconcileMeasured();
    final taken = _outcomeTaken;
    if (taken != null && !s.timestamp.isAfter(taken)) return;
    _outcomeTaken = s.timestamp;
    final absorbed = _absorbedAt;
    final reached = absorbed != null &&
        !absorbed.isAfter(s.timestamp) &&
        s.timestamp.difference(absorbed) <= absorbedWithin;
    final full =
        s.value == 'complete' && _plugged && _chargedThisPlug && reached;
    _resetPlug();
    if (full) _full(s.timestamp);
    // The charge's final SOC, tied to its outcome (later readings, a
    // drive away or a rest correction, are not the charge's).
    // Unknown chemistry: only a measurement taken within [measuredHold]
    // before the outcome is the charge's (never one from after it, nor the
    // held display value).
    final soc = _relayOnly ? _measurementBefore(s.timestamp) : _soc;
    if (soc != null) {
      _writer.put(Keys.batteryChargeEndSocPct, (soc * 10).round() / 10,
          quality: quality, source: source, at: s.timestamp);
    }
  }

  /// Unknown chemistry: recent measured SOCs, sorted by their own time
  /// (one per time: of two observed at the same time, the one delivered
  /// last).
  final _recentMeasured = <(DateTime, double)>[];

  void _noteMeasurement(DateTime at, double pct) {
    var i = _recentMeasured.length;
    while (i > 0 && _recentMeasured[i - 1].$1.isAfter(at)) {
      i--;
    }
    if (i > 0 && _recentMeasured[i - 1].$1 == at) {
      _recentMeasured[i - 1] = (at, pct);
    } else {
      _recentMeasured.insert(i, (at, pct));
    }
    // Kept a while past the hold, for an outcome that arrives late.
    final keepFrom = _recentMeasured.last.$1.subtract(measuredHold * 4);
    _recentMeasured.removeWhere((m) => m.$1.isBefore(keepFrom));
  }

  /// The measurement with the latest time in [at] - [measuredHold] .. [at]
  /// (both ends included), or null.
  double? _measurementBefore(DateTime at) {
    for (final (t, v) in _recentMeasured.reversed) {
      if (t.isAfter(at)) continue;
      return at.difference(t) <= measuredHold ? v : null;
    }
    return null;
  }

  /// Unknown chemistry: brings the relayed SOC in line with the latest
  /// device reading on the bus, taken as a whole (value, kind, role and
  /// its own time). The bus refreshes an unchanged value's time, or its
  /// kind, without a value event, so this runs on every kind or role
  /// change, every tick and before an outcome. Only a fresh measured
  /// reading counts. One observed before the one shown goes into the
  /// history only: the shown time never goes backwards.
  void _reconcileMeasured() {
    final now = _now();
    // The dash clock went back: what was observed "later" belongs to the
    // old clock era and must not hold off readings in the new one.
    final shownAt = _measuredAt;
    if (shownAt != null && shownAt.isAfter(now)) _measuredAt = null;
    _recentMeasured.removeWhere((m) => m.$1.isAfter(now));
    final latest = _bus.latest(Keys.batteryDeviceSocPct);
    final v = latest?.asDouble;
    if (latest == null || !latest.isFresh || v == null) return;
    if (_text(Keys.batteryDeviceSocKind) != 'measured') return;
    final at = latest.timestamp;
    // An observation dated in the future is not believed (nor kept).
    if (at.isAfter(now)) return;
    final pct = v.clamp(0, 100).toDouble();
    final role = _text(Keys.batteryDeviceSocRole) ?? 'bms';
    _noteMeasurement(at, pct);
    final shown = _measuredAt;
    if (shown != null && at.isBefore(shown)) return;
    if (now.difference(at) > measuredHold) return;
    if (shown == at && _soc == pct && _measured == role) return;
    _measuredAt = at;
    _measured = role;
    if (pct >= 100) {
      _full(at);
      return;
    }
    _soc = pct;
    _ahSinceFull = (100 - pct) * pack.ahPerPct;
    _anchor = 'measured';
    _dirty = true;
    _publish();
  }

  void _resetPlug() {
    _chargedThisPlug = false;
    _absorbedAt = null;
  }

  /// A fresh voltage at the chemistry's absorption level, measured while
  /// this charge was topping (or charging, when no phase is reported).
  void _checkAbsorbed(Signal s) {
    final v = s.asDouble;
    if (v == null || !_charging) return;
    final phase = _text(Keys.batteryChargePhase);
    if (phase != null && phase != 'topping') return;
    final perCell = pack.chemistry.taperCellVolts, cells = pack.cells;
    // An unknown chemistry has no absorption voltage: a charge it ends is
    // logged as complete without claiming the pack is full.
    if (perCell == null || cells == null) return;
    if (v < perCell * cells) return;
    if (_now().difference(s.timestamp) > maxGap) return;
    _absorbedAt = s.timestamp;
  }

  /// The role of a measured SOC passed through (null: the estimate).
  String? _measured;

  /// When the last measured SOC was taken.
  DateTime? _measuredAt;

  /// An unknown chemistry: the dash infers nothing, it only relays a fresh
  /// measured SOC.
  bool get _relayOnly => !pack.chemistry.isKnown;

  /// Unknown chemistry: drops a measured SOC once [measuredHold] has passed
  /// with no newer one, and clears it on the bus.
  void _expireMeasured() {
    if (!_relayOnly) return;
    // A steady reader refreshes it here; anything else (a lapsed or an
    // estimated reading) does not, and the held one runs out its hold.
    _reconcileMeasured();
    if (_soc == null) return;
    final at = _measuredAt;
    if (at != null &&
        !_now().difference(at).isNegative &&
        _now().difference(at) <= measuredHold) {
      return;
    }
    _soc = null;
    _anchor = null;
    _measured = null;
    final when = _now();
    for (final k in [
      Keys.batterySocPct,
      Keys.batterySocAnchor,
      Keys.batteryAhSinceFull
    ]) {
      _writer.put(k, null, quality: quality, source: source, at: when);
    }
  }

  /// Full by taper, for a charge no device reports phases for (one that
  /// does says when its charge is over).
  void _checkTaper(DateTime now) {
    final phased = phaseCapable || _text(Keys.batteryChargePhase) != null;
    if (!_charging || phased || _soc == null || _soc! >= 100) {
      _taperSince = null;
      return;
    }
    final v = _bus.latest(Keys.batteryVoltage);
    final a = _bus.latest(Keys.batteryCurrent);
    final volts = v != null && v.isFresh ? v.asDouble : null;
    final amps = a != null && a.isFresh ? a.asDouble : null;
    final c = pack.chemistry;
    final perCell = c.taperCellVolts, taperC = c.taperC, cells = pack.cells;
    final tapered = volts != null &&
        amps != null &&
        perCell != null &&
        taperC != null &&
        cells != null &&
        volts >= perCell * cells &&
        amps <= taperC * pack.ratedAh;
    if (!tapered) {
      _taperSince = null;
      return;
    }
    final since = _taperSince ??= now;
    if (now.difference(since) >= taperHold) {
      _taperSince = null;
      _full(now);
    }
  }

  void _countAmps() {
    final now = _now(), from = _countedTo, a = _amps;
    _checkTaper(now);
    // A steady voltage sends no event, but its time moves on each reading:
    // look at the latest on every tick (a silent sensor's does not move).
    final v = _bus.latest(Keys.batteryVoltage);
    if (v != null && v.isFresh) _checkAbsorbed(v);
    // The charger counts while it charges; the controller's current then
    // is only its own idle draw.
    _countedTo = a == null || _charging ? null : now;
    if (from == null || a == null || _charging) return;
    final dt = now.difference(from);
    if (dt <= Duration.zero || dt > maxGap) return;
    final ah = a * dt.inMicroseconds / Duration.microsecondsPerHour;
    // Unknown chemistry: neither direction is counted. Regen into the pack
    // has no known efficiency, and a counted value would no longer be the
    // measurement it is published as.
    if (_relayOnly) return;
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

  void _onChargeAh(Signal s) {
    final v = s.asDouble;
    if (v == null) return;
    // Another counter (the device's after the pack model's own, or back)
    // is a new baseline, not a step.
    final same = s.source == _chargeAhSource;
    _chargeAhSource = s.source;
    final last = same ? _chargerAh : null;
    _chargerAh = v;
    _dirty = true;
    // Counted only while charging: the counter also moves (or resets) as a
    // charge starts and ends. A lower count is a new charge, counted from
    // zero.
    if (!_charging) return;
    final step = last == null ? 0.0 : (v >= last ? v - last : v);
    if (step <= 0) return;
    // Unknown chemistry: how much of the charger's Ah is stored is not
    // known, so none is credited (a measured SOC corrects the pack).
    final efficiency = pack.chemistry.chargeEfficiency;
    if (efficiency == null) return;
    _apply(step * efficiency, charging: true);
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
    final s = _bus.latest(Keys.batteryVoltage);
    final v = s?.asDouble;
    if (s == null || !s.isFresh || v == null) return;
    if ((v - first.$1).abs() > restSpread ||
        s.timestamp.difference(first.$2) < restSettle) {
      return;
    }
    _restCheck = false;
    _restFirst = null;
    final cells = pack.cells;
    if (cells == null) return;
    final target = pack.dashFromTrue(restVoltsToTruePct(v / cells));
    final soc = _soc;
    // A BDI seed is a guess, and an unverified one may be wrong: the rest
    // voltage replaces them.
    final replace = _anchor == 'controller' || _anchor == 'unverified';
    _soc = soc == null || replace ? target : (soc + target) / 2;
    _anchor = 'rest_voltage';
    _dirty = true;
    _publish();
  }

  // ---- the estimate ---------------------------------------------------

  void _seed(double? pct, String anchor) {
    // An unknown chemistry has no defensible anchor: a charger's or the
    // controller's percentage assumes one. Only a measured SOC sets it.
    if (pct == null || !pack.chemistry.isKnown) return;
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
    // A relayed measurement keeps its own time: republishing it must not
    // make it look newer than it is.
    final when = _relayOnly ? (_measuredAt ?? _now()) : _now();
    void put(String k, Object? v) =>
        _writer.put(k, v, quality: quality, source: source, at: when);
    put(Keys.batterySocPct, (soc * 10).round() / 10);
    put(Keys.batterySocSource, _measured ?? 'estimate');
    put(Keys.batterySocAnchor, _anchor);
    put(Keys.batteryAhSinceFull, (_ahSinceFull * 10).round() / 10);
  }

  // ---- saving ---------------------------------------------------------

  Future<void> _restore() async {
    // Nothing saved can be carried forward without self-discharge figures;
    // a measured SOC republishes on its own.
    final selfDischarge = pack.chemistry.selfDischargePerDay;
    if (selfDischarge == null) return;
    final Map<String, Object?>? m;
    try {
      m = await store?.read();
    } on Object {
      return;
    }
    final version = m?['v'];
    if (m == null || (version != storeVersion && version != 1)) return;
    final at = DateTime.tryParse('${m['at']}');
    final soc = (m['soc'] as num?)?.toDouble();
    if (at == null || soc == null) return;
    final now = _now();
    final off = now.difference(at);
    if (off > maxSaveAge || off.isNegative) return;
    final lastFull = DateTime.tryParse('${m['lastFull']}');
    final days = off.inMinutes / (60 * 24);
    final lostPctRated = selfDischarge * days;
    _soc = (soc - lostPctRated / pack.usableFraction).clamp(0, 100).toDouble();
    _ahSinceFull = ((m['ahSinceFull'] as num?)?.toDouble() ?? 0) +
        lostPctRated / 100 * pack.ratedAh;
    _anchor = m['anchor'] as String?;
    _lastFull = lastFull;
    // Saved before 2026-12-14: a "full" (or a charger seed) may be the
    // charger's false 100 %. Unverified: no surface-charge hold, and the
    // next rest voltage replaces it instead of averaging with it.
    if (version == 1 && (_anchor == 'full' || _anchor == 'charger')) {
      _anchor = 'unverified';
      _lastFull = null;
      _dirty = true;
    }
    _chargerAh = (m['chargerAh'] as num?)?.toDouble();
    _chargeAhSource = m['chargeAhSource'] as String?;
    final full = _lastFull;
    _restCheck = off >= restAfter &&
        (full == null || now.difference(full) >= surfaceCharge);
    _dirty = _dirty || days > 0;
  }

  Map<String, Object?> _snapshot(DateTime at) => {
        'v': storeVersion,
        'at': at.toIso8601String(),
        'soc': _soc,
        'ahSinceFull': _ahSinceFull,
        'anchor': _anchor,
        'lastFull': _lastFull?.toIso8601String(),
        'chargerAh': _chargerAh,
        'chargeAhSource': _chargeAhSource,
      };

  /// Apply calls this immediately before its synchronous database commit.
  /// An unfinished restore or write must settle first. A failed checkpoint
  /// leaves the estimate dirty and available for a retry.
  void checkpoint() {
    final s = store;
    if (s == null) return;
    if (_sub == null || _stopped || _saving != null) {
      throw StateError('Battery estimator is busy or stopped');
    }
    if (!_dirty || _soc == null) return;
    if (s is! BatteryCheckpointStore) {
      throw UnsupportedError('Battery store cannot checkpoint synchronously');
    }
    final at = _now();
    s.writeCheckpoint(_snapshot(at));
    _dirty = false;
    _savedAt = at;
  }

  Future<void> _save() =>
      _saving ??= _saveBestEffort().whenComplete(() => _saving = null);

  Future<void> _saveBestEffort() async {
    final s = store;
    if (_soc == null || s == null) return;
    final at = _now();
    _savedAt = at;
    _dirty = false;
    try {
      await s.write(_snapshot(at));
    } on Object {
      _dirty = true;
    }
  }
}
