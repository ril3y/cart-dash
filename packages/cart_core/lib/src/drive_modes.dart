import 'dart:async';

/// Drive modes: the controller's throttle curve, speed-command ramp and
/// forward speed cap, written to RAM only, from the owner's mode selector
/// (docs/specs/2026-11-26-drive-modes.md, section 10). Every rule there is
/// enforced here; nothing writes in the background.
enum DriveMode {
  chill('Chill'),
  standard('Standard'),
  sport('Sport'),
  ludicrous('Ludicrous');

  const DriveMode(this.label);
  final String label;
}

/// The four writable tuning parameters (the controller variable each one
/// is). Only these exist; the controller source maps them to the fixed
/// tuning-write targets.
enum TuningParam {
  throMap1('ThroMap1'),
  throMap('ThroMap'),
  lowAccTime('SpdRefLowAccTime'),
  fwdSpeedLimit('FwdSpeedLimit');

  const TuningParam(this.varName);
  final String varName;
}

/// The pedal calibration settings Cart Dash may write: only the throttle
/// offset (the pedal-offset setting). Separate from [TuningParam] so the
/// modes' vectors, orders and loops never include it.
enum CalibrationParam {
  throOffset('ThroOffset');

  const CalibrationParam(this.varName);
  final String varName;
}

/// The pedal-offset setting's one value: 4 % output as the pedal leaves the
/// dead band (the vendor's remedy for heavy vehicles). The only offsets
/// Cart Dash accepts are the baseline's (0) and this.
const int kPedalOffset = 400;

/// Raw values of the four tuning targets (signed Word16; all positive here).
class TuningVector {
  const TuningVector({
    required this.map1,
    required this.map,
    required this.lowAcc,
    required this.fwdLimit,
  });

  /// `ThroMap1`, % x 100.
  final int map1;

  /// `ThroMap`, % x 100.
  final int map;

  /// `SpdRefLowAccTime`, s x 1000.
  final int lowAcc;

  /// `FwdSpeedLimit`, rpm x RpmScale.
  final int fwdLimit;

  int operator [](TuningParam p) => switch (p) {
        TuningParam.throMap1 => map1,
        TuningParam.throMap => map,
        TuningParam.lowAccTime => lowAcc,
        TuningParam.fwdSpeedLimit => fwdLimit,
      };

  TuningVector withValue(TuningParam p, int raw) => TuningVector(
        map1: p == TuningParam.throMap1 ? raw : map1,
        map: p == TuningParam.throMap ? raw : map,
        lowAcc: p == TuningParam.lowAccTime ? raw : lowAcc,
        fwdLimit: p == TuningParam.fwdSpeedLimit ? raw : fwdLimit,
      );

  Map<String, int> toJson() => {
        'ThroMap1': map1,
        'ThroMap': map,
        'SpdRefLowAccTime': lowAcc,
        'FwdSpeedLimit': fwdLimit,
      };

  static TuningVector fromJson(Map<String, Object?> j) => TuningVector(
        map1: j['ThroMap1']! as int,
        map: j['ThroMap']! as int,
        lowAcc: j['SpdRefLowAccTime']! as int,
        fwdLimit: j['FwdSpeedLimit']! as int,
      );

  @override
  bool operator ==(Object other) =>
      other is TuningVector &&
      other.map1 == map1 &&
      other.map == map &&
      other.lowAcc == lowAcc &&
      other.fwdLimit == fwdLimit;

  @override
  int get hashCode => Object.hash(map1, map, lowAcc, fwdLimit);

  @override
  String toString() => 'TuningVector(${toJson()})';
}

/// The exact vectors for the non-Standard modes (owner decisions
/// 2026-11-26). Standard is the recorded baseline; Chill keeps the
/// baseline's speed cap. Ludicrous only differs from Sport in feel: on the
/// flooded pack, pack power and the low-voltage derate limit both (section
/// 6a); it is for a future LiFePO4 pack.
TuningVector vectorFor(DriveMode m, TuningVector baseline) => switch (m) {
      DriveMode.standard => baseline,
      DriveMode.chill => TuningVector(
          map1: 600, map: 2500, lowAcc: 4500, fwdLimit: baseline.fwdLimit),
      DriveMode.sport =>
        const TuningVector(map1: 3000, map: 6000, lowAcc: 1500, fwdLimit: 6271),
      DriveMode.ludicrous =>
        const TuningVector(map1: 4000, map: 7000, lowAcc: 800, fwdLimit: 6271),
    };

/// The mode [v] is, against [baseline], or null (an unknown tune).
DriveMode? modeOf(TuningVector v, TuningVector baseline) {
  for (final m in DriveMode.values) {
    if (vectorFor(m, baseline) == v) return m;
  }
  return null;
}

/// The controller a baseline belongs to: table, identity words, scales.
class ControllerKey {
  const ControllerKey({
    required this.table,
    required this.identity,
    required this.scales,
    this.board = const {},
  });
  final String table;

  /// The identity words read at fixed addresses (frame, configuration,
  /// software, motor, firmware, encoder).
  final Map<String, int?> identity;
  final Map<String, int> scales;

  /// GETINFO board configuration: protVer, cfgFlags, dataBusWidth.
  final Map<String, int> board;

  Map<String, Object?> toJson() => {
        'table': table,
        'identity': identity,
        'scales': scales,
        'board': board,
      };

  static ControllerKey fromJson(Map<String, Object?> j) => ControllerKey(
        table: j['table']! as String,
        identity: (j['identity']! as Map).cast<String, int?>(),
        scales: (j['scales']! as Map).cast<String, int>(),
        board: ((j['board'] as Map?) ?? const {}).cast<String, int>(),
      );

  @override
  bool operator ==(Object other) =>
      other is ControllerKey &&
      other.table == table &&
      _mapEq(other.identity, identity) &&
      _mapEq(other.scales, scales) &&
      _mapEq(other.board, board);

  @override
  int get hashCode => table.hashCode;

