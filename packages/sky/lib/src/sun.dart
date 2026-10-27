import 'dart:math' as math;

/// Sunrise and sunset: the sun's centre at −0.833° (34′ of refraction at
/// the horizon plus the 16′ semi-diameter), as USNO and NOAA use.
const double kSunriseDeg = -0.833;

/// Civil twilight ends (dusk) and starts (dawn) with the centre at −6°.
const double kCivilDeg = -6;

/// Golden hour: the sun under +6° (photographers' convention), down to
/// sunset in the evening, up from sunrise in the morning.
const double kGoldenDeg = 6;

double _rad(double d) => d * math.pi / 180;
double _deg(double r) => r * 180 / math.pi;

/// Julian day of [t] (any zone; UT is used).
double julianDay(DateTime t) =>
    t.toUtc().millisecondsSinceEpoch / 86400000.0 + 2440587.5;

/// The sun's place for one instant: what the NOAA spreadsheet computes per
/// row (declination, equation of time and apparent longitude), shared by the
/// position, the events and the moon's phase.
class _Ephemeris {
  factory _Ephemeris(DateTime utc) {
    final t = (julianDay(utc) - 2451545) / 36525;
    final l0 = (280.46646 + t * (36000.76983 + t * 0.0003032)) % 360;
    final m = 357.52911 + t * (35999.05029 - 0.0001537 * t);
    final e = 0.016708634 - t * (0.000042037 + 0.0000001267 * t);
    final mr = _rad(m);
    final c = math.sin(mr) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
        math.sin(2 * mr) * (0.019993 - 0.000101 * t) +
        math.sin(3 * mr) * 0.000289;
    final omega = _rad(125.04 - 1934.136 * t);
    final appLong = l0 + c - 0.00569 - 0.00478 * math.sin(omega);
    final meanObliq = 23 +
        (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60;
    final obliq = meanObliq + 0.00256 * math.cos(omega);
    final decl =
        _deg(math.asin(math.sin(_rad(obliq)) * math.sin(_rad(appLong))));
    final y = math.pow(math.tan(_rad(obliq / 2)), 2).toDouble();
    final l0r = _rad(l0);
    final eqTime = 4 *
        _deg(y * math.sin(2 * l0r) -
            2 * e * math.sin(mr) +
            4 * e * y * math.sin(mr) * math.cos(2 * l0r) -
            .5 * y * y * math.sin(4 * l0r) -
            1.25 * e * e * math.sin(2 * mr));
    return _Ephemeris._(decl, eqTime, appLong % 360);
  }
  _Ephemeris._(this.declDeg, this.eqTimeMin, this.appLongDeg);

  final double declDeg;

  /// Equation of time, minutes (apparent minus mean solar time).
  final double eqTimeMin;

  /// The sun's apparent ecliptic longitude, degrees.
  final double appLongDeg;
}

/// The sun's apparent ecliptic longitude at [utc] (degrees, 0..360).
double sunLongitudeDeg(DateTime utc) => _Ephemeris(utc).appLongDeg;

/// The sun's declination at [utc], degrees.
double sunDeclinationDeg(DateTime utc) => _Ephemeris(utc).declDeg;

/// The equation of time at [utc], minutes (sundial minus clock).
double equationOfTimeMinutes(DateTime utc) => _Ephemeris(utc).eqTimeMin;

/// Where the sun is in the sky.
class SunPosition {
  const SunPosition({required this.elevationDeg, required this.azimuthDeg});

  /// Apparent elevation above the horizon (refraction included), degrees;
  /// negative below it.
  final double elevationDeg;

  /// Degrees clockwise from true north (90 east, 180 south, 270 west).
  final double azimuthDeg;

