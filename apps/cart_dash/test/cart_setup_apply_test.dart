import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/battery/battery_store.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/pack_state_carry.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/setup/apply_result.dart';
import 'package:cart_dash/src/setup/setup_editor_actions.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers.dart';

/// The physical device stays the same across a pack replacement. Its new
/// binding must request its own retained-history baseline.
class _History implements CutoverHistorySource {
  @override
  final String device = 'test-device';
  @override
  final String pack = mainPack;
  @override
  final bool simulated = false;
  @override
  final bool ready = true;
  @override
  final int revision = 0;
  @override
  Future<HistoryBatch> read(String? cursor, {int max = 50}) async =>
      const HistoryBatch(
          records: [],
          nextCursor: 'original',
          coverage: HistoryCoverage.baseline);
  @override
  Future<HistoryBaseline> baselineAfterCutover() async => (
        batch: const HistoryBatch(
            records: [],
            nextCursor: 'replacement',
            coverage: HistoryCoverage.baseline),
        stillCurrent: () => true
      );
}

class _Log extends SessionLog {
  _Log(super.store) : super(clock: () => kNow);
  bool failFlush = false;
  int flushes = 0;
  @override
  void flushForSetupCommit() {
    flushes++;
    if (failFlush) throw StateError('injected recorder flush failure');
    super.flushForSetupCommit();
  }
}

