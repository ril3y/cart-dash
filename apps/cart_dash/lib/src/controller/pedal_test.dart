/// The parked pedal test's guide (docs/specs/2026-11-26-drive-modes.md,
/// section 13): which hold to do next, whether the pedal is steady, and the
/// completed holds for comparing runs.
///
/// Plain Dart. It only observes readings (the launch capture's records);
/// nothing here writes to the controller. The probe and its restore stay on
/// the reviewed one-shot command path.
///
/// Fail closed: a safety reading (direction, motor speed, active fault,
/// park brake) that is missing, stale or unexpected stops the run; so does
/// a gap in the readings or a clock that goes backwards. A stopped run
/// never resumes: a new run must be started.
library;

/// One reading from a launch capture record.
class PedalSample {
  const PedalSample({
    required this.monoMs,
    required this.signal,
    required this.opening,
    required this.forward,
    required this.reverse,
    required this.motorRpm,
    required this.activeFault,
    required this.parkBrake,
    this.delivered = true,
  });

  final int monoMs;

  /// The record reached the app promptly ([fromRecord]'s `dms` within the
  /// age limit). A late record's readings are all missing.
  final bool delivered;

  /// Thro1Signal, volts.
  final double? signal;

  /// ThroOpening, percent.
  final double? opening;

  /// FwdDI / RevDI: exactly 0 or 1, else null.
  final bool? forward, reverse;
  final double? motorRpm;
  final int? activeFault;

  /// The verified park brake input (true: on).
  final bool? parkBrake;

  bool get neutral => forward == false && reverse == false;

  /// Every safety reading is present, fresh and as required: neutral,
  /// motor exactly 0, no active fault, park brake on.
  bool get safe => unsafeReason == null;

  /// What is wrong with the safety readings (null: [safe]).
  String? get unsafeReason {
    if (forward == null || reverse == null) return 'direction unknown';
    if (!neutral) return 'direction is not neutral';
    if (motorRpm == null) return 'motor speed unknown';
    if (motorRpm != 0) return 'the motor turned';
    if (activeFault == null) return 'fault state unknown';
    if (activeFault != 0) return 'controller fault $activeFault';
    if (parkBrake == null) return 'park brake unknown';
    if (parkBrake != true) return 'park brake is off';
    return null;
  }

  /// From `LaunchCapture.recordOf` (`{'m': mono ms, 'v': {name: [value,
  /// raw, updatedAge, readAge]}, 'in': {'park_brake': [on, raw, age]}}`);
  /// null if it isn't one.
  ///
  /// Only fresh readings count: an entry carrying a status (stale,
  /// rejected, failed: longer than four fields), with no age, a negative
  /// age, or a non-finite value reads as missing (null), never as its
  /// retained value; so does one whose age at delivery (its age plus the
  /// record's snapshot-to-delivery delay `dms`) is over [maxAgeMs]. A
  /// record without a valid `dms` has no fresh readings at all.
  static PedalSample? fromRecord(Map<String, Object?> r, {int maxAgeMs = 600}) {
    final m = r['m'], v = r['v'], dms = r['dms'];
    if (m is! int || v is! Map) return null;
    final delivered = dms is int && dms >= 0 && dms <= maxAgeMs;
    double? read(String n) {
      if (!delivered) return null;
      final e = v[n];
      if (e is! List || e.length != 4) return null;
      final x = e[0], age = e[2];
      if (x is! num || !x.isFinite) return null;
      if (age is! int || age < 0 || age + dms > maxAgeMs) return null;
      return x.toDouble();
    }

    bool? bit(String n) => switch (read(n)) {
          0 => false,
          1 => true,
          _ => null,
        };

    bool? park() {
      if (!delivered) return null;
      final ins = r['in'];
      final e = ins is Map ? ins['park_brake'] : null;
      if (e is! List || e.length != 3) return null;
      final on = e[0], age = e[2];
      if (on is! bool || age is! int || age < 0 || age + dms > maxAgeMs) {
        return null;
      }
      return on;
    }

    final fault = read('ActiveFault');
    return PedalSample(
      monoMs: m,
      signal: read('Thro1Signal'),
      opening: read('ThroOpening'),
      forward: bit('FwdDI'),
      reverse: bit('RevDI'),
      motorRpm: read('MotorSpeed'),
      activeFault: fault == null || fault != fault.roundToDouble()
          ? null
          : fault.toInt(),
      parkBrake: park(),
      delivered: delivered,
    );
  }
}

