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
    );
  }
}

/// A charger on the bus (the Lester over BLE): its output voltage and
/// current (positive into the pack), charging, AC, stage, its Ah counter,
/// minutes charging, battery probe and its own SOC estimate.
///
/// Its SOC counts only while it is plugged in: unplugged, it is whatever
/// it said at the end of the last charge (33 % on the cart on ACC,
/// 2026-11-05), not the pack now.
class ChargerPackAdapter implements PackAdapter {
  const ChargerPackAdapter();

  @override
  PackRole get role => PackRole.charger;

  @override
  List<String> get inputs => const [
        Keys.chargerVolts,
        Keys.chargerAmps,
        Keys.chargerCharging,
        Keys.chargerAcPresent,
        Keys.chargerStage,
        Keys.chargerAmpHours,
        Keys.chargerMinutesCharging,
        Keys.chargerSocPct,
        Keys.chargerBatteryTempC,
      ];

  @override
  PackReading? read(PackBusRead read, DateTime now) => _read(read, false);

  @override
  PackReading? lastKnown(PackBusRead read) => _read(read, true);

  PackReading? _read(PackBusRead read, bool stale) {
    final signals = {for (final k in inputs) k: _pick(read, k, stale)};
    final s = _newest(signals.values);
    if (s == null) return null;
    double? n(String k) => signals[k]?.asDouble;
    final charging = signals[Keys.chargerCharging]?.asBool;
    final ac = signals[Keys.chargerAcPresent]?.asBool;
    final plugged = ac ?? ((charging ?? false) ? true : null);
    final temp = n(Keys.chargerBatteryTempC);
    return PackReading(
      at: s.timestamp,
      source: s.source,
      quality: s.quality,
      voltage: n(Keys.chargerVolts),
      current: n(Keys.chargerAmps),
      charging: charging,
      plugged: plugged,
      stage: signals[Keys.chargerStage]?.asString,
      chargeAh: n(Keys.chargerAmpHours),
      chargeMinutes: n(Keys.chargerMinutesCharging),
      soc: (plugged ?? false) ? n(Keys.chargerSocPct) : null,
      socKind: SocKind.estimated,
      tempsC: [if (temp != null) temp],
    );
  }
}
