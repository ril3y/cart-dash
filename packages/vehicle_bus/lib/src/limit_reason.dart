import 'dart:math' as math;

/// Which limit is holding the cart back right now, in priority order: when
/// several apply, the first one listed wins (the most specific cause).
///
/// Pure derivation from read-only controller values plus the controller's
/// settings (spec Appendix A, `docs/research/research-speed.md`). Nothing
/// here talks to a driver.
enum LimitReason {
  /// A thermal cutback alarm, or a temperature at the warning threshold.
  thermal,

  /// A deep sag: the under-voltage derate takes 30 % or more of the power
  /// ([kDeepSagDeratePct]; below 42.33 V with the default table), or the
  /// controller reports UnderVoltageCutback.
  batterySag,

  /// A light sag: the pack dips into the top of the derate (43.33 V ->
  /// 42.33 V, up to 30 % less power). On the owner's flooded pack any pull
  /// over about 200 A does this at 90 % charge (2026-11-06), so it is not a
  /// low battery.
  voltageSag,

  /// At the forward speed cap with the pedal down.
  speedCap,

  /// Pedal down and the motor current, battery current or battery power is
  /// at its limit.
  powerLimited;

  String label([LimitSettings settings = const LimitSettings()]) =>
      switch (this) {
        thermal => 'Thermal',
        batterySag => 'Battery sag',
        voltageSag => 'Voltage sag',
        speedCap => speedCapLabel(settings),
        powerLimited => 'Power limited',
      };
}

/// One `(x, y)` breakpoint of a piecewise-linear table.
typedef Breakpoint = (double x, double y);

/// `DrvMotCurLimitBS0-5` vs `CurLimitBaseMotSpeed0-5` (rpm -> A), owner's
/// TFW-P0301 dump 2026-10-17. Regen (`DrvGenCurLimitBSn`) is identical.
const List<Breakpoint> kMotorCurrentLimit = [
  (600, 350.0),
  (2400, 350.0),
  (3000, 272.2),
  (3600, 233.3),
  (4800, 186.7),
  (6000, 132.2),
];

/// The under-voltage derate at or under this share of full power is a deep
/// sag ([LimitReason.batterySag]); above it, up to 100 %, a light one.
const double kDeepSagDeratePct = 70;

/// `BatUNVDegradeVoltN` -> `BatUNVDegradeCoeffN` (V -> % power allowed),
/// ascending by voltage. Full power at or above 43.33 V, none at 40.00 V.
const List<Breakpoint> kUnderVoltageDerate = [
  (40.00, 0.0),
  (40.13, 2.0),
  (40.33, 5.0),
  (40.87, 20.0),
  (41.53, 40.0),
  (42.33, 70.0),
  (43.33, 100.0),
];

/// Alarm codes (TFW-P0301 fault table) that mean a thermal cutback:
/// 22 OverTempCutback, 28 Motor Over Temp Cutback, 52 RC Thermal
/// Protection, 74 Under Temperature Cutback.
const Set<int> kThermalAlarmCodes = {22, 28, 52, 74};

/// 23 UnderVoltageCutback.
const Set<int> kUnderVoltageAlarmCodes = {23};

class LimitSettings {
  const LimitSettings({
    this.fwdSpeedLimitRpm = 5341,
    this.gearRatio = 14.2,
    this.tyreDiameterM = 0.58,
    this.motorCurrentLimit = kMotorCurrentLimit,
    this.underVoltageDerate = kUnderVoltageDerate,
    this.batteryCurrentLimitA = 250,
    this.batteryPowerLimitKw = 9.6,
    this.fullThrottlePct = 90,
    this.speedCapFraction = 0.97,
    this.nearLimitFraction = 0.95,
    this.igbtWarnC = 80,
    this.motorWarnC = 140,
    this.thermalAlarmCodes = kThermalAlarmCodes,
    this.underVoltageAlarmCodes = kUnderVoltageAlarmCodes,
  });

  /// `FwdSpeedLimit` (high-speed mode), 5341 rpm = 25.5 mph.
  final double fwdSpeedLimitRpm;
  final double gearRatio;
  final double tyreDiameterM;
  final List<Breakpoint> motorCurrentLimit;
  final List<Breakpoint> underVoltageDerate;

