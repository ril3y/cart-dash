// The real path: CartCore in sim mode, assets read through rootBundle
// exactly as main.dart does, shown in the shell. No hardware.
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/main.dart' show makeBackend;
import 'package:cart_dash/src/controller/usb_serial_link.dart'
    show usbSerialConnector;
import 'package:cart_dash/src/head_unit/units/mac_dev.dart'
    show kHeadUnitWindow;
import 'package:cart_dash/src/app.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:window_manager/window_manager.dart';

import '../tool/bundle_sources.dart';
import 'helpers.dart';

Future<CartAssets> bundled() =>
    CartAssets.fromReader((p) => rootBundle.loadString('assets/excar/$p'));

void main() {
  test('bundled EXCAR assets match their package sources', () async {
    final src = bundleSources();
    for (final e in src.entries) {
      final copy = File('assets/excar/${e.key}');
      expect(copy.existsSync(), isTrue,
          reason: '${e.key} missing: run dart run tool/sync_assets.dart');
      expect(copy.readAsBytesSync(), File(e.value).readAsBytesSync(),
          reason: '${e.key} drifted: run dart run tool/sync_assets.dart');
    }
  });

  testWidgets('sim drive scenario reaches the Drive screen', (tester) async {
    final assets = (await tester.runAsync(bundled))!;
    late DashBackend backend;
    await tester.runAsync(() async {
      backend = makeBackend(const SourceConfig(), assets,
          cartInputs: loadProfile().inputs)
        ..start();
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (backend.bus.latest(Keys.speedMph) == null ||
          backend.bus.latest(Keys.parkBrake) == null ||
          backend.bus.latest(Keys.ctrlLink)?.value != 'connected') {
        if (DateTime.now().isAfter(end)) fail('controller sim did not start');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    final c = DashController(
      backend: backend,
      settings: DashSettings.memory(theme: ThemeChoice.day),
      registry: AppRegistry.memory(builtInApps()),
      profile: loadProfile(),
      clock: () => kNow,
      mapTiles: const MapTiles.grid(),
    );
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DashApp(controller: c));
    await tester.pump();
    final speed = tester.widget<Text>(find.byKey(const Key('stage.speed')));
    expect(speed.data, isNot('—'));
    expect(find.text('SIM'), findsOneWidget);
    expect(find.byKey(const Key('status.bluetooth')), findsOneWidget);

    // The sim is the owner's controller (TFW-P0301, firmware 3.1,
    // configuration 149, software 4): the cart profile's inputs apply.
    expect(backend.bus.latest(Keys.ctrlInputMap)?.value, 'cart-profile');
    final map = backend.inputMap!;
    expect(map.fromCartProfile, isTrue);
    expect(map.verified, isTrue);
    expect(map.mismatch, isNull);
    expect(backend.bus.latest(Keys.parkBrake)?.asBool, isTrue,
        reason: 'the sim starts parked');

    // The controller holds the one charger command port; nothing else that
    // reaches the backend can claim it.
    expect(backend.claimChargerCommands, throwsStateError);

    // The Battery widget on Home reads health from the sim; let its zero-
    // delay timer fire before the tree goes.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  });

  test('unwired modes give readable errors', () async {
    final src = bundleSources();
    final assets =
        await CartAssets.fromReader((p) => File(src[p]!).readAsString());
    expect(
        () => makeBackend(const SourceConfig(charger: SourceMode.live), assets),
        throwsA(isA<ArgumentError>()
            .having((e) => e.message, 'message', contains('cart_ble'))));
    expect(
        () => makeBackend(const SourceConfig(excar: SourceMode.replay), assets),
        throwsUnsupportedError);
    // Controller `live` is wired now: makeBackend builds the backend with the
    // head unit's USB-serial connector (the FTDI link is opened lazily on
    // start, so this succeeds off-device); without one it is a readable
    // error.
    expect(
        makeBackend(const SourceConfig(excar: SourceMode.live), assets,
            serial: usbSerialConnector),
        isA<DashBackend>());
    expect(
        () => makeBackend(const SourceConfig(excar: SourceMode.live), assets),
        throwsArgumentError);
  });

  testWidgets('sim charging scenario: battery health and fault history',
      (tester) async {
    final assets = (await tester.runAsync(bundled))!;
    await tester.runAsync(() async {
      final b = makeBackend(
          const SourceConfig(scenario: SimScenario.charging), assets)
        ..start();
      final h = await b.batteryHealth();
      expect(h.grade, isNotNull);
      expect(h.cycles, hasLength(30));
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (b.bus.latest(Keys.ctrlLink)?.value != 'connected') {
        if (DateTime.now().isAfter(end)) fail('controller sim did not start');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final f = await b.readFaultHistory();
      expect([...f.faults, ...f.alarms], isNotEmpty);
      final cat = await b.faultCatalog();
      expect(cat.table, 'TFW-P0301');
      await b.dispose();
    });
  });

  test('Mac window: 1280x720, hidden title bar, no traffic-light buttons', () {
    expect(kHeadUnitWindow.size, const Size(1280, 720));
    expect(kHeadUnitWindow.titleBarStyle, TitleBarStyle.hidden);
    // window_manager 0.5.2 keeps the buttons unless this is false.
    expect(kHeadUnitWindow.windowButtonVisibility, isFalse);
  });
}