  @override
  String toString() => 'SunPosition(el ${elevationDeg.toStringAsFixed(2)}°, '
      'az ${azimuthDeg.toStringAsFixed(2)}°)';
}

/// The geometric elevation (no refraction) and the hour angle at [utc].
(double, double, double) _geometric(DateTime utc, double lat, double lon) {
  final eph = _Ephemeris(utc);
  final u = utc.toUtc();
  final minutes = u.hour * 60 +
      u.minute +
      u.second / 60 +
      u.millisecond / 60000 +
      u.microsecond / 60000000;
  final tst = (minutes + eph.eqTimeMin + 4 * lon) % 1440;
  final ha = tst / 4 < 0 ? tst / 4 + 180 : tst / 4 - 180;
  final latR = _rad(lat), declR = _rad(eph.declDeg);
  final cosZ = (math.sin(latR) * math.sin(declR) +
          math.cos(latR) * math.cos(declR) * math.cos(_rad(ha)))
      .clamp(-1.0, 1.0);
  final zenith = _deg(math.acos(cosZ));
  return (90 - zenith, ha, eph.declDeg);
}

/// Atmospheric refraction (degrees) at apparent-ish elevation [e], NOAA's
/// piecewise fit for standard pressure and temperature.
double _refraction(double e) {
  if (e > 85) return 0;
  final te = math.tan(_rad(e));
  final double s;
  if (e > 5) {
    s = 58.1 / te - 0.07 / math.pow(te, 3) + 0.000086 / math.pow(te, 5);
  } else if (e > -0.575) {
    s = 1735 + e * (-518.2 + e * (103.4 + e * (-12.79 + e * 0.711)));
  } else {
    s = -20.772 / te;
  }
  return s / 3600;
}

/// The sun at [utc] from latitude [lat] and longitude [lon] (degrees,
/// north and east positive). The NOAA solar position algorithm.
SunPosition sunPosition(DateTime utc, double lat, double lon) {
  final (el, ha, decl) = _geometric(utc, lat, lon);
  final zenith = 90 - el;
  final latR = _rad(lat), declR = _rad(decl), zR = _rad(zenith);
  final denom = math.cos(latR) * math.sin(zR);
  double az;
  if (denom.abs() < 1e-12) {
    // Sun at the zenith or an observer at a pole: azimuth is undefined.
    az = ha > 0 ? 270 : 90;
  } else {
    final a = _deg(math.acos(
        ((math.sin(latR) * math.cos(zR) - math.sin(declR)) / denom)
            .clamp(-1.0, 1.0)));
    az = ha > 0 ? (a + 180) % 360 : (540 - a) % 360;
  }
  return SunPosition(elevationDeg: el + _refraction(el), azimuthDeg: az);
}

/// Geometric elevation (no refraction): what the event thresholds use.
double sunElevationGeometric(DateTime utc, double lat, double lon) =>
    _geometric(utc, lat, lon).$1;

/// One solar day at a place: noon and the morning/evening crossings of the
/// sunrise, civil and golden-hour elevations. A crossing that does not
/// happen that day (a polar day or night, or a summer night that never gets
/// past civil twilight) is null. All times are UTC.
class SunDay {
  SunDay._({
    required this.lat,
    required this.lon,
    required this.solarNoon,
    required this.noonElevationDeg,
    required this.midnightElevationDeg,
    required this.civilDawn,
    required this.sunrise,
    required this.goldenHourEnd,
    required this.goldenHourStart,
    required this.sunset,
    required this.civilDusk,
  });

  /// The solar day whose noon is nearest [instant].
  factory SunDay.around(DateTime instant, double lat, double lon) {
    // Local mean solar time: UT shifted by the longitude. Its calendar day
    // holds [instant], and its 12:00 is within twelve hours of it.
    final u = instant.toUtc();
    final lmst = u.add(Duration(microseconds: (lon / 15 * 3.6e9).round()));
    var noon = DateTime.utc(lmst.year, lmst.month, lmst.day, 12)
        .subtract(Duration(microseconds: (lon / 15 * 3.6e9).round()));
    // True noon: move by the equation of time (twice: it barely changes).
    for (var i = 0; i < 2; i++) {
      final eq = _Ephemeris(noon).eqTimeMin;
      noon = DateTime.utc(lmst.year, lmst.month, lmst.day, 12).subtract(
          Duration(microseconds: ((lon / 15 * 60 + eq) * 6e7).round()));
    }
    double el(DateTime t) => sunElevationGeometric(t, lat, lon);
    const half = Duration(hours: 12);
    final start = noon.subtract(half), end = noon.add(half);
    DateTime? up(double h) => _cross(el, start, noon, h, rising: true);
    DateTime? down(double h) => _cross(el, noon, end, h, rising: false);
    return SunDay._(
      lat: lat,
      lon: lon,
      solarNoon: noon,
      noonElevationDeg: el(noon),
      midnightElevationDeg: math.max(el(start), el(end)),
      civilDawn: up(kCivilDeg),
      sunrise: up(kSunriseDeg),
      goldenHourEnd: up(kGoldenDeg),
      goldenHourStart: down(kGoldenDeg),
      sunset: down(kSunriseDeg),
      civilDusk: down(kCivilDeg),
    );
  }

