import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_ble/cart_ble.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/cart_setup_defaults.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/setup/apply_result.dart';
import 'package:cart_dash/src/setup/charger_selection.dart';
import 'package:cart_log/sqlite.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reactive_ble_platform_interface/reactive_ble_platform_interface.dart';

import 'helpers.dart';

const second =
    NearbyDevice(id: 'B', name: 'Second charger', rssi: -30, isCharger: true);

/// The BLE plugin registers a platform only on Android, iOS and macOS. On
/// Linux (CI) its default platform throws from initialize(), which the
/// shared FlutterReactiveBle calls as soon as it is made.
class _QuietBle extends ReactiveBlePlatform {
  @override
  Future<void> initialize() async {}
  @override
  Stream<BleStatus> get bleStatusStream => const Stream.empty();
}

class _Ble extends ChargerBle {
  _Ble() : super(chosenId: 'A', chosenName: 'First charger');
  @override
  List<NearbyDevice> get nearby => [second];
}

class _Backend extends FakeBackend {
  _Backend({this.hold, this.onStarting})
      : super(
            config: const SourceConfig(
                excar: SourceMode.live, charger: SourceMode.live),
            values: {Keys.speedMph: 0.0});
  final Completer<void>? hold;
  final void Function()? onStarting;
  @override
  void start() {
    onStarting?.call();
    super.start();
  }

  @override
  Future<void> dispose() async {
    if (hold != null) await hold!.future;
    await super.dispose();
  }
}

void main() {
  ReactiveBlePlatform.instance = _QuietBle();
  TestWidgetsFlutterBinding.ensureInitialized();
  late SqliteLogStore store;
  late Directory dir;
  late DashController dash;
  late _Ble ble;
  late _Backend old;
  late Completer<void> stop;
  late List<String?> starts;
  late bool disposed;
  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [
      'flutter_reactive_ble_method',
      'flutter_reactive_ble_status'
    ]) {
      messenger.setMockMethodCallHandler(
          MethodChannel(channel), (_) async => null);
    }
  });
  setUp(() {
    dir = Directory.systemTemp.createTempSync('charger_selection');
    store = SqliteLogStore.open('${dir.path}/cart.db', clock: () => kNow);
    final setup = loadCartSetup(
        store,
        jsonDecode(loadProfileJson()) as Map<String, Object?>,
        const LegacySettings(chargerId: 'A', chargerName: 'First charger'));
    ble = _Ble();
    starts = [];
    disposed = false;
    stop = Completer<void>();
    old = _Backend(hold: stop);
    dash = DashController(
        backend: old,
        profile: loadProfile(),
        registry: AppRegistry.memory(builtInApps()),
        settings: DashSettings.memory(),
        clock: () => kNow,
        chargerBle: ble,
        activeSetup: setup,
        initialApp: 'builtin.charging',
        sessionLog: SessionLog(store, clock: () => kNow),
        setupBackendFactory: (_, profile, log, candidate) =>
            _Backend(onStarting: () => starts.add(ble.chosenId)));
  });
  tearDown(() async {
    if (!stop.isCompleted) stop.complete();
    if (!disposed) dash.dispose();
    await Future<void>.delayed(Duration.zero);
    dir.deleteSync(recursive: true);
  });

  test(
      'Pick and Forget commit a charger binding before the connector adopts it; same-id retry keeps it',
      () async {
    final result = dash.selectCharger(second);
    expect(store.currentPack().binding, 2);
    expect(
        CartSetup.fromJson(store.committedSetup()!.setup).charger.bleId, 'B');
    expect(ble.chosenId, 'A',
        reason: 'the previous hardware session is still alive');
    stop.complete();
    expect((await result).status, SetupApplyStatus.applied);
    expect(ble.chosenId, 'B');
    expect(starts, ['B']);
    final boot = chargerBleForSetup(loadCartSetup(
        store,
        jsonDecode(loadProfileJson()) as Map<String, Object?>,
        const LegacySettings(chargerId: 'A', chargerName: 'First charger')));
    expect(boot.chosenId, 'B',
        reason: 'the log is authoritative over stale preferences');
    boot.dispose();
    expect((await dash.selectCharger(second)).status, SetupApplyStatus.applied);
    expect(store.currentPack().binding, 2);
    expect(dash.setupRevision, 2);
    expect((await dash.selectCharger(null)).status, SetupApplyStatus.applied);
    expect(store.currentPack().binding, 3);
    expect(ble.chosenId, isNull);
    expect(starts, ['B', null]);
    final restored = loadCartSetup(
        store,
        jsonDecode(loadProfileJson()) as Map<String, Object?>,
        const LegacySettings(chargerId: 'A', chargerName: 'First charger'));
    expect(restored.charger.bleId, isNull);
  });

  test(
      'a committed name edit updates the picker with no new writer or transport',
      () async {
    final log = dash.sessionLog;
    const renamed = NearbyDevice(
        id: 'A', name: 'Garage charger', isCharger: true, rssi: -30);
    expect(
        (await dash.selectCharger(renamed)).status, SetupApplyStatus.applied);
    expect(ble.chosenName, renamed.name);
    expect(dash.sessionLog, same(log));
    expect(store.currentPack().binding, 1);
    expect(starts, isEmpty);
  });

  testWidgets(
      'the picker and Forget report a blocked change while moving and keep the chosen device',
      (tester) async {
    old.put({Keys.speedMph: 4.5});
    await pumpDash(tester, dash);
    await tester.tap(find.byKey(const Key('charging.link')));
    await settle(tester);
    final pick = find.byKey(const Key('connection.device.B'));
    await tester.ensureVisible(pick);
    await tester.tap(pick);
    await settle(tester);
    expect(find.byKey(const Key('connection.selectionError')), findsOneWidget);
    expect(ble.chosenId, 'A');
    final forget = find.byKey(const Key('connection.forget'));
    await tester.ensureVisible(forget);
    await tester.tap(forget);
    await settle(tester);
    expect(ble.chosenId, 'A');
    expect(dash.setupRevision, 1);
    stop.complete();
    dash.dispose();
    disposed = true;
    await tester.pump();
  });
}
