import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The head unit's own clock settings, as far as Cart Dash can see or change
/// them. Android head units hand one out (`HeadUnit.systemTime()`, one
/// channel: `cartdash/time`, TimeChannel.kt); elsewhere there is none.
class SystemTimeStatus {
  const SystemTimeStatus(
      {this.zone,
      this.utc,
      this.rtc,
      this.elapsed,
      this.autoTime,
      this.autoTimeZone});

  /// IANA id of the system zone (`persist.sys.timezone`).
  final String? zone;

  /// The system clock, as UTC.
  final DateTime? utc;

  /// The unit's hardware clock (UTC, whole seconds), read with [utc]; null
  /// where the unit has none or it cannot be read. On the K706 it keeps
  /// time while the cart is off, when the system clock stops.
  final DateTime? rtc;

  /// Time since boot, sleep included, read with [utc].
  final Duration? elapsed;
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
}

class AndroidSystemTime implements SystemTime {
  static const _ch = MethodChannel('cartdash/time');

  @override
  Future<SystemTimeStatus> status() async {
    try {
      final m = (await _ch.invokeMapMethod<String, Object?>('status')) ?? {};
      final ms = (m['utcMillis'] as num?)?.toInt();
      final rtc = (m['rtcMillis'] as num?)?.toInt();
      final up = (m['elapsedMillis'] as num?)?.toInt();
      return SystemTimeStatus(
        zone: m['zone'] as String?,
        utc: ms == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
        rtc: rtc == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(rtc, isUtc: true),
        elapsed: up == null ? null : Duration(milliseconds: up),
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