  final double lat, lon;
  final DateTime solarNoon;

  /// Geometric elevation at noon, and the higher of the two midnights
  /// either side (for a polar day the sun stays above [kSunriseDeg]).
  final double noonElevationDeg;
  final double midnightElevationDeg;

  final DateTime? civilDawn;
  final DateTime? sunrise;

  /// Morning golden hour: sunrise until the sun reaches +6°.
  final DateTime? goldenHourEnd;

  /// Evening golden hour: from the sun at +6° down to sunset.
  final DateTime? goldenHourStart;
  final DateTime? sunset;
  final DateTime? civilDusk;

  /// The sun never sets this day (midnight sun).
  bool get alwaysUp => sunrise == null && midnightElevationDeg > kSunriseDeg;

  /// The sun never rises this day (polar night).
  bool get alwaysDown => sunrise == null && noonElevationDeg < kSunriseDeg;

  /// Daylight from sunrise to sunset; null on a polar day or night.
  Duration? get daylight =>
      (sunrise != null && sunset != null) ? sunset!.difference(sunrise!) : null;

  /// Apparent elevation at [t] (for drawing the day's path).
  double elevationAt(DateTime t) => sunPosition(t, lat, lon).elevationDeg;

  @override
  String toString() => 'SunDay(noon $solarNoon, rise $sunrise, set $sunset, '
      'dawn $civilDawn, dusk $civilDusk)';
}

/// Where [el] crosses [h] between [a] and [b] (to the second), or null when
/// it does not cross it in the direction asked. The NOAA spreadsheet takes
/// the declination at noon for the whole day; finding the crossing on the
/// curve itself is as cheap here and also right near the poles.
DateTime? _cross(double Function(DateTime) el, DateTime a, DateTime b, double h,
    {required bool rising}) {
  final fa = el(a) - h, fb = el(b) - h;
  if (rising ? !(fa < 0 && fb >= 0) : !(fa >= 0 && fb < 0)) return null;
  var lo = a.microsecondsSinceEpoch, hi = b.microsecondsSinceEpoch;
  while (hi - lo > 1000000) {
    final mid = lo + (hi - lo) ~/ 2;
    final fm = el(DateTime.fromMicrosecondsSinceEpoch(mid, isUtc: true)) - h;
    if ((fm < 0) == rising) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return DateTime.fromMicrosecondsSinceEpoch(lo + (hi - lo) ~/ 2, isUtc: true);
}

/// The first sunrise after [after], within two days (null on a polar
/// night).
DateTime? nextSunrise(DateTime after, double lat, double lon) =>
    _next(after, lat, lon, (d) => d.sunrise);

/// The first sunset after [after], within two days (null on a polar day).
DateTime? nextSunset(DateTime after, double lat, double lon) =>
    _next(after, lat, lon, (d) => d.sunset);

DateTime? _next(
    DateTime after, double lat, double lon, DateTime? Function(SunDay) pick) {
  final u = after.toUtc();
  for (final h in [0, 24, 48]) {
    final t = pick(SunDay.around(u.add(Duration(hours: h)), lat, lon));
    if (t != null && t.isAfter(u)) return t;
  }
  return null;
}

/// The light outside, from the sun's elevation and whether it is rising
/// (before solar noon).
enum SunPhase {
  /// The sun more than 6° down.
  night,

  /// Civil dawn to sunrise.
  dawn,

  /// The sun under +6°, rising or setting: the warm low light.
  golden,

  /// The sun above +6°.
  day,

  /// Sunset to civil dusk.
  dusk;

  /// Civil night: dark enough that a car turns its lights on.
  bool get isNight => this == night;
}

/// The phase for a geometric [elevationDeg]; [rising] tells dawn from dusk.
SunPhase sunPhase(double elevationDeg, {required bool rising}) {
  if (elevationDeg < kCivilDeg) return SunPhase.night;
  if (elevationDeg < kSunriseDeg) return rising ? SunPhase.dawn : SunPhase.dusk;
  if (elevationDeg < kGoldenDeg) return SunPhase.golden;
  return SunPhase.day;
}
