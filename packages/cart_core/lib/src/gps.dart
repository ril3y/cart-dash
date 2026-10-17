import 'dart:async';

import 'package:location_source/location_source.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// Mirrors a [LocationSource] onto `gps.*`.
///
/// - Every fix: `gps.lat`, `gps.lon`, `gps.heading_deg`, `gps.speed_mph`,
///   `gps.accuracy_m` (these age out after 5 s, so a dead receiver greys
///   the last known position instead of freezing it).
/// - `gps.fix` only when it changes (false at start), so its timestamp says
///   since when the fix has been there or gone. No fix for [lostAfter], or
///   a `null` from the source, is a loss.
///
/// Privacy: positions go to the bus only; nothing is logged or stored here.
class GpsBusSource {
  GpsBusSource(this.input, this._writer,
      {DateTime Function()? clock, this.lostAfter = const Duration(seconds: 5)})
      : _now = clock ?? DateTime.now;

  final LocationSource input;
  final Duration lostAfter;
  final BusWriter _writer;
  final DateTime Function() _now;
  StreamSubscription<LocationFix?>? _sub;
  Timer? _watchdog;
  bool? _fix;

  SignalQuality get _quality =>
      input.simulated ? SignalQuality.sim : SignalQuality.live;

  void start() {
    if (_sub != null) return;
    _setFix(false);
    _sub = input.fixes.listen(_onFix);
    input.start();
  }

  void _put(String key, Object? value) => _writer.put(key, value,
      quality: _quality, source: input.source, at: _now());

  void _setFix(bool on) {
    if (_fix == on) return;
    _fix = on;
    _put(Keys.gpsFix, on);
  }

  void _onFix(LocationFix? f) {
    _watchdog?.cancel();
    if (f == null) {
      _setFix(false);
      return;
    }
    _put(Keys.gpsLat, f.lat);
    _put(Keys.gpsLon, f.lon);
    _put(Keys.gpsHeadingDeg, f.headingDeg);
    _put(
        Keys.gpsSpeedMph, f.speedMps == null ? null : f.speedMps! / kMpsPerMph);
    _put(Keys.gpsAccuracyM, f.accuracyM);
    _setFix(true);
    _watchdog = Timer(lostAfter, () => _setFix(false));
  }

  Future<void> stop() async {
    _watchdog?.cancel();
    await _sub?.cancel();
    _sub = null;
    await input.stop();
  }
}
