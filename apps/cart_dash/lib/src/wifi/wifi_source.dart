import 'dart:async';

import 'package:flutter/foundation.dart';

/// How a network is secured, as the Wi-Fi pane needs it.
enum WifiSecurity { open, wep, wpa, sae }

/// One network from a scan (strongest access point per name).
@immutable
class WifiNetwork {
  const WifiNetwork({
    required this.ssid,
    required this.rssi,
    required this.security,
    this.saved = false,
    this.frequencyMhz,
  });

  final String ssid;

  /// dBm.
  final int rssi;
  final WifiSecurity security;

  /// Known to the device (connects without a password).
  final bool saved;
  final int? frequencyMhz;

  bool get secured => security != WifiSecurity.open;

  /// 0..4 bars.
  int get bars => wifiBars(rssi);
}

/// 0..4 bars from dBm (Android's own buckets).
int wifiBars(int rssi) => switch (rssi) {
      >= -55 => 4,
      >= -66 => 3,
      >= -77 => 2,
      >= -88 => 1,
      _ => 0,
    };

/// What the radio is doing right now.
@immutable
class WifiState {
  const WifiState({
    this.enabled = false,
    this.ssid,
    this.rssi,
    this.linkMbps,
    this.connecting,
    this.internet = false,
    this.error,
  });

  final bool enabled;

  /// The connected network, null when not connected.
  final String? ssid;
  final int? rssi;
  final int? linkMbps;

  /// A network being joined, null when idle.
  final String? connecting;

  /// The connection reaches the internet (Android's validated flag).
  final bool internet;

  /// The last join failure ("Wrong password"), cleared by the next attempt.
  final String? error;

  bool get connected => ssid != null;

  @override
  bool operator ==(Object other) =>
      other is WifiState &&
      other.enabled == enabled &&
      other.ssid == ssid &&
      other.rssi == rssi &&
      other.linkMbps == linkMbps &&
      other.connecting == connecting &&
      other.internet == internet &&
      other.error == error;

  @override
  int get hashCode =>
      Object.hash(enabled, ssid, rssi, linkMbps, connecting, internet, error);
}

/// The head unit's Wi-Fi, run by Cart Dash's own Wi-Fi pane.
abstract class WifiSource {
  ValueListenable<WifiState> get state;

  /// Latest scan, strongest first, one entry per network name.
  ValueListenable<List<WifiNetwork>> get networks;

  Future<void> setEnabled(bool on);

  /// Starts a scan; results arrive in [networks]. Android allows about
  /// four scans per two minutes.
  Future<void> scan();

  /// Joins [ssid]; [password] for a network that is not saved yet.
  Future<void> connect(String ssid,
      {String? password, WifiSecurity security = WifiSecurity.wpa});

  /// Forgets a saved network (and disconnects from it).
  Future<void> forget(String ssid);

  void dispose();
}

/// Scan results to the list the pane shows: hidden names dropped, the
/// strongest access point per name, strongest first.
List<WifiNetwork> strongestPerName(Iterable<WifiNetwork> all) {
  final best = <String, WifiNetwork>{};
  for (final n in all) {
    if (n.ssid.trim().isEmpty) continue;
    final b = best[n.ssid];
    if (b == null || n.rssi > b.rssi) {
      best[n.ssid] = WifiNetwork(
          ssid: n.ssid,
          rssi: n.rssi,
          security: n.security,
          saved: n.saved || (b?.saved ?? false),
          frequencyMhz: n.frequencyMhz);
    } else if (n.saved && !b.saved) {
      best[n.ssid] = WifiNetwork(
          ssid: b.ssid,
          rssi: b.rssi,
          security: b.security,
          saved: true,
          frequencyMhz: b.frequencyMhz);
    }
  }
  return best.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
}

/// Android capability string ("[WPA2-PSK-CCMP][ESS]") to a security kind.
WifiSecurity securityOf(String capabilities) {
  final c = capabilities.toUpperCase();
  // WPA2/WPA3 transition networks (an iPhone hotspot: "[RSN-PSK+SAE-CCMP]")
  // also take plain WPA2, which every head unit's Wi-Fi supports; only a
  // WPA3-only network is joined as SAE.
  if (c.contains('SAE') && !c.contains('PSK')) return WifiSecurity.sae;
  if (c.contains('WPA') || c.contains('PSK') || c.contains('EAP')) {
    return WifiSecurity.wpa;
  }
  if (c.contains('WEP')) return WifiSecurity.wep;
  return WifiSecurity.open;
}

/// Simulated Wi-Fi (Sim mode on the Mac, and tests).
class SimWifiSource implements WifiSource {
  SimWifiSource({List<WifiNetwork>? around, Map<String, String>? passwords})
      : _around = around ?? kSimNetworks,
        _passwords = passwords ?? const {'Garage': 'cartpass'};

  final List<WifiNetwork> _around;
  final Map<String, String> _passwords;
  final _saved = <String>{'Garage'};
  final _state = ValueNotifier(const WifiState(
      enabled: true, ssid: 'Garage', rssi: -52, linkMbps: 144, internet: true));
  final _networks = ValueNotifier<List<WifiNetwork>>(const []);

  @override
  ValueListenable<WifiState> get state => _state;
  @override
  ValueListenable<List<WifiNetwork>> get networks => _networks;

  @override
  Future<void> setEnabled(bool on) async {
    _state.value =
        on ? const WifiState(enabled: true) : const WifiState(enabled: false);
    _networks.value = on ? _networks.value : const [];
  }

  @override
  Future<void> scan() async {
    if (!_state.value.enabled) return;
    _networks.value = strongestPerName([
      for (final n in _around)
        WifiNetwork(
            ssid: n.ssid,
            rssi: n.rssi,
            security: n.security,
            saved: _saved.contains(n.ssid)),
    ]);
  }

  @override
  Future<void> connect(String ssid,
      {String? password, WifiSecurity security = WifiSecurity.wpa}) async {
    final n = _around.where((x) => x.ssid == ssid).firstOrNull;
    final ok = n != null &&
        (!n.secured ||
            _saved.contains(ssid) ||
            (password != null && password == _passwords[ssid]));
    if (!ok) {
      _state.value = WifiState(
          enabled: true,
          ssid: _state.value.ssid,
          rssi: _state.value.rssi,
          linkMbps: _state.value.linkMbps,
          internet: _state.value.internet,
          error: 'Wrong password for $ssid');
      return;
    }
    _saved.add(ssid);
    _state.value = WifiState(
        enabled: true, ssid: ssid, rssi: n.rssi, linkMbps: 72, internet: true);
    await scan();
  }

  @override
  Future<void> forget(String ssid) async {
    _saved.remove(ssid);
    if (_state.value.ssid == ssid) {
      _state.value = const WifiState(enabled: true);
    }
    await scan();
  }

  @override
  void dispose() {
    _state.dispose();
    _networks.dispose();
  }
}

const kSimNetworks = [
  WifiNetwork(ssid: 'Garage', rssi: -52, security: WifiSecurity.wpa),
  WifiNetwork(ssid: 'Porch', rssi: -71, security: WifiSecurity.wpa),
  WifiNetwork(ssid: 'Clubhouse Guest', rssi: -80, security: WifiSecurity.open),
  WifiNetwork(ssid: 'Neighbor 5G', rssi: -86, security: WifiSecurity.sae),
];
