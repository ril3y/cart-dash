import 'package:cart_core/cart_core.dart';
import 'package:test/test.dart';

// Drive modes (docs/specs/2026-11-26-drive-modes.md, section 10), against
// a fake controller, including the cases from Codex's write-path review
// (.claude/reviews/2026-11-26-write-path-review.txt).

const _profile = kOwnerControllerProfile;
final _baseline = _profile.reference;

/// A fake controller with sessions: [reconnect] ends the current one.
class FakeIo implements TuningIo {
  TuningVector vector = _profile.reference;
  TuningCalibration calibration = _profile.referenceCalibration;
  ControllerKey key = _profile.key;
  int retain = 0;
  int rpm = 0, throttle = 0, fault = 0;
  bool? park = true, throttleSwitch = false;
  bool? forward = false, reverse = false;
  Duration still = const Duration(seconds: 10);
  Duration age = const Duration(milliseconds: 60);
  String? unavailable;
  int _gen = 1;

  /// Every frame sent, in order.
  final writes = <(String, int)>[];

  /// Per frame (0-based): the result; default ok.
  TuningWriteResult Function(int i)? result;

  /// What is stored for an applied write (default: the value).
  int Function(TuningParam p, int raw)? stored;

  /// After each frame (0-based).
  void Function(int i)? afterWrite;

  /// Before each read (0-based), e.g. to move the cart during a read-back.
  void Function(int i)? beforeRead;
  int reads = 0;

  void reconnect() => _gen++;

  TuningInterlock get _il => TuningInterlock(
      motorRpmRaw: rpm,
      throttleRaw: throttle,
      throttleSwitch: throttleSwitch,
      parkBrake: park,
      activeFault: fault,
      stillFor: still,
      sampleAge: age,
      forward: forward,
      reverse: reverse);

  @override
  TuningSession? get session => TuningSession(this, _gen, key, 'fake-$_gen');

  bool _current(TuningSession s) =>
      identical(s.owner, this) && s.generation == _gen;

  @override
  String? writeUnavailable(TuningSession s) => unavailable;

  @override
  Future<TuningSnapshot> read(TuningSession s) async {
    final i = reads++;
    beforeRead?.call(i);
    if (!_current(s)) throw const TuningSessionLost('reconnected');
    return TuningSnapshot(
        session: s,
        vector: vector,
        calibration: calibration,
        retain: retain,
        interlock: _il);
  }

  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    if (!_current(s)) {
      return const TuningWriteOutcome(TuningWriteResult.sessionLost);
    }
    final refusal = guard(_il); // the in-slot check
    if (refusal != null) {
      return TuningWriteOutcome(TuningWriteResult.interlocked, refusal);
    }
    final i = writes.length;
    writes.add((p.varName, raw));
    final r = result?.call(i) ?? TuningWriteResult.ok;
    if (r != TuningWriteResult.refused) {
      vector = vector.withValue(p, stored?.call(p, raw) ?? raw);
    }
    afterWrite?.call(i);
    return TuningWriteOutcome(r);
  }
}