/// A step of the run: hold at [target] volts, or foot off ([target] null).
class PedalStep {
  const PedalStep.hold(double this.target, this.name, this.rep);
  const PedalStep.footOff(this.rep)
      : target = null,
        name = 'foot off';
  final double? target;
  final String name;
  final int rep;
  bool get isHold => target != null;
}

class PedalTestConfig {
  const PedalTestConfig({
    this.targets = const [
      (1.50, 'below half'),
      (1.90, 'half'),
      (2.30, 'above half'),
    ],
    this.reps = 3,
    this.band = 0.05,
    this.steadyRange = 0.03,
    this.window = const Duration(seconds: 1),
    this.holdFor = const Duration(seconds: 5),
    this.footOffFor = const Duration(seconds: 2),
    this.maxGap = const Duration(milliseconds: 600),
    this.maxAge = const Duration(milliseconds: 600),
    this.matchVolts = 0.01,
  });

  /// Pedal voltages to hold at, around the half-pedal point (about 1.93 V
  /// on the owner's cart, where the probe changes the map most).
  final List<(double, String)> targets;
  final int reps;

  /// How close to the target counts (± volts).
  final double band;

  /// Steady: the pedal voltage moved at most this much over [window].
  final double steadyRange;
  final Duration window;

  /// Steady time needed at each hold (consecutive).
  final Duration holdFor;

  /// Opening 0 for this long ends a foot-off step.
  final Duration footOffFor;

  /// A longer gap between readings (or a clock going back) stops the run.
  /// Measured on the owner's cart while capturing: about 5.6 records a
  /// second, gaps up to 369 ms.
  final Duration maxGap;

  /// A reading older than this at delivery (its age plus the record's
  /// `dms`) reads as missing. Measured: up to 367 ms.
  final Duration maxAge;

  /// Two runs' mean pedal voltages at a target closer than this count as
  /// matched; otherwise the comparison is marked inconclusive.
  final double matchVolts;
}

/// The run's progress ([PedalTestRun.status]).
enum PedalRunStatus { running, done, stopped }

/// One completed hold: its readings (pedal volts, opening %).
class PedalHold {
  const PedalHold(this.target, this.rep, this.readings);
  final double target;
  final int rep;
  final List<(double, double)> readings;
}

/// One guided run. Feed it samples in order ([add]); it advances through
/// the steps and keeps each hold's steady, in-band readings once the hold
/// completes (a hold cut short leaves nothing).
class PedalTestRun {
  PedalTestRun({this.config = const PedalTestConfig()})
      : steps = [
          for (var r = 1; r <= config.reps; r++) ...[
            for (final (t, n) in config.targets) PedalStep.hold(t, n, r),
            PedalStep.footOff(r),
          ]
        ];

  final PedalTestConfig config;
  final List<PedalStep> steps;
  int _step = 0;
  PedalRunStatus status = PedalRunStatus.running;

  /// Why the run stopped.
  String? stopReason;
  final _window = <PedalSample>[];
  int? _steadySince;
  final _current = <(double, double)>[];
  PedalSample? last;

  /// Completed holds.
  final holds = <PedalHold>[];

  PedalStep? get step => status == PedalRunStatus.running ? steps[_step] : null;
  int get stepIndex => _step;

  /// Steady time so far in the current step.
  Duration get progress => _steadySince == null || last == null
      ? Duration.zero
      : Duration(milliseconds: last!.monoMs - _steadySince!);

  Duration get needed {
    final s = step;
    return s == null || s.isHold ? config.holdFor : config.footOffFor;
  }

  /// The pedal voltage moved at most [PedalTestConfig.steadyRange] over the
  /// last [PedalTestConfig.window] (and the window is nearly full).
  bool get steady {
    if (_window.length < 2) return false;
    final span = _window.last.monoMs - _window.first.monoMs;
    if (span < config.window.inMilliseconds * 0.8) return false;
    final v = [for (final s in _window) s.signal].whereType<double>().toList();
    if (v.length != _window.length) return false;
    final lo = v.reduce((a, b) => a < b ? a : b);
    final hi = v.reduce((a, b) => a > b ? a : b);
    return hi - lo <= config.steadyRange + 1e-9;
  }

  /// The current pedal voltage is within the step's band.
  bool get inBand {
    final s = step, v = last?.signal;
    if (s == null || v == null || !s.isHold) return false;
    return (v - s.target!).abs() <= config.band + 1e-9;
  }

  void stop(String why) {
    if (status != PedalRunStatus.running) return;
    status = PedalRunStatus.stopped;
    stopReason = why;
    _current.clear();
  }

  void _restartHold() {
    _steadySince = null;
    _current.clear();
  }

