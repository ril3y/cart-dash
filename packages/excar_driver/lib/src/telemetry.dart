import 'dart:async';
import 'dart:math' as math;

import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_tables/excar_tables.dart';

import 'blocks.dart';
import 'controller.dart';
import 'plausibility.dart';

/// ~10 Hz lane: what the driving view needs.
const List<String> kFastVars = [
  'DCVoltage',
  'DCCurrent',
  'MotorSpeed',
  'VehSpeedKmh',
  'ThroOpening',
  'MotorCurrent',
];

/// ~1 Hz lane: temperatures, supplies, SOC, direction inputs, fault code,
/// runtime and odometer. Inputs from the active input map (park brake,
/// ...) are added per connection with [PollerConfig.withSlowVars].
const List<String> kSlowVars = [
  'IGBTTemperature',
  'MotorTemperature',
  'BoardTemperature',
  'KSIVoltage',
  'CtrlPwrVoltage',
  'BatBdiPercentage',
  'FwdDI',
  'RevDI',
  'ActiveFault',
  'OperatingTime',
  'TotalMeater',
];

/// Python `telemetry.TELEMETRY_VARS` (used for byte-identical replays).
const List<String> kPythonTelemetryVars = [
  'DCVoltage',
  'KSIVoltage',
  'DCCurrent',
  'MotorSpeed',
  'ThroOpening',
  'IGBTTemperature',
  'MotorTemperature',
  'ActiveFault',
  'FwdDI',
  'RevDI',
  'MotDirReq',
  'VehSpeedKmh',
];

enum ReadingStatus {
  /// Passed the gates and is younger than the lane's stale age.
  fresh,

  /// Showing the last good value: too old, the read failed, or the newest
  /// sample was rejected. UI greys it.
  stale,

  /// Never had a good value.
  missing,
}

class Reading {
  const Reading({
    required this.name,
    required this.status,
    this.raw,
    this.value,
    this.unit,
    this.label,
    this.updatedAt,
    this.note,
  });

  final String name;
  final ReadingStatus status;

  /// Last *accepted* raw/scaled value (never a rejected one).
  final int? raw;
  final num? value;
  final String? unit;
  final String? label;
  final DateTime? updatedAt;

  /// Why it is stale ("rejected: jump", "read failed", "old").
  final String? note;

  bool get isFresh => status == ReadingStatus.fresh;

  Reading copyWith({ReadingStatus? status, String? note}) => Reading(
      name: name,
      status: status ?? this.status,
      raw: raw,
      value: value,
      unit: unit,
      label: label,
      updatedAt: updatedAt,
      note: note ?? this.note);

  @override
  String toString() => 'Reading($name=$value${unit ?? ''} ${status.name}'
      '${note == null ? '' : ' $note'})';
}

class ExcarSnapshot {
  const ExcarSnapshot(
      this.time, this.cycle, this.readings, this.speedFromRpmKmh);
  final DateTime time;
  final int cycle;
  final Map<String, Reading> readings;

  /// Vehicle speed derived from MotorSpeed (gear ratio, tyre diameter); for
  /// cross-checking VehSpeedKmh. Null when MotorSpeed is not fresh.
  final double? speedFromRpmKmh;

  Reading? operator [](String name) => readings[name];
}

/// Connection state reported by [ExcarPoller].
enum PollerState { running, lost, stopped }

class PollerConfig {
  const PollerConfig({
    this.fastPeriod = const Duration(milliseconds: 100),
    this.fastStaleAfter = const Duration(seconds: 1),
    this.slowStaleAfter = const Duration(seconds: 5),
    this.slowBlocksPerCycle = 1,
    this.gearRatio = 14.2,
    this.tyreDiameterM = 0.58,
    this.fastVars = kFastVars,
    this.slowVars = kSlowVars,
    this.rules = kDefaultRules,
  });

  final Duration fastPeriod;
  final Duration fastStaleAfter;
  final Duration slowStaleAfter;

  /// Slow blocks read per fast cycle (round-robin), so each slow value is
  /// refreshed about once a second without starving the fast lane.
  final int slowBlocksPerCycle;
  final double gearRatio;
  final double tyreDiameterM;
  final List<String> fastVars;
  final List<String> slowVars;
  final Map<String, PlausibilityRule> rules;

  /// This config with [extra] appended to the slow lane (names already in
  /// either lane are not added twice).
  PollerConfig withSlowVars(Iterable<String> extra) => PollerConfig(
        fastPeriod: fastPeriod,
        fastStaleAfter: fastStaleAfter,
        slowStaleAfter: slowStaleAfter,
        slowBlocksPerCycle: slowBlocksPerCycle,
        gearRatio: gearRatio,
        tyreDiameterM: tyreDiameterM,
        fastVars: fastVars,
        slowVars: [
          ...slowVars,
          for (final n in extra.toSet())
            if (!slowVars.contains(n) && !fastVars.contains(n)) n,
        ],
        rules: rules,
      );
}

/// Polls the fast lane every [PollerConfig.fastPeriod] plus slow blocks
/// round-robin, gates every value, and emits [ExcarSnapshot]s. Fault reads
/// and other bulk work can run concurrently on the controller: they queue on
/// the bulk lane and interleave between live transactions.
class ExcarPoller {
  ExcarPoller(this.controller,
      {this.config = const PollerConfig(), DateTime Function()? clock})
      : _now = clock ?? DateTime.now {
    final t = controller.table;
    if (t == null) throw StateError('connect() the controller first');
    _table = t;
    final fast = [
      for (final n in config.fastVars)
        if (t.contains(n)) t[n]
    ];
    final slow = [
      for (final n in config.slowVars)
        if (t.contains(n)) t[n]
    ];
    _fastBlocks = planBlocks(fast, controller.maxChunk);
    _slowBlocks = planBlocks(slow, controller.maxChunk);
    for (final v in [...fast, ...slow]) {
      _gates[v.name] =
          PlausibilityGate.forVar(v, controller.scales, rules: config.rules);
      _fastNames[v.name] = fast.contains(v);
      _readings[v.name] =
          Reading(name: v.name, status: ReadingStatus.missing, unit: v.unit);
    }
  }