void main() {
  group('standstill (one monotonic timebase)', () {
    Duration ms(int v) => Duration(milliseconds: v);

    test('counts from the first still sample, conservatively', () {
      final t = StandstillTracker();
      for (var i = 0; i <= 25; i++) {
        t.note(0, requested: ms(i * 100), done: ms(i * 100 + 40));
      }
      expect(t.stillFor(ms(2540)), ms(2500)); // from the first completion
    });

    test('a gap (by completion minus the previous request) restarts it', () {
      final t = StandstillTracker()
        ..note(0, requested: ms(0), done: ms(40))
        ..note(0, requested: ms(100), done: ms(140))
        // The next read was requested quickly but completed late: the
        // sample could be from as late as 700 ms, a gap of 600 ms.
        ..note(0, requested: ms(150), done: ms(700));
      expect(t.stillFor(ms(700)), Duration.zero);
    });

    test('motion, unknown, out-of-order or stale samples reset it', () {
      final t = StandstillTracker()
        ..note(0, requested: ms(0), done: ms(40))
        ..note(0, requested: ms(100), done: ms(140));
      expect(t.stillFor(ms(140)), ms(100));
      t.note(3, requested: ms(200), done: ms(240));
      expect(t.stillFor(ms(240)), Duration.zero);
      t
        ..note(0, requested: ms(300), done: ms(340))
        ..note(0, requested: ms(250), done: ms(290)); // older than the last
      expect(t.stillFor(ms(290)), Duration.zero);
      t
        ..note(0, requested: ms(400), done: ms(440))
        ..note(null, requested: ms(500), done: ms(540));
      expect(t.stillFor(ms(540)), Duration.zero);
      t.note(0, requested: ms(600), done: ms(640));
      expect(t.stillFor(ms(1200)), Duration.zero,
          reason: 'no sample for 600 ms');
    });
  });

  late FakeIo io;
  late MemoryTuningBaselineStore store;
  late DriveModeService svc;
  setUp(() {
    io = FakeIo();
    store = MemoryTuningBaselineStore(durable: true);
    svc = DriveModeService(io, store, clock: () => DateTime(2026, 11, 26));
  });

  group('vectors and order', () {
    test('modes: exact vectors; Standard is the baseline; Chill keeps its cap',
        () {
      expect(vectorFor(DriveMode.standard, _baseline), _baseline);
      expect(vectorFor(DriveMode.chill, _baseline).fwdLimit, 5341);
      expect(
          vectorFor(DriveMode.sport, _baseline),
          const TuningVector(
              map1: 3000, map: 6000, lowAcc: 1500, fwdLimit: 6271));
      expect(vectorFor(DriveMode.ludicrous, _baseline).fwdLimit, 6271);
      for (final m in DriveMode.values) {
        expect(modeOf(vectorFor(m, _baseline), _baseline), m);
        expect(TuningWriteProfile.allowed(vectorFor(m, _baseline)), isTrue);
      }
    });

    test('order keeps offset <= map1 <= map <= 100 % at every step', () {
      final up = planOrder(_baseline, vectorFor(DriveMode.ludicrous, _baseline),
          offset: 0)!;
      expect(up.indexOf(TuningParam.throMap),
          lessThan(up.indexOf(TuningParam.throMap1)));
      final down = planOrder(
          vectorFor(DriveMode.ludicrous, _baseline), _baseline,
          offset: 0)!;
      expect(down.indexOf(TuningParam.throMap1),
          lessThan(down.indexOf(TuningParam.throMap)));
      const a =
          TuningVector(map1: 2000, map: 2500, lowAcc: 3000, fwdLimit: 5341);
      const b =
          TuningVector(map1: 500, map: 6000, lowAcc: 3000, fwdLimit: 5341);
      expect(planOrder(a, b, offset: 0), isNotNull);
      expect(planOrder(_baseline, _baseline, offset: 0), isEmpty);
      expect(
          planOrder(_baseline, _baseline.withValue(TuningParam.throMap1, 4000),
              offset: 0),
          isNull);
    });
  });

  group('baseline commissioning', () {
    test('the reference tune on the supported controller is commissioned',
        () async {
      final s = await svc.refresh();
      expect((s as DriveModeVerified).mode, DriveMode.standard);
      expect(store.load()!.vector, _baseline);
      expect(store.load()!.provenance, contains('not reset-proven'));
      expect(io.writes, isEmpty);
    });

    test('a vector other than the reference is never commissioned', () async {
      io.vector = _baseline.withValue(TuningParam.lowAccTime, 2000);
      final s = await svc.refresh();
      expect((s as DriveModeUnavailable).reason, contains('reference tune'));
      expect(store.load(), isNull);
      await svc.apply(DriveMode.sport);
      expect(io.writes, isEmpty);
    });

    test('another controller (identity, board or scale): unavailable',
        () async {
      for (final k in [
        ControllerKey(
            table: 'TFW-P0301',
            identity: {..._profile.key.identity, 'swVer': 202},
            scales: _profile.key.scales,
            board: _profile.key.board),
        ControllerKey(
            table: 'TFW-P0301',
            identity: _profile.key.identity,
            scales: _profile.key.scales,
            board: {..._profile.key.board, 'cfgFlags': 1}),
        ControllerKey(
            table: 'TFW-P0301',
            identity: _profile.key.identity,
            scales: const {'RpmScale': 10},
            board: _profile.key.board),
      ]) {
        io.key = k;
        final s = await svc.apply(DriveMode.sport);
        expect(s, isA<DriveModeUnavailable>());
      }
      expect(io.writes, isEmpty);
    });

    test('never after Cart Dash has written; never without a durable store',
        () async {
      store.everWritten = true;
      expect(await svc.refresh(), isA<DriveModeUnavailable>());
      final mem = MemoryTuningBaselineStore();
      final s = await DriveModeService(io, mem).refresh();
      expect((s as DriveModeUnavailable).reason, contains('durable'));
      expect(io.writes, isEmpty);
    });

    test('a store fault blocks writes', () async {
      await svc.refresh();
      store.fault = 'disk full';
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeUnavailable).reason, contains('disk full'));
      expect(io.writes, isEmpty);
    });

    test('an unknown tune is never written', () async {
      await svc.refresh();
      io.vector = _baseline.withValue(TuningParam.throMap, 4200);
      expect(await svc.refresh(), isA<DriveModeUnknownTune>());
      expect(await svc.apply(DriveMode.standard), isA<DriveModeUnknownTune>());
      expect(io.writes, isEmpty);
    });

    test('a read-only build shows the mode but cannot change it', () async {
      io.unavailable = 'this build is read-only';
      final s = await svc.refresh();
      expect((s as DriveModeUnavailable).mode, DriveMode.standard);
      await svc.apply(DriveMode.sport);
      expect(io.writes, isEmpty);
    });
  });

  group('apply', () {
    test('Sport, Ludicrous, Standard: ordered, read back, verified', () async {
      await svc.refresh();
      expect((await svc.apply(DriveMode.sport) as DriveModeVerified).mode,
          DriveMode.sport);
      expect(io.vector, vectorFor(DriveMode.sport, _baseline));
      expect(store.everWritten, isTrue);
      expect((await svc.apply(DriveMode.ludicrous) as DriveModeVerified).mode,
          DriveMode.ludicrous);
      expect((await svc.apply(DriveMode.standard) as DriveModeVerified).mode,
          DriveMode.standard);
      expect(io.vector, _baseline);
    });

    final refusals = <String, void Function(FakeIo)>{
      'moving': (io) => io.rpm = 12,
      'reversing': (io) => io.rpm = -12,
      'not stopped long enough': (io) =>
          io.still = const Duration(milliseconds: 1500),
      'pedal pressed': (io) => io.throttle = 3,
      'throttle switch on': (io) => io.throttleSwitch = true,
      'throttle switch unreadable': (io) => io.throttleSwitch = null,
      'park brake off': (io) => io.park = false,
      'park brake unreadable': (io) => io.park = null,
      'active fault': (io) => io.fault = 7,
      'samples older than one poll cycle': (io) =>
          io.age = const Duration(milliseconds: 150),
      'retain set (EEPROM)': (io) => io.retain = 1,
      'calibration changed': (io) => io.calibration =
          const TuningCalibration(deadband: 3000, max: 22282, offset: 0),
    };
    for (final e in refusals.entries) {
      test('refused before any frame: ${e.key}', () async {
        await svc.refresh();
        e.value(io);
        final s = await svc.apply(DriveMode.sport);
        expect((s as DriveModeVerified).mode, DriveMode.standard);
        expect(s.note, startsWith('not changed'));
        expect(io.writes, isEmpty);
        expect(store.everWritten, isFalse);
      });
    }

    test(
        'the in-slot check refuses (the cart moved after the pre-write read): '
        'nothing sent, latched', () async {
      await svc.refresh();
      // Reads: 0 refresh, 1 apply snapshot, 2 the first pre-write read.
      io.beforeRead = (i) {
        if (i == 3) io.rpm = 5; // never reached: the slot check runs first
      };
      var slotChecks = 0;
      io.afterWrite = null;
      final guarded = _GuardMovesIo(io, () => slotChecks++);
      final s = await DriveModeService(guarded, store).apply(DriveMode.sport);
      expect(slotChecks, 1);
      expect(io.writes, isEmpty);
      expect((s as DriveModeVerified).note, contains('moving'));
    });

    test(
        'Codex #2: the connection changes after the first frame: one frame, '
        'nothing to the new connection', () async {
      await svc.refresh();
      io.afterWrite = (i) {
        if (i == 0) io.reconnect();
      };
      final s = await svc.apply(DriveMode.sport);
      expect(io.writes, hasLength(1));
      expect(s, isA<DriveModeMixed>());
    });

    test(
        'Codex #3: motion seen during a read-back latches: no rollback even '
        'if the cart is still again by then', () async {
      await svc.refresh();
      io.afterWrite = (i) {
        if (i == 0) io.rpm = 30; // moving during the read-back
      };
      io.beforeRead = (i) {
        if (i == 4) io.rpm = 0; // stopped again afterwards
      };
      final s = await svc.apply(DriveMode.sport);
      expect(io.writes, hasLength(1), reason: 'no rollback frame');
      expect((s as DriveModeMixed).reason, contains('moving'));
    });

    test('an unexplained change between frames latches (no rollback)',
        () async {
      await svc.refresh();
      io.afterWrite = (i) {
        if (i == 0) {
          io.vector = io.vector.withValue(TuningParam.lowAccTime, 2222);
        }
      };
      final s = await svc.apply(DriveMode.sport);
      expect(s, isA<DriveModeMixed>());
      expect(io.writes, hasLength(1));
    });

    for (final outcome in [
      TuningWriteResult.ok,
      TuningWriteResult.unknown,
      TuningWriteResult.refused,
    ]) {
      test(
          'Codex r2 #1: another field changes with a ${outcome.name} reply '
          '(the written one also wrong): latched, one frame, no rollback',
          () async {
        await svc.refresh();
        io.result = (i) => i == 0 ? outcome : TuningWriteResult.ok;
        io.stored = (p, raw) => io.writes.length == 1 ? raw - 1 : raw;
        io.afterWrite = (i) {
          if (i == 0) {
            io.vector = io.vector.withValue(TuningParam.fwdSpeedLimit, 5500);
          }
        };
        final s = await svc.apply(DriveMode.sport);
        expect(io.writes, hasLength(1));
        expect(s, isA<DriveModeMixed>());
      });
    }

    test(
        'Codex r2 #1: an unexplained change seen at the final verification: '
        'latched, no rollback (four frames)', () async {
      await svc.refresh();
      // Reads: 0 refresh, 1 apply snapshot, then a pre/back pair per frame
      // (2..9), then the final verification (10).
      io.beforeRead = (i) {
        if (i == 10) {
          io.vector = io.vector.withValue(TuningParam.fwdSpeedLimit, 5500);
        }
      };
      final s = await svc.apply(DriveMode.sport);
      expect(io.writes, hasLength(4));
      expect((s as DriveModeMixed).reason, contains('after the last write'));
    });

    test('INVCMD on a frame that changed the value anyway: latched', () async {
      await svc.refresh();
      io.result =
          (i) => i == 0 ? TuningWriteResult.refused : TuningWriteResult.ok;
      // The fake applies nothing on refused; simulate a value change.
      io.afterWrite = (i) {
        if (i == 0) io.vector = io.vector.withValue(TuningParam.throMap1, 3000);
      };
      final s = await svc.apply(DriveMode.sport);
      expect(io.writes, hasLength(1));
      expect(s, isA<DriveModeMixed>());
    });

    test('a rollback starts only from the vector the failure read back',
        () async {
      await svc.refresh();
      io.result =
          (i) => i == 1 ? TuningWriteResult.refused : TuningWriteResult.ok;
      // Reads: 0 refresh, 1 snapshot, 2/3 frame 1 pre/back, 4/5 frame 2
      // pre/back (refused), 6 the rollback's first read.
      io.beforeRead = (i) {
        if (i == 6) {
          io.vector = io.vector.withValue(TuningParam.lowAccTime, 2500);
        }
      };
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeMixed).reason, contains('before the rollback'));
      expect(io.writes, hasLength(2), reason: 'no rollback frame');
    });

    test('a refused frame part-way: rolled back to the snapshot', () async {
      await svc.refresh();
      io.result =
          (i) => i == 1 ? TuningWriteResult.refused : TuningWriteResult.ok;
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeVerified).mode, DriveMode.standard);
      expect(s.note, contains('rolled back'));
      expect(io.vector, _baseline);
    });

    test('a value that reads back different: rolled back', () async {
      await svc.refresh();
      io.stored = (p, raw) =>
          p == TuningParam.fwdSpeedLimit && raw == 6271 ? 6000 : raw;
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeVerified).note, contains('read back 6000'));
      expect(io.vector, _baseline);
    });

    test('no reply (applied anyway): unknown, then rolled back', () async {
      await svc.refresh();
      io.result =
          (i) => i == 0 ? TuningWriteResult.unknown : TuningWriteResult.ok;
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeVerified).note, contains('no reply'));
      expect(io.vector, _baseline);
    });

    test('the first frame refused (firmware takes no writes): unchanged',
        () async {
      await svc.refresh();
      io.result = (i) => TuningWriteResult.refused;
      final s = await svc.apply(DriveMode.sport);
      expect((s as DriveModeVerified).mode, DriveMode.standard);
      expect(s.note, contains('refused'));
      expect(io.writes, hasLength(1));
    });

    test('rollback impossible (the cart moved after an ordinary failure)',
        () async {
      await svc.refresh();
      io.result =
          (i) => i == 1 ? TuningWriteResult.refused : TuningWriteResult.ok;
      io.afterWrite = (i) {
        if (i == 1) io.rpm = 30;
      };
      final s = await svc.apply(DriveMode.sport);
      // Seen right at the read-back after the refused frame: latched.
      expect((s as DriveModeMixed).reason, contains('moving'));
      expect(io.writes, hasLength(2));
    });

    test('a store that cannot record the write: nothing sent', () async {
      await svc.refresh();
      final failing = _FailingStore(store.load()!);
      final s = await DriveModeService(io, failing).apply(DriveMode.sport);
      expect((s as DriveModeVerified).note, contains('could not record'));
      expect(io.writes, isEmpty);
    });
  });

  group('parked-test probe (section 13)', () {
    late DriveModeService probe;
    setUp(() {
      probe = DriveModeService(io, store,
          probeTest: true, clock: () => DateTime(2026, 11, 26));
    });

    test('off unless the probe test is built in', () async {
      await svc.refresh();
      final s = await svc.applyProbe('fake-1');
      expect((s as DriveModeUnavailable).reason, contains('not built in'));
      expect(io.writes, isEmpty);
    });

    test('probe then restore: exactly 3500 -> 3600 -> 3500, neutral required',
        () async {
      await probe.refresh();
      final p = await probe.applyProbe('fake-1');
      expect(p, isA<DriveModeProbe>());
      expect(io.vector, kProbeVector);
      expect(io.writes, [('ThroMap', 3600)]);
      expect(await probe.refresh(), isA<DriveModeProbe>());
      // Modes are blocked while the probe is in place.
      expect(await probe.apply(DriveMode.sport), isA<DriveModeUnknownTune>());
      final r = await probe.restoreProbe('fake-1');
      expect((r as DriveModeVerified).mode, DriveMode.standard);
      expect(io.vector, _baseline);
      expect(io.writes, [('ThroMap', 3600), ('ThroMap', 3500)]);
    });

    test('a command naming another connection is refused', () async {
      await probe.refresh();
      final s = await probe.applyProbe('fake-0');
      expect((s as DriveModeUnavailable).reason, contains('another'));
      io.reconnect();
      expect(await probe.applyProbe('fake-1'), isA<DriveModeUnavailable>());
      expect(io.writes, isEmpty);
    });

    for (final (name, set) in [
      ('forward selected', (FakeIo io) => io.forward = true),
      ('reverse selected', (FakeIo io) => io.reverse = true),
      ('direction unreadable', (FakeIo io) => io.forward = null),
    ]) {
      test('not neutral ($name): refused, nothing sent', () async {
        await probe.refresh();
        set(io);
        final s = await probe.applyProbe('fake-1');
        expect((s as DriveModeVerified).note, contains('not neutral'));
        expect(io.writes, isEmpty);
      });
    }

    test('neutral lost inside the write slot: nothing sent', () async {
      await probe.refresh();
      final moved = _NeutralLostInSlot(io);
      final s = await DriveModeService(moved, store, probeTest: true)
          .applyProbe('fake-1');
      expect(io.writes, isEmpty);
      expect((s as DriveModeVerified).note, contains('not neutral'));
    });

    test('the probe only from exactly the reference tune', () async {
      await probe.refresh();
      await probe.apply(DriveMode.sport); // not available? probeTest svc
      io.writes.clear();
      final s = await probe.applyProbe('fake-1');
      expect(s, isA<DriveModeVerified>());
      expect((s as DriveModeVerified).note, contains('needs the reference'));
      expect(io.writes, isEmpty);
    });

    test('restore only from exactly the probe vector', () async {
      await probe.refresh();
      final s = await probe.restoreProbe('fake-1');
      expect((s as DriveModeVerified).note, contains('needs the probe'));
      io.vector = kProbeVector.withValue(TuningParam.lowAccTime, 2900);
      expect(await probe.restoreProbe('fake-1'), isA<DriveModeUnknownTune>());
      expect(io.writes, isEmpty);
    });

    test('the probe needs the reference baseline (not any stored baseline)',
        () async {
      store.record(TuningBaseline(
          key: _profile.key,
          vector: _baseline.withValue(TuningParam.lowAccTime, 2000),
          calibration: _profile.referenceCalibration,
          recordedAt: DateTime(2026),
          provenance: 'other'));
      io.vector = _baseline.withValue(TuningParam.lowAccTime, 2000);
      final s = await probe.applyProbe('fake-1');
      expect((s as DriveModeUnavailable).reason, contains('reference'));
      expect(io.writes, isEmpty);
    });

    test('a refused probe frame with an unchanged read-back: unchanged',
        () async {
      await probe.refresh();
      io.result = (i) => TuningWriteResult.refused;
      final s = await probe.applyProbe('fake-1');
      expect((s as DriveModeVerified).mode, DriveMode.standard);
      expect(s.note, contains('refused'));
      expect(io.vector, _baseline);
    });
  });
}

