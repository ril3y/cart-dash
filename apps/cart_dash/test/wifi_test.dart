// Settings › Wi-Fi: the pane over a simulated radio.
import 'package:cart_dash/src/wifi/wifi_page.dart';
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

    // The connected network shows its address; tapping it shows the details.
    expect(find.textContaining('192.168.1.101'), findsOneWidget);
    await tester.tap(find.text('Garage'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi.details')), findsOneWidget);
    expect(find.text('192.168.1.101/24'), findsOneWidget);
    expect(find.text('192.168.1.1'), findsNWidgets(2), reason: 'router, DNS');
    expect(find.text('5 GHz (5180 MHz)'), findsOneWidget);
    expect(find.text('-52 dBm'), findsOneWidget);
    // The sim's MAC is Android's placeholder: shown as unavailable.
    expect(find.text('02:00:00:00:00:00'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi.details')), findsNothing);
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

  test('band: only real Wi-Fi bands, placeholder MAC dropped', () {
    String? band(int? f) => WifiState(frequencyMhz: f).band;
    expect(band(2412), '2.4 GHz');
    expect(band(5180), '5 GHz');
    expect(band(5955), '6 GHz');
    expect(band(null), isNull);
    expect(band(0), isNull);
    expect(band(-1), isNull);
    expect(band(60480), isNull, reason: '60 GHz is not 6 GHz');
    expect(realMac('02:00:00:00:00:00'), isNull);
    expect(realMac('8a:72:f9:56:88:f1'), '8a:72:f9:56:88:f1',
        reason: 'a randomized MAC is a real address');
    expect(realMac(null), isNull);
  });

  testWidgets('details dialog follows the live state', (tester) async {
    const garage = WifiState(
        enabled: true,
        ssid: 'Garage',
        ip: '192.168.1.101',
        prefix: 24,
        frequencyMhz: 5180);
    final state = ValueNotifier(garage);
    addTearDown(state.dispose);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: WifiDetailsDialog(state, 'Garage'))));
    expect(find.text('192.168.1.101/24'), findsOneWidget);

    // A new address (DHCP) replaces the old one.
    state.value = const WifiState(
        enabled: true, ssid: 'Garage', ip: '192.168.1.140', prefix: 24);
    await tester.pump();
    expect(find.text('192.168.1.101/24'), findsNothing);
    expect(find.text('192.168.1.140/24'), findsOneWidget);

    // Disconnected: no address left to copy.
    state.value = const WifiState(enabled: true);
    await tester.pump();
    expect(find.byKey(const Key('wifi.details.gone')), findsOneWidget);
    expect(find.textContaining('192.168.1.'), findsNothing);

    // Joined another network: still not this one's details.
    state.value = const WifiState(enabled: true, ssid: 'Porch', ip: '10.0.0.5');
    await tester.pump();
    expect(find.byKey(const Key('wifi.details.gone')), findsOneWidget);
    expect(find.textContaining('10.0.0.5'), findsNothing);
  });

  testWidgets('enterprise: not offered for joining; unknown internet hidden',
      (tester) async {
    final wifi = SimWifiSource(around: const [
      WifiNetwork(ssid: 'Garage', rssi: -52, security: WifiSecurity.open),
      WifiNetwork(ssid: 'Office', rssi: -60, security: WifiSecurity.enterprise),
    ]);
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.settings', page: 'wifi', wifi: wifi);
    await pumpDash(tester, c);
    expect(find.textContaining('Not supported here'), findsOneWidget);
    await tester.tap(find.byKey(const Key('wifi.net.Office')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi.password')), findsNothing,
        reason: 'no password prompt for an enterprise network');
    // Garage is open in this scan: no padlock on the connected row.
    expect(
        find.descendant(
            of: find.byKey(const Key('wifi.current')),
            matching: find.byIcon(Icons.lock_rounded)),
        findsNothing);
    c.dispose();
  });

  testWidgets('dialog: unknown internet is not "No"', (tester) async {
    final state = ValueNotifier(const WifiState(
        enabled: true, ssid: 'Garage', internet: null, ip: '192.168.1.9'));
    addTearDown(state.dispose);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: WifiDetailsDialog(state, 'Garage'))));
    expect(find.text('No'), findsNothing);
    expect(find.text('Yes'), findsNothing);
  });
}
