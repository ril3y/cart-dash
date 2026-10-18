import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:flutter/foundation.dart';

import '../bus_model.dart';
import '../cart_profile.dart';

/// One pack sample: voltage at the controller and the current through it
/// (draw positive).
@immutable
class PowerSample {
  const PowerSample(this.at, this.volts, this.amps);
  final DateTime at;
  final double volts;
  final double amps;
}

/// A pack-resistance estimate from one stretch of driving.
@immutable
class ResistanceEstimate {
  const ResistanceEstimate(this.at, this.ohms, this.restVolts, this.spreadAmps);
  final DateTime at;

  /// Pack + cabling resistance seen by the controller.
  final double ohms;

  /// The fit's voltage at zero current.
  final double restVolts;

  /// How far the current moved within the window (a bigger spread is a
  /// firmer estimate).
  final double spreadAmps;

  double get milliohms => ohms * 1000;
}

/// Watches `pack.voltage` / `pack.current` for the Controller app's Power
/// tab: lowest voltage and highest draw since the controller connected,
/// the last [traceLength] of samples, and the pack resistance from how far
/// the voltage falls as the current rises (least squares over [window]).
///
/// The current is what flows through the controller; loads wired to the
/// pack ahead of it (lights, head unit, 12 V converter) are not in it.
class PowerMonitor extends ChangeNotifier {
  PowerMonitor({DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  static const traceLength = Duration(minutes: 2);
  static const window = Duration(seconds: 8);

  /// Least current spread in [window] for an estimate.
  static const minSpreadAmps = 40.0;
  static const maxEstimates = 300;

  final DateTime Function() _now;
  BusModel? _bus;
  CartProfile? _profile;

  final List<PowerSample> _trace = [];
  final List<ResistanceEstimate> _estimates = [];
  double? _minVolts, _maxAmps;
  DateTime? _since;
  String? _lastLink;
  DateTime? _lastSampleAt;
  bool _disposed = false;

  List<PowerSample> get trace => List.unmodifiable(_trace);
  List<ResistanceEstimate> get estimates => List.unmodifiable(_estimates);

  /// Lowest pack voltage seen since [since].
  double? get minVolts => _minVolts;

  /// Highest draw seen since [since].
  double? get maxAmps => _maxAmps;
  DateTime? get since => _since;

  /// Median of the last five estimates (one hill's worth), or null.
  ResistanceEstimate? get resistance {
    if (_estimates.isEmpty) return null;
    final last = _estimates.length <= 5
        ? [..._estimates]
        : _estimates.sublist(_estimates.length - 5);
    last.sort((a, b) => a.ohms.compareTo(b.ohms));
    return last[last.length ~/ 2];
  }

  void attach(BusModel bus, CartProfile profile) {
    _bus?.removeListener(_onBus);
    _bus = bus;
    _profile = profile;
    _lastLink = null;
    bus.addListener(_onBus);
    _onBus();
  }

  /// Starts the lowest / highest figures over (the "Reset" button).
  void resetExtremes() {
    _minVolts = null;
    _maxAmps = null;
    _since = _now();
    _notify();
  }

  void _onBus() {
    final bus = _bus, profile = _profile;
    if (bus == null || profile == null) return;
    final link = bus.text(Keys.ctrlLink);
    if (link == 'connected' && _lastLink != 'connected') {
      _trace.clear();
      _estimates.clear();
      _minVolts = null;
      _maxAmps = null;
      _since = _now();
    }
    _lastLink = link;
    if (link != 'connected') return;
    if (bus.stale(Keys.packVoltage) || bus.stale(Keys.packCurrent)) return;
    final v = bus.number(Keys.packVoltage);
    final a = profile.packSign(bus.number(Keys.packCurrent));
    if (v == null || a == null) return;
    final at = bus[Keys.packVoltage]?.timestamp ?? _now();
    if (_lastSampleAt != null && !at.isAfter(_lastSampleAt!)) return;
    _lastSampleAt = at;
    _add(PowerSample(at, v, a));
  }

  /// Adds a sample (the bus does this; tests call it directly).
  @visibleForTesting
  void add(PowerSample s) => _add(s);

  void _add(PowerSample s) {
    _since ??= s.at;
    _trace.add(s);
    final cut = s.at.subtract(traceLength);
    while (_trace.isNotEmpty && _trace.first.at.isBefore(cut)) {
      _trace.removeAt(0);
    }
    if (_minVolts == null || s.volts < _minVolts!) _minVolts = s.volts;
    if (_maxAmps == null || s.amps > _maxAmps!) _maxAmps = s.amps;
    final e = _estimate(s.at);
    if (e != null) {
      _estimates.add(e);
      if (_estimates.length > maxEstimates) _estimates.removeAt(0);
    }
    _notify();
  }

  ResistanceEstimate? _estimate(DateTime now) {
    final from = now.subtract(window);
    final w = [
      for (final s in _trace)
        if (!s.at.isBefore(from)) s
    ];
    if (w.length < 8) return null;
    var lo = double.infinity, hi = -double.infinity;
    for (final s in w) {
      lo = math.min(lo, s.amps);
      hi = math.max(hi, s.amps);
    }
    if (hi - lo < minSpreadAmps) return null;
    final n = w.length;
    final mi = w.fold(0.0, (t, s) => t + s.amps) / n;
    final mv = w.fold(0.0, (t, s) => t + s.volts) / n;
    var sii = 0.0, siv = 0.0;
    for (final s in w) {
      sii += (s.amps - mi) * (s.amps - mi);
      siv += (s.amps - mi) * (s.volts - mv);
    }
    if (sii <= 0) return null;
    final r = -siv / sii;
    // Outside this the fit is noise (or regen / a charger confusing it).
    if (r < 0.005 || r > 1.0) return null;
    return ResistanceEstimate(now, r, mv + r * mi, hi - lo);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _bus?.removeListener(_onBus);
    super.dispose();
  }
}