  static bool _mapEq(Map<String, Object?> a, Map<String, Object?> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

/// Throttle calibration raw values (never written; compared before writes).
class TuningCalibration {
  const TuningCalibration(
      {required this.deadband, required this.max, required this.offset});
  final int deadband, max, offset;

  /// 0 <= dead band < max <= 5 V (raw 5/32767 V per count).
  bool get valid => deadband >= 0 && deadband < max && max <= 32767;

  Map<String, int> toJson() =>
      {'ThroDeadband': deadband, 'ThroMax': max, 'ThroOffset': offset};
  static TuningCalibration fromJson(Map<String, Object?> j) =>
      TuningCalibration(
          deadband: j['ThroDeadband']! as int,
          max: j['ThroMax']! as int,
          offset: j['ThroOffset']! as int);

  @override
  bool operator ==(Object other) =>
      other is TuningCalibration &&
      other.deadband == deadband &&
      other.max == max &&
      other.offset == offset;
  @override
  int get hashCode => Object.hash(deadband, max, offset);
}

/// Standard: the controller's own vector, recorded with where it came from.
class TuningBaseline {
  const TuningBaseline({
    required this.key,
    required this.vector,
    required this.calibration,
    required this.recordedAt,
    required this.provenance,
  });
  final ControllerKey key;
  final TuningVector vector;
  final TuningCalibration calibration;
  final DateTime recordedAt;
  final String provenance;

  Map<String, Object?> toJson() => {
        'key': key.toJson(),
        'vector': vector.toJson(),
        'calibration': calibration.toJson(),
        'recordedAt': recordedAt.toIso8601String(),
        'provenance': provenance,
      };

  static TuningBaseline fromJson(Map<String, Object?> j) => TuningBaseline(
        key: ControllerKey.fromJson((j['key']! as Map).cast()),
        vector: TuningVector.fromJson((j['vector']! as Map).cast()),
        calibration:
            TuningCalibration.fromJson((j['calibration']! as Map).cast()),
        recordedAt: DateTime.parse(j['recordedAt']! as String),
        provenance: j['provenance']! as String,
      );
}

/// The one controller the write path supports, pinned (design section 10):
/// table, GETINFO board configuration, identity words, scales and the four
/// targets' width and signedness, plus the reference tune that may be
/// commissioned as Standard. Anything else fails closed.
class TuningWriteProfile {
  const TuningWriteProfile({
    required this.key,
    required this.reference,
    required this.referenceCalibration,
    required this.referenceSource,
  });

  /// The controller: every field must match exactly.
  final ControllerKey key;

  /// The tune read from this controller before any write, independently
  /// more than once ([referenceSource]); the only vector that can be
  /// commissioned as the baseline.
  final TuningVector reference;
  final TuningCalibration referenceCalibration;
  final String referenceSource;

  /// The raw envelope every written value must lie in (the encoder's).
  static bool allowed(TuningVector v) =>
      v.map1 >= 0 &&
      v.map1 <= 10000 &&
      v.map >= 0 &&
      v.map <= 10000 &&
      v.lowAcc >= 500 &&
      v.lowAcc <= 10000 &&
      v.fwdLimit >= 1000 &&
      v.fwdLimit <= 6271;
}

/// The owner's controller (Tercel TFW-P0301, firmware 3.1, configuration
/// 149, software 4.201, motor 19 type 2), as read on 2026-10-17 and
/// 2026-11-26.
const TuningWriteProfile kOwnerControllerProfile = TuningWriteProfile(
  key: ControllerKey(
    table: 'TFW-P0301',
    identity: {
      'frameId': 0,
      'configId': 149,
      'swId': 4,
      'swVer': 201,
      'motId': 19,
      'motType': 2,
      'fwId': 3,
      'fwVer': 1,
      'encType': 1,
    },
    scales: {'RpmScale': 1},
    board: {'protVer': 3, 'cfgFlags': 0, 'dataBusWidth': 1},
  ),
  reference: TuningVector(map1: 1000, map: 3500, lowAcc: 3000, fwdLimit: 5341),
  referenceCalibration:
      TuningCalibration(deadband: 3277, max: 22282, offset: 0),
  referenceSource: 'read 2026-10-17 (Python dump) and 2026-11-26 (launch '
      'capture headers), before any controller write',
);

/// The parked-test probe (design section 13): exactly the reference tune
/// with `ThroMap` 35 % -> 36 %. The only vector besides the modes the
/// writer may target, and only through [DriveModeService.applyProbe].
const TuningVector kProbeVector =
    TuningVector(map1: 1000, map: 3600, lowAcc: 3000, fwdLimit: 5341);

/// Where the baseline and the "Cart Dash has written to this controller"
/// mark live (the app keeps them in a file).
abstract interface class TuningBaselineStore {
  TuningBaseline? load();

  /// Keeps [b] as the baseline; throws if it could not be kept durably
  /// (and then keeps nothing).
  void record(TuningBaseline b);

  /// True once Cart Dash has ever started a tuning write.
  bool get everWritten;

  /// Persists the mark before the first frame; throws if it could not be
  /// kept durably (and then no write may go).
  void markWritten();

  /// Survives a restart (a file); a memory store is for simulation only.
  bool get durable;

  /// A storage problem that blocks every write until repaired, or null.
  String? get fault;
}

/// A [TuningBaselineStore] in memory: simulation and tests only (not
/// [durable] unless a test says so).
class MemoryTuningBaselineStore implements TuningBaselineStore {
  MemoryTuningBaselineStore({this.durable = false});
  TuningBaseline? _b;
  @override
  final bool durable;
  @override
  String? fault;
  @override
  bool everWritten = false;
  @override
  TuningBaseline? load() => _b;
  @override
  void record(TuningBaseline b) => _b = b;
  @override
  void markWritten() => everWritten = true;
}

/// The interlock signals, read from the controller.
class TuningInterlock {
  const TuningInterlock({
    required this.motorRpmRaw,
    required this.throttleRaw,
    required this.throttleSwitch,
    required this.parkBrake,
    required this.activeFault,
    required this.stillFor,
    this.sampleAge = Duration.zero,
    this.maxAge = const Duration(milliseconds: 100),
    this.forward,
    this.reverse,
    this.stillGap,
  });

  /// The sample gap that last restarted the standstill, if one did (shown
  /// in the refusal, to tell a gap from motion).
  final Duration? stillGap;

  /// The direction inputs (`FwdDI`, `RevDI`), or null when not read.
  final bool? forward, reverse;

  /// Neither direction selected, as the controller reports it. A test
  /// precondition for the probe, not a demonstrated torque inhibit.
  bool get neutral => forward == false && reverse == false;

  /// `MotorSpeed` raw (signed; 0 = stopped, forward or reverse).
  final int motorRpmRaw;

  /// `ThroOpening` raw (0 = pedal released).
  final int throttleRaw;

  /// The verified throttle-switch input (false = off), or null when it
  /// can't be read.
  final bool? throttleSwitch;

  /// The verified park-brake input, or null when it can't be read.
  final bool? parkBrake;

  /// `ActiveFault` (0 = none).
  final int activeFault;

  /// How long the motor has been seen at 0 without a gap in the samples.
  final Duration stillFor;

  /// From the first sample's request to when this is judged (and, inside a
  /// write, re-checked at dispatch).
  final Duration sampleAge;

  /// The most [sampleAge] may be: one fast poll cycle (design section 10,
  /// "telemetry younger than one fast cycle"). If the link can't read the
  /// signals that fast, every write is refused.
  final Duration maxAge;

  static const Duration minStill = Duration(seconds: 2);

  /// Why a write may not go now, or null when it may.
  String? get refusal {
    if (sampleAge > maxAge) {
      return 'the interlock samples are older than one poll cycle';
    }
    if (motorRpmRaw != 0) return 'the cart is moving';
    if (stillFor < minStill) {
      final g = stillGap;
      return 'not stopped long enough (still ${stillFor.inMilliseconds} ms'
          '${g == null ? '' : '; a ${g.inMilliseconds} ms gap in the motor '
              'samples restarted it'})';
    }
    if (throttleRaw != 0) return 'the pedal is pressed';
    if (throttleSwitch == null) return 'the throttle switch cannot be read';
    if (throttleSwitch!) return 'the throttle switch is on';
    if (parkBrake == null) return 'the park brake cannot be read';
    if (!parkBrake!) return 'the park brake is off';
    if (activeFault != 0) return 'the controller has an active fault';
    return null;
  }
}

