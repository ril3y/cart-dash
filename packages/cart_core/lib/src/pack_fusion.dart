import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

/// Reads the latest value of a bus key (`VehicleBus.latest`).
typedef PackBusRead = Signal? Function(String key);

/// What kind of device a pack reading comes from. The kind, not the make:
/// a JBD and an ECO BMS are both [bms].
enum PackRole { bms, shunt, charger, controller }

/// How far a state of charge can be trusted: [measured] by something that
/// knows the pack (a BMS, a synchronised shunt), or [estimated] from a
/// voltage curve or a count (a charger, the controller's BDI).
enum SocKind { measured, estimated }

/// Where a device measures the pack: at its terminals (a BMS, a shunt), at
/// a charger's output, or at a controller's input. Accessories and cabling
/// sit between them, so a current at one is not the pack's at another.
enum MeasurementPoint { packTerminals, chargerOutput, controllerInput, unknown }

/// What phase a charge is in, in words that fit any charger or BMS. The
/// device's own stage name goes in [PackReading.stage], for display only.
enum ChargePhase {
  idle,

  /// The main charge (bulk, constant current).
  charging,

  /// Absorption or finishing (constant voltage, pulses, top balancing).
  topping,

  /// After a completed charge: float, equalize, balance.
  maintaining,
}

/// How a charge ended, by the device that ran it. [complete] means the
/// device's own algorithm finished; whether the pack is full is the
/// estimate's call, from the chemistry.
enum ChargeOutcome { complete, interrupted, fault, unknown }

/// The fields a [PackReading] can carry: what an adapter [PackAdapter.
/// supports] (whether or not it is connected now) and the time of each.
enum PackField {
  voltage,
  current,
  charging,
  plugged,
  stage,
  phase,
  outcome,
  chargeAh,
  chargeMinutes,
  soc,
  temp,
}

/// One device's view of the pack, in the dash's units and its one sign
/// convention (docs/specs/2026-10-27-pack-data-model.md). Every field is
/// optional: absent means the device does not say, never zero.
class PackReading {
  const PackReading({
    required this.at,
    required this.source,
    this.quality = SignalQuality.live,
    this.voltage,
    this.current,
    this.charging,
    this.plugged,
    this.stage,
    this.chargeAh,
    this.chargeMinutes,
    this.soc,
    this.socKind = SocKind.estimated,
    this.tempsC = const [],
    this.cellsV = const [],
    this.phase,
    this.outcome,
    this.outcomeAt,
    this.packId = mainPack,
    this.point = MeasurementPoint.unknown,
    this.fieldAt = const {},
  });

  /// The one traction pack a cart has today. Readings for another pack
  /// are ignored until aggregation is designed.
  static const mainPack = 'main';

  /// When it was measured (the newest input behind it).
  final DateTime at;

  /// When each field was measured, where it differs from [at] (a device
  /// whose values arrive separately): a voltage update must not make an
  /// older current look new.
  final Map<PackField, DateTime> fieldAt;

  /// When [field] was measured.
  DateTime timeOf(PackField field) => fieldAt[field] ?? at;

  /// Which pack this is ([mainPack]).
  final String packId;

  /// Where the device measures it.
  final MeasurementPoint point;

  /// The bus source of the device (`excar.live`, `charger.sim`, `bms.jbd`):
  /// provenance for every fused value.
  final String source;
  final SignalQuality quality;

  /// Pack voltage, V.
  final double? voltage;

  /// Pack current, A: positive into the pack (charge, regen), negative
  /// out (draw). An adapter converts its device's sign once, here.
  final double? current;

  /// The device says a charge is running. Only a hint for
  /// `battery.state`: the current decides when there is one.
  final bool? charging;

  /// A charger is connected.
  final bool? plugged;

  /// The device's own name for its charge stage: for display and
  /// diagnostics only, never for decisions (use [phase], [outcome]).
  final String? stage;

  /// The charge phase, in device-neutral terms.
  final ChargePhase? phase;

  /// How the last charge on this plug-in ended, and when ([outcomeAt]).
  /// Null while one runs, or when the device cannot tell.
  final ChargeOutcome? outcome;
  final DateTime? outcomeAt;

  /// Ah into the pack this charge, by the device's own counter.
  final double? chargeAh;

  /// How long this charge has run by the device's own count, minutes.
  final double? chargeMinutes;

  /// State of charge, %, and how far to trust it.
  final double? soc;
  final SocKind socKind;
  final List<double> tempsC;
  final List<double> cellsV;
}

