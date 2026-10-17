import 'package:excar_tables/excar_tables.dart';

/// Range + jump limits for one variable, in *scaled* units.
class PlausibilityRule {
  const PlausibilityRule(
      {this.min, this.max, this.maxRatePerSecond, this.jumpSlack = 0});

  final double? min;
  final double? max;

  /// Largest believable change per second (null = no jump gate).
  final double? maxRatePerSecond;

  /// Change always allowed regardless of elapsed time (sensor noise).
  final double jumpSlack;
}

/// Default gates for the dash variables (scaled units). Ranges are wide
/// physical bounds for a 48 V cart; the jump gates follow spec 4.2 (speed
/// jumps > 8 km/h in 100 ms are rejected; 1 km/h ~ 130 rpm on this cart).
const Map<String, PlausibilityRule> kDefaultRules = {
  'DCVoltage':
      PlausibilityRule(min: 0, max: 80, maxRatePerSecond: 150, jumpSlack: 2),
  'KSIVoltage':
      PlausibilityRule(min: 0, max: 80, maxRatePerSecond: 150, jumpSlack: 2),
  'CtrlPwrVoltage':
      PlausibilityRule(min: 0, max: 30, maxRatePerSecond: 50, jumpSlack: 1),
  // Currents and throttle feed drive.power_kw and the limit chip, and are
  // read once per cycle (not read twice), so a one-sample spike from two
  // compensating bit flips needs the confirmSamples agreement too.
  'DCCurrent': PlausibilityRule(
      min: -500, max: 700, maxRatePerSecond: 3000, jumpSlack: 20),
  'MotorCurrent':
      PlausibilityRule(min: 0, max: 700, maxRatePerSecond: 3000, jumpSlack: 20),
  'MotorSpeed': PlausibilityRule(
      min: -8000, max: 8000, maxRatePerSecond: 10400, jumpSlack: 50),
  'VehSpeedKmh':
      PlausibilityRule(min: -30, max: 80, maxRatePerSecond: 80, jumpSlack: 0.5),
  'ThroOpening':
      PlausibilityRule(min: 0, max: 100, maxRatePerSecond: 400, jumpSlack: 5),
  'BatBdiPercentage':
      PlausibilityRule(min: 0, max: 100, maxRatePerSecond: 5, jumpSlack: 1),
  'IGBTTemperature':
      PlausibilityRule(min: -40, max: 150, maxRatePerSecond: 5, jumpSlack: 2),
  'MotorTemperature':
      PlausibilityRule(min: -40, max: 200, maxRatePerSecond: 5, jumpSlack: 2),
  'BoardTemperature':
      PlausibilityRule(min: -40, max: 150, maxRatePerSecond: 5, jumpSlack: 2),
  'OperatingTime': PlausibilityRule(
      min: 0, max: 1000000, maxRatePerSecond: 0.01, jumpSlack: 0.01),
  'TotalMeater': PlausibilityRule(
      min: 0, max: 1000000, maxRatePerSecond: 0.05, jumpSlack: 0.2),
};

enum GateVerdict { accept, rejectRange, rejectJump, rejectEnum }

/// Per-variable gate: rejects values outside the range or the allowed enum
/// set, and values that jump faster than physically plausible. A jump is
/// accepted once [confirmSamples] consecutive samples agree with each other
/// (so a genuine step is not locked out forever).
class PlausibilityGate {
  PlausibilityGate(this.rule, {this.allowed, this.confirmSamples = 2});

  /// Rule for [v]: the default rule if any; else the table's MIN/MAX when
  /// both evaluate and MIN < MAX; plus the table's allowed raw values.
  factory PlausibilityGate.forVar(VarDef v, Map<String, num> scales,
      {Map<String, PlausibilityRule> rules = kDefaultRules}) {
    var rule = rules[v.name];
    if (rule == null) {
      final (lo, hi) = v.limits(scales);
      rule = (lo != null && hi != null && lo < hi)
          ? PlausibilityRule(min: lo, max: hi)
          : const PlausibilityRule();
    }
    return PlausibilityGate(rule, allowed: v.allowedValues?.toSet());
  }

  final PlausibilityRule rule;
  final Set<int>? allowed;
  final int confirmSamples;

  double? _last;
  DateTime? _lastAt;
  final List<double> _pending = [];

  double? get lastAccepted => _last;

  GateVerdict check(int raw, num value, DateTime at) {
    final v = value.toDouble();
    if (allowed != null && !allowed!.contains(raw)) {
      return GateVerdict.rejectEnum;
    }
    if ((rule.min != null && v < rule.min!) ||
        (rule.max != null && v > rule.max!)) {
      return GateVerdict.rejectRange;
    }
    final rate = rule.maxRatePerSecond;
    final last = _last, lastAt = _lastAt;
    if (rate != null && last != null && lastAt != null) {
      final dt = at.difference(lastAt).inMicroseconds / 1e6;
      final allowedStep = rate * (dt < 0 ? 0 : dt) + rule.jumpSlack;
      if ((v - last).abs() > allowedStep) {
        // Consistent new level? Accept after confirmSamples agreeing reads.
        if (_pending.isNotEmpty &&
            (v - _pending.last).abs() > rule.jumpSlack + rate * 0.2) {
          _pending.clear();
        }
        _pending.add(v);
        if (_pending.length >= confirmSamples) {
          _accept(v, at);
          return GateVerdict.accept;
        }
        return GateVerdict.rejectJump;
      }
    }
    _accept(v, at);
    return GateVerdict.accept;
  }

  void _accept(double v, DateTime at) {
    _last = v;
    _lastAt = at;
    _pending.clear();
  }

  void reset() {
    _last = null;
    _lastAt = null;
    _pending.clear();
  }
}
