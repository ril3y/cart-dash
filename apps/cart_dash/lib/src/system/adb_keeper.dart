import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What [AdbKeeper] reports (`cartdash/adb`, AdbKeeper.kt).
class AdbStatus {
  const AdbStatus(
      {this.granted = false,
      this.keepOn = false,
      this.adbOn = false,
      this.tcpPort});

  /// Cart Dash holds WRITE_SECURE_SETTINGS (granted over adb), so it can
  /// switch adb back on.
  final bool granted;

  /// The owner's setting: keep adb on.
  final bool keepOn;

  /// adb is on right now.
  final bool adbOn;

  /// Wireless adb port, when one is set.
  final String? tcpPort;

  factory AdbStatus.fromMap(Map<Object?, Object?> m) => AdbStatus(
        granted: m['granted'] == true,
        keepOn: m['keepOn'] == true,
        adbOn: m['adbOn'] == true,
        tcpPort: m['tcpPort'] as String?,
      );
}

/// Developer: keeps adb on where the head unit's firmware turns it off by
/// itself (the K706's key-on check). Android head units hand one out
/// (`HeadUnit.adbKeeper()`); elsewhere there is none. A channel failure
/// reads as null (logged), never a throw.
class AdbKeeper {
  const AdbKeeper();

  static const _channel = MethodChannel('cartdash/adb');

  Future<AdbStatus?> status() => _call('status');

  Future<AdbStatus?> setKeepOn(bool on) => _call('setKeepOn', {'on': on});

  Future<AdbStatus?> _call(String method, [Object? args]) async {
    try {
      final m =
          await _channel.invokeMethod<Map<Object?, Object?>>(method, args);
      return m == null ? null : AdbStatus.fromMap(m);
    } on Object catch (e) {
      debugPrint('adb: $method failed ($e)');
      return null;
    }
  }
}
