// The moon's place in the sky, its rising and setting, and the next new and
// full moons with their perigee/apogee (supermoon) status.
//
// Sources (all Jean Meeus, *Astronomical Algorithms*, 2nd ed., 1998):
//  - ch. 47, "Position of the Moon": the ELP-2000/82 truncation, tables
//    47.A and 47.B (accuracy about 10" in longitude, 4" in latitude);
//  - ch. 22, nutation (the low-precision terms, 0.5" in longitude);
//  - ch. 12, sidereal time; ch. 13, horizontal coordinates; ch. 14, the
//    parallactic angle (14.1); ch. 16, refraction (Saemundsson, 16.4);
//  - ch. 11 and 40, the observer's geocentric place and topocentric
//    correction; ch. 48, the position angle of the bright limb (48.5) and
//    the phase angle (48.2/48.3).
// Rise and set follow USNO's definition: the upper limb on the horizon,
// topocentric, with 34' of refraction.
import 'dart:math' as math;

import 'moon.dart';
import 'sun.dart';

double _rad(double d) => d * math.pi / 180;
double _deg(double r) => r * 180 / math.pi;

/// [d] wrapped into −180..180.
double _wrap180(double d) {
  final x = d % 360;
  return x > 180 ? x - 360 : x;
}

/// Equatorial radius of the Earth, km (Meeus ch. 11, IAU 1976).
const double kEarthRadiusKm = 6378.14;

/// Mean radius of the moon, km (for its apparent size).
const double kMoonRadiusKm = 1737.4;

/// Mean length of the anomalistic month (perigee to perigee), days.
const double kAnomalisticMonthDays = 27.554549886;

/// ΔT = TT − UT, seconds, for a decimal [year]: Espenak & Meeus's
/// polynomials (NASA "Polynomial expressions for Delta T", 2006). A few
/// seconds of error here move the moon by about a second of arc.
double deltaTSeconds(double year) {
  final t = year - 2000;
  if (year >= 2005 && year < 2050) {
    return 62.92 + 0.32217 * t + 0.005589 * t * t;
  }
  if (year >= 1986 && year < 2005) {
    return 63.86 +
        t *
            (0.3345 +
                t *
                    (-0.060374 +
                        t *
                            (0.0017275 +
                                t * (0.000651814 + t * 0.00002373599))));
  }
  if (year >= 1961 && year < 1986) {
    final u = year - 1975;
    return 45.45 + u * (1.067 + u * (-1 / 260 - u / 718));
  }
  final u = (year - 1820) / 100;
  if (year >= 2050 && year < 2150) {
    return -20 + 32 * u * u - 0.5628 * (2150 - year);
  }
  return -20 + 32 * u * u;
}

/// Julian Ephemeris Day (dynamical time) for the instant [utc].
double julianEphemerisDay(DateTime utc) {
  final u = utc.toUtc();
  final year = u.year + (u.month - 1) / 12;
  return julianDay(u) + deltaTSeconds(year) / 86400;
}

// Table 47.A: D, M, M', F, then the sine coefficient of the longitude
// (1e-6 degree) and the cosine coefficient of the distance (1e-3 km).
const List<List<int>> _tableA = [
  [0, 0, 1, 0, 6288774, -20905355],
  [2, 0, -1, 0, 1274027, -3699111],
  [2, 0, 0, 0, 658314, -2955968],
  [0, 0, 2, 0, 213618, -569925],
  [0, 1, 0, 0, -185116, 48888],
  [0, 0, 0, 2, -114332, -3149],
  [2, 0, -2, 0, 58793, 246158],
  [2, -1, -1, 0, 57066, -152138],
  [2, 0, 1, 0, 53322, -170733],
  [2, -1, 0, 0, 45758, -204586],
  [0, 1, -1, 0, -40923, -129620],
  [1, 0, 0, 0, -34720, 108743],
  [0, 1, 1, 0, -30383, 104755],
  [2, 0, 0, -2, 15327, 10321],
  [0, 0, 1, 2, -12528, 0],
  [0, 0, 1, -2, 10980, 79661],
  [4, 0, -1, 0, 10675, -34782],
  [0, 0, 3, 0, 10034, -23210],
  [4, 0, -2, 0, 8548, -21636],
  [2, 1, -1, 0, -7888, 24208],
  [2, 1, 0, 0, -6766, 30824],
  [1, 0, -1, 0, -5163, -8379],
  [1, 1, 0, 0, 4987, -16675],
  [2, -1, 1, 0, 4036, -12831],
  [2, 0, 2, 0, 3994, -10445],
  [4, 0, 0, 0, 3861, -11650],
  [2, 0, -3, 0, 3665, 14403],
  [0, 1, -2, 0, -2689, -7003],
  [2, 0, -1, 2, -2602, 0],
  [2, -1, -2, 0, 2390, 10056],
  [1, 0, 1, 0, -2348, 6322],
  [2, -2, 0, 0, 2236, -9884],
  [0, 1, 2, 0, -2120, 5751],
  [0, 2, 0, 0, -2069, 0],
  [2, -2, -1, 0, 2048, -4950],
  [2, 0, 1, -2, -1773, 4130],
  [2, 0, 0, 2, -1595, 0],
  [4, -1, -1, 0, 1215, -3958],
  [0, 0, 2, 2, -1110, 0],
  [3, 0, -1, 0, -892, 3258],
  [2, 1, 1, 0, -810, 2616],
  [4, -1, -2, 0, 759, -1897],
  [0, 2, -1, 0, -713, -2117],
  [2, 2, -1, 0, -700, 2354],
  [2, 1, -2, 0, 691, 0],
  [2, -1, 0, -2, 596, 0],
  [4, 0, 1, 0, 549, -1423],
  [0, 0, 4, 0, 537, -1117],
  [4, -1, 0, 0, 520, -1571],
  [1, 0, -2, 0, -487, -1739],
  [2, 1, 0, -2, -399, 0],
  [0, 0, 2, -2, -381, -4421],
  [1, 1, 1, 0, 351, 0],
  [3, 0, -2, 0, -340, 0],
  [4, 0, -3, 0, 330, 0],
  [2, -1, 2, 0, 327, 0],
  [0, 2, 1, 0, -323, 1165],
  [1, 1, -1, 0, 299, 0],
  [2, 0, 3, 0, 294, 0],
  [2, 0, -1, -2, 0, 8752],
];