/// How long the motor has been at 0, from samples on one monotonic
/// timebase. Each sample carries when its read was requested and when it
/// completed (the value is from somewhere in between), so continuity is
/// judged conservatively: the gap to the previous sample is this sample's
/// completion minus the previous one's request, and the standstill counts
/// from the first still sample's completion. A gap over [maxGap], a
/// non-zero or unknown sample, or an out-of-order one restarts it.
class StandstillTracker {
  StandstillTracker({this.maxGap = const Duration(milliseconds: 500)});
  final Duration maxGap;
  Duration? _firstDone, _lastReq, _lastDone;

  void note(int? raw, {required Duration requested, required Duration done}) {
    if (raw == null || raw != 0 || done < requested) {
      reset();
      return;
    }
    final lastReq = _lastReq, lastDone = _lastDone;
    if (lastDone != null && done < lastDone) reset(); // out of order
    if (_firstDone == null ||
        lastReq == null ||
        _lastReq == null ||
        done - lastReq > maxGap) {
      if (lastReq != null && _lastReq != null) lastGap = done - lastReq;
      _firstDone = done;
    }
    // The newest moment a still motor is proven: the latest request seen.
    // A sample requested earlier but finishing later (a poll queued behind
    // a write) proves nothing newer and must not move it back.
    final r = _lastReq;
    _lastReq = r == null || requested > r ? requested : r;
    _lastDone = done;
  }

  /// The gap that last restarted the standstill (for the refusal text).
  Duration? lastGap;

  /// The standstill at [now]: zero when the newest sample is older than
  /// [maxGap].
  Duration stillFor(Duration now) {
    final first = _firstDone, lastReq = _lastReq;
    if (first == null || lastReq == null || now - lastReq > maxGap) {
      return Duration.zero;
    }
    final d = now - first;
    return d.isNegative ? Duration.zero : d;
  }

  void reset() {
    _firstDone = null;
    _lastReq = null;
    _lastDone = null;
    lastGap = null; // a restart for another reason: not a gap
  }
}

/// One controller connection. Every [TuningIo] call takes the session it
/// belongs to and fails with [TuningSessionLost] once that connection is
/// gone: an operation is never retargeted to a newer connection.
class TuningSession {
  TuningSession(this.owner, this.generation, this.key, this.token);

  /// The source that made it (compared by identity).
  final Object owner;
  final int generation;
  final ControllerKey key;

  /// Unpredictable, different for every connection: what an operator
  /// command names to say which connection it is meant for.
  final String token;
}

/// The session a call named is no longer current.
class TuningSessionLost implements Exception {
  const TuningSessionLost(this.message);
  final String message;
  @override
  String toString() => 'TuningSessionLost: $message';
}

/// One read of the tune (each block read twice and required to match) and
/// of the interlock signals (single, checksummed reads in one slot, for
/// age; the protocol's additive checksum does not catch every corruption,
/// so these are not safety-rated telemetry).
class TuningSnapshot {
  const TuningSnapshot({
    required this.session,
    required this.vector,
    required this.calibration,
    required this.retain,
    required this.interlock,
    this.earlier = const [],
  });

  /// The session it was read in.
  final TuningSession session;
  final TuningVector vector;
  final TuningCalibration calibration;

  /// `InterfaceParameterRetain` (must be 0: RAM only).
  final int retain;

  /// The newest interlock observation.
  final TuningInterlock interlock;

  /// Earlier interlock observations made by the same read. Every one is
  /// judged ([observations]): a failure seen at any point counts, even if
  /// the newest looks fine.
  final List<TuningInterlock> earlier;

  /// All interlock observations of this read, oldest first.
  List<TuningInterlock> get observations => [...earlier, interlock];
}

/// The first refusal among every interlock observation in [s] (null: all
/// pass).
String? judgeAll(TuningSnapshot s, String? Function(TuningInterlock) refusal) {
  for (final i in s.observations) {
    final r = refusal(i);
    if (r != null) return r;
  }
  return null;
}

/// How one write ended.
enum TuningWriteResult {
  /// Status OK.
  ok,

  /// INVCMD: the controller did not execute the command.
  refused,

  /// Sent, but no proof either way (no reply, a bad checksum, a transport
  /// failure, an error status other than INVCMD): a read-back decides.
  unknown,

  /// The final interlock check, inside the write slot, refused: nothing
  /// was sent. Latches the operation (no rollback).
  interlocked,

  /// The session ended before the frame went: nothing was sent. Latches
  /// the operation.
  sessionLost,
}

/// One write's result, with the interlock refusal when [result] is
/// [TuningWriteResult.interlocked].
class TuningWriteOutcome {
  const TuningWriteOutcome(this.result, [this.detail]) : _local = false;

  /// Refused before any frame was built or sent (unknown target, value out
  /// of its envelope).
  const TuningWriteOutcome.notSent(String this.detail)
      : result = TuningWriteResult.refused,
        _local = true;

  final TuningWriteResult result;
  final String? detail;
  final bool _local;

  /// A frame went out (ok, an INVCMD refusal, or an unknown outcome).
  bool get sent =>
      !_local &&
      (result == TuningWriteResult.ok ||
          result == TuningWriteResult.refused ||
          result == TuningWriteResult.unknown);
}

/// What the mode service needs from the controller link
/// ([ExcarBusSource] implements it).
abstract interface class TuningIo {
  /// The current connection, or null when there is none.
  TuningSession? get session;

  /// Why writes can't go in [s] (build, link, profile), or null.
  String? writeUnavailable(TuningSession s);

  /// The tune (each block read twice) and the interlock signals (single,
  /// checksummed reads in one slot) in [s].
  /// Throws [TuningSessionLost] when [s] is no longer current.
  Future<TuningSnapshot> read(TuningSession s);

