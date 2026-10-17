import 'dart:math' as math;

/// Mean Earth radius (m), as in haversine.
const double kEarthRadiusM = 6371008.8;

const double kMpsPerMph = 0.44704;

double _rad(double d) => d * math.pi / 180;
double _deg(double r) => r * 180 / math.pi;

/// Great-circle distance in metres.
double distanceM(double lat1, double lon1, double lat2, double lon2) {
  final p1 = _rad(lat1), p2 = _rad(lat2);
  final dp = p2 - p1, dl = _rad(lon2 - lon1);
  final a = math.pow(math.sin(dp / 2), 2) +
      math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
  return 2 * kEarthRadiusM * math.asin(math.min(1, math.sqrt(a)));
}

/// Initial bearing from point 1 to point 2, degrees clockwise from north
/// in `[0, 360)`.
double bearingDeg(double lat1, double lon1, double lat2, double lon2) {
  final p1 = _rad(lat1), p2 = _rad(lat2), dl = _rad(lon2 - lon1);
  final y = math.sin(dl) * math.cos(p2);
  final x =
      math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
  return (_deg(math.atan2(y, x)) + 360) % 360;
}

/// The point [eastM] / [northM] metres from ([lat], [lon]) (flat-earth;
/// fine for the few hundred metres of a demo route).
(double, double) offsetM(double lat, double lon, double eastM, double northM) {
  final dLat = _deg(northM / kEarthRadiusM);
  final dLon = _deg(eastM / (kEarthRadiusM * math.cos(_rad(lat))));
  return (lat + dLat, lon + dLon);
}