// Table 47.B: D, M, M', F, then the sine coefficient of the latitude
// (1e-6 degree).
const List<List<int>> _tableB = [
  [0, 0, 0, 1, 5128122],
  [0, 0, 1, 1, 280602],
  [0, 0, 1, -1, 277693],
  [2, 0, 0, -1, 173237],
  [2, 0, -1, 1, 55413],
  [2, 0, -1, -1, 46271],
  [2, 0, 0, 1, 32573],
  [0, 0, 2, 1, 17198],
  [2, 0, 1, -1, 9266],
  [0, 0, 2, -1, 8822],
  [2, -1, 0, -1, 8216],
  [2, 0, -2, -1, 4324],
  [2, 0, 1, 1, 4200],
  [2, 1, 0, -1, -3359],
  [2, -1, -1, 1, 2463],
  [2, -1, 0, 1, 2211],
  [2, -1, -1, -1, 2065],
  [0, 1, -1, -1, -1870],
  [4, 0, -1, -1, 1828],
  [0, 1, 0, 1, -1794],
  [0, 0, 0, 3, -1749],
  [0, 1, -1, 1, -1565],
  [1, 0, 0, 1, -1491],
  [0, 1, 1, 1, -1475],
  [0, 1, 1, -1, -1410],
  [0, 1, 0, -1, -1344],
  [1, 0, 0, -1, -1335],
  [0, 0, 3, 1, 1107],
  [4, 0, 0, -1, 1021],
  [4, 0, -1, 1, 833],
  [0, 0, 1, -3, 777],
  [4, 0, -2, 1, 671],
  [2, 0, 0, -3, 607],
  [2, 0, 2, -1, 596],
  [2, -1, 1, -1, 491],
  [2, 0, -2, 1, -451],
  [0, 0, 3, -1, 439],
  [2, 0, 2, 1, 422],
  [2, 0, -3, -1, 421],
  [2, 1, -1, 1, -366],
  [2, 1, 0, 1, -351],
  [4, 0, 0, 1, 331],
  [2, -1, 1, 1, 315],
  [2, -2, 0, -1, 302],
  [0, 0, 1, 3, -283],
  [2, 1, 1, -1, -229],
  [1, 1, 0, -1, 223],
  [1, 1, 0, 1, 223],
  [0, 1, -2, -1, -220],
  [2, 1, -1, -1, -220],
  [1, 0, 1, 1, -185],
  [2, -1, -2, -1, 181],
  [0, 1, 2, 1, -177],
  [4, 0, -2, -1, 176],
  [4, -1, -1, -1, 166],
  [1, 0, 1, -1, -164],
  [4, 0, 1, -1, 132],
  [1, 0, -1, -1, -119],
  [4, -1, 0, -1, 115],
  [2, -2, 0, 1, 107],
];

/// The moon's geocentric place at one instant (Meeus ch. 47), referred to
/// the true equinox of date.
class MoonGeocentric {
  const MoonGeocentric({
    required this.jde,
    required this.geometricLongitudeDeg,
    required this.longitudeDeg,
    required this.latitudeDeg,
    required this.distanceKm,
    required this.rightAscensionDeg,
    required this.declinationDeg,
    required this.obliquityDeg,
    required this.nutationLongitudeDeg,
  });

