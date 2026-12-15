/// One position from the receiver.
class LocationFix {
  const LocationFix({
    required this.lat,
    required this.lon,
    required this.at,
    this.headingDeg,
    this.speedMps,
    this.accuracyM,
    this.altitudeM,
    this.ageAtReceipt,
  });

  /// WGS84 degrees.
  final double lat;
  final double lon;

  /// Course over ground, degrees clockwise from north; null when unknown
  /// (most receivers report none while standing still).
  final double? headingDeg;
  final double? speedMps;

  /// Horizontal accuracy (68 %), metres.
  final double? accuracyM;
  final double? altitudeM;

  /// When the receiver took the fix.
  final DateTime at;

  /// Elapsed time since observation when delivered, if measured by the source.
  /// Independent of changes to the wall clock.
  final Duration? ageAtReceipt;

  @override
  String toString() => 'LocationFix(±${accuracyM?.toStringAsFixed(0)} m)';
}

/// Where the GPS position comes from.
///
/// - Mac / tests: [SimLocationSource].
/// - Head unit: the app's `AndroidLocationSource` (the QF001's own GPS
///   receiver through Android's LocationManager GPS_PROVIDER; needs
///   ACCESS_FINE_LOCATION).
///
/// Privacy: a source only hands fixes to `cart_core`; nothing here logs or
/// sends a position anywhere.
abstract interface class LocationSource {
  /// New fixes; `null` means the receiver lost its fix.
  Stream<LocationFix?> get fixes;

  /// The newest fix, null before the first one or after a loss.
  LocationFix? get current;

  /// Bus source id, e.g. `gps.sim`, `gps.android`.
  String get source;

  /// True for simulated positions (stamped `sim` on the bus).
  bool get simulated;

  void start();
  Future<void> stop();
}
