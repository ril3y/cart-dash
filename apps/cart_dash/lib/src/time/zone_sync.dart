import 'dart:async';

import 'package:flutter/foundation.dart';

import '../control/notice_center.dart';
import '../control/notice_route.dart';
import '../settings.dart';
import '../weather/weather_service.dart';
import 'system_time.dart';
import 'wall_clock.dart' show zoneLabel;

/// The time zone from GPS: the weather lookup for the cart's position
/// (NWS `/points`, or Open-Meteo) names the place's IANA zone. ZoneSync
/// keeps it as [DashSettings.gpsTimeZone], which the dash's clock uses while
/// [DashSettings.autoTimeZone] is on, and writes it as the head unit's
/// system zone when that differs (Android has no SIM here, so it never
/// finds its own; the K706 ships on Asia/Shanghai). Android and the vendor
/// apps follow the system zone after the head unit restarts; a notice says
/// so. Nothing restarts on its own.
///
/// Only a zone for a real fix counts ([liveFix]): a simulated position
/// never changes the clock or the head unit.
class ZoneSync {
  ZoneSync({
    required this.settings,
    required this.weather,
    required this.liveFix,
    this.system,
    this.notices,
  }) {
    weather.addListener(_check);
    settings.addListener(_check);
    _check();
  }

  final DashSettings settings;
  final WeatherService weather;

  /// The weather's position is from the GPS now (not simulated, not saved).
  final bool Function() liveFix;

  /// The head unit's clock settings; null off Android.
  final SystemTime? system;
  final NoticeCenter? notices;

  /// Zones already written (or tried) this run: one attempt each.
  final Set<String> _tried = {};
  bool _busy = false;
  bool _disposed = false;

  void _check() {
    final zone = weather.report?.timeZone;
    if (zone == null || zone.isEmpty || !weather.fixLive || !liveFix()) {
      return;
    }
    settings.gpsTimeZone = zone; // A no-op when unchanged.
    if (settings.autoTimeZone) unawaited(_syncSystem(zone));
  }

  Future<void> _syncSystem(String zone) async {
    final sys = system;
    if (sys == null || _busy || _tried.contains(zone)) return;
    _busy = true;
    _tried.add(zone);
    try {
      final status = await sys.status();
      if (_disposed || status.zone == zone) return;
      final r = await sys.setZone(zone);
      if (_disposed) return;
      if (!r.ok) {
        debugPrint('zone: setting the system zone to $zone failed '
            '(${r.error})');
        return;
      }
      debugPrint('zone: system zone ${status.zone} -> $zone (${r.method})');
      notices?.post(
        kind: 'time',
        title: 'Time zone set to ${zoneLabel(zone)}',
        body: r.needsRestart
            ? 'From GPS. Android and its status bar switch after the head '
                'unit restarts; Cart Dash already shows local time.'
            : 'From GPS.',
        route: NoticeRoute.settings('time'),
        dedupeKey: 'time.zone',
      );
    } on Object catch (e) {
      debugPrint('zone: system zone check failed ($e)');
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    _disposed = true;
    weather.removeListener(_check);
    settings.removeListener(_check);
  }
}