  final double jde;

  /// Geometric longitude (mean equinox of date), degrees; Meeus's λ.
  final double geometricLongitudeDeg;

  /// Apparent longitude (nutation added), degrees.
  final double longitudeDeg;
  final double latitudeDeg;

  /// Centre of the Earth to the centre of the moon, km.
  final double distanceKm;

  /// Apparent geocentric right ascension and declination, degrees.
  final double rightAscensionDeg;
  final double declinationDeg;

  /// True obliquity of the ecliptic, degrees.
  final double obliquityDeg;

  /// Nutation in longitude (Δψ), degrees.
  final double nutationLongitudeDeg;

  /// Equatorial horizontal parallax, degrees.
  double get parallaxDeg => _deg(math.asin(kEarthRadiusKm / distanceKm));
}

/// The moon's geocentric place at [utc] (UT; ΔT is applied).
MoonGeocentric moonGeocentric(DateTime utc) =>
    moonGeocentricJde(julianEphemerisDay(utc));

/// The moon's geocentric place at Julian Ephemeris Day [jde] (dynamical
/// time), as Meeus's example 47.a states it.
MoonGeocentric moonGeocentricJde(double jde) {
  final t = (jde - 2451545) / 36525;
  final t2 = t * t, t3 = t2 * t, t4 = t3 * t;
  // Meeus 47.1–47.5 (degrees).
  final lp = 218.3164477 +
      481267.88123421 * t -
      0.0015786 * t2 +
      t3 / 538841 -
      t4 / 65194000;
  final d = 297.8501921 +
      445267.1114034 * t -
      0.0018819 * t2 +
      t3 / 545868 -
      t4 / 113065000;
  final m = 357.5291092 + 35999.0502909 * t - 0.0001536 * t2 + t3 / 24490000;
  final mp = 134.9633964 +
      477198.8675055 * t +
      0.0087414 * t2 +
      t3 / 69699 -
      t4 / 14712000;
  final f = 93.2720950 +
      483202.0175233 * t -
      0.0036539 * t2 -
      t3 / 3526000 +
      t4 / 863310000;
  final a1 = 119.75 + 131.849 * t;
  final a2 = 53.09 + 479264.290 * t;
  final a3 = 313.45 + 481266.484 * t;
  // 47.6: the eccentricity of the Earth's orbit scales the terms in M.
  final e = 1 - 0.002516 * t - 0.0000074 * t2;
  final dr = _rad(d % 360),
      mr = _rad(m % 360),
      mpr = _rad(mp % 360),
      fr = _rad(f % 360);
  double ef(int k) => k == 0 ? 1 : (k.abs() == 1 ? e : e * e);

  var sl = 0.0, sr = 0.0, sb = 0.0;
  for (final r in _tableA) {
    final arg = r[0] * dr + r[1] * mr + r[2] * mpr + r[3] * fr;
    final k = ef(r[1]);
    sl += r[4] * k * math.sin(arg);
    sr += r[5] * k * math.cos(arg);
  }
  for (final r in _tableB) {
    final arg = r[0] * dr + r[1] * mr + r[2] * mpr + r[3] * fr;
    sb += r[4] * ef(r[1]) * math.sin(arg);
  }
  // The additive terms (Venus, Jupiter and the flattening of the Earth).
  final lpr = _rad(lp % 360);
  sl += 3958 * math.sin(_rad(a1)) +
      1962 * math.sin(lpr - fr) +
      318 * math.sin(_rad(a2));
  sb += -2235 * math.sin(lpr) +
      382 * math.sin(_rad(a3)) +
      175 * math.sin(_rad(a1) - fr) +
      175 * math.sin(_rad(a1) + fr) +
      127 * math.sin(lpr - mpr) -
      115 * math.sin(lpr + mpr);

  final lon = (lp + sl / 1e6) % 360;
  final lat = sb / 1e6;
  final dist = 385000.56 + sr / 1000;

  // Nutation, low precision (Meeus ch. 22, 0.5" in Δψ, 0.1" in Δε).
  final om = _rad((125.04452 - 1934.136261 * t) % 360);
  final ls = _rad((280.4665 + 36000.7698 * t) % 360);
  final lm = _rad((218.3165 + 481267.8813 * t) % 360);
  final dpsi = (-17.20 * math.sin(om) -
          1.32 * math.sin(2 * ls) -
          0.23 * math.sin(2 * lm) +
          0.21 * math.sin(2 * om)) /
      3600;
  final deps = (9.20 * math.cos(om) +
          0.57 * math.cos(2 * ls) +
          0.10 * math.cos(2 * lm) -
          0.09 * math.cos(2 * om)) /
      3600;
  // 22.2: mean obliquity.
  final eps0 =
      23.43929111111111 - (46.8150 * t + 0.00059 * t2 - 0.001813 * t3) / 3600;
  final eps = eps0 + deps;
  final appLon = (lon + dpsi) % 360;
  // 13.3 and 13.4.
  final lr = _rad(appLon), br = _rad(lat), er = _rad(eps);
  final ra = _deg(math.atan2(
          math.sin(lr) * math.cos(er) - math.tan(br) * math.sin(er),
          math.cos(lr))) %
      360;
  final dec = _deg(math.asin(math.sin(br) * math.cos(er) +
      math.cos(br) * math.sin(er) * math.sin(lr)));
  return MoonGeocentric(
    jde: jde,
    geometricLongitudeDeg: lon,
    longitudeDeg: appLon,
    latitudeDeg: lat,
    distanceKm: dist,
    rightAscensionDeg: ra,
    declinationDeg: dec,
    obliquityDeg: eps,
    nutationLongitudeDeg: dpsi,
  );
}

