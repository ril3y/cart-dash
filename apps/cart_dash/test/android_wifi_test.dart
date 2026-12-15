// The head unit's Wi-Fi over MainActivity's channels (no device): events
// from WifiManager mapped to WifiState / WifiNetwork, Android capability
// strings mapped to a security kind, and the method calls sent back.
import 'package:cart_dash/src/wifi/android_wifi.dart';
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const events = EventChannel('cartdash/wifi/events');
  const methods = MethodChannel('cartdash/wifi');

  late MockStreamHandlerEventSink sink;
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
            onListen: (_, s) => sink = s, onCancel: (_) {}));
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockStreamHandler(events, null);
    messenger.setMockMethodCallHandler(methods, null);
  });

  Future<AndroidWifiSource> open() async {
    final w = AndroidWifiSource();
    addTearDown(w.dispose);
    await pumpEventQueue();
    return w;
  }

  test('a state event becomes the WifiState', () async {
    final w = await open();
    sink.success({
      'type': 'state',
      'enabled': true,
      'ssid': 'Garage',
      'rssi': -55.0,
      'linkMbps': 144,
      'connecting': null,
      'internet': true,
      'ip': '192.168.1.57',
      'prefix': 24,
      'gateway': '192.168.1.1',
      'dns': ['192.168.1.1', '8.8.8.8'],
      'frequencyMhz': 2437,
      'bssid': 'aa:bb:cc:dd:ee:ff',
      'mac': '8a:72:f9:56:88:f1',
    });
    await pumpEventQueue();
    final s = w.state.value;
    expect(s.ip, '192.168.1.57');
    expect(s.prefix, 24);
    expect(s.gateway, '192.168.1.1');
    expect(s.dns, ['192.168.1.1', '8.8.8.8']);
    expect(s.band, '2.4 GHz');
    expect(s.bssid, 'aa:bb:cc:dd:ee:ff');
    expect(s.mac, '8a:72:f9:56:88:f1');
    expect(s.enabled, isTrue);
    expect(s.ssid, 'Garage');
    expect(s.rssi, -55);
    expect(s.linkMbps, 144);
    expect(s.internet, isTrue);
    expect(s.error, isNull);

    sink.success({'type': 'state', 'enabled': false, 'error': 'auth'});
    await pumpEventQueue();
    expect(w.state.value.enabled, isFalse);
    expect(w.state.value.ssid, isNull);
    expect(w.state.value.error, 'auth');
  });

  test('a malformed optional field does not keep the old address', () async {
    final w = await open();
    sink.success({
      'type': 'state',
      'enabled': true,
      'ssid': 'Garage',
      'ip': '192.168.1.57',
      'prefix': 24,
      'dns': ['192.168.1.1'],
    });
    await pumpEventQueue();
    expect(w.state.value.ip, '192.168.1.57');
    sink.success({
      'type': 'state',
      'enabled': true,
      'ssid': 'Garage',
      'ip': '192.168.1.80',
      'prefix': '24',
      'dns': '192.168.1.1',
      'frequencyMhz': 'x',
      'mac': 5,
    });
    await pumpEventQueue();
    final s = w.state.value;
    expect(s.ip, '192.168.1.80');
    expect(s.prefix, isNull);
    expect(s.dns, isEmpty);
    expect(s.frequencyMhz, isNull);
    expect(s.mac, isNull);
  });

  test('unknown internet and link speed are not shown as facts', () async {
    final w = await open();
    sink.success({
      'type': 'state',
      'enabled': true,
      'ssid': 'Garage',
      'internet': null,
      'linkMbps': -1,
      'prefix': double.nan,
    });
    await pumpEventQueue();
    expect(w.state.value.internet, isNull, reason: 'ambiguous, not "No"');
    expect(w.state.value.linkMbps, isNull, reason: 'Android -1 = unknown');
    expect(w.state.value.prefix, isNull, reason: 'NaN must not throw');
    sink.success({'type': 'state', 'enabled': true, 'internet': true});
    await pumpEventQueue();
    expect(w.state.value.internet, isTrue);
    sink.success({'type': 'state', 'enabled': true});
    await pumpEventQueue();
    expect(w.state.value.internet, isFalse, reason: 'not connected');
  });

  test(
      'review 2026-12-14 (Codex probe) failed association read clears the address until recovery',
      () async {
    final w = await open();
    final success = {
      'type': 'state',
      'enabled': true,
      'ssid': 'Garage',
      'ip': '10.0.0.1'
    };
    sink.success(success);
    await pumpEventQueue();
    expect(w.state.value.ip, '10.0.0.1');
    sink.success({'type': 'stateUnavailable'});
    await pumpEventQueue();
    expect(w.state.value.available, isFalse);
    expect(w.state.value.ip, isNull);
    expect(w.state.value.connected, isFalse);
    sink.success({...success, 'ip': '10.0.0.2'});
    await pumpEventQueue();
    expect(w.state.value.available, isTrue);
    expect(w.state.value.ip, '10.0.0.2');
  });

  test(
      'review 2026-12-14 (Codex probe) independent scan failure clears on successful empty scan',
      () async {
    final w = await open();
    sink.success({'type': 'state', 'enabled': true, 'error': 'Join refused'});
    sink.success(
        {'type': 'scan', 'results': <Object?>[], 'error': 'Scan denied'});
    await pumpEventQueue();
    expect(w.networks.value, isEmpty);
    expect(w.scanError, 'Scan denied');
    expect(w.state.value.error, 'Join refused');
    sink.success({'type': 'scan', 'results': <Object?>[]});
    await pumpEventQueue();
    expect(w.scanError, isNull);
    expect(w.state.value.error, 'Join refused');
  });

  test(
      'review 2026-12-14 (Codex probe) associated BSSID determines security before deduplication',
      () async {
    final w = await open();
    const assoc = WifiState(ssid: 'Guest', bssid: 'AA:00:00:00:00:01');
    sink.success({
      'type': 'scan',
      'results': [
        {
          'ssid': 'Guest',
          'bssid': 'aa:00:00:00:00:01',
          'rssi': -80,
          'caps': '[ESS]'
        },
        {
          'ssid': 'Guest',
          'bssid': 'aa:00:00:00:00:02',
          'rssi': -20,
          'caps': '[WPA2-PSK]'
        },
      ]
    });
    await pumpEventQueue();
    expect(w.networks.value.single.security, WifiSecurity.wpa);
    expect(w.securityFor(assoc), WifiSecurity.open);
    expect(
        w.securityFor(
            const WifiState(ssid: 'Guest', bssid: 'aa:00:00:00:00:03')),
        isNull);
    sink.success({'type': 'scan', 'results': <Object?>[]});
    await pumpEventQueue();
    expect(w.securityFor(assoc), isNull);
  });

  test(
      'a scan: security from capabilities, hidden dropped, strongest per '
      'name, saved kept', () async {
    final w = await open();
    sink.success({
      'type': 'scan',
      'results': [
        {'ssid': 'Porch', 'rssi': -70, 'caps': '[WPA2-PSK-CCMP][ESS]'},
        {
          'ssid': 'Porch',
          'rssi': -50,
          'caps': '[WPA2-PSK-CCMP][ESS]',
          'freq': 5180,
        },
        {'ssid': 'Hotspot', 'rssi': -60, 'caps': '[RSN-PSK+SAE-CCMP][ESS]'},
        {'ssid': 'WPA3', 'rssi': -65, 'caps': '[RSN-SAE-CCMP][ESS]'},
        {'ssid': 'Old', 'rssi': -80, 'caps': '[WEP][ESS]'},
        {'ssid': 'Office', 'rssi': -75, 'caps': '[WPA2-EAP-CCMP][ESS]'},
        {'ssid': 'Clubhouse Guest', 'rssi': -72, 'caps': '[ESS]'},
        {'ssid': '', 'rssi': -30, 'caps': '[ESS]'},
        // A weaker access point of a saved network: the strongest one is
        // shown, still marked saved.
        {'ssid': 'Garage', 'rssi': -40, 'caps': '[WPA2-PSK-CCMP]'},
        {
          'ssid': 'Garage',
          'rssi': -85,
          'caps': '[WPA2-PSK-CCMP]',
          'saved': true
        },
        // Odd rows the platform should never send.
        'not a map',
        {'rssi': -20},
      ],
    });
    await pumpEventQueue();
    final byName = {for (final n in w.networks.value) n.ssid: n};
    expect(byName['Porch']!.rssi, -50);
    expect(byName['Porch']!.frequencyMhz, 5180);
    expect(byName['Porch']!.security, WifiSecurity.wpa);
    expect(byName['Hotspot']!.security, WifiSecurity.wpa,
        reason: 'WPA2/WPA3 transition joins as WPA2');
    expect(byName['WPA3']!.security, WifiSecurity.sae);
    expect(byName['Old']!.security, WifiSecurity.wep);
    expect(byName['Office']!.security, WifiSecurity.enterprise,
        reason: 'EAP needs more than a password');
    expect(byName['Office']!.joinable, isFalse);
    expect(byName['Clubhouse Guest']!.security, WifiSecurity.open);
    expect(byName['Clubhouse Guest']!.secured, isFalse);
    expect(byName.containsKey(''), isFalse);
    expect(byName['Garage']!.rssi, -40);
    expect(byName['Garage']!.saved, isTrue);
    // Strongest first.
    final rssi = [for (final n in w.networks.value) n.rssi];
    expect(rssi, [...rssi]..sort((a, b) => b.compareTo(a)));
  });

  test('unknown or malformed events change nothing', () async {
    final w = await open();
    sink.success('hello');
    sink.success({'type': 'battery'});
    sink.success({'type': 'scan'});
    await pumpEventQueue();
    expect(w.state.value.enabled, const WifiState().enabled);
    expect(w.networks.value, isEmpty);
  });

  test('an error on the event stream is logged, not thrown', () async {
    final w = await open();
    sink.error(code: 'E', message: 'radio');
    await pumpEventQueue();
    sink.success({'type': 'state', 'enabled': true});
    await pumpEventQueue();
    expect(w.state.value.enabled, isTrue);
  });

  test('commands go out on the method channel', () async {
    final w = await open();
    await w.setEnabled(true);
    await w.scan();
    await w.connect('Porch', password: 'pw');
    await w.connect('WPA3', security: WifiSecurity.sae);
    await w.forget('Porch');
    expect([for (final c in calls) c.method],
        ['setEnabled', 'scan', 'connect', 'connect', 'forget']);
    expect(calls[0].arguments, {'on': true});
    expect(calls[2].arguments,
        {'ssid': 'Porch', 'password': 'pw', 'security': 'wpa'});
    expect(calls[3].arguments,
        {'ssid': 'WPA3', 'password': null, 'security': 'sae'});
    expect(calls[4].arguments, {'ssid': 'Porch'});
  });

  group('securityOf', () {
    test('Android capability strings', () {
      expect(securityOf(''), WifiSecurity.open);
      expect(securityOf('[wpa2-psk-ccmp]'), WifiSecurity.wpa,
          reason: 'case-insensitive');
      expect(securityOf('[WPA-PSK-TKIP][WPA2-PSK-CCMP][ESS][WPS]'),
          WifiSecurity.wpa);
      expect(securityOf('[RSN-SAE-CCMP][ESS][MFPR]'), WifiSecurity.sae);
      expect(securityOf('[WEP]'), WifiSecurity.wep);
      // Enhanced Open needs OWE key management, not an open profile.
      expect(securityOf('[RSN-OWE-CCMP][ESS]'), WifiSecurity.owe);
      // Enterprise unless a pre-shared key is offered too.
      expect(securityOf('[WPA2-EAP-CCMP][ESS]'), WifiSecurity.enterprise);
      expect(securityOf('[WPA2-EAP+PSK-CCMP][ESS]'), WifiSecurity.wpa);
      const saved = WifiNetwork(
          ssid: 'Work',
          rssi: -60,
          security: WifiSecurity.enterprise,
          saved: true);
      expect(saved.joinable, isTrue, reason: "Android's own profile joins");
    });
  });
}