  /// One write in [s]. Right before the frame, inside the controller's
  /// write slot, the interlock signals are read again and [guard] decides
  /// (a non-null refusal sends nothing).
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
      {required String? Function(TuningInterlock) guard});

  /// The same, for a pedal calibration setting ([CalibrationParam]).
  Future<TuningWriteOutcome> writeCalibration(
      TuningSession s, CalibrationParam p, int raw,
      {required String? Function(TuningInterlock) guard});
}

/// A [TuningIo] with no controller (simulators without a writer, tests).
class NoTuningIo implements TuningIo {
  @override
  TuningSession? get session => null;
  @override
  String? writeUnavailable(TuningSession s) => 'no controller';
  @override
  Future<TuningSnapshot> read(TuningSession s) =>
      Future.error(const TuningSessionLost('no controller'));
  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
          {required String? Function(TuningInterlock) guard}) async =>
      const TuningWriteOutcome(TuningWriteResult.sessionLost);
  @override
  Future<TuningWriteOutcome> writeCalibration(
          TuningSession s, CalibrationParam p, int raw,
          {required String? Function(TuningInterlock) guard}) async =>
      const TuningWriteOutcome(TuningWriteResult.sessionLost);
}

/// What the dash shows.
sealed class DriveModeState {
  const DriveModeState();
}

/// Mode changes impossible now ([reason]).
final class DriveModeUnavailable extends DriveModeState {
  const DriveModeUnavailable(this.reason, {this.mode});
  final String reason;

  /// The verified mode, when it could still be read.
  final DriveMode? mode;
}

/// A fresh read of the full vector matches [mode].
final class DriveModeVerified extends DriveModeState {
  const DriveModeVerified(this.mode, {this.note});
  final DriveMode mode;

  /// Why the last change didn't happen, when it didn't.
  final String? note;
}

/// The vector matches no mode (a tune we didn't make): never written.
final class DriveModeUnknownTune extends DriveModeState {
  const DriveModeUnknownTune(this.vector);
  final TuningVector vector;
}

/// Writes in progress towards [target].
final class DriveModeApplying extends DriveModeState {
  const DriveModeApplying(this.label, {this.target});
  final String label;

  /// The mode, when the change is to a mode.
  final DriveMode? target;
}

/// The controller holds the parked-test probe vector (section 13): Standard
/// with `ThroMap` at 36 %. Only the probe's restore can leave it.
final class DriveModeProbe extends DriveModeState {
  const DriveModeProbe({this.note});
  final String? note;
}

/// A change stopped part-way and was not (or could not be) rolled back: the
/// vector may be mixed ([reason]). Writes stay blocked until a read matches
/// a mode again.
final class DriveModeMixed extends DriveModeState {
  const DriveModeMixed(this.reason);
  final String reason;
}

/// A single-write order from [from] to [to] that keeps
/// `offset <= ThroMap1 <= ThroMap <= 100 %` at every step, or null when
/// none does. Unchanged targets are left out.
List<TuningParam>? planOrder(TuningVector from, TuningVector to,
    {required int offset}) {
  final changed = [
    for (final p in TuningParam.values)
      if (from[p] != to[p]) p
  ];
  bool ok(TuningVector v) =>
      offset <= v.map1 && v.map1 <= v.map && v.map <= 10000;
  if (!ok(to)) return null;
  for (final order in _permutations(changed)) {
    var v = from;
    var good = true;
    for (final p in order) {
      v = v.withValue(p, to[p]);
      if (!ok(v)) {
        good = false;
        break;
      }
    }
    if (good) return order;
  }
  return null;
}

Iterable<List<T>> _permutations<T>(List<T> xs) sync* {
  if (xs.length <= 1) {
    yield List.of(xs);
    return;
  }
  for (var i = 0; i < xs.length; i++) {
    final rest = [...xs]..removeAt(i);
    for (final p in _permutations(rest)) {
      yield [xs[i], ...p];
    }
  }
}

/// Why a batch stopped. [latched]: permission to continue was lost
/// (movement or another interlock, the session, an unexplained change), so
/// nothing more is written in this operation: no rollback.
class _Stop {
  const _Stop(this.reason, {this.latched = false});
  final String reason;
  final bool latched;
}

/// Applies drive modes with every rule of the design's section 10.
///
/// - Only on the pinned [profile]'s controller, with a commissioned
///   baseline and a durable, healthy store.
/// - Each operation is bound to one [TuningSession]; it never moves to a
///   newer connection.
/// - Before each frame the full vector must equal the expected
///   intermediate vector; inside the write slot the interlocks are read
///   again and must allow it.
/// - Each value is read back, with the interlocks.
/// - An interlock, session or integrity stop latches the operation: no
///   further writes, no rollback, the state is Mixed unless nothing was
///   written.
/// - An ordinary failure (refused, unknown, wrong read-back) rolls back to
///   the pre-change vector, under the same checks.
/// - Nothing runs unless [apply] is called (the owner's confirmed choice);
///   nothing is replayed.
class DriveModeService {
  DriveModeService(this.io, this.store,
      {this.profile = kOwnerControllerProfile,
      this.probeTest = false,
      DateTime Function()? clock,
      void Function(String)? log})
      : _now = clock ?? DateTime.now,
        _log = log ?? ((_) {});

  final TuningIo io;
  final TuningBaselineStore store;
  final TuningWriteProfile profile;

  /// The parked-test probe is built in (section 13; a separate gate on top
  /// of the write build). Off: [applyProbe] and [restoreProbe] refuse.
  final bool probeTest;

  /// The current connection's token, for an operator command to name.
  String? get sessionToken => io.session?.token;
  final DateTime Function() _now;
  final void Function(String) _log;

  DriveModeState _state = const DriveModeUnavailable('not read yet');
  DriveModeState get state => _state;
  final _changes = StreamController<DriveModeState>.broadcast();
  Stream<DriveModeState> get changes => _changes.stream;
  bool _busy = false;

  /// True while an operation or a refresh runs.
  bool get busy => _busy;

  /// Counts operation boundaries: +1 when any refresh, mode change or probe
  /// command starts and +1 when it ends. A probe command names the value
  /// it was armed at, so any operation since (even one that started and
  /// ended between two polls) refuses it; nothing made during one runs
  /// after it.
  int get operationGeneration => _opGen;
  int _opGen = 0;

  bool _enter() {
    if (_busy) return false;
    _busy = true;
    _opGen++;
    return true;
  }

  void _leave() {
    _opGen++;
    _busy = false;
  }

  /// Evidence for the operation in progress (probe commands collect it).
  /// Buffered in memory while the operation runs (no disk I/O near a
  /// dispatch); each step carries its own wall and monotonic time.
  List<Map<String, Object?>>? _evidence;
  final _mono = Stopwatch()..start();

  void _note(Map<String, Object?> e) => _evidence?.add({
        't': _now().toIso8601String(),
        'monoUs': _mono.elapsedMicroseconds,
        ...e,
      });