/// Apparent sidereal time at Greenwich, degrees (Meeus 12.4, plus the
/// equation of the equinoxes).
double _gast(DateTime utc, MoonGeocentric g) {
  final jd = julianDay(utc);
  final t = (jd - 2451545) / 36525;
  final mean = 280.46061837 +
      360.98564736629 * (jd - 2451545) +
      0.000387933 * t * t -
      t * t * t / 38710000;
  return (mean + g.nutationLongitudeDeg * math.cos(_rad(g.obliquityDeg))) % 360;
}

/// The sun's apparent right ascension and declination (degrees) and its
/// distance (km) at [utc], from the NOAA solar longitude.
(double, double, double) _sunEquatorial(DateTime utc, double obliquityDeg) {
  final lam = _rad(sunLongitudeDeg(utc)), er = _rad(obliquityDeg);
  final ra =
      _deg(math.atan2(math.cos(er) * math.sin(lam), math.cos(lam))) % 360;
  final dec = _deg(math.asin(math.sin(er) * math.sin(lam)));
  // Radius vector (Meeus 25.5, low precision), AU to km.
  final t = (julianDay(utc) - 2451545) / 36525;
  final m = _rad((357.52911 + 35999.05029 * t) % 360);
  final e = 0.016708634 - 0.000042037 * t;
  final c = (1.914602 - 0.004817 * t) * math.sin(m) +
      0.019993 * math.sin(2 * m) +
      0.000289 * math.sin(3 * m);
  final v = m + _rad(c);
  final au = 1.000001018 * (1 - e * e) / (1 + e * math.cos(v));
  return (ra, dec, au * 149597870.7);
}

/// Where the moon is for an observer, and how it looks.
class MoonPosition {
  const MoonPosition({
    required this.at,
    required this.altitudeDeg,
    required this.geometricAltitudeDeg,
    required this.azimuthDeg,
    required this.distanceKm,
    required this.geocentricDistanceKm,
    required this.angularDiameterDeg,
    required this.rightAscensionDeg,
    required this.declinationDeg,
    required this.hourAngleDeg,
    required this.parallacticAngleDeg,
    required this.brightLimbAngleDeg,
    required this.phaseAngleDeg,
    required this.illumination,
    required this.waxing,
  });

  final DateTime at;

  /// Apparent topocentric altitude of the centre (parallax and
  /// refraction), degrees.
  final double altitudeDeg;

  /// Topocentric altitude without refraction (what rise and set use).
  final double geometricAltitudeDeg;

  /// Degrees clockwise from true north (90 east, 180 south).
  final double azimuthDeg;

  /// Observer to the moon's centre, km.
  final double distanceKm;

  /// Earth's centre to the moon's centre, km (what perigee and apogee
  /// refer to).
  final double geocentricDistanceKm;

  /// The disc's apparent diameter from the observer, degrees (about 0.5).
  final double angularDiameterDeg;

  /// Topocentric right ascension and declination, degrees.
  final double rightAscensionDeg;
  final double declinationDeg;

  /// Topocentric local hour angle, −180..180 (negative east of the
  /// meridian, still rising toward transit).
  final double hourAngleDeg;

  /// The parallactic angle q (Meeus 14.1): the angle at the moon between
  /// the direction to the celestial north pole and to the zenith,
  /// degrees, −180..180. Negative before transit, positive after.
  final double parallacticAngleDeg;

  /// Position angle χ of the midpoint of the bright limb (Meeus 48.5),
  /// degrees from the celestial north point of the disc toward the east,
  /// 0..360. About 270 for an evening (waxing) moon, 90 for a morning one.
  final double brightLimbAngleDeg;

  /// The phase angle i (Meeus 48.3), sun–moon–Earth, degrees: 0 full, 180
  /// new.
  final double phaseAngleDeg;

