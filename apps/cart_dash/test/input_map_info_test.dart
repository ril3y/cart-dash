import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

const _sim = SourceConfig();

const _options = [
  InputMapOption(
      id: 'bintelli-beyond-tfw-p0301',
      name: "Bintelli Beyond (owner's cart, TFW-P0301)",
      verified: true,
      matches: true),
  InputMapOption(
      id: 'excar-vendor-default-tfw-p030x',
      name: 'EXCAR vendor default (TFW-P030x)',
      verified: false,
      matches: true),
];

const ownerMap = InputMapView(
  id: 'bintelli-beyond-tfw-p0301',
  name: "Bintelli Beyond (owner's cart, TFW-P0301)",
  verified: true,
  manual: false,
  match: 'table TFW-P0301 · firmware 3.1 · configuration 149 · software 4',
  inputs: [
    InputMapInputView(
        id: 'park_brake',
        label: 'Parking brake',
        source: 'DISignal bit 14 active-low',
        verified: '2026-10-26'),
    InputMapInputView(id: 'brake_pedal', label: 'Brake pedal'),
  ],
  options: _options,
);

void main() {
  Future<DashController> pump(WidgetTester tester, FakeBackend b) async {
    final c = controllerFor(b, app: 'builtin.controller');
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DashScope(
      controller: c,
      child: BusScope(
        model: c.bus,
        child: CartTheme(
          palette: CartPalette.day,
          child: const MaterialApp(
            debugShowCheckedModeBanner: false,
            home:
                Scaffold(body: ControllerPane(initialTab: ControllerTab.info)),
          ),
        ),
      ),
    ));
    await tester.pump();
    return c;
  }

  Future<void> finish(WidgetTester tester, DashController c) async {
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('no map section before the controller is identified',
      (tester) async {
    final c = await pump(tester, FakeBackend(config: _sim, values: parked()));
    expect(find.byKey(const Key('controller.inputs.map')), findsNothing);
    await finish(tester, c);
  });

  testWidgets('active map, verified, each input; pick another and back',
      (tester) async {
    final b = FakeBackend(config: _sim, values: parked())..inputMap = ownerMap;
    final c = await pump(tester, b);
    expect(b.inputMapOverride, isNull, reason: 'automatic by default');
    expect(text(tester, 'controller.inputs.name'),
        "Bintelli Beyond (owner's cart, TFW-P0301)");
    expect(text(tester, 'controller.inputs.status'),
        "Verified on a cart · chosen by the controller's identity");
    expect(
        find.descendant(
            of: find.byKey(const Key('controller.inputs.park_brake')),
            matching:
                find.text('DISignal bit 14 active-low · verified 2026-10-26')),
        findsOneWidget);
    expect(
        find.descendant(
            of: find.byKey(const Key('controller.inputs.brake_pedal')),
            matching: find.text('Not sensed')),
        findsOneWidget);

    await tester.tap(find.byKey(const Key('controller.inputs.map')));
    await tester.pumpAndSettle();
    expect(find.text('Controller inputs'), findsOneWidget);
    await tester.tap(find.byKey(
        const Key('controller.inputs.option.excar-vendor-default-tfw-p030x')));
    await tester.pumpAndSettle();
    expect(b.inputMapOverride, 'excar-vendor-default-tfw-p030x');
    expect(c.settings.inputMap, 'excar-vendor-default-tfw-p030x');

    await tester.tap(find.byKey(const Key('controller.inputs.map')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('controller.inputs.option.auto')));
    await tester.pumpAndSettle();
    expect(b.inputMapOverride, isNull);
    expect(c.settings.inputMap, isNull);
    await finish(tester, c);
  });

  testWidgets('a saved pick reaches the backend at start', (tester) async {
    final b = FakeBackend(config: _sim, values: parked());
    final c = controllerFor(b,
        settings:
            DashSettings.memory(inputMap: 'excar-vendor-default-tfw-p030x'));
    expect(b.inputMapOverride, 'excar-vendor-default-tfw-p030x');
    c.dispose();
  });

  test('the pick is persisted in settings.v1', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    Future<DashSettings> load() =>
        DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
    final s = await load();
    expect(s.inputMap, isNull);
    s.inputMap = 'bintelli-beyond-tfw-p0301';
    await Future<void>.delayed(Duration.zero);
    expect((await load()).inputMap, 'bintelli-beyond-tfw-p0301');
    s.inputMap = null;
    await Future<void>.delayed(Duration.zero);
    expect((await load()).inputMap, isNull);
  });
}
