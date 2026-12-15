import 'package:vehicle_bus/vehicle_bus.dart';

import 'pack_fusion.dart';

/// The value of [key] when it is fresh (or, with [stale], when it is
/// stale: the last known), else null.
Signal? _pick(PackBusRead read, String key, bool stale) {
  final s = read(key);
  return s != null && s.isStale == stale && s.value != null ? s : null;
}

/// The newest of [signals] (time, quality, source of the reading).
Signal? _newest(Iterable<Signal?> signals) {
  Signal? best;
  for (final s in signals) {
    if (s != null && (best == null || s.timestamp.isAfter(best.timestamp))) {
      best = s;
    }
  }
  return best;
}

/// The motor controller (EXCAR): `pack.voltage`, `pack.current` and the
/// BDI (`pack.soc_pct`, estimated).
///
/// `pack.current` is draw positive on the bus (the cart profile's
/// `invertPackCurrent` is applied once, where the controller's readings
/// enter the bus, so the Controller page, the power meter and this agree);
/// here it becomes the pack's convention, positive into the pack.
///
/// A lone voltage that jumps more than [spikeVolts] from the last one
/// while the current moved less than [spikeAmps] is held back until a
/// second reading confirms it: the cart logged one 40.98 V between 49.97
/// and 50.07 V at about 0 A, a second either side (2026-11-06). A real
/// step (load, or a long gap such as a wake) comes with a current change
/// or repeats. After [spikeReset] without a reading the next one is taken
/// as it is.
///
/// With `ctrl.link` `off` (cable there, controller silent: key off) or
/// `none` (no cable) it says nothing at all, not even its last values:
/// there is no controller to have read them from (as the dash blanks the
/// controller's own figures then).
class ControllerPackAdapter implements PackAdapter {
  ControllerPackAdapter({
    this.spikeVolts = 3,
    this.spikeAmps = 30,
    this.spikeReset = const Duration(seconds: 30),
  });

  final double spikeVolts, spikeAmps;
  final Duration spikeReset;

  // The last accepted voltage reading (volts, draw amps, time) and one
  // held back, waiting for a second reading.
  (double, double, DateTime)? _ok;
  (double, DateTime)? _held;
  DateTime? _seen;

  @override
  PackRole get role => PackRole.controller;

  @override
  Set<PackField> get supports =>
      const {PackField.voltage, PackField.current, PackField.soc};

  @override
  List<String> get inputs => const [
        Keys.packVoltage,
        Keys.packCurrent,
        Keys.packSocPct,
        Keys.ctrlLink
      ];

  /// [v] measured at [at], with the draw [a] beside it: accepted, or the
  /// last good voltage while it waits for confirmation.
  double _voltage(double v, double? a, DateTime at) {
    if (at == _seen) return _held == null ? v : _ok!.$1;
    _seen = at;
    final ok = _ok;
    if (ok == null || at.difference(ok.$3) > spikeReset) {
      _held = null;
      _ok = (v, a ?? 0, at);
      return v;
    }
    final held = _held;
    final jump = (v - ok.$1).abs() > spikeVolts;
    final loadMoved = a != null && (a - ok.$2).abs() >= spikeAmps;
    if (!jump || loadMoved || (held != null && (v - held.$1).abs() <= 1)) {
      _held = null;
      _ok = (v, a ?? ok.$2, at);
      return v;
    }
    _held = (v, at);
    return ok.$1;
  }

  @override
  PackReading? read(PackBusRead read, DateTime now) => _read(read, false);

  @override
  PackReading? lastKnown(PackBusRead read) => _read(read, true);

  PackReading? _read(PackBusRead read, bool stale) {
    final link = read(Keys.ctrlLink)?.value;
    if (link == 'off' || link == 'none') return null;
    final v = _pick(read, Keys.packVoltage, stale);
    final a = _pick(read, Keys.packCurrent, stale);
    final soc = _pick(read, Keys.packSocPct, stale);
    final s = _newest([v, a, soc]);
    if (s == null) return null;
    final draw = a?.asDouble;
    final volts = v?.asDouble;
    return PackReading(
      at: s.timestamp,
      source: s.source,
      quality: s.quality,
      voltage: volts == null
          ? null
          : stale
              ? (_ok?.$1 ?? volts)
              : _voltage(volts, draw, v!.timestamp),
      // 0 stays 0 (not −0.0, which prints as "-0.0").
      current: draw == null ? null : (draw == 0 ? 0.0 : -draw),
      soc: soc?.asDouble,
      socKind: SocKind.estimated,
      point: MeasurementPoint.controllerInput,
      fieldAt: {
        if (v != null) PackField.voltage: v.timestamp,
        if (a != null) PackField.current: a.timestamp,
        if (soc != null) PackField.soc: soc.timestamp,
      },
    );
  }
}