  void _set(DriveModeState s) {
    _state = s;
    if (!_changes.isClosed) _changes.add(s);
  }

  /// The baseline for [s]'s controller. When none is recorded it may be
  /// commissioned only if Cart Dash has never written, the store is durable
  /// and healthy, the controller is the [profile]'s, and the snapshot's
  /// vector and calibration equal the profile's reference tune. Null with
  /// [why] otherwise.
  TuningBaseline? _baseline(TuningSnapshot s, void Function(String) why) {
    final key = s.session.key;
    if (key != profile.key) {
      why('not the supported controller');
      return null;
    }
    final b = store.load();
    if (b != null) {
      if (b.key != key) {
        why('a different controller from the recorded baseline');
        return null;
      }
      if (!TuningWriteProfile.allowed(b.vector)) {
        why('the recorded baseline is outside the writable range');
        return null;
      }
      return b;
    }
    if (store.fault != null) {
      why('baseline storage fault: ${store.fault}');
      return null;
    }
    if (!store.durable) {
      why('no durable place to keep the baseline');
      return null;
    }
    if (store.everWritten) {
      why('no baseline, and Cart Dash has written to this controller '
          'before: a new baseline needs a verified controller reset');
      return null;
    }
    if (s.vector != profile.reference ||
        s.calibration != profile.referenceCalibration) {
      why('the controller does not hold the reference tune, so it cannot '
          'be commissioned as Standard');
      return null;
    }
    final nb = TuningBaseline(
      key: key,
      vector: s.vector,
      calibration: s.calibration,
      recordedAt: _now(),
      provenance: 'commissioned: equals the reference tune '
          '(${profile.referenceSource}); before any Cart Dash write; not '
          'reset-proven',
    );
    try {
      store.record(nb);
    } on Object catch (e) {
      why('could not keep the baseline ($e)');
      return null;
    }
    _log('drive modes: baseline commissioned ${s.vector}');
    return nb;
  }

  /// Reads the controller and shows what it is in. Writes nothing.
  Future<DriveModeState> refresh() async {
    if (!_enter()) return _state;
    try {
      _set(await _classify());
    } finally {
      _leave();
    }
    return _state;
  }

  Future<DriveModeState> _classify() async {
    final s = io.session;
    if (s == null) {
      return const DriveModeUnavailable('controller not connected');
    }
    final TuningSnapshot snap;
    try {
      snap = await io.read(s);
    } on Object catch (e) {
      return DriveModeUnavailable('controller not readable ($e)');
    }
    String? why;
    final b = _baseline(snap, (w) => why = w);
    if (b == null) return DriveModeUnavailable(why!);
    final m = modeOf(snap.vector, b.vector);
    if (m == null) {
      return _isProbe(snap.vector, b)
          ? const DriveModeProbe()
          : DriveModeUnknownTune(snap.vector);
    }
    final off = _writeBlocked(s);
    if (off != null) return DriveModeUnavailable(off, mode: m);
    return DriveModeVerified(m,
        note: snap.calibration.offset == kPedalOffset &&
                b.calibration.offset != kPedalOffset
            ? 'pedal offset ${kPedalOffset ~/ 100} %'
            : null);
  }

  /// [v] is the probe vector, against a baseline that is the reference.
  bool _isProbe(TuningVector v, TuningBaseline b) =>
      v == kProbeVector &&
      b.vector == profile.reference &&
      b.calibration == profile.referenceCalibration;

  String? _writeBlocked(TuningSession s) {
    final off = io.writeUnavailable(s);
    if (off != null) return off;
    if (store.fault != null) return 'baseline storage fault: ${store.fault}';
    if (!store.durable) return 'no durable place to keep the baseline';
    return null;
  }

  /// Changes to [target] (the owner confirmed it). Returns the new state.
  Future<DriveModeState> apply(DriveMode target) async {
    if (!_enter()) return _state;
    try {
      _set(await _apply(target));
    } on Object catch (e) {
      _set(DriveModeMixed('unexpected error: $e'));
    } finally {
      _leave();
    }
    return _state;
  }

  /// Checks on a fresh snapshot that don't depend on the interlocks.
  String? _tuneProblem(TuningSnapshot snap, TuningBaseline b) {
    if (snap.retain != 0) {
      return 'the controller is set to save parameters (retain '
          '${snap.retain}); writes are RAM-only';
    }
    if (!snap.calibration.valid) return 'throttle calibration out of range';
    final c = snap.calibration, bc = b.calibration;
    // The dead band and max must match the baseline exactly; the offset may
    // be the baseline's or the pedal-offset setting's, nothing else.
    if (c.deadband != bc.deadband ||
        c.max != bc.max ||
        (c.offset != bc.offset && c.offset != kPedalOffset)) {
      return 'throttle calibration differs from the baseline';
    }
    return null;
  }

  /// Inside one operation the calibration must stay exactly what it was at
  /// the start ([cal]); a change between two admitted values (0 and the
  /// pedal offset) is still unexplained.
  static String? _calibrationMoved(
          TuningSnapshot snap, TuningCalibration cal) =>
      snap.calibration == cal
          ? null
          : 'the throttle calibration changed during the operation '
              '(${snap.calibration.toJson()})';

  Future<DriveModeState> _apply(DriveMode target) async {
    final s = io.session;
    if (s == null) {
      return const DriveModeUnavailable('controller not connected');
    }
    final off = _writeBlocked(s);
    if (off != null) return DriveModeUnavailable(off);
    final TuningSnapshot s0;
    try {
      s0 = await io.read(s);
    } on Object catch (e) {
      return DriveModeUnavailable('controller not readable ($e)');
    }
    String? why;
    final b = _baseline(s0, (w) => why = w);
    if (b == null) return DriveModeUnavailable(why!);
    final from = modeOf(s0.vector, b.vector);
    if (from == null) return DriveModeUnknownTune(s0.vector);
    if (from == target) {
      final pre = _tuneProblem(s0, b) ?? judgeAll(s0, (i) => i.refusal);
      return DriveModeVerified(from,
          note: pre == null ? null : 'not changed: $pre');
    }
    return _change(
      s: s,
      b: b,
      s0: s0,
      goal: vectorFor(target, b.vector),
      label: target.label,
      target: target,
      unchanged: (note) => DriveModeVerified(from, note: note),
      done: () => DriveModeVerified(target),
    );
  }