/// Turns one device's bus keys (or its driver's readings) into a
/// [PackReading]. Adapters are the only code that knows a device's keys,
/// units and sign; everything after them reads `battery.*`.
abstract interface class PackAdapter {
  PackRole get role;

  /// The fields this device can report, connected or not (what a cart
  /// with it is capable of; [read] says what it has now).
  Set<PackField> get supports;

  /// The bus keys [read] looks at (the fusion re-runs when they change).
  List<String> get inputs;

  /// The device's reading now from fresh values only; null when it says
  /// nothing (link down, asleep).
  PackReading? read(PackBusRead read, DateTime now);

  /// Its last known values (quality stale), for a field no device has
  /// fresh: the dash greys the last value instead of blanking it.
  PackReading? lastKnown(PackBusRead read);
}

/// For a driver that is not on the bus (a BMS or a shunt through its own
/// package): the driver [push]es readings, the fusion takes the newest one
/// that is no older than [maxAge].
class PushedPackAdapter implements PackAdapter {
  PushedPackAdapter(this.role,
      {Set<PackField>? supports, this.maxAge = const Duration(seconds: 10)})
      : supports = supports ?? _typical[role]!;

  /// What a device of each kind usually reports; a driver that reports
  /// more (or less) says so.
  static const _typical = {
    PackRole.bms: {
      PackField.voltage,
      PackField.current,
      PackField.soc,
      PackField.temp,
    },
    PackRole.shunt: {PackField.voltage, PackField.current, PackField.soc},
    PackRole.charger: {
      PackField.voltage,
      PackField.current,
      PackField.charging,
      PackField.plugged,
    },
    PackRole.controller: {PackField.voltage, PackField.current},
  };

  @override
  final PackRole role;

  @override
  final Set<PackField> supports;
  final Duration maxAge;
  PackReading? _last;

  // A driver's call, not a property: it may grow (link state, logging).
  // ignore: use_setters_to_change_properties
  void push(PackReading r) => _last = r;

  /// The link to the device is gone.
  void clear() => _last = null;

  @override
  List<String> get inputs => const [];

  @override
  PackReading? read(PackBusRead read, DateTime now) {
    final r = _last;
    if (r == null || !r.quality.isFresh || now.difference(r.at) > maxAge) {
      return null;
    }
    return r;
  }

  @override
  PackReading? lastKnown(PackBusRead read) {
    final r = _last;
    return r == null
        ? null
        : PackReading(
            at: r.at,
            source: r.source,
            quality: SignalQuality.stale,
            voltage: r.voltage,
            current: r.current,
            plugged: r.plugged,
            stage: r.stage,
            phase: r.phase,
            outcome: r.outcome,
            outcomeAt: r.outcomeAt,
            chargeAh: r.chargeAh,
            chargeMinutes: r.chargeMinutes,
            tempsC: r.tempsC,
            packId: r.packId,
            point: r.point,
            fieldAt: r.fieldAt);
  }
}

/// Values of `battery.state`.
abstract final class PackStates {
  static const charging = 'charging';
  static const discharging = 'discharging';
  static const resting = 'resting';
}

/// Makes one pack out of every device that sees it and publishes it as
/// `battery.*` (docs/specs/2026-10-27-pack-data-model.md).
///
/// - **Per field, the highest-ranked device that has it wins** ([ranks]:
///   data, not code; BMS 100, shunt 90, charger 60, controller 50). A
///   charger's voltage and current rank above the controller's only while
///   it charges (the controller does not see the charge current); idle, it
///   is the last resort (a controller asleep, a charger still reporting).
///   Only fresh readings count; a field nobody has any more goes stale.
///   Each value keeps its device's source and quality.
/// - `battery.state` from `battery.current`: `charging` once above
///   [chargeAmps] for [chargeAfter] while the cart is not moving (regen
///   down a long hill is not a charge), at once when a device also says it
///   is charging; back out once under [holdAmps] for
///   [restAfter] (not while a device still says it is charging and nothing
///   flows out: a charger between stages); `discharging` below
///   −[dischargeAmps]; `resting` otherwise. With no current at all, a
///   device's own "charging" says `charging` (a charger reporting while
///   the controller sleeps); anything else is unknown (stale).
/// - `battery.charge_ah`: the device's counter when one has it, else the
///   charge current counted from where it first rose above [chargeAmps]
///   (source [countSource]).
/// - `battery.device_soc_*`: the best SOC a device reports, measured
///   before estimated, then by rank (the estimate reads it).
class PackFusion {
  PackFusion({
    required VehicleBus bus,
    required BusWriter writer,
    required List<PackAdapter> adapters,
    Map<PackRole, int>? ranks,
    DateTime Function()? clock,
    this.every = const Duration(milliseconds: 250),
    this.chargeAmps = 1,
    this.holdAmps = .5,
    this.dischargeAmps = 1,
    this.chargeAfter = const Duration(seconds: 10),
    this.restAfter = const Duration(seconds: 10),
    this.maxStep = const Duration(seconds: 5),
  })  : _bus = bus,
        _writer = writer,
        adapters = List.unmodifiable(adapters),
        ranks = {...defaultRanks, ...?ranks},
        _now = clock ?? DateTime.now;

