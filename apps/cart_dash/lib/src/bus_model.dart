import 'dart:async';

import 'package:cart_core/cart_core.dart'
    show ControllerState, controllerState, isControllerFigure;
import 'package:flutter/widgets.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

/// Moving: starts above this speed (either direction) ...
const double kMovingAboveMph = 1.0;

/// ... and ends once the speed has stayed under this for [kStoppedFor].
const double kStoppedBelowMph = 0.3;
const Duration kStoppedFor = Duration(seconds: 1);

/// The UI's view of the vehicle bus: latest signal per key, refreshed at
/// most [hz] times a second per rate class (drive.* at 10 Hz, pack/ctrl at
/// 5 Hz, charger/body/faults at 2 Hz: the scope caps; the bus caps any
/// subscriber at 10 Hz, under the 30 Hz UI cap). Read-only: subscribing
/// never triggers a driver read.
///
/// While the cart is off or there is no controller cable
/// ([ControllerState.blanksFigures]), the controller's figures (drive.*,
/// pack.*, fault.*, ctrl.* readings) read as absent through [number],
/// [text], [flag] and [list], so every screen shows "—" rather than the
/// last numbers; the odometer and key-on hours stay, dimmed. The raw
/// signal stays under `[]`.
class BusModel extends ChangeNotifier {
  BusModel(this.bus, {double hz = 10}) {
    _values.addAll(bus.snapshot());
    _controller = controllerState(_get);
    lights.value = _values[Keys.bodyLights]?.asBool;
    _moving = speedMagnitude > kMovingAboveMph;
    // One subscription per rate class: a subscription runs at the slowest
    // scope cap among its keys, so mixing drive.* (10 Hz) with charger.*
    // (2 Hz) would hold speed to 2 Hz.
    for (final (patterns, cap) in _groups) {
      final sub = bus.subscribe(patterns, maxHz: hz < cap ? hz : cap);
      _subs.add(sub);
      _listens.add(sub.batches.listen(_onBatch));
    }
  }

  static const _groups = [
    (['drive.*'], 10.0),
    (['pack.*', 'ctrl.*', 'battery.*'], 5.0),
    (['charger.*', 'body.*', 'fault.*'], 2.0),
    (['gps.*'], 5.0),
    // The relay box and the mesh summary (2 Hz caps; the first change
    // after a quiet spell goes out at once, so a tap's readback is not
    // held back).
    (['accessory.*', 'relay.*', 'mesh.*'], 2.0),
  ];

  final VehicleBus bus;
  final Map<String, Signal> _values = {};
  final List<BusSubscription> _subs = [];
  final List<StreamSubscription<SignalBatch>> _listens = [];
  bool _disposed = false;

  /// `body.lights` alone, so the theme switch does not rebuild at 10 Hz.
  final ValueNotifier<bool?> lights = ValueNotifier(null);

  void _onBatch(SignalBatch b) {
    if (_disposed) return;
    _values.addAll(b);
    _controller = controllerState(_get);
    final l = b[Keys.bodyLights];
    if (l != null) lights.value = l.asBool;
    _updateMoving();
    notifyListeners();
  }

  late bool _moving;
  Timer? _stopTimer;

  void _updateMoving() {
    final v = speedMagnitude;
    if (!_moving) {
      if (v > kMovingAboveMph) _moving = true;
      return;
    }
    if (v >= kStoppedBelowMph) {
      _stopTimer?.cancel();
      _stopTimer = null;
    } else {
      _stopTimer ??= Timer(kStoppedFor, () {
        _stopTimer = null;
        if (_disposed || speedMagnitude >= kStoppedBelowMph) return;
        _moving = false;
        notifyListeners();
      });
    }
  }

  Signal? _get(String key) => _values[key];

  late ControllerState _controller;

  /// The controller link: no cable, cart off, connecting, live or stale.
  ControllerState get controller => _controller;

  /// The cart is off: the cable is there and the controller is silent.
  bool get cartOff => _controller == ControllerState.cartOff;