  /// One guarded change from [s0] to [goal] in session [s], with every rule
  /// of section 10: pre-checks, a safe order, the write mark persisted
  /// first, [_writeAll], the final verification, latching, and the
  /// conditional rollback. [extra] adds a refusal to every interlock check
  /// (pre-frame, in-slot, read-back). [unchanged] is the state when nothing
  /// changed (with a note), [done] when [goal] verified.
  Future<DriveModeState> _change({
    required TuningSession s,
    required TuningBaseline b,
    required TuningSnapshot s0,
    required TuningVector goal,
    required String label,
    DriveMode? target,
    required DriveModeState Function(String? note) unchanged,
    required DriveModeState Function() done,
    String? Function(TuningInterlock)? extra,
  }) async {
    String? refusal(TuningInterlock i) => i.refusal ?? extra?.call(i);
    final pre = _tuneProblem(s0, b) ?? judgeAll(s0, refusal);
    if (pre != null) return unchanged('not changed: $pre');
    if (!TuningWriteProfile.allowed(goal)) {
      return unchanged('not changed: $label is outside the writable range');
    }
    final order = planOrder(s0.vector, goal, offset: s0.calibration.offset);
    if (order == null) return unchanged('not changed: no safe write order');
    try {
      store.markWritten(); // durable before the first frame
    } on Object catch (e) {
      return unchanged('not changed: could not record the write ($e)');
    }

    _note({
      'step': 'start',
      'label': label,
      'session': s.token,
      'generation': s.generation,
      'identity': s.key.toJson(),
      'vector': s0.vector.toJson(),
      'calibration': s0.calibration.toJson(),
      'retain': s0.retain,
      'goal': goal.toJson(),
      'order': [for (final p in order) p.varName],
    });
    _set(DriveModeApplying(label, target: target));
    _log('drive modes: -> $label ${order.map((p) => p.varName)}');
    final run =
        await _writeAll(s, b, s0.vector, s0.calibration, order, goal, refusal);
    final stop = run.stop;
    if (stop == null) {
      final TuningSnapshot end;
      try {
        end = await io.read(s);
      } on Object catch (e) {
        return DriveModeMixed('final read failed ($e)');
      }
      _note({
        'step': 'final',
        'vector': end.vector.toJson(),
        'calibration': end.calibration.toJson()
      });
      if (end.vector == goal && end.calibration == s0.calibration) {
        _log('drive modes: verified $label');
        return done();
      }
      // Every value read back right after its write; a difference now is
      // unexplained: stop for good.
      return DriveModeMixed('the tune changed after the last write '
          '(${end.vector}); stopped with no rollback');
    }
    _note({
      'step': 'stop',
      'reason': stop.reason,
      'latched': stop.latched,
      // Frames answered OK or with an unknown outcome (INVCMD excluded);
      // each frame step's 'sent' is the dispatch record.
      'framesOkOrUnknown': run.writes,
      'lastSeen': run.seen?.toJson(),
    });
    if (stop.latched) {
      _log('drive modes: stopped (${stop.reason}); no rollback');
      // Unchanged only if the last vector seen is still the starting one.
      if (run.writes == 0 && run.seen == s0.vector) {
        return unchanged(stop.reason);
      }
      return DriveModeMixed('${stop.reason}; stopped with no rollback');
    }
    return _rollback(
        s, b, s0.vector, s0.calibration, run.known, unchanged, stop, refusal);
  }

  // ---- the parked-test probe (section 13) --------------------------------

  /// Writes the probe vector, from exactly the reference tune. [token] is
  /// the session the operator's command named; it must be the current one.
  Future<DriveModeState> applyProbe(String token) async =>
      (await probeCommand(token, toProbe: true, generation: _opGen)).state;

  /// Writes the reference tune back, from exactly the probe vector.
  Future<DriveModeState> restoreProbe(String token) async =>
      (await probeCommand(token, toProbe: false, generation: _opGen)).state;

  /// One probe command, with its own result: whether it started at all
  /// (a busy service starts nothing and leaves the current state alone),
  /// the state it ended in, and the evidence of every step (vectors,
  /// frames, replies, read-backs, rollback) for the command's log.
  ///
  /// [generation] is the [operationGeneration] the command was armed at;
  /// if any operation has started since, nothing starts.
  Future<ProbeCommandResult> probeCommand(String token,
      {required bool toProbe, required int generation}) async {
    if (generation != _opGen) {
      return ProbeCommandResult(
          started: false,
          state: _state,
          reason: 'another operation ran since the arming',
          evidence: const []);
    }
    if (!_enter()) {
      return ProbeCommandResult(
          started: false, state: _state, reason: 'busy', evidence: const []);
    }
    final evidence = _evidence = <Map<String, Object?>>[];
    try {
      _set(await _probe(token, toProbe: toProbe));
    } on Object catch (e) {
      _set(DriveModeMixed('unexpected error: $e'));
    } finally {
      _leave();
      _evidence = null;
    }
    return ProbeCommandResult(started: true, state: _state, evidence: evidence);
  }

  /// The pedal-offset setting (design section 14; a test command for now,
  /// built in only with [probeTest]): one write of `ThroOffset`, exactly
  /// from the baseline's offset to [kPedalOffset] ([on]) or back, with the
  /// controller in a known mode, neutral, and every interlock (judged on
  /// every observation, in the slot and at the read-back). The four mode
  /// settings are never touched. The result attributes the outcome and
  /// carries the step evidence, like [probeCommand].
  Future<ProbeCommandResult> pedalOffsetCommand(String token,
      {required bool on, required int generation}) async {
    if (generation != _opGen) {
      return ProbeCommandResult(
          started: false,
          state: _state,
          reason: 'another operation ran since the arming',
          evidence: const []);
    }
    if (!_enter()) {
      return ProbeCommandResult(
          started: false, state: _state, reason: 'busy', evidence: const []);
    }
    final evidence = _evidence = <Map<String, Object?>>[];
    try {
      _set(await _offset(token, on: on));
    } on Object catch (e) {
      _set(DriveModeMixed('unexpected error: $e'));
    } finally {
      _leave();
      _evidence = null;
    }
    return ProbeCommandResult(started: true, state: _state, evidence: evidence);
  }