/// The Lester charger on the bus (`charger.*`, from [ChargerBusSource]):
/// its output voltage and current (positive into the pack), charging, AC,
/// stage, its Ah counter, minutes charging, battery probe and its own SOC
/// estimate. Everything the dash knows about how a Lester charges lives
/// here; what leaves is device-neutral ([ChargePhase], [ChargeOutcome]).
///
/// - **Phase:** from its charge-phase code when it sends one (bulk is the
///   main charge; absorb, finish and further phases are topping; equalize
///   and balance only count as maintaining after the charge, when the code
///   says the charge is over). Without the code, from the stage name; a
///   `balance` before this plug-in's charge has completed is taken as a
///   charge, not maintenance (2026-12-01: "balance" at 12 A, 52 V, 848 min
///   left, at the start of a charge).
/// - **Outcome:** a Lester ends a charge in `finish` (pulses of up to 8 A
///   to 61-63 V, 45-103 min on this cart), then goes `idle` with AC still
///   there. `complete` once it has been in finish for [finishHold] and
///   goes idle; `interrupted` when it goes idle (or AC goes) before that;
///   `fault` when it reported a fault during the charge; `unknown` when
///   the dash arrived part way through finish and cannot tell how long it
///   ran. A charge the dash never saw has no outcome. Finish counts only
///   as long as the dash watched it: after a gap of more than
///   [continuityGap] in its status (link lost, head unit asleep; its
///   heartbeat of volts, amps, AC and fault does not say what stage it is
///   in) or a
///   clock step back, the charge is followed as if just arrived. A fault
///   reported at any point, the last reading included, makes it `fault`.
/// - Its SOC counts only while it is plugged in: unplugged, it is whatever
///   it said at the end of the last charge (33 % on the cart on ACC,
///   2026-11-05), not the pack now. (It also says 100 at plug-in and all
///   through bulk; the estimate never takes a device's 100 as full.)
class LesterPackAdapter implements PackAdapter {
  LesterPackAdapter({
    this.finishHold = const Duration(minutes: 20),
    this.continuityGap = const Duration(minutes: 2),
  });

  /// How long finish must run for the charge to count as complete.
  final Duration finishHold;

  /// Readings further apart than this break the watch on a charge (the
  /// Lester is polled every few seconds).
  final Duration continuityGap;

  DateTime? _lastSeen;

  // This plug-in's charge, as seen: running, when finish began (and
  // whether the dash saw it begin, or arrived during it), a fault, and how
  // it ended.
  bool _inCharge = false;
  DateTime? _finishSince;
  bool _sawBeforeFinish = false;

  // A gap in the readings since the last stage that settles it: an end
  // seen now could have come from anything in between.
  bool _unwatched = false;
  bool _faulted = false;
  ChargeOutcome? _outcome;
  DateTime? _outcomeAt;

  @override
  PackRole get role => PackRole.charger;

  @override
  Set<PackField> get supports => const {
        PackField.voltage,
        PackField.current,
        PackField.charging,
        PackField.plugged,
        PackField.stage,
        PackField.phase,
        PackField.outcome,
        PackField.chargeAh,
        PackField.chargeMinutes,
        PackField.soc,
        PackField.temp,
      };

  @override
  List<String> get inputs => const [
        Keys.chargerVolts,
        Keys.chargerAmps,
        Keys.chargerCharging,
        Keys.chargerAcPresent,
        Keys.chargerStage,
        Keys.chargerPhase,
        Keys.chargerLedFault,
        Keys.chargerAmpHours,
        Keys.chargerMinutesCharging,
        Keys.chargerSocPct,
        Keys.chargerBatteryTempC,
      ];

  @override
  PackReading? read(PackBusRead read, DateTime now) => _read(read, false);

  @override
  PackReading? lastKnown(PackBusRead read) => _read(read, true);

  ChargePhase? _phase(int? code, String? stage) {
    final post = stage == 'equalize' || stage == 'balance';
    if (code != null) {
      if (code < 0) return post ? ChargePhase.maintaining : ChargePhase.idle;
      return code == 0 ? ChargePhase.charging : ChargePhase.topping;
    }
    return switch (stage) {
      null => null,
      'idle' => ChargePhase.idle,
      'bulk' => ChargePhase.charging,
      'equalize' || 'balance' => _outcome == ChargeOutcome.complete
          ? ChargePhase.maintaining
          : ChargePhase.charging,
      'absorb' || 'finish' => ChargePhase.topping,
      final String name when name.startsWith('phase ') => ChargePhase.topping,
      // A name this adapter does not know says nothing.
      _ => null,
    };
  }

  void _end(ChargeOutcome outcome, DateTime at) {
    _inCharge = false;
    _finishSince = null;
    _sawBeforeFinish = false;
    _unwatched = false;
    _faulted = false;
    _outcome = outcome;
    _outcomeAt = at;
  }

