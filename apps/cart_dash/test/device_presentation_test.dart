import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/charge_views.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/control/control_tiles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

DashDevice device(DashDeviceRole role, String kind, DashDeviceState state) => (
      role: role,
      kind: kind,
      label: kind == 'external' ? 'Other charger' : kind,
      packId: state == DashDeviceState.absent ? null : 'main',
      supported: state == DashDeviceState.ready ||
          state == DashDeviceState.disconnected,
      state: state,
    );

void main() {
  final none = [
    device(DashDeviceRole.controller, 'none', DashDeviceState.absent),
    device(DashDeviceRole.charger, 'none', DashDeviceState.absent),
  ];
  testWidgets('absent roles disappear from the status bar and Control Center',
      (tester) async {
    final b = FakeBackend(devices: none, values: {
      ...parked(),
      Keys.ctrlLink: 'lost',
      Keys.chargerLink: 'released'
    });
    final c = controllerFor(b);
    await pumpDash(tester, c);
    expect(find.byKey(const Key('status.controller')), findsNothing);
    expect(find.byKey(const Key('status.charger')), findsNothing);
    expect(find.byKey(const Key('status.gear')), findsNothing);
    expect(find.byKey(const Key('status.source')), findsNothing);
    expect(find.byKey(const Key('status.battery')), findsOneWidget);
    expect(controlTiles(dash: c, bus: c.bus).map((t) => t.id),
        isNot(contains('charger')));
    c.dispose();
  });

  testWidgets(
      'the absent controller shows its setup message even on a deep link',
      (tester) async {
    final c =
        controllerFor(FakeBackend(devices: none), app: 'builtin.controller');
    await pumpDash(tester, c);
    expect(find.text('No controller set up. Settings › Cart setup.'),
        findsOneWidget);
    expect(find.byKey(const Key('controller.tabs')), findsNothing);
    c.dispose();
  });

  for (final external in [false, true]) {
    testWidgets(
        'generic charging keeps pack readings and history, external=$external',
        (tester) async {
      final b = FakeBackend(devices: [
        none.first,
        external
            ? device(
                DashDeviceRole.charger, 'external', DashDeviceState.unsupported)
            : none.last
      ]);
      final c = controllerFor(b, app: 'builtin.charging');
      b.put({
        Keys.batteryState: 'charging',
        Keys.batteryVoltage: 53.2,
        Keys.batteryCurrent: 12.5
      }, updatePack: false, quality: SignalQuality.live);
      await pumpDash(tester, c);
      expect(find.byKey(const Key('charging.start')), findsNothing);
      expect(find.byKey(const Key('charging.stop')), findsNothing);
      expect(find.byKey(const Key('charging.phases')), findsNothing);
      expect(find.byKey(const Key('charging.headline')), findsOneWidget);
      expect(
          tester.widget<Text>(find.byKey(const Key('charging.headline'))).data,
          'Charging');
      expect(find.text('PACK VOLTAGE'), findsOneWidget);
      expect(find.text('Other charger · Unsupported'),
          external ? findsOneWidget : findsNothing);
      c.open('builtin.charging', section: 'connection');
      await tester.pump();
      expect(find.text('Release'), findsNothing);
      expect(chargesSim(c), isFalse);
      await tester.tap(find.byKey(const Key('charging.view.history')));
      await tester.pump();
      expect(find.byKey(const Key('charging.history.empty')), findsOneWidget);
      c.dispose();
    });
  }

  testWidgets(
      'settings deep links expose no release or BLE controls without a charger',
      (tester) async {
    final c = controllerFor(FakeBackend(devices: none),
        app: 'builtin.settings', page: 'charger');
    await pumpDash(tester, c);
    expect(find.byKey(const Key('settings.release')), findsNothing);
    expect(find.byKey(const Key('settings.charger')), findsNothing);
    c.openSettings('chargerlink');
    await tester.pump();
    expect(find.text('Charger connection'), findsNothing);
    c.openSettings('bluetooth');
    await tester.pump();
    expect(find.text('Charger link (BLE)'), findsNothing);
    expect(find.byKey(const Key('bt.ble.link')), findsNothing);
    c.dispose();
  });

  testWidgets('charger release events from absent devices do not post a notice',
      (tester) async {
    final b = FakeBackend(devices: none, values: parked());
    final c = controllerFor(b);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await b.setChargerReleased(true);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(c.notices.byKey('charge.released'), isNull);
    c.dispose();
  });
}