/// Wraps [FakeIo]: the in-slot check sees the cart moving (as if it moved
/// between the pre-write read and the frame).
class _GuardMovesIo implements TuningIo {
  _GuardMovesIo(this.inner, this.onCheck);
  final FakeIo inner;
  final void Function() onCheck;
  @override
  TuningSession? get session => inner.session;
  @override
  String? writeUnavailable(TuningSession s) => inner.writeUnavailable(s);
  @override
  Future<TuningSnapshot> read(TuningSession s) => inner.read(s);
  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    onCheck();
    final r = guard(const TuningInterlock(
        motorRpmRaw: 9,
        throttleRaw: 0,
        throttleSwitch: false,
        parkBrake: true,
        activeFault: 0,
        stillFor: Duration.zero));
    if (r != null) return TuningWriteOutcome(TuningWriteResult.interlocked, r);
    return inner.write(s, p, raw, guard: guard);
  }
}

class _FailingStore implements TuningBaselineStore {
  _FailingStore(this._b);
  final TuningBaseline _b;
  @override
  bool get durable => true;
  @override
  String? get fault => null;
  @override
  bool get everWritten => false;
  @override
  TuningBaseline? load() => _b;
  @override
  void record(TuningBaseline b) {}
  @override
  void markWritten() => throw StateError('disk full');
}

/// Wraps [FakeIo]: the in-slot check sees forward selected.
class _NeutralLostInSlot implements TuningIo {
  _NeutralLostInSlot(this.inner);
  final FakeIo inner;
  @override
  TuningSession? get session => inner.session;
  @override
  String? writeUnavailable(TuningSession s) => inner.writeUnavailable(s);
  @override
  Future<TuningSnapshot> read(TuningSession s) => inner.read(s);
  @override
  Future<TuningWriteOutcome> write(TuningSession s, TuningParam p, int raw,
      {required String? Function(TuningInterlock) guard}) async {
    final r = guard(const TuningInterlock(
        motorRpmRaw: 0,
        throttleRaw: 0,
        throttleSwitch: false,
        parkBrake: true,
        activeFault: 0,
        stillFor: Duration(seconds: 10),
        forward: true,
        reverse: false));
    if (r != null) return TuningWriteOutcome(TuningWriteResult.interlocked, r);
    return inner.write(s, p, raw, guard: guard);
  }
}
