import 'dart:async';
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
          start.add(Duration(microseconds: (span * i / steps).round())),
        ),
    ]);
  }

  final DateTime start;
  final DateTime end;
  final List<double> samples;

  /// Where [t] falls in the window (0..1; outside it, beyond).
  double fraction(DateTime t) =>
      t.difference(start).inMicroseconds / end.difference(start).inMicroseconds;
}

/// The moon's path tonight, sampled for drawing: [samples] apparent
/// altitudes (degrees) at even steps from [start] (the evening's sunset)
/// to [end] (the next sunrise). Where the sun neither sets nor rises, the
/// eighteen hours around now.
@immutable
class MoonPath {
  const MoonPath(this.start, this.end, this.samples);

  factory MoonPath.of(
    DateTime start,
    DateTime end,
    double lat,
    double lon, {
    int steps = 48,
  }) {
    final span = end.difference(start).inMicroseconds;
    return MoonPath(start, end, [
      for (var i = 0; i <= steps; i++)
        moonPosition(
          start.add(Duration(microseconds: (span * i / steps).round())),
          lat,
          lon,
        ).altitudeDeg,
    ]);
  }

  final DateTime start;
  final DateTime end;
  final List<double> samples;

  /// Where [t] falls in the window (0..1; outside it, beyond).
  double fraction(DateTime t) =>
      t.difference(start).inMicroseconds / end.difference(start).inMicroseconds;
}

/// The moon now, for a place: where it is (altitude, azimuth, the tilt of
/// its lit side), its next rise and set, the next new and full moons, and
/// whether the full moon it is near is a supermoon.
@immutable
class MoonNow {
  const MoonNow({
    required this.position,
    required this.nextRise,
    required this.nextSet,
    required this.nextFull,
    required this.nextNew,
    required this.nearFull,
    required this.path,
  });

  final MoonPosition position;

  /// The next moonrise and moonset within two days (null: the moon stays
  /// up, or down, that long).
  final DateTime? nextRise;
  final DateTime? nextSet;
  final Syzygy nextFull;
  final Syzygy nextNew;

  /// The full moon within a day and a half of now, if any (the moon looks
  /// full and almanacs name it).
  final Syzygy? nearFull;

  /// Tonight's path.
  final MoonPath path;

  double get altitudeDeg => position.altitudeDeg;
  double get azimuthDeg => position.azimuthDeg;
  double get illumination => position.illumination;

  /// Where the lit side faces, degrees clockwise from up, as drawn.
  double get brightLimbDeg => position.brightLimbScreenDeg;
  bool get up => position.isUp;

  /// A supermoon (package:sky's 90 %-of-perigee rule) is full tonight.
  bool get supermoon => nearFull?.isSupermoon ?? false;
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

  static Future<SkyContext> load(
    SharedPreferencesAsync prefs, {
    DateTime Function()? clock,
  }) async {
    SkyFix? saved;
    try {
      final raw = await prefs.getString(key);
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        saved = SkyFix(
          (j['lat'] as num).toDouble(),
          (j['lon'] as num).toDouble(),
        );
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
  MoonNow? _moon;
  // Cached moon events: rise/set and the syzygies are recomputed when one
  // passes, the place changes or an hour goes by, not every minute.
  DateTime? _moonEventsAt;

  BusModel? _bus;
  Signal? _seenLat, _seenLon;

  /// Civil night (the sun more than 6° down) while there is sun data; null
  /// without. Changes only at dusk and dawn, so the app's day/night
  /// switch can listen to it without rebuilding every minute.
  final ValueNotifier<bool?> civilNight = ValueNotifier(null);

  /// The sun and moon now; null without a position.
  Sky? get sky => _sky;

  /// The moon now (position, rise, set, next new and full, tonight's
  /// path); null without a position.
  MoonNow? get moon => _moon;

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
      unawaited(
          p.setString(key, jsonEncode({'lat': _saved!.lat, 'lon': _saved!.lon})));
    }
  }

  /// Recomputes the sky for now.
  void update() {
    final f = fix;
    if (f == null) {
      if (_sky == null) return;
      _sky = null;
      _path = null;
      _moon = null;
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
          SunDay.around(t.add(const Duration(hours: 24)), f.lat, f.lon),
        );
      }
      _path = path;
      _moon = _moonAt(t, s, f);
      _sky = s;
    }
    civilNight.value = _sky?.phase.isNight;
    notifyListeners();
  }

  MoonNow _moonAt(DateTime t, Sky s, SkyFix f) {
    final was = _moon;
    final pos = moonPosition(t, f.lat, f.lon);
    final moved = _sky?.lat != f.lat || _sky?.lon != f.lon;
    final stale =
        was == null ||
        moved ||
        _moonEventsAt == null ||
        t.difference(_moonEventsAt!) >= const Duration(hours: 1) ||
        [
          was.nextRise,
          was.nextSet,
          was.nextFull.at,
          was.nextNew.at,
        ].any((e) => e != null && !e.isAfter(t)) ||
        (was.nearFull != null &&
            t.difference(was.nearFull!.at) > const Duration(hours: 36)) ||
        !t.isBefore(was.path.end);
    if (!stale) {
      return MoonNow(
        position: pos,
        nextRise: was.nextRise,
        nextSet: was.nextSet,
        nextFull: was.nextFull,
        nextNew: was.nextNew,
        nearFull: was.nearFull,
        path: was.path,
      );
    }
    _moonEventsAt = t;
    const near = Duration(hours: 36), within = Duration(days: 2);
    final full = nextFullMoon(t);
    final recent = nextFullMoon(t.subtract(near));
    // Tonight: from the latest sunset (this evening's, while the sun is
    // up) to the sunrise after it.
    final evening = s.sunUp
        ? s.nextSunset
        : nextSunset(t.subtract(const Duration(hours: 24)), f.lat, f.lon);
    final morning = evening == null ? null : nextSunrise(evening, f.lat, f.lon);
    final path = evening != null && morning != null
        ? MoonPath.of(evening, morning, f.lat, f.lon)
        : MoonPath.of(
            t.subtract(const Duration(hours: 6)),
            t.add(const Duration(hours: 12)),
            f.lat,
            f.lon,
          );
    return MoonNow(
      position: pos,
      nextRise: nextMoonrise(t, f.lat, f.lon, within: within),
      nextSet: nextMoonset(t, f.lat, f.lon, within: within),
      nextFull: full,
      nextNew: nextNewMoon(t),
      nearFull: recent.at.difference(t).abs() <= near ? recent : null,
      path: path,
    );
  }

  @override
  void dispose() {
    _bus?.removeListener(_onBus);
    civilNight.dispose();
    super.dispose();
  }
}
