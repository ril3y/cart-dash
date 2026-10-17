import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:location_source/location_source.dart';

/// The head unit's own GPS receiver (QF001, Android 10): Android's
/// LocationManager GPS_PROVIDER through geolocator with
/// `forceLocationManager` (no Google Play services needed), one fix a
/// second. Needs ACCESS_FINE_LOCATION (in the manifest; asked for at first
/// start) and location turned on.
///
/// Unverified until M1 on the real unit. Fixes go to cart_core only;
/// nothing is logged.
class AndroidLocationSource implements LocationSource {
  final _fixes = StreamController<LocationFix?>.broadcast(sync: true);
  StreamSubscription<Position>? _sub;
  LocationFix? _current;
  bool _stopped = false;

  @override
  Stream<LocationFix?> get fixes => _fixes.stream;
  @override
  LocationFix? get current => _current;
  @override
  String get source => 'gps.android';
  @override
  bool get simulated => false;

  @override
  void start() => unawaited(_start());

  Future<void> _start() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (_stopped) return;
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        debugPrint('gps: location permission denied');
        _emit(null);
        return;
      }
      _sub = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
          forceLocationManager: true,
          intervalDuration: const Duration(seconds: 1),
        ),
      ).listen(
        (p) => _emit(LocationFix(
          lat: p.latitude,
          lon: p.longitude,
          // Android reports 0 heading/speed when it has none.
          headingDeg: p.speed > 0.5 && p.heading >= 0 ? p.heading : null,
          speedMps: p.speed >= 0 ? p.speed : null,
          accuracyM: p.accuracy > 0 ? p.accuracy : null,
          altitudeM: p.altitude,
          at: p.timestamp,
        )),
        // Location turned off, service gone: no fix (the stream may resume).
        onError: (Object e) {
          debugPrint('gps: ${e.runtimeType}');
          _emit(null);
        },
      );
    } on Object catch (e) {
      debugPrint('gps: unavailable (${e.runtimeType})');
      _emit(null);
    }
  }

  void _emit(LocationFix? f) {
    if (_fixes.isClosed) return;
    _current = f;
    _fixes.add(f);
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    await _sub?.cancel();
    await _fixes.close();
  }
}