  Future<DriveModeState> _offset(String token, {required bool on}) async {
    if (!probeTest) {
      return const DriveModeUnavailable(
          'the pedal-offset test is not built in');
    }
    final s = io.session;
    if (s == null) {
      return const DriveModeUnavailable('controller not connected');
    }
    if (s.token != token) {
      return const DriveModeUnavailable(
          'the command names another controller connection');
    }
    final off = _writeBlocked(s);
    if (off != null) return DriveModeUnavailable(off);
    final TuningSnapshot s0;
    try {
      s0 = await io.read(s);
    } on Object catch (e) {
      return DriveModeUnavailable('controller not readable ($e)');
    }
    String? why;
    final b = _baseline(s0, (w) => why = w);
    if (b == null) return DriveModeUnavailable(why!);
    if (b.calibration != profile.referenceCalibration) {
      return const DriveModeUnavailable(
          'the pedal offset needs the reference calibration baseline');
    }
    final mode = modeOf(s0.vector, b.vector);
    if (mode == null) return DriveModeUnknownTune(s0.vector);
    final from = on ? b.calibration.offset : kPedalOffset;
    final to = on ? kPedalOffset : b.calibration.offset;
    final label = on ? 'pedal offset on' : 'pedal offset off';
    DriveModeState stay(String? note) => DriveModeVerified(mode, note: note);
    if (s0.calibration.offset != from) {
      return stay('not changed: the pedal offset is '
          '${s0.calibration.offset}, not $from');
    }
    String? refusal(TuningInterlock i) =>
        i.refusal ?? (i.neutral ? null : 'the direction is not neutral');
    final pre = _tuneProblem(s0, b) ?? judgeAll(s0, refusal);
    if (pre != null) return stay('not changed: $pre');
    if (to > s0.vector.map1) {
      return stay('not changed: the offset would exceed the first map point');
    }
    try {
      store.markWritten(); // durable before the frame
    } on Object catch (e) {
      return stay('not changed: could not record the write ($e)');
    }
    _note({
      'step': 'start',
      'label': label,
      'session': s.token,
      'generation': s.generation,
      'identity': s.key.toJson(),
      'vector': s0.vector.toJson(),
      'calibration': s0.calibration.toJson(),
      'retain': s0.retain,
      'goalOffset': to,
    });
    final out = await io.writeCalibration(s, CalibrationParam.throOffset, to,
        guard: refusal);
    _log('drive modes: ThroOffset <- $to: ${out.result.name}');
    _note({
      'step': 'frame',
      'param': 'ThroOffset',
      'value': to,
      'result': out.result.name,
      'sent': out.sent,
      'detail': out.detail,
    });
    switch (out.result) {
      case TuningWriteResult.interlocked:
        return stay('not changed: ${out.detail ?? 'interlock'}');
      case TuningWriteResult.sessionLost:
        return const DriveModeUnavailable(
            'the controller connection changed before the frame');
      case TuningWriteResult.ok ||
            TuningWriteResult.refused ||
            TuningWriteResult.unknown:
        break;
    }
    final TuningSnapshot back;
    try {
      back = await io.read(s);
    } on Object catch (e) {
      return DriveModeMixed(
          'no read-back after the pedal-offset frame ($e); writes stay '
          'blocked until a read matches');
    }
    _note({
      'step': 'readback',
      'vector': back.vector.toJson(),
      'calibration': back.calibration.toJson(),
      'retain': back.retain,
    });
    final after = judgeAll(back, refusal);
    if (after != null) {
      return DriveModeMixed('stopped after the pedal-offset frame ($after)');
    }
    final bc = back.calibration, c0 = s0.calibration;
    if (back.vector != s0.vector ||
        bc.deadband != c0.deadband ||
        bc.max != c0.max ||
        back.retain != 0) {
      return const DriveModeMixed(
          'an unexplained change after the pedal-offset '
          'frame; writes stay blocked until a read matches');
    }
    final detail = out.detail == null ? '' : ' (${out.detail})';
    switch (out.result) {
      case TuningWriteResult.refused:
        // INVCMD: the controller did not execute it, so nothing may have
        // changed; a changed offset contradicts the reply.
        if (bc.offset == from) return stay('not changed: refused$detail');
        return DriveModeMixed('the controller refused the pedal-offset '
            'frame, but the offset reads ${bc.offset}; writes stay blocked '
            'until a read matches');
      case TuningWriteResult.unknown:
        if (bc.offset == to) {
          return stay('pedal offset ${on ? '${kPedalOffset ~/ 100} %' : 'off'}'
              ' (frame outcome unknown$detail; the read-back verified it)');
        }
        if (bc.offset == from) {
          return stay('not changed: frame outcome unknown$detail; the '
              'read-back shows the offset unchanged');
        }
      case TuningWriteResult.ok:
        if (bc.offset == to) {
          _log('drive modes: verified $label');
          return stay(on ? 'pedal offset ${kPedalOffset ~/ 100} %' : null);
        }
        if (bc.offset == from) {
          // As for a mode write that does not stick: nothing changed.
          return stay('not changed: the controller accepted the frame but '
              'the offset still reads ${bc.offset}');
        }
      case TuningWriteResult.interlocked || TuningWriteResult.sessionLost:
        break; // handled before the read-back
    }
    return DriveModeMixed('the pedal offset reads ${bc.offset}, neither '
        '$from nor $to');
  }

  Future<DriveModeState> _probe(String token, {required bool toProbe}) async {
    if (!probeTest) {
      return const DriveModeUnavailable('the probe test is not built in');
    }
    final s = io.session;
    if (s == null) {
      return const DriveModeUnavailable('controller not connected');
    }
    if (s.token != token) {
      return const DriveModeUnavailable(
          'the command names another controller connection');
    }
    final off = _writeBlocked(s);
    if (off != null) return DriveModeUnavailable(off);
    final TuningSnapshot s0;
    try {
      s0 = await io.read(s);
    } on Object catch (e) {
      return DriveModeUnavailable('controller not readable ($e)');
    }
    String? why;
    final b = _baseline(s0, (w) => why = w);
    if (b == null) return DriveModeUnavailable(why!);
    if (b.vector != profile.reference ||
        b.calibration != profile.referenceCalibration ||
        s0.calibration != profile.referenceCalibration) {
      return const DriveModeUnavailable(
          'the probe needs the reference baseline and calibration');
    }
    final from = toProbe ? profile.reference : kProbeVector;
    final goal = toProbe ? kProbeVector : profile.reference;
    DriveModeState unchanged(String? note) => toProbe
        ? DriveModeVerified(DriveMode.standard, note: note)
        : DriveModeProbe(note: note);
    if (s0.vector != from) {
      final m = modeOf(s0.vector, b.vector);
      final where = m != null
          ? DriveModeVerified(m,
              note: 'not changed: the ${toProbe ? 'probe' : 'restore'} '
                  'needs the ${toProbe ? 'reference tune' : 'probe vector'}')
          : _isProbe(s0.vector, b)
              ? const DriveModeProbe(note: 'not changed: already the probe')
              : DriveModeUnknownTune(s0.vector);
      return where;
    }
    return _change(
      s: s,
      b: b,
      s0: s0,
      goal: goal,
      label: toProbe ? 'probe' : 'restore',
      unchanged: unchanged,
      done: () => toProbe
          ? const DriveModeProbe()
          : const DriveModeVerified(DriveMode.standard),
      extra: (i) => i.neutral ? null : 'the direction is not neutral',
    );
  }

