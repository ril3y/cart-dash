import 'dart:async';

import 'package:vehicle_bus/vehicle_bus.dart';

/// "Moving" for the relay box's driving lockouts and the Messages
/// keyboard (docs/specs/relay-box-and-mesh-integration.md §8): above
/// [aboveMph] for at least [forAtLeast] on `drive.speed_mph`, falling back
/// to `gps.speed_mph`. With neither fresh, the cart counts as **moving**
/// (fails safe) unless the owner's override says unknown speed is parked
/// (open question Q4, the escape hatch while EXCAR has not landed).
///
/// Stricter than the dash's display rule (`BusModel.moving`): this one
/// gates commands.
class MotionRule {
  MotionRule(this._bus,
      {required DateTime Function() clock, bool Function()? unknownIsParked})
      : _now = clock,
        _unknownIsParked = unknownIsParked ?? (() => false);

  static const double aboveMph = 2;
  static const Duration forAtLeast = Duration(seconds: 2);

  final VehicleBus _bus;
  final DateTime Function() _now;
  final bool Function() _unknownIsParked;
  DateTime? _aboveSince;
  BusSubscription? _sub;
  StreamSubscription<SignalBatch>? _listen;

  /// Follows the speed keys so "above 2 mph for 2 s" counts from the first
  /// sample above, not from the first question.
  void start() {
    if (_sub != null) return;
    final sub = _sub = _bus.subscribe([Keys.speedMph, Keys.gpsSpeedMph]);
    _listen = sub.batches.listen((_) => moving);
  }

  void stop() {
    // Not awaited (fake-async tests; see NodeSession.disconnect).
    unawaited(_listen?.cancel());
    unawaited(_sub?.cancel());
    _sub = null;
  }

  /// The speed the rule uses, null when no source is fresh.
  double? get speedMph {
    for (final k in [Keys.speedMph, Keys.gpsSpeedMph]) {
      final s = _bus.latest(k);
      final v = s?.asDouble;
      if (s != null && s.isFresh && v != null) return v.abs();
    }
    return null;
  }

  /// Whether a speed source is live.
  bool get speedKnown => speedMph != null;

  bool get moving {
    final v = speedMph;
    if (v == null) {
      _aboveSince = null;
      return !_unknownIsParked();
    }
    if (v <= aboveMph) {
      _aboveSince = null;
      return false;
    }
    final now = _now();
    final since = _aboveSince ??= now;
    return now.difference(since) >= forAtLeast;
  }

  bool get parked => !moving;
}
