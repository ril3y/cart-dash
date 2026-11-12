// Settings › Bluetooth, the Add phone guide, the status-bar Bluetooth icon,
// and the QF / generic Android phone Bluetooth readers.
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/bluetooth/android_phone_bluetooth.dart';
import 'package:cart_dash/src/bluetooth/bluetooth_page.dart';
import 'package:cart_dash/src/bluetooth/phone_bluetooth.dart';
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/head_unit/units/generic_android.dart';
import 'package:cart_dash/src/head_unit/units/mac_dev.dart';
import 'package:cart_dash/src/head_unit/units/qf.dart';
import 'package:cart_dash/src/head_unit/units/qf/qf_phone_bluetooth.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Future<void> tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(Key(key)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key(key)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

/// The K706 as read on 2026-10-27 with no phone connected.
const qfIdle = PhoneBtState(
    enabled: true,
    unitName: 'CAR1786',
    pin: '0000',
    phoneAddress: '40:89:C2:4B:BD:2A',
    autoConnect: true);

void main() {
  group('QfPhoneBluetooth', () {
    // A per-test fake event feed; dropped with the test.
    // ignore: close_sinks
    late StreamController<Object?> events;
    late List<bool> watched;
    late QfPhoneBluetooth bt;

    setUp(() {
      events = StreamController<Object?>();
      watched = [];
      bt = QfPhoneBluetooth(
          events: events.stream,
          setWatching: (on) async => watched.add(on),
          codeTimeout: const Duration(milliseconds: 200));
    });
    tearDown(() => bt.dispose());

    Future<void> send(Map<String, Object?> e) async {
      events.add(e);
      await Future<void>.delayed(Duration.zero);
    }

    Map<String, Object?> props({bool connected = false, String? name}) => {
          'type': 'props',
          'open': true,
          'connected': connected,
          'address': '40:89:C2:4B:BD:2A',
          'unitName': 'CAR1786',
          'autoConnect': true,
          'phoneName': name,
        };

    test('props: name, link, default PIN 0000; a PIN pairing', () async {
      expect(bt.pairing, PhonePairing.pin);
      expect(bt.state.value.pin, kQfDefaultPin);
      await send(props());
      expect(bt.state.value, qfIdle);
      await send(props(connected: true, name: 'ipizzlefoshizzle'));
      expect(bt.state.value.connected, isTrue);
      expect(bt.state.value.phoneLabel, 'ipizzlefoshizzle');
      // The address alone until the name is read.
      await send(props(connected: false));
      await send(props(connected: true));
      expect(bt.state.value.phoneLabel, '40:89:C2:4B:BD:2A');
    });

    test('module replies: code, phone, PIN, name; cleared on connect',
        () async {
      await send(props());
      await send({'type': 'module', 'cmd': 'MN1234'});
      await send({'type': 'module', 'cmd': 'MMCART'});
      expect(bt.state.value.pin, '1234');
      expect(bt.state.value.unitName, 'CART');
      await send({'type': 'module', 'cmd': 'RNPixel 8'});
      await send({'type': 'module', 'cmd': 'RP123456'});
      expect(bt.state.value.pairingCode, '123456');
      expect(bt.state.value.pairingPhone, 'Pixel 8');
      await send(props(connected: true));
      expect(bt.state.value.pairingCode, isNull);
      expect(bt.state.value.phoneLabel, 'Pixel 8');
      // Pairing mode over drops a code nobody confirmed; so does time.
      await send({'type': 'module', 'cmd': 'RP000111'});
      await send({'type': 'module', 'cmd': 'IJ'});
      expect(bt.state.value.pairingCode, isNull);
      await send({'type': 'module', 'cmd': 'RP000222'});
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(bt.state.value.pairingCode, isNull);
    });

    test('pairing is followed once however many pages watch', () async {
      bt
        ..watchPairing()
        ..watchPairing()
        ..unwatchPairing();
      expect(watched, [true]);
      bt.unwatchPairing();
      bt.unwatchPairing();
      expect(watched, [true, false]);
    });
  });

  test('AndroidPhoneBluetooth: name and connected device; system pairing',
      () async {
    final calls = <String>[];
    final bt = AndroidPhoneBluetooth(call: (m) async {
      calls.add(m);
      return {
        'enabled': true,
        'name': 'Tablet',
        'phoneName': 'Pixel 8',
        'phoneAddress': 'AA:BB'
      };
    });
    await Future<void>.delayed(Duration.zero);
    expect(bt.pairing, PhonePairing.confirmCode);
    expect(bt.canRequestVisible, isTrue);
    expect(bt.state.value.unitName, 'Tablet');
    expect(bt.state.value.connected, isTrue);
    expect(bt.state.value.phoneLabel, 'Pixel 8');
    await bt.requestVisible();
    expect(calls, ['info', 'requestVisible']);
    bt.dispose();
  });

  test('head units: QF, generic Android and the Mac each bring their own', () {
    const id = HeadUnitIdentity(host: HostPlatform.android);
    expect(const MacDevHeadUnit(id).phoneBluetooth(), isA<SimPhoneBluetooth>());
    // (The QF and Android readers need the platform channels: only their
    // types are checked here.)
    expect(QfHeadUnit(id).phoneBluetooth, isA<Function>());
    expect(const GenericAndroidHeadUnit(id).phoneBluetooth, isA<Function>());
    expect(pairingSummary(PhonePairing.pin, '0000'),
        'PIN 0000 (or confirm the code)');
    expect(pairingSummary(PhonePairing.confirmCode, null),
        'Your phone shows a code; confirm it');
  });

  group('pages', () {
    testWidgets('status-bar Bluetooth opens Settings › Bluetooth',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              phoneBluetooth: SimPhoneBluetooth()));
      await tap(tester, 'status.bluetooth.tap');
      expect(c.currentApp, 'builtin.settings');
      expect(c.settingsPage, 'bluetooth');
      expect(find.byKey(const Key('bt.phone.name')), findsOneWidget);
      c.dispose();
    });

    testWidgets('Bluetooth page (QF-like): name, PIN, phone, auto-connect',
        (tester) async {
      final bt = SimPhoneBluetooth(initial: qfIdle);
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'bluetooth', phoneBluetooth: bt));
      expect(bt.watchers, 1);
      expect(text(tester, 'bt.phone.on.value'), 'On');
      expect(text(tester, 'bt.phone.name.value'), 'CAR1786');
      expect(
          text(tester, 'bt.phone.pin.value'), 'PIN 0000 (or confirm the code)');
      expect(text(tester, 'bt.phone.connected.value'), 'None');
      expect(text(tester, 'bt.phone.autoConnect.value'), 'On');
      expect(find.byKey(const Key('bt.phone.soon')), findsOneWidget);
      // Write actions are shown but off.
      final rename = tester.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Rename'));
      expect(rename.onPressed, isNull);
      bt.value = qfIdle.copyWith(connected: true, phoneName: 'Pixel 8');
      await tester.pump();
      expect(text(tester, 'bt.phone.connected.value'), 'Pixel 8');
      // Charger link: simulated here.
      expect(
          text(tester, 'bt.ble.adapter.value'), 'Not used (simulated charger)');
      await tap(tester, 'bt.ble.open');
      expect(c.settingsPage, 'chargerlink');
      await tap(tester, 'pane.back');
      expect(c.settingsPage, 'bluetooth');
      await tap(tester, 'pane.back');
      expect(c.settingsPage, isNull);
      expect(bt.watchers, 0);
      c.dispose();
    });

    testWidgets('Bluetooth page: generic pairing; none without the capability',
        (tester) async {
      final bt = SimPhoneBluetooth(
          initial: const PhoneBtState(enabled: true, unitName: 'Tablet'),
          pairing: PhonePairing.confirmCode);
      var c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'bluetooth', phoneBluetooth: bt));
      expect(text(tester, 'bt.phone.pin.value'),
          'Your phone shows a code; confirm it');
      expect(find.byKey(const Key('bt.phone.autoConnect')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      c.dispose();

      c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'bluetooth'));
      expect(find.byKey(const Key('bt.phone.none')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    });

    testWidgets('Settings list shows Bluetooth with the phone', (tester) async {
      final bt = SimPhoneBluetooth(initial: qfIdle);
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', phoneBluetooth: bt));
      expect(text(tester, 'settings.page.bluetooth.value'), 'No phone');
      bt.value = qfIdle.copyWith(connected: true, phoneName: 'Pixel 8');
      await tester.pump();
      expect(text(tester, 'settings.page.bluetooth.value'), 'Pixel 8');
      await tap(tester, 'settings.page.bluetooth');
      expect(c.settingsPage, 'bluetooth');
      c.dispose();
    });

    testWidgets('Add phone: name and PIN large, code, flips to Connected',
        (tester) async {
      final bt = SimPhoneBluetooth(initial: qfIdle);
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'bluetooth', phoneBluetooth: bt));
      await tap(tester, 'bt.addPhone');
      expect(c.settingsPage, 'addphone');
      expect(text(tester, 'addphone.name'), 'CAR1786');
      expect(text(tester, 'addphone.pin'), '0000');
      expect(text(tester, 'addphone.status'), 'Waiting for your phone…');
      expect(find.byKey(const Key('addphone.visible')), findsNothing);

      // The unit reports a pairing: its code replaces the PIN.
      bt.value = qfIdle.copyWith(
          pairingCode: () => '123456', pairingPhone: () => 'Pixel 8');
      await tester.pump();
      expect(text(tester, 'addphone.code'), '123456');
      expect(find.byKey(const Key('addphone.pin')), findsNothing);
      expect(text(tester, 'addphone.status'), 'Pairing with Pixel 8…');

      // sys.qf.bt.is.connect goes true.
      bt.value = qfIdle.copyWith(
          connected: true, phoneName: 'Pixel 8', pairingCode: () => null);
      await tester.pump();
      expect(text(tester, 'addphone.status'), 'Connected: Pixel 8');

      await tap(tester, 'pane.back');
      expect(c.settingsPage, 'bluetooth');
      c.dispose();
    });

    testWidgets('Add phone: another phone already connected, then the new one',
        (tester) async {
      final bt = SimPhoneBluetooth(
          initial: qfIdle.copyWith(connected: true, phoneName: 'Old phone'));
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'addphone', phoneBluetooth: bt));
      expect(find.byKey(const Key('addphone.busy')), findsOneWidget);
      expect(find.byKey(const Key('addphone.status')), findsNothing);
      // The old phone lets go; the new one connects.
      bt.value = qfIdle;
      await tester.pump();
      expect(text(tester, 'addphone.status'), 'Waiting for your phone…');
      bt.value = const PhoneBtState(
          enabled: true,
          unitName: 'CAR1786',
          pin: '0000',
          connected: true,
          phoneName: 'New phone',
          phoneAddress: '11:22');
      await tester.pump();
      expect(text(tester, 'addphone.status'), 'Connected: New phone');
      c.dispose();
    });

    testWidgets('Add phone (generic Android): confirm the code, make visible',
        (tester) async {
      final bt = _VisibleSim();
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'addphone', phoneBluetooth: bt));
      expect(text(tester, 'addphone.name'), 'Tablet');
      expect(find.byKey(const Key('addphone.confirm')), findsOneWidget);
      expect(find.byKey(const Key('addphone.pin')), findsNothing);
      await tap(tester, 'addphone.visible');
      expect(bt.asked, 1);
      c.dispose();
    });

    testWidgets('Media › Add phone opens the guide; Back goes to Media',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.media',
              phoneBluetooth: SimPhoneBluetooth(initial: qfIdle)));
      await tap(tester, 'media.addPhone');
      expect(c.settingsPage, 'addphone');
      expect(text(tester, 'addphone.name'), 'CAR1786');
      await tap(tester, 'pane.back');
      expect(c.currentApp, 'builtin.media');
      c.dispose();
    });
  });

  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    for (final page in ['bluetooth', 'addphone']) {
      testWidgets('settings_$page ($mode)', (tester) async {
        final c = controllerFor(
            FakeBackend(
                values: parked(lights: night),
                config: const SourceConfig(charger: SourceMode.sim)),
            app: 'builtin.settings',
            page: page,
            phoneBluetooth: SimPhoneBluetooth(
                initial: page == 'bluetooth'
                    ? qfIdle.copyWith(connected: true, phoneName: 'Pixel 8')
                    : qfIdle),
            theme: night ? ThemeChoice.auto : ThemeChoice.day);
        await pumpDash(tester, c);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/settings_${page}_$mode.png'));
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      });
    }
  }
}

class _VisibleSim extends SimPhoneBluetooth {
  _VisibleSim()
      : super(
            initial: const PhoneBtState(enabled: true, unitName: 'Tablet'),
            pairing: PhonePairing.confirmCode);
  int asked = 0;

  @override
  bool get canRequestVisible => true;

  @override
  Future<void> requestVisible() async => asked++;
}