  /// Fraction of the disc lit, 0..1 (Meeus 48.1).
  final double illumination;
  final bool waxing;

  /// The bright limb's angle from the observer's zenith, χ − q, degrees
  /// (0..360), measured the way position angles are: from up, through
  /// east. Up toward the left (east) for a southern sky in the northern
  /// hemisphere.
  double get brightLimbZenithDeg =>
      (brightLimbAngleDeg - parallacticAngleDeg) % 360;

  /// The same as a drawing angle: where the lit side faces, degrees
  /// clockwise from straight up on a screen (90 = lit on the right, as an
  /// evening crescent in the northern hemisphere). What a renderer rotates
  /// a crescent by.
  double get brightLimbScreenDeg => (360 - brightLimbZenithDeg) % 360;

  /// The upper limb is above the apparent horizon (between rise and set).
  bool get isUp =>
      geometricAltitudeDeg > kMoonHorizonDeg - angularDiameterDeg / 2;

  @override
  String toString() => 'MoonPosition(alt ${altitudeDeg.toStringAsFixed(2)}°, '
      'az ${azimuthDeg.toStringAsFixed(2)}°, '
      '${distanceKm.toStringAsFixed(0)} km, '
      'limb ${brightLimbScreenDeg.toStringAsFixed(1)}° cw)';
}

/// Refraction at the horizon (34'): the upper limb is on the apparent
/// horizon when its geometric topocentric altitude is this far down.
const double kMoonHorizonDeg = -34 / 60;

/// Refraction (degrees) for a true altitude [h] (Saemundsson, Meeus 16.4,
/// standard pressure and temperature), tapering to nothing below −2°.
double _refraction(double h) {
  if (h < -2) return 0;
  final x = math.max(h, -1.0);
  final r = 1.02 / math.tan(_rad(x + 10.3 / (x + 5.11))) / 60;
  return h < -1 ? r * (h + 2) : r;
}

/// The topocentric place: (right ascension, declination, distance,
/// hour angle, altitude, azimuth).
(double, double, double, double, double, double) _topocentric(
    DateTime utc, MoonGeocentric g, double lat, double lon) {
  final phi = _rad(lat);
  // Meeus ch. 11: geocentric latitude of the observer (sea level).
  final u = math.atan(0.99664719 * math.tan(phi));
  final rs = 0.99664719 * math.sin(u), rc = math.cos(u);
  final theta = _rad((_gast(utc, g) + lon) % 360);
  final a = _rad(g.rightAscensionDeg), d = _rad(g.declinationDeg);
  final r = g.distanceKm;
  final x =
      r * math.cos(d) * math.cos(a) - kEarthRadiusKm * rc * math.cos(theta);
  final y =
      r * math.cos(d) * math.sin(a) - kEarthRadiusKm * rc * math.sin(theta);
  final z = r * math.sin(d) - kEarthRadiusKm * rs;
  final dist = math.sqrt(x * x + y * y + z * z);
  final ra = math.atan2(y, x);
  final dec = math.asin(z / dist);
  final h = theta - ra;
  // Meeus 13.5 and 13.6, azimuth turned to count from north.
  final alt = math.asin(math.sin(phi) * math.sin(dec) +
      math.cos(phi) * math.cos(dec) * math.cos(h));
  final az = math.atan2(
      -math.cos(dec) * math.sin(h),
      math.sin(dec) * math.cos(phi) -
          math.cos(dec) * math.sin(phi) * math.cos(h));
  return (
    _deg(ra) % 360,
    _deg(dec),
    dist,
    _wrap180(_deg(h)),
    _deg(alt),
    _deg(az) % 360,
  );
}

