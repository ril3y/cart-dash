import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/head_unit/units/generic_android.dart';
import 'package:cart_dash/src/head_unit/units/qf.dart';
import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/pack_state_carry.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/setup/apply_result.dart';
import 'package:cart_dash/src/setup/setup_startup.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('setup_boot'));
  tearDown(() => dir.deleteSync(recursive: true));
  Future<CartStartup> start({
    LegacySettings settings = const LegacySettings(relayMode: 'off'),
    SourceConfig sources = const SourceConfig(),
    Duration busyWait = const Duration(milliseconds: 10),
    AccWiring defaultAccWiring = AccWiring.unknown,
    Map<String, dynamic>? bundled,
    Future<Directory> Function()? location,
    Future<LegacyLogState> Function()? legacy,
  }) =>
      prepareCartStartup(
          supportDirectory: location ?? () async => dir,
          defaultAccWiring: defaultAccWiring,
          bundled:
              bundled ?? jsonDecode(loadProfileJson()) as Map<String, Object?>,
          bundledProfile:
              bundled == null ? loadProfile() : CartProfile.fromJson(bundled),
          sources: sources,
          busyWait: busyWait,
          settings: settings,
          readLegacy: legacy ?? () async => const LegacyLogState());

  Future<CartStartup> prepare(
          WidgetTester tester, Future<CartStartup> Function() create) async =>
      (await tester.runAsync(create))!;

  Future<void> expectTemporary(WidgetTester tester, CartStartup boot) async {
    expect(boot.storageIssue, isNotNull);
    expect(boot.log.store, isA<MemoryLogStore>());
    final backend = FakeBackend(
        config: const SourceConfig(excar: SourceMode.live), values: parked());
    final dash = DashController(
        backend: backend,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: boot.profile,
        clock: () => kNow,
        mapTiles: const MapTiles.grid(),
        activeSetup: boot.setup,
        sessionLog: boot.log,
        trip: boot.trip,
        storageIssue: boot.storageIssue);
    try {
      await pumpDash(tester, dash);
      expect(backend.started, isTrue);
      final banner = find.textContaining('History is not being saved');
      expect(banner, findsOneWidget);
      backend.put({Keys.speedMph: 12.0}, quality: SignalQuality.live);
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(dash.bus.speedMagnitude, 12);
      final speed =
          find.byKey(Key(dash.focusLayout ? 'hud.speed' : 'stage.speed'));
      expect(tester.widget<Text>(speed).data, '12');
      // The warning persists across screens and when the cart stops.
      backend.put({Keys.speedMph: 0.0}, quality: SignalQuality.live);
      await tester.pump(const Duration(seconds: 3));
      dash.open('builtin.charging');
      await tester.pump();
      expect(banner, findsOneWidget);
      final edit = await dash.applyCartSetup(
          SetupCommitKind.replacePack, boot.setup,
          opId: 'blocked', baseRev: 0);
      expect(edit.status, SetupApplyStatus.blocked);
      expect(edit.reason, contains('Storage unavailable'));
      expect(boot.log.store.committedSetup(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      dash.dispose();
      await tester.pump();
    }
  }

  test(
      'startup captures the post-seed setup revision with its effective wiring',
      () async {
    final old = await start();
    expect(old.activeSetupRevision, 1);
    old.trip.dispose();
    old.log.dispose();
    final seeded = await start(defaultAccWiring: AccWiring.followsKey);
    addTearDown(seeded.log.dispose);
    addTearDown(seeded.trip.dispose);
    expect(seeded.setup.accWiring, AccWiring.followsKey);
    expect(seeded.activeSetupRevision, 2);
    seeded.log.store.commitSetup(
        SetupRequest(
            opId: 'later',
            kind: SetupCommitKind.edit,
            baseRev: 2,
            setup:
                seeded.setup.copyWith(accWiring: AccWiring.constant).toJson()),
        classifyPackSetup);
    expect(seeded.log.store.committedSetup()!.rev, 3);
    expect(seeded.activeSetupRevision, 2);
    expect(seeded.setup.accWiring, AccWiring.followsKey);
  });

  test(
      'only the QF profile seeds key-following ACC; an unreadable DB cannot enable it',
      () async {
    const identity = HeadUnitIdentity(host: HostPlatform.android);
    final qf = QfHeadUnit(identity);
    const generic = GenericAndroidHeadUnit(identity);
    expect(generic.defaultAccWiring, AccWiring.unknown);
    expect(qf.defaultAccWiring, AccWiring.followsKey);
    final qfBoot = await start(defaultAccWiring: qf.defaultAccWiring);
    expect(qfBoot.setup.accWiring, AccWiring.followsKey);
    expect(qfBoot.storageIssue, isNull);
    qfBoot.trip.dispose();
    qfBoot.log.dispose();
    File('${dir.path}/$cartLogFile').writeAsBytesSync([4, 3, 2]);
    final temporary = await start(defaultAccWiring: qf.defaultAccWiring);
    expect(temporary.storageIssue, isNotNull);
    expect(temporary.activeSetupRevision, isNull);
    expect(temporary.setup.accWiring, AccWiring.unknown);
    temporary.trip.dispose();
    temporary.log.dispose();
  });

  testWidgets('missing support keeps the dash and speed live and blocks Apply',
      (tester) async {
    final boot = await prepare(
        tester,
        () => start(
            location: () async =>
                throw const FileSystemException('storage inaccessible'),
            sources: const SourceConfig(excar: SourceMode.live)));
    expect(boot.support, isNull);
    expect(boot.storageIssue, contains('storage inaccessible'));
    await expectTemporary(tester, boot);
  });

  testWidgets(
      'a corrupt authoritative file stays byte-identical while live startup uses memory',
      (tester) async {
    final file = File('${dir.path}/$cartLogFile')
      ..writeAsBytesSync([12, 10, 9]);
    var prefsReads = 0;
    final boot = await prepare(
        tester,
        () => start(
            sources: const SourceConfig(charger: SourceMode.live),
            legacy: () async {
              prefsReads++;
              return const LegacyLogState();
            }));
    await expectTemporary(tester, boot);
    expect(prefsReads, 0);
    expect(file.readAsBytesSync(), [12, 10, 9]);
  });

  testWidgets(
      'an exclusive lock starts a temporary log, and releasing it restores the same setup',
      (tester) async {
    final first = await prepare(tester, start);
    first.log.dispose();
    final path = '${dir.path}/$cartLogFile';
    final locker = sqlite3.open(path);
    try {
      locker.execute('PRAGMA journal_mode = DELETE');
      locker.execute('BEGIN EXCLUSIVE');
      final before = File(path).readAsBytesSync();
      final boot = await prepare(tester, start);
      await expectTemporary(tester, boot);
      expect(File(path).readAsBytesSync(), before);
      locker.execute('ROLLBACK');
    } finally {
      locker.dispose();
    }
    final recovered = await prepare(tester, start);
    addTearDown(recovered.log.dispose);
    expect(recovered.storageIssue, isNull);
    expect(recovered.log.store, isA<SqliteLogStore>());
    expect(recovered.log.store.committedSetup()!.rev, 1);
  });

  testWidgets(
      'a journal without the main file remains in place without a replacement being published',
      (tester) async {
    final journal = File('${dir.path}/$cartLogFile-wal')
      ..writeAsBytesSync([1, 2]);
    await expectTemporary(tester, await prepare(tester, start));
    expect(File('${dir.path}/$cartLogFile').existsSync(), isFalse);
    expect(journal.readAsBytesSync(), [1, 2]);
  });

  testWidgets(
      'an incompatible live setup and malformed setup stay intact while the fallback runs',
      (tester) async {
    const live = SourceConfig(excar: SourceMode.live);
    final first = await prepare(tester, () => start(sources: live));
    final unsupported = first.setup.copyWith(
        controller: ControllerSetup.excar(pack: 'main', driver: {
      'inputs': {'brake_pedal': 'invalid'}
    }));
    first.log.store.commitSetup(
        SetupRequest(
            opId: 'foreign',
            kind: SetupCommitKind.edit,
            baseRev: 1,
            setup: unsupported.toJson()),
        classifyPackSetup);
    first.log.dispose();
    final path = '${dir.path}/$cartLogFile';
    final db = sqlite3.open(path);
    try {
      final archived =
          db.select('SELECT setup FROM setup_log WHERE rev=2').single['setup'];
      final before = File(path).readAsBytesSync();
      await expectTemporary(
          tester, await prepare(tester, () => start(sources: live)));
      expect(
          db.select('SELECT setup FROM setup_log WHERE rev=2').single['setup'],
          archived);
      expect(File(path).readAsBytesSync(), before);
      db.execute("UPDATE setup_log SET setup = 'broken' WHERE rev = 2");
      await expectTemporary(
          tester, await prepare(tester, () => start(sources: live)));
      expect(
          db.select('SELECT setup FROM setup_log WHERE rev=2').single['setup'],
          'broken');
    } finally {
      db.dispose();
    }
  });

  test(
      'normal relay and charger source-mode switches keep the durable database',
      () async {
    final first = await start(
        sources:
            const SourceConfig(charger: SourceMode.live, relay: RelayMode.live),
        settings: const LegacySettings(relayMode: 'live', chargerId: 'A'));
    first.log.dispose();
    final next = await start(
        sources:
            const SourceConfig(charger: SourceMode.sim, relay: RelayMode.sim),
        settings:
            const LegacySettings(relayMode: 'sim', chargerId: 'irrelevant'));
    addTearDown(next.log.dispose);
    expect(next.storageIssue, isNull);
    expect(next.log.store, isA<SqliteLogStore>());
    expect(next.setup.charger.bleId, 'A');
  });

  test('a saved cart with no fitted relay can select a simulated relay',
      () async {
    final first = await start();
    expect(first.setup.relayBox, RelayBoxKind.none);
    first.log.dispose();
    final sim = await start(
        sources: const SourceConfig(relay: RelayMode.sim),
        settings: const LegacySettings(relayMode: 'sim'));
    addTearDown(sim.log.dispose);
    expect(sim.storageIssue, isNull);
    expect(sim.log.store, isA<SqliteLogStore>());
    expect(sim.setup.relayBox, RelayBoxKind.none);
    expect(sim.log.store.committedSetup()!.rev, 1);
  });

  test(
      'an absent relay stays absent in live mode without discarding the durable log',
      () async {
    final first = await start();
    expect(first.setup.relayBox, RelayBoxKind.none);
    first.log.dispose();
    final boot = await start(
        sources: const SourceConfig(relay: RelayMode.live),
        settings: const LegacySettings(relayMode: 'live'));
    expect(boot.storageIssue, isNull);
    expect(boot.setup.relayBox, RelayBoxKind.none);
    expect(boot.log.store, isA<SqliteLogStore>());
    boot.log.dispose();
    final again = await start();
    addTearDown(again.log.dispose);
    expect(again.storageIssue, isNull);
    expect(again.setup.relayBox, RelayBoxKind.none);
    expect(again.log.store.committedSetup()!.rev, 1);
  });

  test('a saved BMS-only cart retains its hardware declaration on startup',
      () async {
    final original = await start();
    final setup = original.setup.copyWith(
      controller: const ControllerSetup.none(),
      charger: const ChargerSetup(kind: ChargerKind.bmsManaged, pack: 'main'),
      monitor: const MonitorSetup(
          kind: MonitorKind.bms, pack: 'main', driver: 'fixture', device: 'b1'),
    );
    original.log.store.commitSetup(
        SetupRequest(
            opId: 'bms',
            kind: SetupCommitKind.edit,
            baseRev: 1,
            setup: setup.toJson()),
        classifyPackSetup);
    original.log.dispose();
    final boot = await start(
        sources: const SourceConfig(
            charger: SourceMode.live, excar: SourceMode.live));
    addTearDown(boot.log.dispose);
    expect(boot.storageIssue, isNull);
    expect(boot.log.store, isA<SqliteLogStore>());
    expect(boot.setup.toJson(), setup.toJson());
    expect(boot.profile.inputs, isNull);
    expect(boot.profile.battery.monitor.kind, 'bms');
    expect(boot.profile.battery.monitor.driver, 'fixture');
    expect(boot.profile.battery.monitor.id, 'b1');
  });

  test(
      'a supported saved Lester target and a fitted but off relay survive restart; the legacy sign stays in epoch one',
      () async {
    final old = await start(
        settings: const LegacySettings(
            relayMode: 'off',
            relayBound: true,
            chargerId: 'old',
            chargerName: '  '));
    final initial = old.setup;
    expect(initial.charger.bleId, 'old');
    expect(initial.charger.bleName, isNull);
    final opposite =
        initial.controller.currentSign == CurrentSign.chargePositive
            ? CurrentSign.dischargePositive
            : CurrentSign.chargePositive;
    final next = initial.copyWith(
        controller: ControllerSetup.excar(
            pack: 'main',
            currentSign: opposite,
            driver: initial.controller.driver),
        charger: const ChargerSetup(
            kind: ChargerKind.lester,
            pack: 'main',
            bleId: 'new',
            bleName: 'replacement'));
    old.log.store.commitSetup(
        SetupRequest(
            opId: 'replace binding and sign',
            kind: SetupCommitKind.edit,
            baseRev: 1,
            setup: next.toJson(),
            calibration: setupCalibration(next)),
        classifyPackSetup);
    old.log.dispose();
    // A later app asset also changed sign. Old trip analytics must still
    // use epoch one's sign, irrespective of both the new setup and asset.
    final asset = jsonDecode(loadProfileJson()) as Map<String, dynamic>;
    (asset['limits'] as Map)['invertPackCurrent'] =
        opposite == CurrentSign.chargePositive;
    final boot = await start(
        bundled: asset,
        settings:
            const LegacySettings(relayMode: 'off', chargerId: 'stale-prefs'));
    addTearDown(boot.log.dispose);
    expect(boot.setup.charger.bleId, 'new');
    expect(boot.setup.relayBox, RelayBoxKind.battlemesh);
    expect(
        boot.profile.invertPackCurrent, opposite == CurrentSign.chargePositive);
    expect(boot.log.legacy.invertPackCurrent,
        initial.controller.currentSign == CurrentSign.chargePositive);
  });
}
