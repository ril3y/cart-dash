import 'dart:async';

import 'package:flutter/foundation.dart';

/// How a network is secured, as the Wi-Fi pane needs it. [enterprise]
/// (EAP) and [owe] (Enhanced Open) can't be set up from the pane: it only
/// joins them through a profile Android already has.
enum WifiSecurity { open, wep, wpa, sae, enterprise, owe }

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

  /// The pane can join it (a saved profile joins whatever its type).
  bool get joinable =>
      saved ||
      (security != WifiSecurity.enterprise && security != WifiSecurity.owe);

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

/// [mac] unless it is the placeholder Android reports when it will not
/// give an app the real address (02:00:00:00:00:00); randomized addresses
/// are real and kept.
String? realMac(String? mac) =>
    mac == null || mac.toLowerCase() == '02:00:00:00:00:00' ? null : mac;

/// What the radio is doing right now.
@immutable
class WifiState {
  const WifiState({
    this.enabled = false,
    this.available = true,
    this.ssid,
    this.rssi,
    this.linkMbps,
    this.connecting,
    this.internet = false,
    this.error,
    this.ip,
    this.prefix,
    this.gateway,
    this.dns = const [],
    this.frequencyMhz,
    this.bssid,
    this.mac,
  });

  /// Connection details (null or empty when not connected or not known):
  /// the IPv4 address and its prefix length, the default router, the DNS
  /// servers, the channel frequency, the access point and the radio's MAC
  /// (Android may report a randomized or placeholder MAC).
  final String? ip;
  final int? prefix;
  final String? gateway;
  final List<String> dns;
  final int? frequencyMhz;
  final String? bssid;
  final String? mac;

  /// "2.4 GHz", "5 GHz" or "6 GHz" from [frequencyMhz]; null for a
  /// frequency outside those bands (0, negative, 60 GHz, ...).
  String? get band => switch (frequencyMhz) {
        final f? when f >= 2400 && f <= 2500 => '2.4 GHz',
        final f? when f >= 4900 && f <= 5900 => '5 GHz',
        final f? when f >= 5925 && f <= 7125 => '6 GHz',
        _ => null,
      };

  final bool enabled;
  final bool available;

  /// The connected network, null when not connected.
  final String? ssid;
  final int? rssi;
  final int? linkMbps;

  /// A network being joined, null when idle.
  final String? connecting;

  /// The connection reaches the internet (Android's validated flag); null
  /// when connected but Android's view of this network is ambiguous.
  final bool? internet;

  /// The last join failure ("Wrong password"), cleared by the next attempt.
  final String? error;

  bool get connected => ssid != null;

  @override
  bool operator ==(Object other) =>
      other is WifiState &&
      other.enabled == enabled &&
      other.available == available &&
      other.ssid == ssid &&
      other.rssi == rssi &&
      other.linkMbps == linkMbps &&
      other.connecting == connecting &&
      other.internet == internet &&
      other.error == error &&
      other.ip == ip &&
      other.prefix == prefix &&
      other.gateway == gateway &&
      listEquals(other.dns, dns) &&
      other.frequencyMhz == frequencyMhz &&
      other.bssid == bssid &&
      other.mac == mac;

  @override
  int get hashCode => Object.hash(
      enabled,
      available,
      ssid,
      rssi,
      linkMbps,
      connecting,
      internet,
      error,
      ip,
      prefix,
      gateway,
      Object.hashAll(dns),
      frequencyMhz,
      bssid,
      mac);
}

/// The head unit's Wi-Fi, run by Cart Dash's own Wi-Fi pane.
abstract class WifiSource {
  ValueListenable<WifiState> get state;

  /// Latest scan, strongest first, one entry per network name.
  ValueListenable<List<WifiNetwork>> get networks;

  /// Failure of the last scan, updated together with [networks].
  String? get scanError;

  /// Security of the associated access point, if independently identified.
  WifiSecurity? securityFor(WifiState association);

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
  if (c.contains('PSK')) return WifiSecurity.wpa;
  // EAP without a pre-shared key is enterprise (user name, certificates).
  if (c.contains('EAP')) return WifiSecurity.enterprise;
  if (c.contains('OWE')) return WifiSecurity.owe;
  if (c.contains('WPA')) return WifiSecurity.wpa;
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
      enabled: true,
      ssid: 'Garage',
      rssi: -52,
      linkMbps: 144,
      internet: true,
      ip: '192.168.1.101',
      prefix: 24,
      gateway: '192.168.1.1',
      dns: ['192.168.1.1'],
      frequencyMhz: 5180,
      bssid: '00:11:22:33:44:55',
      mac: '02:00:00:00:00:00'));
  final _networks = ValueNotifier<List<WifiNetwork>>(const []);

  @override
  ValueListenable<WifiState> get state => _state;
  @override
  ValueListenable<List<WifiNetwork>> get networks => _networks;

  @override
  String? get scanError => null;

  @override
  WifiSecurity? securityFor(WifiState association) =>
      _around.where((n) => n.ssid == association.ssid).firstOrNull?.security;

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
      final c = _state.value;
      _state.value = WifiState(
          enabled: true,
          ssid: c.ssid,
          rssi: c.rssi,
          linkMbps: c.linkMbps,
          internet: c.internet,
          ip: c.ip,
          prefix: c.prefix,
          gateway: c.gateway,
          dns: c.dns,
          frequencyMhz: c.frequencyMhz,
          bssid: c.bssid,
          mac: c.mac,
          error: 'Wrong password for $ssid');
      return;
    }
    _saved.add(ssid);
    _state.value = WifiState(
        enabled: true,
        ssid: ssid,
        rssi: n.rssi,
        linkMbps: 72,
        internet: true,
        ip: '192.168.1.120',
        prefix: 24,
        gateway: '192.168.1.1',
        dns: const ['192.168.1.1'],
        frequencyMhz: 2437);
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
