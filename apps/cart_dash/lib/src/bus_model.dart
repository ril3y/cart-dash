import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// The UI's view of the vehicle bus: latest signal per key, refreshed at
/// most [hz] times a second (the bus caps subscribers at 10 Hz, under the
/// 30 Hz UI cap). Read-only: subscribing never triggers a driver read.
class BusModel extends ChangeNotifier {
  BusModel(this.bus, {double hz = 10}) {
    _values.addAll(bus.snapshot());
    lights.value = _values[Keys.bodyLights]?.asBool;
    _sub = bus.subscribe(const [
      'drive.*',
      'pack.*',
      'charger.*',
      'ctrl.*',
      'body.*',
      'fault.*',
    ], maxHz: hz);
    _listen = _sub.batches.listen(_onBatch);
  }

  final VehicleBus bus;
  final Map<String, Signal> _values = {};
  late final BusSubscription _sub;
  late final StreamSubscription<SignalBatch> _listen;
  bool _disposed = false;

  /// `body.lights` alone, so the theme switch does not rebuild at 10 Hz.
  final ValueNotifier<bool?> lights = ValueNotifier(null);

  void _onBatch(SignalBatch b) {
    if (_disposed) return;
    _values.addAll(b);
    final l = b[Keys.bodyLights];
    if (l != null) lights.value = l.asBool;
    notifyListeners();
  }

  Signal? operator [](String key) => _values[key];
  double? number(String key) => _values[key]?.asDouble;
  String? text(String key) => _values[key]?.asString;
  bool? flag(String key) => _values[key]?.asBool;
  List<Object?> list(String key) => _values[key]?.asList ?? const [];

  /// True when the key has a value and it is stale.
  bool stale(String key) => _values[key]?.isStale ?? false;

  /// Speed magnitude in mph (reverse is negative on the bus).
  double get speedMagnitude => (number(Keys.speedMph) ?? 0).abs();

  /// Moving in either direction.
  bool get moving => speedMagnitude > 0.5;

  /// The one state-of-charge every screen shows (CarCard, Drive, Charging),
  /// so two numbers never disagree on screen. While charging or plugged in
  /// the charger's estimate wins (the controller's BatBdiPercentage is not
  /// updated during a charge, and would jump back to a stale value when the
  /// charge finishes); otherwise the controller's pack SOC.
  DisplaySoc get displaySoc {
    final charging = flag(Keys.chargerCharging) ?? false;
    final plugged = flag(Keys.chargerAcPresent) ?? false;
    final c = number(Keys.chargerSocPct), p = number(Keys.packSocPct);
    final fromCharger =
        (charging || plugged) ? c != null : p == null && c != null;
    final key = fromCharger ? Keys.chargerSocPct : Keys.packSocPct;
    return DisplaySoc(fromCharger ? c : p, stale(key), fromCharger);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_listen.cancel());
    unawaited(_sub.cancel());
    lights.dispose();
    super.dispose();
  }
}

/// See [BusModel.displaySoc].
class DisplaySoc {
  const DisplaySoc(this.value, this.stale, this.fromCharger);
  final double? value;
  final bool stale;

  /// True when the value is the charger's estimate.
  final bool fromCharger;
}

/// Provides the [BusModel]; dependents rebuild on every batch.
class BusScope extends InheritedNotifier<BusModel> {
  const BusScope({super.key, required BusModel model, required super.child})
      : super(notifier: model);

  static BusModel of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<BusScope>();
    assert(s != null, 'no BusScope above this widget');
    return s!.notifier!;
  }
}

extension BusContext on BuildContext {
  BusModel get bus => BusScope.of(this);
}