  /// Writes [order] from [start] towards [goal] in session [s].
  ///
  /// Before each frame the full vector must equal the expected one. After
  /// every frame (whatever the reply) it is read back: the interlocks must
  /// still allow writing, and no field other than the one written may have
  /// changed; otherwise the stop latches. An ordinary stop (INVCMD with
  /// nothing changed, an unknown reply, the written value not sticking)
  /// returns the vector that read back, which is where a rollback starts.
  Future<({int writes, _Stop? stop, TuningVector known, TuningVector? seen})>
      _writeAll(
          TuningSession s,
          TuningBaseline b,
          TuningVector start,
          TuningCalibration cal,
          List<TuningParam> order,
          TuningVector goal,
          String? Function(TuningInterlock) refusal) async {
    var expected = start;
    var writes = 0;
    TuningVector? seen; // the last vector read (null after a failed read)
    ({int writes, _Stop? stop, TuningVector known, TuningVector? seen}) latch(
            String why) =>
        (
          writes: writes,
          stop: _Stop(why, latched: true),
          known: expected,
          seen: seen
        );
    for (final p in order) {
      final TuningSnapshot snap;
      try {
        snap = await io.read(s);
      } on Object catch (e) {
        seen = null;
        return latch('read failed ($e)');
      }
      seen = snap.vector;
      if (snap.vector != expected) {
        return latch('the tune changed unexpectedly (${snap.vector})');
      }
      final pre = _tuneProblem(snap, b) ??
          _calibrationMoved(snap, cal) ??
          judgeAll(snap, refusal);
      if (pre != null) return latch(pre);
      final out = await io.write(s, p, goal[p], guard: refusal);
      _log('drive modes: ${p.varName} <- ${goal[p]}: ${out.result.name}');
      _note({
        'step': 'frame',
        'param': p.varName,
        'value': goal[p],
        'result': out.result.name,
        'sent': out.sent,
        'detail': out.detail,
      });
      switch (out.result) {
        case TuningWriteResult.interlocked:
          return latch(out.detail ?? 'interlock');
        case TuningWriteResult.sessionLost:
          return latch('the controller connection changed');
        case TuningWriteResult.ok || TuningWriteResult.unknown:
          writes++;
        case TuningWriteResult.refused:
          break;
      }
      final TuningSnapshot back;
      try {
        back = await io.read(s);
      } on Object catch (e) {
        seen = null;
        return latch('read failed ($e)');
      }
      seen = back.vector;
      _note({
        'step': 'readback',
        'vector': back.vector.toJson(),
        'calibration': back.calibration.toJson(),
        'retain': back.retain,
      });
      final after = _tuneProblem(back, b) ??
          _calibrationMoved(back, cal) ??
          judgeAll(back, refusal);
      if (after != null) return latch(after);
      for (final q in TuningParam.values) {
        if (q != p && back.vector[q] != expected[q]) {
          return latch('the tune changed unexpectedly (${back.vector})');
        }
      }
      switch (out.result) {
        case TuningWriteResult.refused:
          if (back.vector[p] != expected[p]) {
            return latch('${p.varName} changed although the write was '
                'refused');
          }
          return (
            writes: writes,
            stop: _Stop('the controller refused the write to ${p.varName}'),
            known: back.vector,
            seen: seen
          );
        case TuningWriteResult.unknown:
          return (
            writes: writes,
            stop: _Stop('no reply to the write to ${p.varName}'
                '${out.detail == null ? '' : ' (${out.detail})'}'),
            known: back.vector,
            seen: seen
          );
        case TuningWriteResult.ok:
          if (back.vector[p] != goal[p]) {
            return (
              writes: writes,
              stop: _Stop('${p.varName} read back ${back.vector[p]}, not '
                  '${goal[p]}'),
              known: back.vector,
              seen: seen
            );
          }
          expected = expected.withValue(p, goal[p]);
        case TuningWriteResult.interlocked || TuningWriteResult.sessionLost:
          return latch('unreachable');
      }
    }
    return (writes: writes, stop: null, known: expected, seen: seen);
  }

  /// After an ordinary failure: back to [snapshot] in the same session,
  /// starting only from [known] (the vector the failure read back), under
  /// the same checks. Any stop during it, or a vector that is no longer
  /// [known], leaves Mixed.
  Future<DriveModeState> _rollback(
      TuningSession s,
      TuningBaseline b,
      TuningVector snapshot,
      TuningCalibration cal,
      TuningVector known,
      DriveModeState Function(String? note) unchanged,
      _Stop why,
      String? Function(TuningInterlock) refusal) async {
    _log('drive modes: failed (${why.reason}); rolling back');
    _note(
        {'step': 'rollback', 'from': known.toJson(), 'to': snapshot.toJson()});
    final TuningSnapshot now;
    try {
      now = await io.read(s);
    } on Object catch (e) {
      return DriveModeMixed('${why.reason}; then unreadable ($e)');
    }
    if (now.vector != known) {
      return DriveModeMixed('${why.reason}; the tune changed before the '
          'rollback (${now.vector}); not rolled back');
    }
    final r = _tuneProblem(now, b) ??
        _calibrationMoved(now, cal) ??
        judgeAll(now, refusal);
    if (r != null) return DriveModeMixed('${why.reason}; not rolled back: $r');
    if (now.vector == snapshot) return unchanged(why.reason);
    final order =
        planOrder(now.vector, snapshot, offset: now.calibration.offset);
    if (order == null) {
      return DriveModeMixed('${why.reason}; no safe order to roll back');
    }
    final run =
        await _writeAll(s, b, now.vector, cal, order, snapshot, refusal);
    if (run.stop != null) {
      return DriveModeMixed(
          '${why.reason}; rollback stopped: ${run.stop!.reason}');
    }
    final TuningSnapshot end;
    try {
      end = await io.read(s);
    } on Object catch (e) {
      return DriveModeMixed('${why.reason}; rollback unverified ($e)');
    }
    if (end.vector != snapshot || end.calibration != cal) {
      return DriveModeMixed('${why.reason}; rollback did not read back');
    }
    return unchanged('${why.reason} (rolled back)');
  }

  Future<void> dispose() => _changes.close();
}

/// How one probe command ended ([DriveModeService.probeCommand]).
class ProbeCommandResult {
  const ProbeCommandResult({
    required this.started,
    required this.state,
    required this.evidence,
    this.reason,
  });

  /// False: the service was busy and nothing was attempted.
  final bool started;
  final DriveModeState state;

  /// Why it did not start.
  final String? reason;

  /// Each step: start (session, identity, vectors, calibration, retain,
  /// goal, order), frame (param, value, result, detail), read-back
  /// (vector, calibration, retain), stop, rollback, final.
  final List<Map<String, Object?>> evidence;

  /// Frames that went out: accepted, refused by the firmware (an INVCMD
  /// frame was still sent) or with an unknown outcome.
  int get framesSent =>
      evidence.where((e) => e['step'] == 'frame' && e['sent'] == true).length;

  /// Of those, the ones whose outcome is unknown (they may have executed).
  int get framesUnknown => evidence
      .where((e) => e['step'] == 'frame' && e['result'] == 'unknown')
      .length;
}
