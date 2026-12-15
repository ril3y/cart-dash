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
        .listen(_onEvent, onError: (Object e) => _unavailable());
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

  @override
  String? get scanError => _scanError;
  String? _scanError;
  final _security = <(String, String), WifiSecurity>{};

  @override
  WifiSecurity? securityFor(WifiState association) {
    final id = realMac(association.bssid)?.toLowerCase();
    final name = association.ssid;
    return id == null || name == null ? null : _security[(name, id)];
  }

  void _unavailable() {
    _state.value =
        const WifiState(available: false, error: 'Wi-Fi status unavailable');
  }

  void _onEvent(Object? e) {
    if (e is! Map) return;
    final m = e.cast<String, Object?>();
    switch (m['type']) {
      case 'stateUnavailable':
        _unavailable();
      case 'state':
        // Type-checked: one malformed optional field must not throw and
        // leave the previous state (and its address) on screen.
        String? str(Object? v) => v is String ? v : null;
        int? integer(Object? v) => v is num && v.isFinite ? v.toInt() : null;
        final dns = m['dns'];
        _state.value = WifiState(
          enabled: m['enabled'] == true,
          ssid: str(m['ssid']),
          rssi: integer(m['rssi']),
          // Android reports an unknown speed as -1.
          linkMbps: switch (integer(m['linkMbps'])) {
            final n? when n > 0 => n,
            _ => null,
          },
          connecting: str(m['connecting']),
          internet: switch (m['internet']) {
            final bool b => b,
            _ => m['ssid'] is String ? null : false,
          },
          error: str(m['error']),
          ip: str(m['ip']),
          prefix: integer(m['prefix']),
          gateway: str(m['gateway']),
          dns: [
            if (dns is List)
              for (final d in dns)
                if (d is String) d
          ],
          frequencyMhz: integer(m['frequencyMhz']),
          bssid: str(m['bssid']),
          mac: str(m['mac']),
        );
      case 'scan':
        _scanError = m['error'] is String ? m['error'] as String : null;
        _security.clear();
        final networks = <WifiNetwork>[];
        for (final r in (m['results'] as List? ?? const [])
            .whereType<Map<Object?, Object?>>()) {
          final ssid = r['ssid'];
          if (ssid is! String || ssid.trim().isEmpty) continue;
          final caps = r['caps'];
          final security = securityOf(caps is String ? caps : '');
          final id = r['bssid'];
          if (id is String &&
              realMac(id) != null &&
              caps is String &&
              caps.isNotEmpty) {
            _security[(ssid, id.toLowerCase())] = security;
          }
          networks.add(WifiNetwork(
            ssid: ssid,
            rssi: (r['rssi'] as num?)?.toInt() ?? -100,
            security: security,
            saved: r['saved'] == true,
            frequencyMhz: (r['freq'] as num?)?.toInt(),
          ));
        }
        _networks.value = strongestPerName(networks);
    }
  }

  @override
  Future<void> setEnabled(bool on) => _call('setEnabled', {'on': on});

  @override
  Future<void> scan() => _call('scan');

  @override
  Future<void> connect(String ssid,
          {String? password, WifiSecurity security = WifiSecurity.wpa}) =>
      _call('connect', {
        'ssid': ssid,
        'password': password,
        'security': security.name,
      });

  @override
  Future<void> forget(String ssid) => _call('forget', {'ssid': ssid});

  /// The page fires these from timers and taps without awaiting a result;
  /// a refused call is logged, and the event stream shows what happened.
  Future<void> _call(String method, [Object? args]) async {
    try {
      await _methods.invokeMethod<Object?>(method, args);
    } on Object catch (e) {
      debugPrint('wifi: $method failed ($e)');
    }
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    _state.dispose();
    _networks.dispose();
  }
}
