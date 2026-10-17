import 'dart:async';

import 'geo.dart';
import 'location_source.dart';

/// Centre of the demo loop: a made-up spot with no meaning (not anyone's
/// home); the route is drawn around it in metres.
const double kSimCentreLat = 33.3960;
const double kSimCentreLon = -84.5960;

/// The demo loop as (east, north) metres from the centre: a winding,
/// golf-path-like closed route of about 1.1 km, driven clockwise.
const List<(double, double)> kSimLoopM = [
  (0, 0),
  (-40, 40),
  (-60, 120),
  (-40, 220),
  (20, 290),
  (90, 330),
  (200, 320),
  (280, 260),
  (300, 160),
  (260, 60),
  (180, 10),
];

/// The demo loop in degrees (closed: the last point joins the first).
List<(double, double)> simLoop(
        {double lat = kSimCentreLat, double lon = kSimCentreLon}) =>
    [for (final (e, n) in kSimLoopM) offsetM(lat, lon, e, n)];

/// Plays a closed route at a speed taken from [speedMph] (cart_core wires
/// it to `drive.speed_mph`, so the map and the speedometer agree; reverse
/// counts as forward along the loop). One fix every [interval].
///
/// [hasFix] = false drops the fix (no-GPS demos and tests).
class SimLocationSource implements LocationSource {
  SimLocationSource({
    List<(double, double)>? route,
    double Function()? speedMph,
    this.interval = const Duration(milliseconds: 500),
    this.accuracyM = 4,
    DateTime Function()? clock,
  })  : route = route ?? simLoop(),
        _speedMph = speedMph ?? (() => 12),
        _now = clock ?? DateTime.now {
    if (this.route.length < 2) {
      throw ArgumentError.value(route, 'route', 'needs two points or more');
    }
    for (var i = 0; i < this.route.length; i++) {
      final (a, b) = this.route[i];
      final (c, d) = this.route[(i + 1) % this.route.length];
      _segM.add(distanceM(a, b, c, d));
    }
  }

  /// Closed: the last point joins the first.
  final List<(double, double)> route;
  final Duration interval;
  final double accuracyM;
  final double Function() _speedMph;
  final DateTime Function() _now;
  final List<double> _segM = [];
  final _fixes = StreamController<LocationFix?>.broadcast(sync: true);
  Timer? _timer;
  bool _hasFix = true;
  LocationFix? _current;

  /// Distance along the loop from its first point, metres.
  double _along = 0;
  int _seg = 0;

  double get loopLengthM => _segM.fold(0.0, (a, b) => a + b);

  @override
  Stream<LocationFix?> get fixes => _fixes.stream;
  @override
  LocationFix? get current => _current;
  @override
  String get source => 'gps.sim';
  @override
  bool get simulated => true;

  bool get hasFix => _hasFix;
  set hasFix(bool on) {
    if (on == _hasFix) return;
    _hasFix = on;
    if (!on) {
      _current = null;
      if (!_fixes.isClosed) _fixes.add(null);
    } else {
      tick(Duration.zero);
    }
  }

  @override
  void start() {
    if (_timer != null) return;
    tick(Duration.zero);
    _timer = Timer.periodic(interval, (_) => tick(interval));
  }

  /// Advances [dt] at the current speed and emits a fix (none while
  /// [hasFix] is false). Public for tests.
  void tick(Duration dt) {
    final mps = _speedMph().abs() * kMpsPerMph;
    if (_hasFix) {
      _along += mps * dt.inMicroseconds / 1e6;
    }
    // Walk the segments; the loop wraps.
    while (_along >= _segM[_seg]) {
      _along -= _segM[_seg];
      _seg = (_seg + 1) % _segM.length;
    }
    if (!_hasFix || _fixes.isClosed) return;
    final (lat1, lon1) = route[_seg];
    final (lat2, lon2) = route[(_seg + 1) % route.length];
    final f = _segM[_seg] == 0 ? 0.0 : _along / _segM[_seg];
    final fix = LocationFix(
      lat: lat1 + (lat2 - lat1) * f,
      lon: lon1 + (lon2 - lon1) * f,
      headingDeg: bearingDeg(lat1, lon1, lat2, lon2),
      speedMps: mps,
      accuracyM: accuracyM,
      altitudeM: 290,
      at: _now(),
    );
    _current = fix;
    _fixes.add(fix);
  }

  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _fixes.close();
  }
}
