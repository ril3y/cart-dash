// Charging › Connection: the one-line link status and the connection view.
import 'package:cart_ble/cart_ble.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/charger_connection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  ({String text, bool problem}) status({
    bool simulated = false,
    bool released = false,
    String? link,
    BleAdapter? adapter = BleAdapter.ready,
    String? name,
    String? note,
  }) =>
      chargerLinkStatus(
          simulated: simulated,
          released: released,
          link: link,
          adapter: adapter,
          chargerName: name,
          note: note);

  test('link status lines', () {
    expect(status(simulated: true).text, 'Simulated charger');
    expect(status(released: true).text, contains('Released'));
    final denied = status(adapter: BleAdapter.unauthorized);
    expect(denied.text, contains('permission'));
    expect(denied.problem, isTrue);
    expect(status(adapter: BleAdapter.off).text, 'Bluetooth is off');
    expect(status(link: 'ready', name: 'CHARGER').text,
        'Connected to CHARGER');
    expect(status(link: 'connecting').text, 'Looking for the charger…');
    expect(status(link: 'connecting', name: 'CHARGER').text,
        'Connecting to CHARGER…');
    final r = status(link: 'reconnecting', note: 'No charger found in 12 s');
    expect(r.text, 'No charger found in 12 s');
    expect(r.problem, isTrue);
  });

  testWidgets('Charging shows the link and opens the connection view',
      (tester) async {
    final b = FakeBackend(
        config: const SourceConfig(
            excar: SourceMode.bridge, charger: SourceMode.live),
        values: {...parked(), Keys.chargerLink: 'reconnecting'});
    final c =
        await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
    expect(
        tester
            .widget<Text>(find.byKey(const Key('charging.link.status')))
            .data,
        'Not connected to the charger; retrying');
    await tester.tap(find.byKey(const Key('charging.link')));
    await settle(tester);
    expect(find.text('Charger connection'), findsOneWidget);
    expect(find.textContaining('not available in this build'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pane.back')));
    await settle(tester);
    expect(find.byKey(const Key('charging.start')), findsOneWidget);
    c.dispose();
  });
}
