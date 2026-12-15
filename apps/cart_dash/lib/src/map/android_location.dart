import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:location_source/location_source.dart';

/// The head unit's own GPS receiver through Android's LocationManager
/// (GPS_PROVIDER, one fix a second; no Google Play services), read by
/// LocationChannel.kt over `cartdash/location`. Standard Android, so it works
/// on any Android head unit. geolocator is only used to ask for
/// ACCESS_FINE_LOCATION at first start.
///
/// Why not geolocator's position stream: on the K706 its location service
/// kept dropping the request (Android showed it active for 6 of 62 minutes
/// while the receiver had an 11-satellite fix), so the map said "No GPS".
///
/// Fixes go to cart_core only; nothing is logged.
class AndroidLocationSource implements LocationSource {
  AndroidLocationSource({EventChannel? channel, this.rerequestAfter})
      : _channel = channel ?? const EventChannel('cartdash/location');

  final EventChannel _channel;

  /// Make the GPS request again when no fix has come for this long, and
  /// whenever the app comes back to the front; null = one plain request.
  /// A head-unit setting: the K706's location service drops app requests
  /// (docs/head-units/k706.md, "GPS"), so its unit sets 10 s.
  final Duration? rerequestAfter;
  final _fixes = StreamController<LocationFix?>.broadcast(sync: true);
  StreamSubscription<Object?>? _sub;
  LocationFix? _current;
  bool _stopped = false;

  /// Satellites used in the last fix and visible, from GnssStatus (null
  /// until the receiver reports).
  final ValueNotifier<({int used, int visible})?> satellites =
      ValueNotifier(null);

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
    // Listen straight away: LocationChannel checks the permission itself.
    // geolocator is only asked for the permission when that check fails
    // (its own permission call never returned on the K706).
    _listen();
  }

  void _listen() {
    if (_stopped) return;
    final every = rerequestAfter;
    _sub = _channel
        .receiveBroadcastStream(
            every == null ? null : {'rerequestAfterMs': every.inMilliseconds})
        .listen(_onEvent, onError: (Object e) {
      debugPrint('gps: ${e.runtimeType}');
      _emit(null);
    });
  }

  bool _asked = false;

  Future<void> _askPermissionAndRetry() async {
    if (_asked || _stopped) return;
    _asked = true;
    try {
      final perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.whileInUse ||
          perm == LocationPermission.always) {
        await _sub?.cancel();
        _listen();
      }
    } on Object catch (e) {
      debugPrint('gps: permission request failed (${e.runtimeType})');
    }
  }

  void _onEvent(Object? e) {
    if (e is! Map) return;
    switch (e['type']) {
      case 'fix':
        final speed = (e['speed'] as num?)?.toDouble();
        final bearing = (e['bearing'] as num?)?.toDouble();
        final accuracy = (e['accuracy'] as num?)?.toDouble();
        final ageMs = (e['ageMs'] as num?)?.toInt();
        _emit(LocationFix(
          lat: (e['lat'] as num).toDouble(),
          lon: (e['lon'] as num).toDouble(),
          // Android reports a heading only while moving; ignore it at a crawl.
          headingDeg:
              speed != null && speed > 0.5 && bearing != null ? bearing : null,
          speedMps: speed,
          accuracyM: accuracy != null && accuracy > 0 ? accuracy : null,
          altitudeM: (e['altitude'] as num?)?.toDouble(),
          ageAtReceipt: ageMs == null ? null : Duration(milliseconds: ageMs),
          at: DateTime.fromMillisecondsSinceEpoch((e['time'] as num).toInt()),
        ));
      case 'sats':
        satellites.value = (
          used: (e['used'] as num).toInt(),
          visible: (e['visible'] as num).toInt(),
        );
      case 'lost':
        _emit(null);
      case 'error':
        debugPrint('gps: ${e['message']}');
        _emit(null);
        if (e['message'] == 'location permission denied') {
          unawaited(_askPermissionAndRetry());
        }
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
    satellites.dispose();
  }
}
