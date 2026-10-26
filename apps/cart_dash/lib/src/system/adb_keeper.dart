import 'dart:io' show Platform;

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
/// itself (the K706's key-on check). Android only; elsewhere [status] is null.
class AdbKeeper {
  const AdbKeeper();

  static const _channel = MethodChannel('cartdash/adb');

  static bool get supported => !kIsWeb && Platform.isAndroid;

  Future<AdbStatus?> status() async {
    if (!supported) return null;
    final m = await _channel.invokeMethod<Map<Object?, Object?>>('status');
    return m == null ? null : AdbStatus.fromMap(m);
  }

  Future<AdbStatus?> setKeepOn(bool on) async {
    if (!supported) return null;
    final m = await _channel
        .invokeMethod<Map<Object?, Object?>>('setKeepOn', {'on': on});
    return m == null ? null : AdbStatus.fromMap(m);
  }
}