  /// `BatMaxPowerOutCurrent` (250 A, "max 2C discharge").
  final double batteryCurrentLimitA;

  /// `BatMaxPowerOut` (9.6 kW peak).
  final double batteryPowerLimitKw;

  /// Throttle at or above this counts as "pedal down".
  final double fullThrottlePct;

  /// Motor rpm at or above this fraction of [fwdSpeedLimitRpm] is "at the
  /// cap".
  final double speedCapFraction;

  /// A current/power at or above this fraction of its limit is "at the
  /// limit".
  final double nearLimitFraction;

  /// Temperature warnings before the controller's own cutback alarm.
  /// Estimates, not controller settings: the fault table only names the
  /// fault points (heatsink 85 °C air-cooled, motor 150 °C).
  final double igbtWarnC;
  final double motorWarnC;
  final Set<int> thermalAlarmCodes;
  final Set<int> underVoltageAlarmCodes;

  /// Under-voltage derate starts here (the table's full-power breakpoint).
  double get underVoltageStartV => underVoltageDerate.last.$1;
}

/// Piecewise-linear lookup, clamped to the first/last y outside the table.
/// [table] must be sorted by x.
double interpolate(List<Breakpoint> table, double x) {
  if (table.isEmpty) throw ArgumentError('empty table');
  if (x <= table.first.$1) return table.first.$2;
  if (x >= table.last.$1) return table.last.$2;
  for (var i = 1; i < table.length; i++) {
    final (x1, y1) = table[i];
    if (x <= x1) {
      final (x0, y0) = table[i - 1];
      return y0 + (y1 - y0) * (x - x0) / (x1 - x0);
    }
  }
  return table.last.$2;
}

const double _metresPerMile = 1609.344;

double rpmToMph(double rpm, [LimitSettings s = const LimitSettings()]) =>
    rpm / s.gearRatio * math.pi * s.tyreDiameterM * 60 / _metresPerMile;

double mphToRpm(double mph, [LimitSettings s = const LimitSettings()]) =>
    mph * _metresPerMile / 60 / (math.pi * s.tyreDiameterM) * s.gearRatio;

/// Motor current limit at [rpm] (direction ignored).
double motorCurrentLimitA(double rpm,
        [LimitSettings s = const LimitSettings()]) =>
    interpolate(s.motorCurrentLimit, rpm.abs());

/// Power allowed by the under-voltage derate at [volts], 0-100 %.
double underVoltageDeratePct(double volts,
        [LimitSettings s = const LimitSettings()]) =>
    interpolate(s.underVoltageDerate, volts);

/// "Speed cap 25" for the default 5341 rpm (25.55 mph): the cap rounded to
/// 0.1 mph, then shown as whole mph rounded down, like a speed sign (so
/// 2508 rpm = 11.998 mph reads "Speed cap 12").
String speedCapLabel([LimitSettings s = const LimitSettings()]) {
  final tenths = (rpmToMph(s.fwdSpeedLimitRpm, s) * 10).round();
  return 'Speed cap ${tenths ~/ 10}';
}

/// Controller values one analysis needs. Any of them may be unknown (null);
/// a rule whose inputs are missing simply does not fire.
class LimitInputs {
  const LimitInputs({
    this.motorRpm,
    this.motorCurrentA,
    this.packVoltage,
    this.packCurrentA,
    this.throttlePct,
    this.igbtTempC,
    this.motorTempC,
    this.uvDegradeCoeffPct,
    this.activeAlarmCodes = const {},
  });

  final double? motorRpm;
  final double? motorCurrentA;
  final double? packVoltage;

  /// Positive = draw, negative = regen.
  final double? packCurrentA;
  final double? throttlePct;
  final double? igbtTempC;
  final double? motorTempC;

  /// Live `BatUNVDegradeCoeff` when it is polled (100 = no derate).
  final double? uvDegradeCoeffPct;
  final Set<int> activeAlarmCodes;
}

class LimitAnalysis {
  const LimitAnalysis({
    required this.reason,
    required this.label,
    this.motorCurrentLimitA,
    this.uvDeratePct,
    this.packPowerKw,
    this.speedCapFraction,
    this.all = const [],
  });