class _Backend extends FakeBackend {
  _Backend(this.battery, {super.compositionIssues})
      : super(
            config: const SourceConfig(excar: SourceMode.live),
            values: {Keys.speedMph: 0.0}) {
    historySources = [_History()];
  }
  final LogBatteryStore battery;
  int checkpoints = 0;
  bool failCheckpoint = false;
  @override
  void checkpointBattery() {
    checkpoints++;
    if (failCheckpoint) throw StateError('injected estimator write failure');
    battery.writeCheckpoint({'v': 2, 'at': kNow.toIso8601String(), 'soc': 72});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String path;
  late SqliteLogStore store;
  late CartSetup setup;
  late _Log log;
  late _Backend backend;
  late TripTracker trip;
  late DashController dash;
  late DashSettings settings;
  late bool failFactory;
  late int builds;
  late DateTime observedNow;
  late bool disposed;
  late List<CartSetup> builtSetups;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('dash_setup_apply');
    path = '${dir.path}/cart.db';
    store = SqliteLogStore.open(path, clock: () => kNow);
    setup = loadCartSetup(
        store,
        jsonDecode(loadProfileJson()) as Map<String, Object?>,
        const LegacySettings());
    log = _Log(store);
    backend = _Backend(LogBatteryStore(log.writer));
    settings = DashSettings.memory()..attachWatering(log.writer);
    settings.logWatering(WateringLog(kNow, chargeCount: 20));
    log.writer.putPackState({'whPerMile': '83', 'learnedMiles': '14'});
    final profile = loadProfile();
    trip =
        TripTracker.load(log.writer, tripConfigFor(profile), clock: () => kNow);
    failFactory = false;
    builds = 0;
    observedNow = kNow;
    disposed = false;
    builtSetups = [];
    dash = DashController(
        backend: backend,
        settings: settings,
        registry: AppRegistry.memory(builtInApps()),
        profile: profile,
        clock: () => observedNow,
        activeSetup: setup,
        trip: trip,
        sessionLog: log,
        setupBackendFactory: (config, profile, next, candidate) {
          builds++;
          builtSetups.add(candidate);
          if (failFactory) throw StateError('injected activation failure');
          return _Backend(LogBatteryStore(next.writer),
              compositionIssues: candidate.charger.kind == ChargerKind.external
                  ? ['Other charger has no driver']
                  : const []);
        });
  });
  tearDown(() async {
    if (!disposed) dash.dispose();
    await Future<void>.delayed(Duration.zero);
    dir.deleteSync(recursive: true);
  });

  CartSetup rename() =>
      setup.copyWith(pack: setup.pack.copyWith(label: 'Another pack name'));
  CartSetup reserve() =>
      setup.copyWith(pack: setup.pack.copyWith(usableFraction: 0.75));
  Future<SetupApplyResult> apply(CartSetup c,
          {SetupCommitKind kind = SetupCommitKind.edit,
          String op = 'apply',
          int rev = 1}) =>
      dash.applyCartSetup(kind, c, opId: op, baseRev: rev);

  test('another writer cannot rebase the running setup onto its rename',
      () async {
    final other = SqliteLogStore.open(path);
    try {
      other.commitSetup(
          SetupRequest(
              opId: 'rename',
              kind: SetupCommitKind.edit,
              baseRev: 1,
              setup: rename().toJson()),
          classifyPackSetup);
    } finally {
      other.close();
    }
    expect(dash.setupRevision, 1);
    expect(dash.activeSetup!.pack.label, setup.pack.label);
    final editor = SetupEditor(dash);
    addTearDown(editor.dispose);
    expect(editor.restartRequired, isTrue);
    expect(editor.message, contains('Restart Cart Dash'));
    for (final rev in [1, 2]) {
      expect((await apply(reserve(), rev: rev)).status, SetupApplyStatus.stale);
    }
    final saved = store.committedSetup()!;
    expect(saved.rev, 2);
    expect(CartSetup.fromJson(saved.setup).pack.label, rename().pack.label);
    expect((log.flushes, backend.checkpoints, builds), (0, 0, 0));
  });

  test('changing only ACC wiring activates the new input on Apply', () async {
    final result = await apply(setup.copyWith(accWiring: AccWiring.followsKey));
    expect(result.status, SetupApplyStatus.applied);
    expect(builtSetups.single.accWiring, AccWiring.followsKey);
    expect(store.currentPack().install, 1);
  });

  test(
      'explicitly choosing the existing Unknown ACC is durable and retry-specific',
      () async {
    expect(setup.accWiring, AccWiring.unknown);
    final explicit = await dash.applyCartSetup(SetupCommitKind.edit, setup,
        opId: 'choose-unknown', baseRev: 1, accWiringExplicit: true);
    expect(explicit.status, SetupApplyStatus.applied);
    expect(explicit.receipt!.changes, isEmpty);
    final replay = await dash.applyCartSetup(SetupCommitKind.edit, setup,
        opId: 'choose-unknown', baseRev: 1, accWiringExplicit: true);
    expect(replay.receipt!.replayed, isTrue);
    final different = await dash.applyCartSetup(SetupCommitKind.edit, setup,
        opId: 'choose-unknown', baseRev: 1);
    expect(different.receipt, isNull);
    final reader = SqliteLogStore.open(path);
    try {
      final loaded = loadCartSetup(reader, const {}, const LegacySettings(),
          defaultAccWiring: AccWiring.followsKey);
      expect(loaded.accWiring, AccWiring.unknown);
      expect(reader.committedSetup()!.rev, 2);
    } finally {
      reader.close();
    }
  });

  test('pinning a controller cable rebuilds with its exact match', () async {
    const match = UsbCable(vid: 0x0403, pid: 0x6001, product: 'Workshop');
    final result = await apply(setup.copyWith(
        controller: ControllerSetup.excar(
            pack: 'main', driver: setup.controller.driver, cable: match)));
    expect(result.status, SetupApplyStatus.applied);
    expect(builtSetups.single.controller.cable, match);
    expect(dash.activeSetup!.controller.cable, match);
    expect(store.currentPack().install, 1);
  });

  test(
      'cosmetic Apply keeps all current consumers; replay, stale drafts and op collisions do no checkpointing',
      () async {
    final r = await apply(rename());
    expect(r.status, SetupApplyStatus.applied);
    expect(r.receipt!.rev, 2);
    expect(dash.setupRevision, r.receipt!.rev);
    expect(dash.activeSetup!.pack.label, 'Another pack name');
    expect(dash.sessionLog, same(log));
    expect(dash.trip, same(trip));
    expect(dash.backend, same(backend));
    expect(trip.meter.recentWhPerMile, 83);
    expect((log.flushes, backend.checkpoints, builds), (1, 1, 0));
    final replay = await apply(rename());
    expect(replay.receipt!.replayed, isTrue);
    expect(replay.receipt!.rev, r.receipt!.rev);
    expect((await apply(reserve())).status, SetupApplyStatus.blocked);
    expect(
        (await apply(reserve(), op: 'stale')).status, SetupApplyStatus.stale);
    expect((log.flushes, backend.checkpoints, builds), (1, 1, 0));
    expect(store.committedSetup()!.rev, 2);
    expect((await backend.battery.read())!['soc'], 72);
  });

  test(
      'reserve rebuilds on a new writer with learned efficiency and watering, and retires the old consumers',
      () async {
    final r = await apply(reserve());
    expect(r.status, SetupApplyStatus.applied, reason: r.reason);
    expect(builds, 1);
    expect(backend.disposed, isTrue);
    expect(dash.setupRevision, r.receipt!.rev);
    expect(dash.sessionLog, isNot(same(log)));
    expect(dash.trip, isNot(same(trip)));
    expect(dash.profile.battery.usableFraction, 0.75);
    expect(dash.trip.meter.recentWhPerMile, 83);
    expect(settings.watering.single.chargeCount, 20);
    expect(await (dash.backend as _Backend).battery.read(), isNull);
    expect(() => backend.battery.writeCheckpoint({'soc': 1}),
        throwsA(isA<StaleLease>()));
    expect(trip.checkpointForSetup, throwsA(isA<StaleLease>()));
    settings.logWatering(WateringLog(kNow.add(const Duration(days: 1))));
    expect(jsonDecode(store.packState()['watering']!) as List, hasLength(2));
    final replay = await apply(reserve());
    expect(replay.receipt!.replayed, isTrue);
    expect(builds, 1);
    expect((dash.backend as _Backend).checkpoints, 0);
  });

  test(
      'replacePack starts a fresh estimate and charger history while keeping Wh/mi',
      () async {
    HistoryScope scope(String key) =>
        (device: 'test-device', pack: key, simulated: false);
    await log.tickHistory();
    expect(store.historyCursor(scope('main')), 'original');
    final r = await apply(setup, kind: SetupCommitKind.replacePack);
    expect(r.status, SetupApplyStatus.applied, reason: r.reason);
    expect(store.currentPack().install, 2);
    expect(store.currentPack().historyKey, 'main#2');
    await dash.sessionLog.tickHistory();
    expect(store.historyCursor(scope('main#2')), 'replacement');
    expect(store.historyCursor(scope('main')), 'original');
    expect(settings.watering, isEmpty);
    expect(dash.trip.meter.recentWhPerMile, 83);
    expect(await (dash.backend as _Backend).battery.read(), isNull);
    expect(backend.checkpoints, 1);
  });

  test('changing a charger to None and back rebuilds on the new bindings',
      () async {
    final without = setup.copyWith(charger: const ChargerSetup.none());
    expect((await apply(without)).status, SetupApplyStatus.applied);
    expect(builtSetups.single.charger.kind, ChargerKind.none);
    expect(store.currentPack().binding, 2);
    expect((await apply(setup, rev: 2, op: 'restore')).status,
        SetupApplyStatus.applied);
    expect(builtSetups.last.charger.kind, ChargerKind.lester);
    expect(store.currentPack().binding, 3);
    expect(dash.activeSetup!.charger.kind, ChargerKind.lester);
  });

  test('a relay edit rebuilds its runtime without changing the pack epoch',
      () async {
    final relay = setup.relayBox == RelayBoxKind.none
        ? RelayBoxKind.battlemesh
        : RelayBoxKind.none;
    final changed = setup.copyWith(relayBox: relay);
    final oldEpoch = store.currentPack().seq;
    expect((await apply(changed)).status, SetupApplyStatus.applied);
    expect(builtSetups.single.relayBox, relay);
    expect(store.currentPack().seq, oldEpoch);
    await dash.applySources(const SourceConfig(relay: RelayMode.sim));
    expect(builtSetups.last.relayBox, relay);
    expect(builtSetups.length, 2);
    expect(dash.activeSetup!.relayBox, relay);
  });

  Future<_Backend> removeController() async {
    final without = setup.copyWith(controller: const ControllerSetup.none());
    expect((await apply(without)).status, SetupApplyStatus.applied);
    final next = dash.backend as _Backend;
    next.put({Keys.speedMph: null, Keys.gpsFix: true},
        quality: SignalQuality.live, at: observedNow, updatePack: false);
    return next;
  }

  void gps(_Backend next, int second,
      {double? speed = .3,
      double east = 0,
      int age = 0,
      SignalQuality quality = SignalQuality.live}) {
    observedNow = kNow.add(Duration(seconds: second));
    // WGS84 longitude at the equator, offset in metres.
    next.put(
        {Keys.gpsLat: 0.0, Keys.gpsLon: east / 111195, Keys.gpsSpeedMph: speed},
        quality: quality,
        at: observedNow.subtract(Duration(seconds: age)),
        updatePack: false);
  }

  Future<SetupApplyResult> refit() => apply(setup, rev: 2, op: 'refit');

  testWidgets(
      'fresh real GPS jitter allows a controller-free cart to refit after ten seconds',
      (tester) async {
    final next = await removeController();
    dash.sessionLog.writer.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: false,
        startedAt: kNow,
        lastSeenAt: kNow));
    gps(next, 0);
    expect((await refit()).status, SetupApplyStatus.blocked);
    for (var t = 1; t <= 10; t++) {
      gps(next, t, speed: [.1, .3, .5][t % 3], east: t.isEven ? 2.5 : -2.5);
      await tester.pump(const Duration(seconds: 1));
    }
    final result = await refit();
    expect(result.status, SetupApplyStatus.applied, reason: result.reason);
    dash.dispose();
    disposed = true;
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('identical real GPS fixes earn a window without repeated Apply',
      (tester) async {
    final next = await removeController();
    for (var t = 0; t <= 10; t++) {
      gps(next, t);
      await tester.pump(const Duration(seconds: 1));
    }
    expect((await refit()).status, SetupApplyStatus.applied);
    dash.dispose();
    disposed = true;
    await tester.pump(const Duration(seconds: 2));
  });

  test('GPS position jumping away and back breaks a parked window', () async {
    final next = await removeController();
    for (var t = 0; t <= 10; t++) {
      gps(next, t, east: t == 4 || t == 5 ? 15 : 0);
      expect((await refit()).status, SetupApplyStatus.blocked);
    }
  });

  test(
      'GPS slow roll below one mph, teleport and threshold crossing refuse refit',
      () async {
    final next = await removeController();
    for (var t = 0; t < 12; t++) {
      gps(next, t, speed: .8, east: t * .36);
      expect((await refit()).status, SetupApplyStatus.blocked);
    }
    // Motion interrupts the history. The first nine seconds after it
    // cannot prove a new stationary window.
    for (var t = 12; t <= 21; t++) {
      gps(next, t, speed: t == 12 ? 1 : 0, east: 3.96);
      expect((await refit()).status, SetupApplyStatus.blocked);
    }
    gps(next, 22, east: 30);
    expect((await refit()).status, SetupApplyStatus.blocked);
    expect(store.committedSetup()!.rev, 2);
  });

  for (final invalid in [
    'simulated',
    'stale',
    'future',
    'loss',
    'missing speed',
    'silent gap'
  ]) {
    test('a $invalid GPS reading breaks the parking window', () async {
      final next = await removeController();
      for (var t = 0; t < 10; t++) {
        gps(next, t);
        expect((await refit()).status, SetupApplyStatus.blocked);
      }
      if (invalid == 'loss') {
        next.put({Keys.gpsFix: false},
            at: observedNow, quality: SignalQuality.live, updatePack: false);
      } else {
        gps(next, invalid == 'silent gap' ? 16 : 10,
            speed: invalid == 'missing speed' ? null : .3,
            age: invalid == 'stale'
                ? 6
                : invalid == 'future'
                    ? -2
                    : 0,
            quality: invalid == 'simulated'
                ? SignalQuality.sim
                : SignalQuality.live);
      }
      expect((await refit()).status, SetupApplyStatus.blocked);
      final restart = observedNow.add(const Duration(seconds: 1));
      next.put({Keys.gpsFix: true},
          at: restart, quality: SignalQuality.live, updatePack: false);
      gps(next, restart.difference(kNow).inSeconds);
      expect((await refit()).status, SetupApplyStatus.blocked);
    });
  }

  test('an unsupported charger is saved and posts a notice until replaced',
      () async {
    final external = setup.copyWith(
        charger: const ChargerSetup(kind: ChargerKind.external, pack: 'main'));
    expect((await apply(external)).status, SetupApplyStatus.applied);
    expect(dash.notices.byKey('setup.devices')!.body, contains('no driver'));
    expect(dash.sourcesDisconnected, isFalse);
    expect((await apply(setup, rev: 2, op: 'return')).status,
        SetupApplyStatus.applied);
    expect(dash.notices.byKey('setup.devices'), isNull);
  });

  test('a failed trip checkpoint aborts before the estimator or the commit',
      () async {
    // With a fixed wall clock the first tick saves normally, the second
    // leaves a dirty checkpoint for Apply to finish. Wait for both actual
    // notifications instead of depending on a wall-clock delay.
    var ticks = 0;
    final dirty = Completer<void>();
    void observed() {
      if (++ticks == 2) dirty.complete();
    }

    trip.addListener(observed);
    await dirty.future;
    trip.removeListener(observed);
    final db = sqlite3.open(path);
    try {
      db.execute(
          "CREATE TRIGGER refuse_trip BEFORE INSERT ON cart_state WHEN NEW.name='total' BEGIN SELECT RAISE(ABORT,'trip checkpoint failed'); END");
      final failed = await apply(reserve());
      expect(failed.status, SetupApplyStatus.failed);
      expect(failed.reason, contains('trip checkpoint failed'));
      expect((log.flushes, backend.checkpoints, builds), (1, 0, 0));
      expect(store.committedSetup()!.rev, 1);
      expect(dash.trip, same(trip));
      db.execute('DROP TRIGGER refuse_trip');
      final retry = await apply(reserve());
      expect(retry.status, SetupApplyStatus.applied, reason: retry.reason);
    } finally {
      db.dispose();
    }
  });

  for (final failure in ['flush', 'estimator', 'commit']) {
    test('$failure failure keeps the previous consumers and permits a retry',
        () async {
      log.failFlush = failure == 'flush';
      backend.failCheckpoint = failure == 'estimator';
      final db = sqlite3.open(path);
      try {
        if (failure == 'commit') {
          db.execute(
              "CREATE TRIGGER refuse_edit BEFORE INSERT ON setup_log WHEN NEW.kind = 'edit' BEGIN SELECT RAISE(ABORT,'injected commit failure'); END");
        }
        final r = await apply(reserve());
        expect(r.status, SetupApplyStatus.failed, reason: r.reason);
        expect(store.committedSetup()!.rev, 1);
        expect(dash.activeSetup!.toJson(), setup.toJson());
        expect(dash.sessionLog, same(log));
        expect(dash.backend, same(backend));
        expect(backend.disposed, isFalse);
        expect(dash.trip, same(trip));
        expect(builds, 0);
        expect(backend.checkpoints, failure == 'flush' ? 0 : 1);
        log.writer.putCartState({'proof': 'old still writes'});
        log.failFlush = false;
        backend.failCheckpoint = false;
        db.execute('DROP TRIGGER IF EXISTS refuse_edit');
        final retry = await apply(reserve());
        expect(retry.status, SetupApplyStatus.applied, reason: retry.reason);
        expect(store.cartState()['proof'], 'old still writes');
        expect(store.committedSetup()!.rev, 2);
      } finally {
        db.dispose();
      }
    });
  }

  test(
      'Apply blocks even a slow reverse below the HUD threshold before touching a checkpoint',
      () async {
    for (final speed in [-0.2, 0.2, 5.0]) {
      // Motion wins even if the other input would allow Apply while charging.
      backend.put({Keys.speedMph: speed, Keys.batteryState: 'charging'},
          updatePack: false);
      final r = await apply(rename());
      expect(r.status, SetupApplyStatus.blocked, reason: 'speed $speed');
      expect(store.committedSetup()!.rev, 1);
    }
    expect((log.flushes, backend.checkpoints, builds), (0, 0, 0));
  });

  test(
      'a failed activation reports restart required and preserves the committed receipt on retry',
      () async {
    failFactory = true;
    final r = await apply(reserve());
    expect(r.status, SetupApplyStatus.restartRequired, reason: r.reason);
    expect(r.receipt!.rev, 2);
    expect(store.committedSetup()!.setup, reserve().toJson());
    expect(dash.sourceRestartRequired, isTrue);
    expect(backend.disposed, isTrue);
    expect(dash.sourcesDisconnected, isTrue);
    expect(trip.checkpointForSetup, throwsA(isA<StaleLease>()));
    final again = await apply(reserve());
    expect(again.status, SetupApplyStatus.restartRequired);
    expect(again.receipt!.replayed, isTrue);
    expect((backend.checkpoints, builds), (1, 1));
  });
}
