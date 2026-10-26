import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The head unit's own clock settings, as far as Cart Dash can see or change
/// them. Android-only; one channel (`cartdash/time`, TimeChannel.kt) so it can
/// move behind the HeadUnit abstraction's `TimeCapability` later.
class SystemTimeStatus {
  const SystemTimeStatus(
      {this.zone, this.utc, this.autoTime, this.autoTimeZone});

  /// IANA id of the system zone (`persist.sys.timezone`).
  final String? zone;

  /// The system clock, as UTC.
  final DateTime? utc;
  final bool? autoTime;
  final bool? autoTimeZone;
}

/// Outcome of [SystemTime.setZone]: [method] is how it was applied
/// (`alarm` = the proper API, `property`/`setprop` = the zone property, which
/// Java apps and the system status bar only pick up after a restart).
class SetZoneResult {
  const SetZoneResult({required this.ok, this.method, this.zone, this.error});
  final bool ok;
  final String? method;
  final String? zone;
  final String? error;

  /// True when other apps need a restart to follow the change.
  bool get needsRestart => ok && method != 'alarm';
}

abstract class SystemTime {
  Future<SystemTimeStatus> status();
  Future<SetZoneResult> setZone(String id);
  Future<bool> openDateSettings();

  /// The head unit's, on Android; null elsewhere (Mac dev, tests).
  static SystemTime? platform() =>
      !kIsWeb && Platform.isAndroid ? AndroidSystemTime() : null;
}

class AndroidSystemTime implements SystemTime {
  static const _ch = MethodChannel('cartdash/time');

  @override
  Future<SystemTimeStatus> status() async {
    try {
      final m = (await _ch.invokeMapMethod<String, Object?>('status')) ?? {};
      final ms = (m['utcMillis'] as num?)?.toInt();
      return SystemTimeStatus(
        zone: m['zone'] as String?,
        utc: ms == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
        autoTime: m['autoTime'] as bool?,
        autoTimeZone: m['autoTimeZone'] as bool?,
      );
    } on Object catch (e) {
      debugPrint('time: status failed: $e');
      return const SystemTimeStatus();
    }
  }

  @override
  Future<SetZoneResult> setZone(String id) async {
    try {
      final m = (await _ch
              .invokeMapMethod<String, Object?>('setSystemZone', {'id': id})) ??
          {};
      return SetZoneResult(
        ok: m['ok'] == true,
        method: m['method'] as String?,
        zone: m['zone'] as String?,
        error: m['error'] as String?,
      );
    } on Object catch (e) {
      return SetZoneResult(ok: false, error: '$e');
    }
  }

  @override
  Future<bool> openDateSettings() async {
    try {
      return await _ch.invokeMethod<bool>('openDateSettings') ?? false;
    } on Object {
      return false;
    }
  }
}