  /// The winning reason, null when nothing limits.
  final LimitReason? reason;
  final String? label;

  final double? motorCurrentLimitA;
  final double? uvDeratePct;
  final double? packPowerKw;

  /// Motor rpm / FwdSpeedLimit.
  final double? speedCapFraction;

  /// Every reason that applies (priority order); [reason] is the first.
  final List<LimitReason> all;
}

/// All reasons that currently apply, in priority order.
List<LimitReason> limitReasons(LimitInputs i,
        [LimitSettings s = const LimitSettings()]) =>
    analyzeLimit(i, s).all;

/// Derives the active limit from read-only controller values.
LimitAnalysis analyzeLimit(LimitInputs i,
    [LimitSettings s = const LimitSettings()]) {
  final rpm = i.motorRpm?.abs();
  final pedalDown =
      i.throttlePct != null && i.throttlePct! >= s.fullThrottlePct;
  final curLimit = rpm == null ? null : motorCurrentLimitA(rpm, s);
  final uv =
      i.packVoltage == null ? null : underVoltageDeratePct(i.packVoltage!, s);
  final kw = i.packVoltage != null && i.packCurrentA != null
      ? i.packVoltage! * i.packCurrentA! / 1000
      : null;
  final capFrac = rpm == null ? null : rpm / s.fwdSpeedLimitRpm;
  final drawing = i.packCurrentA == null || i.packCurrentA! > 0;

  final out = <LimitReason>[];

  final thermal = i.activeAlarmCodes.any(s.thermalAlarmCodes.contains) ||
      (i.igbtTempC != null && i.igbtTempC! >= s.igbtWarnC) ||
      (i.motorTempC != null && i.motorTempC! >= s.motorWarnC);
  if (thermal) out.add(LimitReason.thermal);

  final coeff = i.uvDegradeCoeffPct;
  final deep = i.activeAlarmCodes.any(s.underVoltageAlarmCodes.contains) ||
      (coeff != null && coeff <= kDeepSagDeratePct) ||
      (uv != null && uv <= kDeepSagDeratePct && drawing);
  final light = !deep &&
      ((coeff != null && coeff < 100) || (uv != null && uv < 100 && drawing));
  if (deep) out.add(LimitReason.batterySag);
  if (light) out.add(LimitReason.voltageSag);

  if (pedalDown && capFrac != null && capFrac >= s.speedCapFraction) {
    out.add(LimitReason.speedCap);
  }

  final near = s.nearLimitFraction;
  final power = pedalDown &&
      ((curLimit != null &&
              i.motorCurrentA != null &&
              i.motorCurrentA! >= near * curLimit) ||
          (i.packCurrentA != null &&
              i.packCurrentA! >= near * s.batteryCurrentLimitA) ||
          (kw != null && kw >= near * s.batteryPowerLimitKw));
  if (power) out.add(LimitReason.powerLimited);

  final reason = out.isEmpty ? null : out.first;
  return LimitAnalysis(
    reason: reason,
    label: reason?.label(s),
    motorCurrentLimitA: curLimit,
    uvDeratePct: uv,
    packPowerKw: kw,
    speedCapFraction: capFrac,
    all: List.unmodifiable(out),
  );
}

/// Keeps the limit chip steady: a new reason of higher priority shows at
/// once; the shown reason stays until it has been absent for [hold].
class LimitReasonFilter {
  LimitReasonFilter({this.hold = const Duration(milliseconds: 1500)});

  final Duration hold;
  LimitReason? _shown;
  DateTime? _lastSeen;

  LimitReason? get shown => _shown;

  LimitReason? update(LimitReason? raw, DateTime now) {
    final shown = _shown;
    if (raw != null && raw == shown) {
      _lastSeen = now;
    } else if (raw != null && (shown == null || raw.index < shown.index)) {
      _shown = raw;
      _lastSeen = now;
    } else if (_lastSeen == null || now.difference(_lastSeen!) > hold) {
      _shown = raw;
      _lastSeen = raw == null ? null : now;
    }
    return _shown;
  }

  void reset() {
    _shown = null;
    _lastSeen = null;
  }
}