  static const defaultRanks = {
    PackRole.bms: 100,
    PackRole.shunt: 90,
    PackRole.charger: 60,
    PackRole.controller: 50,
  };

  /// Source of a `battery.charge_ah` the fusion counted itself.
  static const countSource = 'battery.count';

  final List<PackAdapter> adapters;
  final Map<PackRole, int> ranks;
  final Duration every, chargeAfter, restAfter, maxStep;
  final double chargeAmps, holdAmps, dischargeAmps;

  final VehicleBus _bus;
  final BusWriter _writer;
  final DateTime Function() _now;
  BusSubscription? _sub;
  Timer? _timer;

  final _readings = <PackRole, PackReading>{};
  List<PackReading> _stale = const [];
  String? _state;
  DateTime? _overSince, _underSince, _countedTo;

  /// When the current `charging` state began (a charge episode, whatever
  /// device sees it).
  DateTime? _chargingSince;

  /// The latest time a charge was seen running (an active phase, or the
  /// start of a `charging` state). Never goes back.
  DateTime? _episodeAt;
  double _countedAh = 0;

  /// The latest reading of each device kind (diagnostics, tests).
  PackReading? reading(PackRole role) => _readings[role];

  /// `battery.state` as last decided.
  String? get state => _state;

  void start() {
    if (_timer != null) return;
    final keys = {
      for (final a in adapters) ...a.inputs,
      Keys.speedMph,
    };
    _sub = _bus.subscribe(keys);
    _sub!.batches.listen((_) => update());
    _timer = Timer.periodic(every, (_) => update());
    update();
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _sub?.cancel();
    _sub = null;
  }

  int _rank(PackRole role, PackReading r) {
    final base = ranks[role] ?? 0;
    if (role != PackRole.charger) return base;
    final charging = (r.charging ?? false) || (r.current ?? 0) > chargeAmps;
    return charging ? base : base - 1000;
  }

  /// Reads every adapter and publishes `battery.*` (synchronous; the timer
  /// and bus changes call it, tests and fakes may too).
  void update([DateTime? at]) {
    final now = at ?? _now();
    _readings.clear();
    final ranked = <(int, PackRole, PackReading)>[];
    for (final a in adapters) {
      final r = a.read(_bus.latest, now);
      if (r == null || r.packId != PackReading.mainPack) continue;
      _readings[a.role] = r;
      ranked.add((_rank(a.role, r), a.role, r));
    }
    ranked.sort((a, b) => b.$1.compareTo(a.$1));
    // Last known values, by plain rank, for what nobody has fresh.
    final stale = <PackReading>[
      for (final a in [
        ...adapters
      ]..sort((x, y) => (ranks[y.role] ?? 0).compareTo(ranks[x.role] ?? 0)))
        if (a.lastKnown(_bus.latest) case final r?)
          if (r.packId == PackReading.mainPack) r
    ];
    _stale = stale;

    (PackReading, T)? pick<T>(T? Function(PackReading r) f) {
      for (final (_, _, r) in ranked) {
        final v = f(r);
        if (v != null) return (r, v);
      }
      return null;
    }

    final volts = pick((r) => r.voltage);
    final amps = pick((r) => r.current);
    _put(Keys.batteryVoltage, volts);
    _put(Keys.batteryCurrent, amps);
    _put(Keys.batteryPlugged, pick((r) => r.plugged));
    _put(Keys.batteryStage, pick((r) => r.stage));
    _put(Keys.batteryChargePhase, pick((r) => r.phase?.name));
    _put(Keys.batteryChargeMinutes, pick((r) => r.chargeMinutes));
    _put(
        Keys.batteryTempC,
        pick((r) => r.tempsC.isEmpty
            ? null
            : r.tempsC.reduce((a, b) => a > b ? a : b)));

    _decideState(amps, pick((r) => r.charging), now);
    _putOutcome(ranked);
    final counter = pick((r) => r.chargeAh);
    if (counter != null) {
      _put(Keys.batteryChargeAh, counter);
    } else if (_state == PackStates.charging && amps != null) {
      final (r, _) = amps;
      _writer.put(Keys.batteryChargeAh, (_countedAh * 1000).round() / 1000,
          quality: r.quality, source: countSource, at: now);
    }

    // The best SOC a device reports: measured first, then by rank (the
    // plain rank: a charger's SOC is no worse for it being idle).
    (PackReading, PackRole)? soc;
    int score(PackRole role, PackReading r) =>
        (r.socKind == SocKind.measured ? 1000 : 0) + (ranks[role] ?? 0);
    for (final (_, role, r) in ranked) {
      if (r.soc == null) continue;
      if (soc == null || score(role, r) > score(soc.$2, soc.$1)) {
        soc = (r, role);
      }
    }
    if (soc == null) {
      for (final k in const [
        Keys.batteryDeviceSocPct,
        Keys.batteryDeviceSocKind,
        Keys.batteryDeviceSocRole
      ]) {
        _put(k, null);
      }
    } else {
      final (r, role) = soc;
      _put(Keys.batteryDeviceSocPct, (r, r.soc));
      _put(Keys.batteryDeviceSocKind, (r, r.socKind.name));
      _put(Keys.batteryDeviceSocRole, (r, role.name));
    }
  }

