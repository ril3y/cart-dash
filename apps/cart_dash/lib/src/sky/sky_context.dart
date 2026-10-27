import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:location_source/location_source.dart' show distanceM;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sky/sky.dart';

import '../bus_model.dart';

/// Where the sun is worked out from.
enum SkyFixSource {
  /// A fresh fix from `gps.*`.
  gps,

  /// The last good fix saved on the head unit (no fix right now).
  saved,

  /// Neither: no sun data (nothing is made up).
  none,
}

/// A position for the sun. Rough is fine: 10 km moves sunset by seconds.
@immutable
class SkyFix {
  const SkyFix(this.lat, this.lon);
  final double lat;
  final double lon;

  /// Rounded to 0.01° (about 1 km) for saving: enough for the sun, and
  /// the head unit keeps no exact position.
  SkyFix get rounded =>
      SkyFix((lat * 100).round() / 100, (lon * 100).round() / 100);
}

/// A day's sun path, sampled for drawing: [samples] elevations (degrees)
/// at even steps from [start] to [end] (UTC). The window runs from a bit
/// before sunrise to a bit after sunset, or the whole day around noon when
/// the sun does not rise or set.
@immutable
class SunPath {
  const SunPath(this.day, this.start, this.end, this.samples);

  /// The day drawn: today until its window ends, then tomorrow (so after
  /// dark the arc shows the sunrise being counted down to).
  final SunDay day;

  factory SunPath.of(SunDay day, {int steps = 96}) {
    const margin = Duration(minutes: 75);
    final rise = day.sunrise, set = day.sunset;
    final start = rise == null
        ? day.solarNoon.subtract(const Duration(hours: 12))
        : rise.subtract(margin);
    final end = set == null
        ? day.solarNoon.add(const Duration(hours: 12))
        : set.add(margin);
    final span = end.difference(start).inMicroseconds;
    return SunPath(day, start, end, [
      for (var i = 0; i <= steps; i++)
        day.elevationAt(
            start.add(Duration(microseconds: (span * i / steps).round()))),
    ]);
  }

  final DateTime start;
  final DateTime end;
  final List<double> samples;

  /// Where [t] falls in the window (0..1; outside it, beyond).
  double fraction(DateTime t) =>
      t.difference(start).inMicroseconds / end.difference(start).inMicroseconds;
}

/// The sun and moon as app-level context (spec: location-and-ambient
/// slice 1), like the trip meter: computed in the app from `gps.*` and the
/// clock, never written to the vehicle bus (only cart_core holds its
/// writer, and this is not vehicle data). The values are the ones the
/// design names `sun.*` / `moon.*`: [sky] carries the elevation and
/// azimuth, rise, set, golden hour, civil dawn and dusk, the light's
/// phase, and the moon's phase and illumination.
///
/// Position: a fresh `gps.*` fix; without one the last good fix saved on
/// the head unit (`sky.fix.v1`, rounded to about 1 km, live fixes only,
/// never a simulated one); without that, no sun data at all.
///
/// Updated once a minute ([update], from the app's minute tick) and when
/// the first fix arrives or the cart has moved 5 km. Themes read it; it
/// never picks a colour.
class SkyContext extends ChangeNotifier {
  SkyContext({DateTime Function()? clock, SkyFix? saved, this.prefs})
      : now = clock ?? DateTime.now,
        _saved = saved {
    update();
  }

  static const key = 'sky.fix.v1';

  /// Moving this far re-centres the sun at once instead of on the minute.
  static const double moveM = 5000;

  final DateTime Function() now;

  /// Where the last good fix is saved; null keeps it in memory (tests).
  final SharedPreferencesAsync? prefs;

  static Future<SkyContext> load(SharedPreferencesAsync prefs,
      {DateTime Function()? clock}) async {
    SkyFix? saved;
    try {
      final raw = await prefs.getString(key);
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        saved =
            SkyFix((j['lat'] as num).toDouble(), (j['lon'] as num).toDouble());
      }
    } on Object catch (e) {
      debugPrint('sky: ignoring unreadable $key: $e');
    }
    return SkyContext(clock: clock, saved: saved, prefs: prefs);
  }

  SkyFix? _gps;
  SkyFix? _saved;
  Sky? _sky;
  SunPath? _path;
  BusModel? _bus;
  Signal? _seenLat, _seenLon;

  /// Civil night (the sun more than 6° down) while there is sun data; null
  /// without. Changes only at dusk and dawn, so the app's day/night
  /// switch can listen to it without rebuilding every minute.
  final ValueNotifier<bool?> civilNight = ValueNotifier(null);

  /// The sun and moon now; null without a position.
  Sky? get sky => _sky;

  /// The sun path to draw: today's, or tomorrow's once today's window
  /// (sunset plus 75 minutes) has passed.
  SunPath? get path => _path;

  SkyFixSource get source => _gps != null
      ? SkyFixSource.gps
      : (_saved != null ? SkyFixSource.saved : SkyFixSource.none);

  /// The position in use.
  SkyFix? get fix => _gps ?? _saved;

  /// Follows `gps.*` on [bus] (the controller re-attaches after a source
  /// switch).
  void attach(BusModel bus) {
    _bus?.removeListener(_onBus);
    _bus = bus..addListener(_onBus);
    _onBus();
  }

  void _onBus() {
    final bus = _bus!;
    final lat = bus[Keys.gpsLat], lon = bus[Keys.gpsLon];
    if (identical(lat, _seenLat) && identical(lon, _seenLon)) return;
    _seenLat = lat;
    _seenLon = lon;
    final a = lat?.asDouble, b = lon?.asDouble;
    if (a == null ||
        b == null ||
        lat!.isStale ||
        lon!.isStale ||
        bus.flag(Keys.gpsFix) != true) {
      // No fix: keep the last one this run (the sun has not moved).
      return;
    }
    final next = SkyFix(a, b);
    final was = _gps;
    final live =
        lat.quality == SignalQuality.live && lon.quality == SignalQuality.live;
    if (live) _save(next);
    if (was != null && distanceM(was.lat, was.lon, a, b) < moveM) return;
    _gps = next;
    update();
  }

  /// Saves a live fix when it is new or 5 km from the saved one.
  void _save(SkyFix f) {
    final s = _saved;
    if (s != null && distanceM(s.lat, s.lon, f.lat, f.lon) < moveM) return;
    _saved = f.rounded;
    final p = prefs;
    if (p != null) {
      p.setString(key, jsonEncode({'lat': _saved!.lat, 'lon': _saved!.lon}));
    }
  }

  /// Recomputes the sky for now.
  void update() {
    final f = fix;
    if (f == null) {
      if (_sky == null) return;
      _sky = null;
      _path = null;
    } else {
      final t = now().toUtc();
      final s = Sky.at(t, f.lat, f.lon);
      var path = _path;
      if (path == null ||
          _sky?.lat != s.lat ||
          _sky?.lon != s.lon ||
          (path.day.solarNoon != s.day.solarNoon && !t.isAfter(path.end))) {
        path = SunPath.of(s.day);
      }
      if (t.isAfter(path.end)) {
        path = SunPath.of(
            SunDay.around(t.add(const Duration(hours: 24)), f.lat, f.lon));
      }
      _path = path;
      _sky = s;
    }
    civilNight.value = _sky?.phase.isNight;
    notifyListeners();
  }

  @override
  void dispose() {
    _bus?.removeListener(_onBus);
    civilNight.dispose();
    super.dispose();
  }
}
