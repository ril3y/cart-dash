import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'wifi_source.dart';

/// The head unit's Wi-Fi through MainActivity's `cartdash/wifi` channels
/// (WifiManager; the app targets API 28 so it may join networks itself).
class AndroidWifiSource implements WifiSource {
  AndroidWifiSource() {
    _sub = _events
        .receiveBroadcastStream()
        .listen(_onEvent, onError: (Object e) => debugPrint('wifi: $e'));
  }

  static const _methods = MethodChannel('cartdash/wifi');
  static const _events = EventChannel('cartdash/wifi/events');

  final _state = ValueNotifier(const WifiState());
  final _networks = ValueNotifier<List<WifiNetwork>>(const []);
  late final StreamSubscription<Object?> _sub;

  @override
  ValueListenable<WifiState> get state => _state;
  @override
  ValueListenable<List<WifiNetwork>> get networks => _networks;

  void _onEvent(Object? e) {
    if (e is! Map) return;
    final m = e.cast<String, Object?>();
    switch (m['type']) {
      case 'state':
        _state.value = WifiState(
          enabled: m['enabled'] == true,
          ssid: m['ssid'] as String?,
          rssi: (m['rssi'] as num?)?.toInt(),
          linkMbps: (m['linkMbps'] as num?)?.toInt(),
          connecting: m['connecting'] as String?,
          internet: m['internet'] == true,
          error: m['error'] as String?,
        );
      case 'scan':
        _networks.value = strongestPerName([
          for (final r in (m['results'] as List? ?? const []))
            if (r is Map)
              WifiNetwork(
                ssid: r['ssid'] as String? ?? '',
                rssi: (r['rssi'] as num?)?.toInt() ?? -100,
                security: securityOf(r['caps'] as String? ?? ''),
                saved: r['saved'] == true,
                frequencyMhz: (r['freq'] as num?)?.toInt(),
              ),
        ]);
    }
  }

  @override
  Future<void> setEnabled(bool on) =>
      _methods.invokeMethod('setEnabled', {'on': on});

  @override
  Future<void> scan() => _methods.invokeMethod('scan');

  @override
  Future<void> connect(String ssid,
          {String? password, WifiSecurity security = WifiSecurity.wpa}) =>
      _methods.invokeMethod('connect', {
        'ssid': ssid,
        'password': password,
        'security': security.name,
      });

  @override
  Future<void> forget(String ssid) =>
      _methods.invokeMethod('forget', {'ssid': ssid});

  @override
  void dispose() {
    unawaited(_sub.cancel());
    _state.dispose();
    _networks.dispose();
  }
}