  (PackReading, Object)? _lastKnown(String key) {
    Object? field(PackReading r) => switch (key) {
          Keys.batteryVoltage => r.voltage,
          Keys.batteryCurrent => r.current,
          Keys.batteryPlugged => r.plugged,
          Keys.batteryStage => r.stage,
          Keys.batteryChargePhase => r.phase?.name,
          Keys.batteryChargeAh => r.chargeAh,
          Keys.batteryChargeMinutes => r.chargeMinutes,
          Keys.batteryTempC =>
            r.tempsC.isEmpty ? null : r.tempsC.reduce((a, b) => a > b ? a : b),
          _ => null,
        };
    for (final r in _stale) {
      final v = field(r);
      if (v != null) return (r, v);
    }
    return null;
  }

  void _decideState(
      (PackReading, double)? amps, (PackReading, bool)? hint, DateTime now) {
    final speed = _bus.latest(Keys.speedMph);
    final moving =
        speed != null && speed.isFresh && (speed.asDouble ?? 0).abs() >= 1;
    final was = _state;
    String? next;
    PackReading? from;
    if (amps != null) {
      final (r, a) = amps;
      from = r;
      // Count the charge from where the current first rose, so the 10 s
      // before it is called a charge are in it.
      final countFrom = _countedTo;
      // Only a current measured lately: a held reading of a link that has
      // gone quiet is not a charge.
      if (_overSince != null &&
          countFrom != null &&
          a > 0 &&
          now.difference(r.timeOf(PackField.current)) <= maxStep) {
        final dt = now.difference(countFrom);
        if (dt > Duration.zero && dt <= maxStep) {
          _countedAh += a * dt.inMicroseconds / Duration.microsecondsPerHour;
        }
      }
      final over = a > chargeAmps && !moving;
      if (over) {
        if (_overSince == null) {
          _overSince = now;
          if (was != PackStates.charging) _countedAh = 0;
        }
      } else if (was != PackStates.charging) {
        _overSince = null;
      }
      _countedTo = _overSince == null ? null : now;
      if (a < holdAmps || moving) {
        _underSince ??= now;
      } else {
        _underSince = null;
      }
      final idle =
          a < -dischargeAmps ? PackStates.discharging : PackStates.resting;
      if (was == PackStates.charging) {
        // A device that still says it charges holds a charge through a
        // quiet spell (a charger between stages) unless current flows out.
        final held = (hint?.$2 ?? false) && a >= -dischargeAmps;
        final under = _underSince;
        final out = moving ||
            (!held && under != null && now.difference(under) >= restAfter);
        next = out ? idle : PackStates.charging;
      } else {
        // A device that says it charges, with the current to show it,
        // needs no wait (the wait is for regen, which no device calls a
        // charge).
        final o = _overSince;
        final said = (hint?.$2 ?? false) && over;
        next = said || (o != null && now.difference(o) >= chargeAfter)
            ? PackStates.charging
            : idle;
      }
      if (next != PackStates.charging && !over) _overSince = null;
    } else {
      _overSince = _underSince = _countedTo = null;
      // Only "charging" is news: an idle charger does not know whether
      // the pack is resting or being drawn from.
      if (hint != null && hint.$2) {
        from = hint.$1;
        if (was != PackStates.charging) _countedAh = 0;
        next = PackStates.charging;
      }
    }
    if (next == null || from == null) {
      _put(Keys.batteryState, null);
      return;
    }
    if (next == PackStates.charging && was != PackStates.charging) {
      _chargingSince =
          from.timeOf(amps != null ? PackField.current : PackField.charging);
    } else if (next != PackStates.charging) {
      _chargingSince = null;
    }
    _state = next;
    _writer.put(Keys.batteryState, next,
        quality: from.quality,
        source: from.source,
        at: from.timeOf(amps != null ? PackField.current : PackField.charging));
  }