/// The moon at [utc] from latitude [lat] and longitude [lon] (degrees,
/// north and east positive): topocentric altitude (with refraction) and
/// azimuth, distance, size, phase and the tilt of its bright limb.
MoonPosition moonPosition(DateTime utc, double lat, double lon) {
  final u = utc.toUtc();
  final g = moonGeocentric(u);
  final (ra, dec, dist, ha, alt, az) = _topocentric(u, g, lat, lon);
  // Meeus 14.1, the parallactic angle at the topocentric place.
  final q = _deg(math.atan2(
      math.sin(_rad(ha)),
      math.tan(_rad(lat)) * math.cos(_rad(dec)) -
          math.sin(_rad(dec)) * math.cos(_rad(ha))));
  // Meeus 48.5 (geocentric moon, apparent sun).
  final (ra0, dec0, rSun) = _sunEquatorial(u, g.obliquityDeg);
  final a = _rad(g.rightAscensionDeg), d = _rad(g.declinationDeg);
  final a0 = _rad(ra0), d0 = _rad(dec0);
  final chi = _deg(math.atan2(
          math.cos(d0) * math.sin(a0 - a),
          math.sin(d0) * math.cos(d) -
              math.cos(d0) * math.sin(d) * math.cos(a0 - a))) %
      360;
  // 48.2 and 48.3: elongation and phase angle; 48.1 the lit fraction.
  final cpsi = (math.sin(d0) * math.sin(d) +
          math.cos(d0) * math.cos(d) * math.cos(a0 - a))
      .clamp(-1.0, 1.0);
  final psi = math.acos(cpsi);
  final i = math.atan2(rSun * math.sin(psi), g.distanceKm - rSun * cpsi);
  final waxing = (g.longitudeDeg - sunLongitudeDeg(u)) % 360 < 180;
  return MoonPosition(
    at: u,
    altitudeDeg: alt + _refraction(alt),
    geometricAltitudeDeg: alt,
    azimuthDeg: az,
    distanceKm: dist,
    geocentricDistanceKm: g.distanceKm,
    angularDiameterDeg: 2 * _deg(math.asin(kMoonRadiusKm / dist)),
    rightAscensionDeg: ra,
    declinationDeg: dec,
    hourAngleDeg: ha,
    parallacticAngleDeg: q,
    brightLimbAngleDeg: chi,
    phaseAngleDeg: _deg(i),
    illumination: ((1 + math.cos(i)) / 2).clamp(0.0, 1.0),
    waxing: waxing,
  );
}

/// The rise/set function: the upper limb's height over the apparent
/// horizon (degrees; positive while the moon is up), and the hour angle.
(double, double) _limb(DateTime t, double lat, double lon) {
  final g = moonGeocentric(t);
  final (_, _, dist, ha, alt, _) = _topocentric(t, g, lat, lon);
  final sd = _deg(math.asin(kMoonRadiusKm / dist));
  return (alt + sd - kMoonHorizonDeg, ha);
}

DateTime _mid(DateTime a, DateTime b) => DateTime.fromMicrosecondsSinceEpoch(
    a.microsecondsSinceEpoch +
        (b.microsecondsSinceEpoch - a.microsecondsSinceEpoch) ~/ 2,
    isUtc: true);

/// Bisects [f] between [a] (f < 0) and [b] (f >= 0) to a second.
DateTime _bisect(double Function(DateTime) f, DateTime a, DateTime b) {
  var lo = a, hi = b;
  while (hi.difference(lo).inMilliseconds > 1000) {
    final m = _mid(lo, hi);
    if (f(m) < 0) {
      lo = m;
    } else {
      hi = m;
    }
  }
  return _mid(lo, hi);
}

/// Sampling step for the rise/set/transit search. The moon cannot rise
/// and set within 20 minutes except at a grazing high-latitude horizon.
const Duration _step = Duration(minutes: 20);

/// The moon over one day at a place: rise, set and upper transit. Unlike
/// the sun's day, a moonrise or moonset can be missing (it comes about 50
/// minutes later each day, so about once a month it slips past midnight),
/// and at high latitudes the moon can stay up or down all day.
class MoonDay {
  MoonDay._({
    required this.lat,
    required this.lon,
    required this.start,
    required this.end,
    required this.rise,
    required this.set,
    required this.transit,
    required this.transitAltitudeDeg,
    required this.upAtStart,
    required this.everUp,
    required this.everDown,
  });

  /// The day holding [instant]: local midnight to midnight, local being
  /// [utcOffset] from UTC (the zone's offset, as an almanac for a town
  /// would use); without one, local mean solar time (longitude / 15 h),
  /// within an hour of the civil day almost everywhere.
  factory MoonDay.around(DateTime instant, double lat, double lon,
      {Duration? utcOffset}) {
    final off = utcOffset ?? Duration(microseconds: (lon / 15 * 3.6e9).round());
    final local = instant.toUtc().add(off);
    final start =
        DateTime.utc(local.year, local.month, local.day).subtract(off);
    return MoonDay.from(start, lat, lon);
  }

