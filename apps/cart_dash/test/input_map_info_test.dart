import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const _sim = SourceConfig();

const cartMap = InputMapView(
  fromCartProfile: true,
  name: 'White 6-seater (2023)',
  verified: true,
  match: 'table TFW-P0301 · firmware 3.1 · configuration 149 · software 4',
  source: 'cart profile',
  inputs: [
    InputMapInputView(
        id: 'park_brake',
        label: 'Parking brake',
        source: 'DISignal bit 14 active-low',
        verified: '2026-10-26'),
    InputMapInputView(id: 'brake_pedal', label: 'Brake pedal'),
  ],
);

const vendorMap = InputMapView(
  fromCartProfile: false,
  name: 'EXCAR vendor default (TFW-P030x)',
  verified: false,
  match: 'table TFW-P0300/TFW-P0301/TFW-P0302/TFW-P0303/TFW-P0304',
  mismatch: 'The cart profile expects table TFW-P0301 · firmware 3.1 · '
      'configuration 149 · software 4; this controller is table TFW-P0301 · '
      'firmware 3.1 · configuration 150 · software 4',
  inputs: [
    InputMapInputView(
        id: 'park_brake',
        label: 'Parking brake',
        source: 'HandBrakeState == 1'),
  ],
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

  Finder inRow(String id, String t) => find.descendant(
      of: find.byKey(Key('controller.inputs.$id')), matching: find.text(t));

  testWidgets('no inputs section before the controller is identified',
      (tester) async {
    final c = await pump(tester, FakeBackend(config: _sim, values: parked()));
    expect(find.byKey(const Key('controller.inputs.status')), findsNothing);
    await finish(tester, c);
  });

  testWidgets('cart profile inputs: verified, each input, read-only',
      (tester) async {
    final b = FakeBackend(config: _sim, values: parked())..inputMap = cartMap;
    final c = await pump(tester, b);
    expect(text(tester, 'controller.inputs.status'),
        'Cart profile · verified on this cart');
    expect(text(tester, 'controller.inputs.match'),
        'For table TFW-P0301 · firmware 3.1 · configuration 149 · software 4');
    expect(find.byKey(const Key('controller.inputs.mismatch')), findsNothing);
    expect(
        inRow('park_brake', 'DISignal bit 14 active-low · verified 2026-10-26'),
        findsOneWidget);
    expect(inRow('brake_pedal', 'Not sensed'), findsOneWidget);
    // Hardware facts, not a setting: nothing to tap.
    expect(find.byType(SimpleDialog), findsNothing);
    await finish(tester, c);
  });

  testWidgets('another controller: vendor default, mismatch flagged',
      (tester) async {
    final b = FakeBackend(config: _sim, values: parked())..inputMap = vendorMap;
    final c = await pump(tester, b);
    expect(text(tester, 'controller.inputs.status'),
        'Vendor default · unverified');
    expect(text(tester, 'controller.inputs.mismatch'),
        contains('configuration 150'));
    expect(inRow('park_brake', 'HandBrakeState == 1 · unverified'),
        findsOneWidget);
    await finish(tester, c);
  });

  test('the bundled cart profile carries the verified inputs', () {
    final p = CartProfile.parse(
        File('assets/cart/cart_profile.json').readAsStringSync());
    final m = p.inputs!;
    expect(m.controller,
        'table TFW-P0301 · firmware 3.1 · configuration 149 · software 4');
    expect(m.verified, isTrue);
    expect(m.sources['park_brake'], 'DISignal bit 14 active-low');
    expect(m.verifiedOn('park_brake'), '2026-10-26');
    expect(m.decode('park_brake', 0x4025), isFalse, reason: 'released');
    expect(m.decode('park_brake', 0x002D), isTrue, reason: 'set');
    expect(m.sources.containsKey('brake_pedal'), isTrue);
    expect(m.sources['brake_pedal'], isNull, reason: 'not sensed');
    expect(m.decode('brake_pedal', 1), isNull);
  });

  test('a profile with controller but no inputs is rejected', () {
    final j = File('assets/cart/cart_profile.json').readAsStringSync();
    expect(() => CartProfile.parse(j.replaceFirst('"inputs"', '"_inputs"')),
        throwsFormatException);
  });
}
