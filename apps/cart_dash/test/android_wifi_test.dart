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
    });
    await pumpEventQueue();
    final s = w.state.value;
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
    expect(byName['Office']!.security, WifiSecurity.wpa);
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
      // Enhanced Open (OWE) has no password: it maps to open.
      expect(securityOf('[RSN-OWE-CCMP][ESS]'), WifiSecurity.open);
    });
  });
}
