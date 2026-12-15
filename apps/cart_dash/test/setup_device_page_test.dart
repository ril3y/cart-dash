import 'package:cart_ble/cart_ble.dart';
import 'package:cart_dash/src/apps/input_mapping_page.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/setup/setup_device_page.dart';
import 'package:cart_dash/src/setup/setup_editor_actions.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'quiet_ble.dart';
import 'setup_page_fixture.dart';

class _Discovery extends ChargerBle {
  _Discovery() : super(chosenId: 'fixture', chosenName: 'Summit II');
  @override
  List<NearbyDevice> get nearby => const [
        NearbyDevice(
            id: 'draft', name: 'Test Lester', rssi: -48, isCharger: true)
      ];
}

void main() {
  Future<SetupEditor> open(WidgetTester tester, SetupHardwarePage page,
      {ChargerBle? ble}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dash = setupPageController(chargerBle: ble);
    final editor = SetupEditor(dash);

    await tester.pumpWidget(DashScope(
        controller: dash,
        child: BusScope(
            model: dash.bus,
            child: CartTheme(
                palette: CartPalette.day,
                child: MaterialApp(
                    home: Scaffold(
                        body: ListView(children: [
                  ListenableBuilder(
                      listenable: editor,
                      builder: (context, _) =>
                          SetupDevicePageBody(editor: editor, page: page))
                ])))))));
    await tester.pump();
    return editor;
  }

  void close(SetupEditor editor) {
    editor.dispose();
    editor.dash.dispose();
  }

  Future<void> choose(WidgetTester t, String key) async {
    final finder = find.byKey(Key('setup.$key'));
    await t.ensureVisible(finder);
    await t.tap(finder);
    await t.pump();
  }

  testWidgets('controller, cable, sign and input mapping use the draft',
      (tester) async {
    final editor = await open(tester, SetupHardwarePage.controller);
    final original = editor.draft.controller;
    await choose(tester, 'currentSign');
    expect(editor.draft.controller.currentSign, isNot(original.currentSign));
    expect(editor.draft.controller.driver, original.driver);
    const ch = MethodChannel('cartdash/usb');
    final msg =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final methods = <String>[];
    msg.setMockMethodCallHandler(ch, (call) async {
      methods.add(call.method);
      return call.method == 'devices'
          ? [
              {
                'id': 5,
                'vid': 0x403,
                'pid': 0x6001,
                'product': 'Drive',
                'serial': 'X'
              }
            ]
          : null;
    });
    const ec = MethodChannel('cartdash/usb/events');
    msg.setMockMethodCallHandler(ec, (_) async => null);
    addTearDown(() {
      msg.setMockMethodCallHandler(ch, null);
      msg.setMockMethodCallHandler(ec, null);
    });
    await choose(tester, 'cable');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Drive'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(editor.draft.controller.cable,
        const UsbCable(vid: 0x403, pid: 0x6001, product: 'Drive', serial: 'X'));
    expect(methods, ['devices']);
    expect(editor.dash.activeSetup!.controller.cable, original.cable);
    await choose(tester, 'inputs');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(InputMappingPage), findsOneWidget);
    await tester.tap(find.byKey(const Key('mapping.close')));
    await tester.pump(const Duration(milliseconds: 400));
    await choose(tester, 'controller.none');
    expect(editor.draft.controller.kind, ControllerKind.none);
    close(editor);
  });
  testWidgets('a charger pick or forget never changes the running binding',
      (tester) async {
    useQuietBle();
    final ble = _Discovery();
    final editor = await open(tester, SetupHardwarePage.charger, ble: ble);
    expect(find.text('No charger on this cart'), findsOneWidget);
    expect(find.text('Not in this build. Watch the pack current.'),
        findsOneWidget);
    expect(find.text('Not in this build. Choose a BMS battery monitor first.'),
        findsOneWidget);
    await choose(tester, 'ble');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('connection.release')), findsNothing);
    await tester.tap(find.byKey(const Key('connection.device.draft')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(editor.draft.charger.bleId, 'draft');
    expect(ble.chosenId, 'fixture');
    await choose(tester, 'ble.forget');
    expect(editor.draft.charger.bleId, isNull);
    expect(ble.chosenId, 'fixture');
    await choose(tester, 'charger.external');
    expect(editor.draft.charger.kind, ChargerKind.external);
    await choose(tester, 'charger.bmsManaged');
    expect(editor.draft.charger.kind, ChargerKind.external);
    await choose(tester, 'charger.none');
    expect(editor.draft.charger.kind, ChargerKind.none);
    editor.update(editor.draft.copyWith(
        monitor: const MonitorSetup(kind: MonitorKind.bms, pack: 'main')));
    await tester.pump();
    expect(find.text('Not in this build. The BMS manages charging.'),
        findsOneWidget);
    await choose(tester, 'charger.bmsManaged');
    expect(editor.draft.charger.kind, ChargerKind.bmsManaged);
    close(editor);
  });
  testWidgets('monitor choices keep a BMS-managed charger valid',
      (tester) async {
    final editor = await open(tester, SetupHardwarePage.monitor);
    await choose(tester, 'monitor.bms');
    expect(editor.draft.monitor.kind, MonitorKind.bms);
    editor.update(editor.draft.copyWith(
        charger:
            const ChargerSetup(kind: ChargerKind.bmsManaged, pack: 'main')));
    await tester.pump();
    await choose(tester, 'monitor.shunt');
    expect(editor.draft.monitor.kind, MonitorKind.bms);
    editor.update(editor.draft.copyWith(charger: const ChargerSetup.none()));
    await tester.pump();
    await choose(tester, 'monitor.shunt');
    expect(editor.draft.monitor.kind, MonitorKind.shunt);
    expect(editor.dash.activeSetup!.monitor.kind, MonitorKind.none);
    close(editor);
  });
  testWidgets('relay choices are staged', (tester) async {
    final editor = await open(tester, SetupHardwarePage.relay);
    await choose(tester, 'relay.none');
    expect(editor.draft.relayBox, RelayBoxKind.none);
    expect(editor.dash.activeSetup!.relayBox, RelayBoxKind.battlemesh);
    await choose(tester, 'relay.battlemesh');
    expect(editor.dirty, isFalse);
    close(editor);
  });
  testWidgets('an explicit head-unit choice is saved even at the seeded value',
      (tester) async {
    final editor = await open(tester, SetupHardwarePage.acc);
    await choose(tester, 'acc.followsKey');
    expect(editor.dirty, isTrue);
    await choose(tester, 'acc.constant');
    expect(editor.draft.accWiring, AccWiring.constant);
    await choose(tester, 'acc.unknown');
    expect(editor.draft.accWiring, AccWiring.unknown);
    expect(editor.dash.activeSetup!.accWiring, AccWiring.followsKey);
    close(editor);
  });
}
