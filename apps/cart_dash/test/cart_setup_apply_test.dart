import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/battery/battery_store.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/setup/apply_result.dart';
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
  _Backend(this.battery)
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
    dash = DashController(
        backend: backend,
        settings: settings,
        registry: AppRegistry.memory(builtInApps()),
        profile: profile,
        clock: () => kNow,
        activeSetup: setup,
        trip: trip,
        sessionLog: log,
        setupBackendFactory: (config, profile, next) {
          builds++;
          if (failFactory) throw StateError('injected activation failure');
          return _Backend(LogBatteryStore(next.writer));
        });
  });
  tearDown(() async {
    dash.dispose();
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

  test(
      'cosmetic Apply keeps all current consumers; replay, stale drafts and op collisions do no checkpointing',
      () async {
    final r = await apply(rename());
    expect(r.status, SetupApplyStatus.applied);
    expect(r.receipt!.rev, 2);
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
