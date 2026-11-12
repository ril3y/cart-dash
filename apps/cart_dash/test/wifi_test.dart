// Settings › Wi-Fi: the pane over a simulated radio.
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  test('scan results: hidden names dropped, strongest per name, sorted', () {
    final l = strongestPerName(const [
      WifiNetwork(ssid: 'A', rssi: -80, security: WifiSecurity.wpa),
      WifiNetwork(ssid: 'A', rssi: -60, security: WifiSecurity.wpa),
      WifiNetwork(ssid: '', rssi: -40, security: WifiSecurity.open),
      WifiNetwork(
          ssid: 'B', rssi: -50, security: WifiSecurity.open, saved: true),
    ]);
    expect(l.map((n) => n.ssid), ['B', 'A']);
    expect(l.last.rssi, -60);
    expect(securityOf('[WPA2-PSK-CCMP][ESS]'), WifiSecurity.wpa);
    expect(securityOf('[RSN-SAE-CCMP][ESS]'), WifiSecurity.sae);
    // WPA2/WPA3 transition (iPhone hotspot) joins as WPA2.
    expect(securityOf('[WPA2-PSK+SAE-CCMP][RSN-PSK+SAE-CCMP][ESS]'),
        WifiSecurity.wpa);
    expect(securityOf('[ESS]'), WifiSecurity.open);
    expect(wifiBars(-50), 4);
    expect(wifiBars(-90), 0);
  });

  testWidgets('connected network, list, wrong password, join, forget',
      (tester) async {
    final wifi = SimWifiSource();
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.settings', page: 'wifi', wifi: wifi);
    await pumpDash(tester, c);
    expect(find.byKey(const Key('wifi.current')), findsOneWidget);
    expect(find.text('Garage'), findsOneWidget);
    expect(find.byKey(const Key('wifi.net.Porch')), findsOneWidget);

    // A secured network: password dialog; a wrong one says so.
    await tester.tap(find.byKey(const Key('wifi.net.Porch')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('wifi.password')), 'nope');
    await tester.tap(find.byKey(const Key('wifi.join')));
    await tester.pumpAndSettle();
    expect(find.text('Wrong password for Porch'), findsOneWidget);

    // An open network joins straight away.
    await tester.tap(find.byKey(const Key('wifi.net.Clubhouse Guest')));
    await tester.pumpAndSettle();
    expect(wifi.state.value.ssid, 'Clubhouse Guest');
    expect(find.byKey(const Key('wifi.net.Garage.forget')), findsOneWidget);

    // Forget the saved one.
    await tester.tap(find.byKey(const Key('wifi.net.Garage.forget')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi.net.Garage.forget')), findsNothing);

    await tester.tap(find.byKey(const Key('wifi.enabled')));
    await tester.pumpAndSettle();
    expect(wifi.state.value.enabled, isFalse);
    expect(find.byKey(const Key('wifi.scan')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
