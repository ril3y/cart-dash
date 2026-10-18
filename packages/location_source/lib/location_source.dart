/// GPS position for Cart Dash: [LocationSource] and [SimLocationSource]
/// (a made-up loop for the Mac), plus the small geodesy helpers both the
/// simulator and the Map app use. Pure Dart, no vehicle_bus import:
/// `cart_core` mirrors a source onto the bus as `gps.*`.
library;

export 'src/geo.dart';
export 'src/location_source.dart';
export 'src/no_location_source.dart';
export 'src/sim_location_source.dart';