  /// The [length] (24 h) from [start].
  factory MoonDay.from(DateTime start, double lat, double lon,
      {Duration length = const Duration(hours: 24)}) {
    final s = start.toUtc(), e = s.add(length);
    double limb(DateTime t) => _limb(t, lat, lon).$1;
    double ha(DateTime t) => _limb(t, lat, lon).$2;
    DateTime? rise, set, transit;
    var t0 = s;
    var (f0, h0) = _limb(t0, lat, lon);
    final up0 = f0 >= 0;
    var everUp = up0, everDown = !up0;
    while (t0.isBefore(e)) {
      var t1 = t0.add(_step);
      if (t1.isAfter(e)) t1 = e;
      final (f1, h1) = _limb(t1, lat, lon);
      if (f1 >= 0) everUp = true;
      if (f1 < 0) everDown = true;
      if (rise == null && f0 < 0 && f1 >= 0) rise = _bisect(limb, t0, t1);
      if (set == null && f0 >= 0 && f1 < 0) {
        set = _bisect((t) => -limb(t), t0, t1);
      }
      // Upper transit: the hour angle through 0 (not the ±180 wrap).
      if (transit == null && h0 < 0 && h1 >= 0 && h1 - h0 < 90) {
        transit = _bisect(ha, t0, t1);
      }
      t0 = t1;
      f0 = f1;
      h0 = h1;
    }
    return MoonDay._(
      lat: lat,
      lon: lon,
      start: s,
      end: e,
      rise: rise,
      set: set,
      transit: transit,
      transitAltitudeDeg:
          transit == null ? null : moonPosition(transit, lat, lon).altitudeDeg,
      upAtStart: up0,
      everUp: everUp,
      everDown: everDown,
    );
  }

  final double lat, lon;

  /// The day's bounds (UTC).
  final DateTime start, end;

  /// The first moonrise and moonset in the day; either can be null.
  final DateTime? rise;
  final DateTime? set;

  /// Upper transit (the moon due south, or north, and highest); null on
  /// the day each month it slips past midnight.
  final DateTime? transit;
  final double? transitAltitudeDeg;

  /// Whether the moon was up as the day began.
  final bool upAtStart;
  final bool everUp, everDown;

  /// Up the whole day (circumpolar for now).
  bool get alwaysUp => !everDown;

  /// Down the whole day.
  bool get alwaysDown => !everUp;

  /// Apparent altitude at [t] (for drawing the moon's path).
  double altitudeAt(DateTime t) => moonPosition(t, lat, lon).altitudeDeg;

  @override
  String toString() => 'MoonDay($start: rise $rise, set $set, transit $transit'
      '${alwaysUp ? ', always up' : ''}${alwaysDown ? ', always down' : ''})';
}

/// The first moonrise after [after], looking [within] ahead (null if none:
/// the moon stays up or down that long at high latitudes).
DateTime? nextMoonrise(DateTime after, double lat, double lon,
        {Duration within = const Duration(days: 3)}) =>
    _nextCrossing(after, lat, lon, within, rising: true);

/// The first moonset after [after], looking [within] ahead.
DateTime? nextMoonset(DateTime after, double lat, double lon,
        {Duration within = const Duration(days: 3)}) =>
    _nextCrossing(after, lat, lon, within, rising: false);

DateTime? _nextCrossing(DateTime after, double lat, double lon, Duration within,
    {required bool rising}) {
  final s = after.toUtc(), e = s.add(within);
  double f(DateTime t) =>
      rising ? _limb(t, lat, lon).$1 : -_limb(t, lat, lon).$1;
  var t0 = s;
  var f0 = f(t0);
  while (t0.isBefore(e)) {
    final t1 = t0.add(_step);
    final f1 = f(t1);
    if (f0 < 0 && f1 >= 0) {
      final x = _bisect(f, t0, t1);
      if (x.isAfter(s)) return x;
    }
    t0 = t1;
    f0 = f1;
  }
  return null;
}

/// New or full.
enum SyzygyKind {
  newMoon('New moon'),
  fullMoon('Full moon');

  const SyzygyKind(this.label);
  final String label;
}

/// A supermoon: the new or full moon falls within 90 % of the way from
/// apogee to perigee in its orbit (Richard Nolle's 1979 definition, the
/// one NASA and most almanacs quote): (apogee − d) / (apogee − perigee) ≥
/// 0.9, with d the Earth–moon distance at the syzygy and the perigee and
/// apogee the ones nearest it in time. A micromoon is the mirror case,
/// ≤ 0.1 (within 90 % of the way to apogee).
const double kSupermoonFraction = .9;

/// A new or full moon, with its distance against the orbit it sits in.
class Syzygy {
  const Syzygy({
    required this.kind,
    required this.at,
    required this.distanceKm,
    required this.perigeeAt,
    required this.perigeeKm,
    required this.apogeeAt,
    required this.apogeeKm,
  });

  final SyzygyKind kind;

  /// The instant (UTC): the moon's apparent longitude equal to the sun's
  /// (new) or opposite it (full).
  final DateTime at;

  /// Earth's centre to the moon's at [at], km.
  final double distanceKm;

  /// The nearest perigee and apogee in time (geocentric, km).
  final DateTime perigeeAt;
  final double perigeeKm;
  final DateTime apogeeAt;
  final double apogeeKm;

  /// Where [distanceKm] sits between apogee (0) and perigee (1).
  double get perigeeFraction =>
      ((apogeeKm - distanceKm) / (apogeeKm - perigeeKm)).clamp(0.0, 1.0);