  final ExcarController controller;
  final PollerConfig config;
  final DateTime Function() _now;
  late final VarTable _table;
  late final List<ReadBlock> _fastBlocks;
  late final List<ReadBlock> _slowBlocks;
  final _gates = <String, PlausibilityGate>{};
  final _fastNames = <String, bool>{};
  final _readings = <String, Reading>{};
  final _snapshots = StreamController<ExcarSnapshot>.broadcast();
  final _states = StreamController<PollerState>.broadcast();
  int _slowCursor = 0;
  int _cycle = 0;
  bool _running = false;
  int rejectedSamples = 0;

  Stream<ExcarSnapshot> get snapshots => _snapshots.stream;
  Stream<PollerState> get states => _states.stream;
  List<ReadBlock> get fastBlocks => _fastBlocks;
  List<ReadBlock> get slowBlocks => _slowBlocks;
  bool get isRunning => _running;

  /// One cycle: all fast blocks + the next slow block(s). Public so tests and
  /// replays can step deterministically.
  Future<ExcarSnapshot> pollOnce() async {
    for (final b in _fastBlocks) {
      await _readBlock(b, TxLane.live);
    }
    for (var i = 0;
        i < config.slowBlocksPerCycle && _slowBlocks.isNotEmpty;
        i++) {
      await _readBlock(
          _slowBlocks[_slowCursor++ % _slowBlocks.length], TxLane.slow);
    }
    // Slow lane complete at least once? (first cycles read all slow blocks)
    if (_cycle == 0) {
      while (_slowCursor < _slowBlocks.length) {
        await _readBlock(_slowBlocks[_slowCursor++], TxLane.slow);
      }
    }
    _cycle++;
    final snap = _snapshot();
    _snapshots.add(snap);
    return snap;
  }

  Future<void> _readBlock(ReadBlock b, TxLane lane) async {
    final at = _now();
    final raw = <String, int>{};
    try {
      final data = await controller.readMem(b.start, b.size, lane: lane);
      controller.decodeBlock(b, data, raw);
    } on Object catch (e) {
      for (final v in b.vars) {
        final r = _readings[v.name]!;
        if (r.status != ReadingStatus.missing) {
          _readings[v.name] =
              r.copyWith(status: ReadingStatus.stale, note: 'read failed');
        }
      }
      // No reply / refused / malformed: the values just go stale.
      if (e is! ExcarTransactionException && e is! ExcarProtocolException) {
        rethrow;
      }
      return;
    }
    for (final v in b.vars) {
      _ingest(v, raw[v.name]!, at);
    }
  }

  void _ingest(VarDef v, int raw, DateTime at) {
    final num value;
    try {
      value = v.scaled(raw, controller.scales);
    } on FormulaException {
      _readings[v.name] =
          _readings[v.name]!.copyWith(note: 'scale unavailable');
      return;
    }
    final verdict = _gates[v.name]!.check(raw, value, at);
    if (verdict != GateVerdict.accept) {
      rejectedSamples++;
      final r = _readings[v.name]!;
      _readings[v.name] = r.copyWith(
          status: r.status == ReadingStatus.missing
              ? ReadingStatus.missing
              : ReadingStatus.stale,
          note: 'rejected: ${verdict.name}');
      return;
    }
    _readings[v.name] = Reading(
      name: v.name,
      status: ReadingStatus.fresh,
      raw: raw,
      value: value,
      unit: v.unit,
      label: v.labelFor(raw),
      updatedAt: at,
    );
  }

  ExcarSnapshot _snapshot() {
    final now = _now();
    final out = <String, Reading>{};
    for (final e in _readings.entries) {
      var r = e.value;
      final maxAge =
          _fastNames[e.key]! ? config.fastStaleAfter : config.slowStaleAfter;
      if (r.status == ReadingStatus.fresh &&
          r.updatedAt != null &&
          now.difference(r.updatedAt!) > maxAge) {
        r = r.copyWith(status: ReadingStatus.stale, note: 'old');
        _readings[e.key] = r;
      }
      out[e.key] = r;
    }
    final rpm = out['MotorSpeed'];
    double? derived;
    if (rpm != null && rpm.isFresh && rpm.value != null) {
      derived = rpm.value! /
          config.gearRatio *
          math.pi *
          config.tyreDiameterM *
          60 /
          1000;
    }
    return ExcarSnapshot(now, _cycle, Map.unmodifiable(out), derived);
  }

  /// Polls until [stop] or until the controller needs a reconnect (then
  /// emits [PollerState.lost] and returns).
  Future<void> run() async {
    if (_running) return;
    _running = true;
    _states.add(PollerState.running);
    try {
      while (_running) {
        final sw = Stopwatch()..start();
        await pollOnce();
        if (controller.needsReconnect) {
          _states.add(PollerState.lost);
          return;
        }
        final left = config.fastPeriod - sw.elapsed;
        if (left > Duration.zero) await Future<void>.delayed(left);
      }
      _states.add(PollerState.stopped);
    } finally {
      _running = false;
    }
  }

  void stop() => _running = false;

  Future<void> dispose() async {
    stop();
    await _snapshots.close();
    await _states.close();
  }

  VarTable get table => _table;
}