  /// Follows this plug-in's charge from a fresh reading.
  ///
  /// [at] is the newest reading of any kind (its heartbeat carries AC and
  /// faults, which can end a charge by themselves); [statusAt] the newest
  /// of its status (stage, phase code, charging), the only thing that
  /// says what stage it is in, so the only thing that earns finish time.
  void _follow(ChargePhase? phase, String? stage, bool? plugged, bool fault,
      {required DateTime at, DateTime? statusAt}) {
    if (_inCharge && fault) _faulted = true;
    if (plugged == false) {
      if (_inCharge) {
        _end(_faulted ? ChargeOutcome.fault : ChargeOutcome.interrupted, at);
      }
      return;
    }
    if (statusAt == null) return;
    final last = _lastSeen;
    if (last != null &&
        (statusAt.isBefore(last) ||
            statusAt.difference(last) > continuityGap)) {
      // Not watched in between: what finish there was is unproven.
      if (_inCharge) {
        _finishSince = null;
        _sawBeforeFinish = false;
        _unwatched = true;
      }
    }
    _lastSeen = statusAt;
    at = statusAt;
    switch (phase) {
      case null:
        return;
      case ChargePhase.charging || ChargePhase.topping:
        if (!_inCharge) {
          _inCharge = true;
          _outcome = null;
          _outcomeAt = null;
        }
        if (fault) _faulted = true;
        if (stage == 'finish') {
          _finishSince ??= at;
        } else {
          // Bulk or absorb (again): finish has not begun, or began over.
          _finishSince = null;
          _sawBeforeFinish = true;
          _unwatched = false;
        }
      case ChargePhase.idle || ChargePhase.maintaining:
        if (!_inCharge) return;
        final since = _finishSince;
        _end(
            _faulted
                ? ChargeOutcome.fault
                : since != null && at.difference(since) >= finishHold
                    ? ChargeOutcome.complete
                    : (since != null && !_sawBeforeFinish) ||
                            (since == null && _unwatched)
                        ? ChargeOutcome.unknown
                        : ChargeOutcome.interrupted,
            at);
    }
  }

  PackReading? _read(PackBusRead read, bool stale) {
    final signals = {for (final k in inputs) k: _pick(read, k, stale)};
    final s = _newest(signals.values);
    if (s == null) return null;
    double? n(String k) => signals[k]?.asDouble;
    final charging = signals[Keys.chargerCharging]?.asBool;
    final ac = signals[Keys.chargerAcPresent]?.asBool;
    final plugged = ac ?? ((charging ?? false) ? true : null);
    final temp = n(Keys.chargerBatteryTempC);
    final stage = signals[Keys.chargerStage]?.asString;
    final code = n(Keys.chargerPhase)?.round();
    final phase = _phase(code, stage);
    if (!stale) {
      // The charger watched is its status (stage, phase code, charging:
      // every few seconds, values unchanged or not), not its heartbeat
      // (volts, amps, AC, fault) alone.
      final status = _newest([
        signals[Keys.chargerStage],
        signals[Keys.chargerPhase],
        signals[Keys.chargerCharging],
      ]);
      final fault = signals[Keys.chargerLedFault]?.value != null;
      _follow(status == null ? null : phase, stage, plugged, fault,
          at: s.timestamp, statusAt: status?.timestamp);
    }
    DateTime? t(String k) => signals[k]?.timestamp;
    return PackReading(
      at: s.timestamp,
      source: s.source,
      quality: s.quality,
      point: MeasurementPoint.chargerOutput,
      voltage: n(Keys.chargerVolts),
      current: n(Keys.chargerAmps),
      charging: charging,
      plugged: plugged,
      stage: stage,
      phase: phase,
      outcome: _outcome,
      outcomeAt: _outcomeAt,
      chargeAh: n(Keys.chargerAmpHours),
      chargeMinutes: n(Keys.chargerMinutesCharging),
      soc: (plugged ?? false) ? n(Keys.chargerSocPct) : null,
      socKind: SocKind.estimated,
      tempsC: [if (temp != null) temp],
      fieldAt: {
        for (final (f, k) in [
          (PackField.voltage, Keys.chargerVolts),
          (PackField.current, Keys.chargerAmps),
          (PackField.charging, Keys.chargerCharging),
          (PackField.plugged, Keys.chargerAcPresent),
          (PackField.stage, Keys.chargerStage),
          (
            PackField.phase,
            code != null ? Keys.chargerPhase : Keys.chargerStage
          ),
          (PackField.chargeAh, Keys.chargerAmpHours),
          (PackField.chargeMinutes, Keys.chargerMinutesCharging),
          (PackField.soc, Keys.chargerSocPct),
          (PackField.temp, Keys.chargerBatteryTempC),
        ])
          if (t(k) case final at?) f: at,
      },
    );
  }
}