  /// Publishes [v] with its device's source, quality and time. With no
  /// fresh value: a device's last known one, stale (the dash greys it);
  /// when no device has even that, nothing is known (null, stale).
  void _put(String key, (PackReading, Object?)? v) {
    if (v == null || v.$2 == null) {
      if (key == Keys.batteryState) _state = null;
      final last = _bus.latest(key);
      final old = _lastKnown(key);
      if (old != null) {
        final (r, value) = old;
        final field = _fields[key];
        _writer.put(key, value,
            quality: SignalQuality.stale,
            source: r.source,
            at: field == null ? r.at : r.timeOf(field));
      } else if (last != null && (last.isFresh || last.value != null)) {
        _writer.publish(Signal(
            key: key,
            value: null,
            unit: last.unit,
            quality: SignalQuality.stale,
            timestamp: last.timestamp,
            source: last.source));
      }
      return;
    }
    final (r, value) = v;
    final field = _fields[key];
    _writer.put(key, value,
        quality: r.quality,
        source: r.source,
        at: field == null ? r.at : r.timeOf(field));
  }

  /// `battery.charge_outcome`: how the latest charge episode ended, or
  /// null while one runs (or one ran and no device said how it ended).
  /// The episode boundary is the latest time a device reported an active
  /// phase (charging, topping) or `battery.state` turned `charging` (a
  /// device with no phases: a BMS, a shunt); it is kept through idle and
  /// source loss. Only an outcome after it counts: the newest any device
  /// reports, at the time the charge ended; a past event, it is kept when
  /// its device goes quiet. `maintaining` comes after a charge and never
  /// holds an outcome back.
  void _putOutcome(List<(int, PackRole, PackReading)> ranked) {
    // The latest sign of a charge running, kept through idle and source
    // loss: an outcome from before it belongs to an earlier charge.
    PackReading? runner;
    void seen(DateTime at, PackReading? r) {
      final e = _episodeAt;
      if (e == null || at.isAfter(e)) {
        _episodeAt = at;
        runner = r ?? runner;
      }
    }

    for (final (_, _, r) in ranked) {
      final p = r.phase;
      if (p == ChargePhase.charging || p == ChargePhase.topping) {
        seen(r.timeOf(PackField.phase), r);
      }
    }
    final since = _chargingSince;
    if (since != null) seen(since, null);
    final boundary = _episodeAt;

    PackReading? best;
    for (final (_, _, r) in ranked) {
      final at = r.outcomeAt;
      if (r.outcome == null || at == null) continue;
      if (boundary != null && !at.isAfter(boundary)) continue;
      if (best == null || at.isAfter(best.outcomeAt!)) best = r;
    }
    if (best != null) {
      _writer.put(Keys.batteryChargeOutcome, best.outcome!.name,
          quality: best.quality, source: best.source, at: best.outcomeAt!);
      return;
    }
    final last = _bus.latest(Keys.batteryChargeOutcome);
    if (boundary == null || last == null || last.value == null) return;
    if (last.timestamp.isAfter(boundary)) return;
    final r = runner ?? ranked.firstOrNull?.$3;
    _writer.put(Keys.batteryChargeOutcome, null,
        quality: r?.quality ?? last.quality,
        source: r?.source ?? last.source,
        at: boundary);
  }

  static const _fields = {
    Keys.batteryVoltage: PackField.voltage,
    Keys.batteryCurrent: PackField.current,
    Keys.batteryPlugged: PackField.plugged,
    Keys.batteryStage: PackField.stage,
    Keys.batteryChargePhase: PackField.phase,
    Keys.batteryChargeAh: PackField.chargeAh,
    Keys.batteryChargeMinutes: PackField.chargeMinutes,
    Keys.batteryTempC: PackField.temp,
    Keys.batteryDeviceSocPct: PackField.soc,
    Keys.batteryDeviceSocKind: PackField.soc,
    Keys.batteryDeviceSocRole: PackField.soc,
  };
}
