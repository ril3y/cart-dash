import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:location_source/location_source.dart' show distanceM;

import '../bus_model.dart';

/// The breadcrumb trail of this drive, from fresh `gps.lat`/`gps.lon`.
///
/// In memory only: never written to disk, never logged, never sent.
/// A point is kept once the cart has moved [minStepM]; a gap of
/// [newDriveAfter] without a fix starts a new trail. Over [maxPoints] the
/// trail is simplified (Douglas-Peucker, tolerance doubling from 1 m) down
/// to three quarters of the cap, so a long drive keeps its shape.
class LocationTrail extends ChangeNotifier {
  LocationTrail({
    this.maxPoints = 2000,
    this.minStepM = 3,
    this.newDriveAfter = const Duration(minutes: 30),
  });

  final int maxPoints;
  final double minStepM;
  final Duration newDriveAfter;

  final List<LatLng> _points = [];
  DateTime? _lastAt;
  BusModel? _bus;
  Signal? _seenLat, _seenLon;

  List<LatLng> get points => List.unmodifiable(_points);

  /// Follows [bus] (the controller re-attaches after a source switch; the
  /// trail carries over).
  void attach(BusModel bus) {
    _bus?.removeListener(_onBus);
    _bus = bus..addListener(_onBus);
    _onBus();
  }

  void _onBus() {
    final bus = _bus!;
    final lat = bus[Keys.gpsLat], lon = bus[Keys.gpsLon];
    if (lat == null || lon == null) return;
    if (identical(lat, _seenLat) && identical(lon, _seenLon)) return;
    _seenLat = lat;
    _seenLon = lon;
    if (lat.isStale || lon.isStale || bus.flag(Keys.gpsFix) != true) return;
    final a = lat.asDouble, b = lon.asDouble;
    if (a == null || b == null) return;
    add(a, b,
        lat.timestamp.isAfter(lon.timestamp) ? lat.timestamp : lon.timestamp);
  }

  void add(double lat, double lon, DateTime at) {
    final last = _lastAt;
    _lastAt = at;
    if (last != null && at.difference(last) > newDriveAfter) _points.clear();
    if (_points.isNotEmpty) {
      final p = _points.last;
      if (distanceM(p.latitude, p.longitude, lat, lon) < minStepM) return;
    }
    _points.add(LatLng(lat, lon));
    if (_points.length > maxPoints) {
      final target = maxPoints * 3 ~/ 4;
      var tol = 1.0;
      var out = _points;
      while (out.length > target) {
        out = simplify(_points, tol);
        tol *= 2;
      }
      _points
        ..clear()
        ..addAll(out);
    }
    notifyListeners();
  }

  void clear() {
    _points.clear();
    _lastAt = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _bus?.removeListener(_onBus);
    super.dispose();
  }
}

/// Douglas-Peucker over [points] with [toleranceM] metres (flat-earth
/// projection around the first point: fine for a cart's range). Keeps the
/// first and last point.
List<LatLng> simplify(List<LatLng> points, double toleranceM) {
  if (points.length < 3) return List.of(points);
  final lat0 = points.first.latitude * math.pi / 180;
  const r = 6371008.8, rad = math.pi / 180;
  final xy = [
    for (final p in points)
      (p.longitude * rad * r * math.cos(lat0), p.latitude * rad * r)
  ];
  final keep = List<bool>.filled(points.length, false)
    ..[0] = true
    ..[points.length - 1] = true;
  final stack = [(0, points.length - 1)];
  while (stack.isNotEmpty) {
    final (a, b) = stack.removeLast();
    final (ax, ay) = xy[a];
    final (bx, by) = xy[b];
    final dx = bx - ax, dy = by - ay;
    final len = math.sqrt(dx * dx + dy * dy);
    var worst = -1.0;
    var at = -1;
    for (var i = a + 1; i < b; i++) {
      final (px, py) = xy[i];
      final d = len == 0
          ? math.sqrt((px - ax) * (px - ax) + (py - ay) * (py - ay))
          : ((px - ax) * dy - (py - ay) * dx).abs() / len;
      if (d > worst) {
        worst = d;
        at = i;
      }
    }
    if (at >= 0 && worst > toleranceM) {
      keep[at] = true;
      stack
        ..add((a, at))
        ..add((at, b));
    }
  }
  return [
    for (var i = 0; i < points.length; i++)
      if (keep[i]) points[i]
  ];
}
