import 'moon.dart';
import 'sun.dart' as sun_;
import 'sun.dart';

/// Everything about the sky at one place and instant: the sun's position,
/// its day, the light ([phase]) and the moon.
class Sky {
  const Sky({
    required this.at,
    required this.lat,
    required this.lon,
    required this.sun,
    required this.day,
    required this.phase,
    required this.moon,
    required this.nextSunrise,
    required this.nextSunset,
  });

  /// Computes the sky at [utc] for ([lat], [lon]).
  factory Sky.at(DateTime utc, double lat, double lon) {
    final u = utc.toUtc();
    final day = SunDay.around(u, lat, lon);
    final geo = sunElevationGeometric(u, lat, lon);
    return Sky(
      at: u,
      lat: lat,
      lon: lon,
      sun: sunPosition(u, lat, lon),
      day: day,
      phase: sunPhase(geo, rising: u.isBefore(day.solarNoon)),
      moon: moonPhase(u),
      nextSunrise: sun_.nextSunrise(u, lat, lon),
      nextSunset: sun_.nextSunset(u, lat, lon),
    );
  }

  final DateTime at;
  final double lat, lon;
  final SunPosition sun;

  /// The solar day whose noon is nearest [at].
  final SunDay day;
  final SunPhase phase;
  final MoonPhase moon;

  /// The next sunrise and sunset after [at] (null in a polar night / day).
  final DateTime? nextSunrise;
  final DateTime? nextSunset;

  /// The sun is above the horizon (sunrise to sunset).
  bool get sunUp => phase == SunPhase.day || phase == SunPhase.golden;
}
