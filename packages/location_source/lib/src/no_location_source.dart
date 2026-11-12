import 'dart:async';

import 'location_source.dart';

/// A device with no GPS receiver (the Mac on real cart data): never a fix,
/// so the bus says `gps.fix = false` and the Map app shows "No GPS".
class NoLocationSource implements LocationSource {
  NoLocationSource({this.source = 'gps.none'});

  // Never emits and never ends: a source with no receiver has nothing to
  // close, and callers do not expect `fixes` to complete.
  // ignore: close_sinks
  final _fixes = StreamController<LocationFix?>.broadcast();

  @override
  Stream<LocationFix?> get fixes => _fixes.stream;
  @override
  LocationFix? get current => null;
  @override
  final String source;
  @override
  bool get simulated => false;
  @override
  void start() {}
  @override
  Future<void> stop() async {}
}