  /// Counters that cannot move while the controller is off: their last
  /// value stays (dimmed, as it is stale) instead of going blank.
  static const _heldWhileOff = {Keys.ctrlOdometerKm, Keys.ctrlOperatingHours};

  /// The value a screen may show: null for a controller figure while
  /// there is no controller to have read it from.
  Signal? _shown(String key) => _controller.blanksFigures &&
          isControllerFigure(key) &&
          !_heldWhileOff.contains(key)
      ? null
      : _values[key];

  Signal? operator [](String key) => _values[key];
  double? number(String key) => _shown(key)?.asDouble;
  String? text(String key) => _shown(key)?.asString;
  bool? flag(String key) => _shown(key)?.asBool;
  List<Object?> list(String key) => _shown(key)?.asList ?? const [];

  /// True when the key has a value and it is stale.
  bool stale(String key) => _values[key]?.isStale ?? false;

  /// Speed magnitude in mph (reverse is negative on the bus).
  double get speedMagnitude => (number(Keys.speedMph) ?? 0).abs();

  /// The one moving rule for the whole dash (glance views, hidden apps,
  /// compact status bar), with hysteresis so nothing flickers at walking
  /// pace: moving once the speed exceeds [kMovingAboveMph] in either
  /// direction, stopped again only after it stays under [kStoppedBelowMph]
  /// for [kStoppedFor]. (Charger commands have their own, stricter check
  /// in cart_core's command gate.)
  bool get moving => _moving;

  /// The one state-of-charge the dash shows (on the stage arch),
  /// so two numbers never disagree on screen: the battery source's
  /// (`battery.soc_pct`: a BMS, a shunt or the estimate) while it is fresh.
  /// Without one, the old rule: while charging or plugged in
  /// the charger's estimate wins (the controller's BatBdiPercentage is not
  /// updated during a charge, and would jump back to a stale value when the
  /// charge finishes); otherwise the controller's pack SOC.
  ///
  /// The estimate (`battery.soc_source` = `estimate`) is counted from the
  /// controller's current, so it shows only while the controller is live
  /// or the charger is reporting ([socBacked]); with the cart off and no
  /// charger it is blank, not the last number. A BMS or shunt stands on
  /// its own.
  DisplaySoc get displaySoc {
    final b = number(Keys.batterySocPct);
    if (b != null && !stale(Keys.batterySocPct) && socBacked) {
      return DisplaySoc(b, false, false);
    }
    final charging = flag(Keys.chargerCharging) ?? false;
    final plugged = flag(Keys.chargerAcPresent) ?? false;
    final c = number(Keys.chargerSocPct), p = number(Keys.packSocPct);
    // The charger's figure only while it is plugged in: unplugged, it is
    // whatever it said at the end of the last charge (33 % on the cart on
    // ACC, 2026-11-05), not the pack now.
    final fromCharger = (charging || plugged) && c != null;
    final key = fromCharger ? Keys.chargerSocPct : Keys.packSocPct;
    return DisplaySoc(fromCharger ? c : p, stale(key), fromCharger);
  }

  /// `battery.soc_pct` has a live source behind it: a BMS or shunt, or an
  /// estimate something is feeding: the controller (live), a device
  /// measuring the pack (a fresh `battery.current` or `battery.state`), or
  /// the charger plugged in.
  bool get socBacked {
    if (text(Keys.batterySocSource) != 'estimate') return true;
    if (_controller.isLive) return true;
    bool fresh(String k) => _values[k]?.value != null && !stale(k);
    if (fresh(Keys.batteryCurrent) || fresh(Keys.batteryState)) return true;
    bool on(String k) => !stale(k) && (flag(k) ?? false);
    return on(Keys.batteryPlugged) ||
        on(Keys.chargerAcPresent) ||
        on(Keys.chargerCharging);
  }

  /// The pack current as the dash shows it, draw positive: the pack
  /// model's `battery.current` is positive into the pack.
  double? get drawAmps {
    final a = number(Keys.batteryCurrent);
    return a == null ? null : (a == 0 ? 0.0 : -a);
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTimer?.cancel();
    for (final l in _listens) {
      unawaited(l.cancel());
    }
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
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