  /// See [kSupermoonFraction].
  bool get isSupermoon => perigeeFraction >= kSupermoonFraction;
  bool get isMicromoon => perigeeFraction <= 1 - kSupermoonFraction;

  bool get isFull => kind == SyzygyKind.fullMoon;

  @override
  String toString() => 'Syzygy(${kind.label} $at, '
      '${distanceKm.toStringAsFixed(0)} km, '
      'perigee ${perigeeKm.toStringAsFixed(0)} km $perigeeAt, '
      'apogee ${apogeeKm.toStringAsFixed(0)} km $apogeeAt'
      '${isSupermoon ? ', supermoon' : ''}${isMicromoon ? ', micromoon' : ''})';
}

/// The next full moon after [after].
Syzygy nextFullMoon(DateTime after) => _nextSyzygy(after, SyzygyKind.fullMoon);

/// The next new moon after [after].
Syzygy nextNewMoon(DateTime after) => _nextSyzygy(after, SyzygyKind.newMoon);

/// The moon's elongation in apparent longitude from the sun, degrees
/// 0..360 (0 new, 180 full).
double _elongation(DateTime t) =>
    (moonGeocentric(t).longitudeDeg - sunLongitudeDeg(t)) % 360;

Syzygy _nextSyzygy(DateTime after, SyzygyKind kind) {
  final s = after.toUtc();
  final target = kind == SyzygyKind.fullMoon ? 180.0 : 0.0;
  // Mean relative motion of the moon from the sun, degrees a day.
  const rate = 360 / kSynodicMonthDays;
  final ahead = (target - _elongation(s)) % 360;
  var t = s.add(Duration(microseconds: (ahead / rate * 8.64e10).round()));
  for (var i = 0; i < 8; i++) {
    final err = _wrap180(_elongation(t) - target);
    final dt = Duration(microseconds: (-err / rate * 8.64e10).round());
    t = t.add(dt);
    if (dt.inMilliseconds.abs() < 500) break;
  }
  if (!t.isAfter(s)) {
    return _nextSyzygy(s.add(const Duration(days: 2)), kind);
  }
  return _withApsides(kind, t);
}

/// Finds the perigee and apogee nearest [at] in time.
Syzygy _withApsides(SyzygyKind kind, DateTime at) {
  double dist(DateTime t) => moonGeocentric(t).distanceKm;
  // Six-hourly samples over 32 days either side's worth of an orbit.
  const step = Duration(hours: 6);
  final from = at.subtract(const Duration(days: 16));
  final ts = [for (var i = 0; i <= 128; i++) from.add(step * i)];
  final ds = [for (final t in ts) dist(t)];
  DateTime? pAt, aAt;
  for (var i = 1; i < ds.length - 1; i++) {
    final t = ts[i];
    if (ds[i] <= ds[i - 1] && ds[i] < ds[i + 1]) {
      if (pAt == null || t.difference(at).abs() < pAt.difference(at).abs()) {
        pAt = t;
      }
    }
    if (ds[i] >= ds[i - 1] && ds[i] > ds[i + 1]) {
      if (aAt == null || t.difference(at).abs() < aAt.difference(at).abs()) {
        aAt = t;
      }
    }
  }
  final (pt, pd) = _golden(dist, pAt!.subtract(step), pAt.add(step), min: true);
  final (at2, ad) =
      _golden(dist, aAt!.subtract(step), aAt.add(step), min: false);
  return Syzygy(
    kind: kind,
    at: at,
    distanceKm: dist(at),
    perigeeAt: pt,
    perigeeKm: pd,
    apogeeAt: at2,
    apogeeKm: ad,
  );
}

/// Golden-section search for the extreme of [f] in [a, b], to a minute.
(DateTime, double) _golden(double Function(DateTime) f, DateTime a, DateTime b,
    {required bool min}) {
  const g = 0.6180339887498949;
  double sgn(double v) => min ? v : -v;
  var lo = a.microsecondsSinceEpoch.toDouble(),
      hi = b.microsecondsSinceEpoch.toDouble();
  DateTime at(double us) =>
      DateTime.fromMicrosecondsSinceEpoch(us.round(), isUtc: true);
  var x1 = hi - g * (hi - lo), x2 = lo + g * (hi - lo);
  var f1 = sgn(f(at(x1))), f2 = sgn(f(at(x2)));
  while (hi - lo > 6e7) {
    if (f1 < f2) {
      hi = x2;
      x2 = x1;
      f2 = f1;
      x1 = hi - g * (hi - lo);
      f1 = sgn(f(at(x1)));
    } else {
      lo = x1;
      x1 = x2;
      f1 = f2;
      x2 = lo + g * (hi - lo);
      f2 = sgn(f(at(x2)));
    }
  }
  final t = at((lo + hi) / 2);
  return (t, f(t));
}
