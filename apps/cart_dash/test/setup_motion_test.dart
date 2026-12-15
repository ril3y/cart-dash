import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/setup/apply_result.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

class _InstalledUnit extends HeadUnit {
  const _InstalledUnit()
      : super(const HeadUnitIdentity(host: HostPlatform.android));

  @override
  String get id => 'installed-fixture';
  @override
  String get displayName => 'Installed cart';
  @override
  bool get expectsLiveController => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SqliteLogStore store;
  late CartSetup current;
  late FakeBackend backend;
  late DashController dash;

  setUp(() {
    store = SqliteLogStore.memory(clock: () => kNow);
    current = loadCartSetup(store, const {}, const LegacySettings());
    backend = FakeBackend(); // can also represent a fallback to simulated data
    dash = DashController(
      backend: backend,
      settings: DashSettings.memory(),
      registry: AppRegistry.memory(builtInApps()),
      profile: loadProfile(),
      activeSetup: current,
      headUnit: const _InstalledUnit(),
      sessionLog: SessionLog(store, clock: () => kNow),
      clock: () => kNow,
    );
  });
  tearDown(() async {
    dash.dispose();
    await Future<void>.delayed(Duration.zero);
  });

  Future<void> check(SetupApplyStatus expected) async {
    final result = await dash.applyCartSetup(SetupCommitKind.edit,
        current.copyWith(pack: current.pack.copyWith(label: 'Renamed')),
        opId: 'edit', baseRev: 1);
    expect(result.status, expected, reason: result.reason);
    expect(store.committedSetup()!.rev,
        expected == SetupApplyStatus.applied ? 2 : 1);
  }

  test('GPS movement blocks Apply even when the controller reports zero',
      () async {
    backend.put({Keys.speedMph: 0.0, Keys.gpsSpeedMph: 8.0},
        at: kNow, quality: SignalQuality.live, updatePack: false);
    await check(SetupApplyStatus.blocked);
  });

  test('an open live trip blocks a sub-threshold GPS crawl at zero drive speed',
      () async {
    dash.sessionLog.writer.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: false,
        startedAt: kNow,
        lastSeenAt: kNow));
    backend.put({Keys.speedMph: 0.0, Keys.gpsSpeedMph: .7},
        at: kNow, quality: SignalQuality.live, updatePack: false);
    await check(SetupApplyStatus.blocked);
  });

  test('an old nonzero drive sample does not veto a current live charge',
      () async {
    backend.put({Keys.speedMph: 4.0},
        at: kNow.subtract(const Duration(hours: 1)),
        quality: SignalQuality.live,
        updatePack: false);
    backend.put({Keys.batteryState: 'charging'},
        at: kNow, quality: SignalQuality.live, updatePack: false);
    await check(SetupApplyStatus.applied);
  });

  for (final age in [
    Duration.zero, // explicitly marked stale, despite its timestamp
    Keys.spec(Keys.speedMph)!.maxAge! + const Duration(milliseconds: 1),
    -const Duration(milliseconds: 1),
  ]) {
    test('a stale or future zero cannot establish parked (age $age)', () async {
      backend.put({Keys.speedMph: 0.0},
          at: kNow.subtract(age),
          quality: SignalQuality.live,
          stale: age == Duration.zero ? {Keys.speedMph} : {},
          updatePack: false);
      await check(SetupApplyStatus.blocked);
    });
  }

  test('fresh live charging allows Apply without a speed reading', () async {
    backend.put({Keys.batteryState: 'charging'},
        at: kNow, quality: SignalQuality.live, updatePack: false);
    await check(SetupApplyStatus.applied);
  });

  test('demo speed and charging on an installed cart cannot permit Apply',
      () async {
    backend.put({Keys.speedMph: 0.0, Keys.batteryState: 'charging'},
        at: kNow, quality: SignalQuality.sim, updatePack: false);
    await check(SetupApplyStatus.blocked);
  });
}