  void add(PedalSample s) {
    if (status != PedalRunStatus.running) return;
    final prev = last;
    if (prev != null) {
      final gap = s.monoMs - prev.monoMs;
      if (gap <= 0) return stop('the reading clock went backwards');
      if (gap > config.maxGap.inMilliseconds) {
        return stop('a gap in the readings ($gap ms)');
      }
    }
    last = s;
    final unsafe = s.unsafeReason;
    if (unsafe != null) return stop(unsafe);
    final st = steps[_step];
    // Unknown pedal feedback: the run cannot guide, so it stops (foot off).
    if (s.signal == null) return stop('pedal reading missing');
    if (s.opening == null) return stop('throttle opening reading missing');
    _window
      ..add(s)
      ..removeWhere((x) => s.monoMs - x.monoMs > config.window.inMilliseconds);
    final ok = st.isHold ? (steady && inBand) : s.opening == 0;
    if (!ok) return _restartHold();
    _steadySince ??= s.monoMs;
    if (st.isHold) _current.add((s.signal!, s.opening!));
    if (progress >= needed) {
      if (st.isHold) {
        holds.add(PedalHold(st.target!, st.rep, List.of(_current)));
      }
      _restartHold();
      _window.clear();
      if (++_step >= steps.length) status = PedalRunStatus.done;
    }
  }

  /// Completed holds summarised per target.
  Map<double, PedalTargetStat> stats() => statsOf(holds);
}

/// The completed holds at one target, across a run.
class PedalTargetStat {
  const PedalTargetStat(
      this.holds, this.readings, this.meanSignal, this.meanOpening);
  final int holds, readings;
  final double meanSignal, meanOpening;

  Map<String, Object?> toJson() => {
        'holds': holds,
        'readings': readings,
        'signal': meanSignal,
        'opening': meanOpening,
      };

  static PedalTargetStat? fromJson(Object? j) {
    if (j is! Map) return null;
    final h = j['holds'], n = j['readings'], s = j['signal'], o = j['opening'];
    if (h is! int || n is! int || s is! num || o is! num) return null;
    return PedalTargetStat(h, n, s.toDouble(), o.toDouble());
  }
}

Map<double, PedalTargetStat> statsOf(List<PedalHold> holds) {
  final by = <double, List<PedalHold>>{};
  for (final h in holds) {
    if (h.readings.isNotEmpty) (by[h.target] ??= []).add(h);
  }
  final keys = by.keys.toList()..sort();
  final out = <double, PedalTargetStat>{};
  for (final k in keys) {
    final r = [for (final h in by[k]!) ...h.readings];
    out[k] = PedalTargetStat(
      by[k]!.length,
      r.length,
      r.map((x) => x.$1).reduce((a, b) => a + b) / r.length,
      r.map((x) => x.$2).reduce((a, b) => a + b) / r.length,
    );
  }
  return out;
}

/// A finished run, kept for comparison.
class PedalRunResult {
  const PedalRunResult({
    required this.label,
    required this.at,
    required this.targets,
    required this.complete,
    this.capture,
    this.session,
    this.stopReason,
  });

  /// The tune as shown when the run started (the service's last reading,
  /// not a fresh verification).
  final String label;
  final DateTime at;
  final Map<double, PedalTargetStat> targets;
  final bool complete;

  /// The launch capture file the run's readings came from.
  final String? capture;

  /// The controller session the run was made in.
  final String? session;
  final String? stopReason;

  Map<String, Object?> toJson() => {
        'label': label,
        'at': at.toIso8601String(),
        'complete': complete,
        'capture': capture,
        'session': session,
        'stopReason': stopReason,
        'targets': {
          for (final e in targets.entries)
            e.key.toStringAsFixed(2): e.value.toJson()
        },
      };

  static PedalRunResult? fromJson(Object? j) {
    if (j is! Map) return null;
    final label = j['label'], at = DateTime.tryParse('${j['at']}');
    final t = j['targets'];
    if (label is! String || at == null || t is! Map) return null;
    final targets = <double, PedalTargetStat>{};
    for (final e in t.entries) {
      final k = double.tryParse('${e.key}');
      final v = PedalTargetStat.fromJson(e.value);
      if (k != null && v != null) targets[k] = v;
    }
    String? str(String k) => j[k] is String ? j[k] as String : null;
    return PedalRunResult(
      label: label,
      at: at,
      targets: targets,
      complete: j['complete'] == true,
      capture: str('capture'),
      session: str('session'),
      stopReason: str('stopReason'),
    );
  }
}
