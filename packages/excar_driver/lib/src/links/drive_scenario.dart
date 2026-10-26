import 'dart:math' as math;

import 'package:excar_tables/excar_tables.dart';

import 'sim_target.dart';

/// One instant of the scripted drive, in physical units.
class DriveFrame {
  const DriveFrame({
    required this.t,
    required this.mph,
    required this.throttlePct,
    required this.packV,
    required this.packA,
    required this.motorA,
    required this.phase,
    this.uvCutbackAlarm = false,
  });

  final double t;
  final double mph;
  final double throttlePct;
  final double packV;

  /// Battery current; negative = regen.
  final double packA;
  final double motorA;
  final String phase;

  /// UnderVoltageCutback alarm (code 23, alarm bit 4) while the pack sags
  /// below the 43.33 V cutback threshold.
  final bool uvCutbackAlarm;

  double get kmh => mph * 1.609344;
}

/// Scripted 60 s drive on the owner's cart (Appendix A of the spec):
///
/// | t (s)   | phase   | what happens                                        |
/// |---------|---------|-----------------------------------------------------|
/// | 0-3     | parked  | key on, Forward selected, 50.4 V, 0 A                |
/// | 3-8     | launch  | full throttle, 0 -> 20 mph, ~200 A, sag to ~46.5 V   |
/// | 8-20    | creep   | E-curve 20 -> 25 mph, current tapers                 |
/// | 20-30   | cruise  | 25 mph, ~80 A                                       |
/// | 30-40   | hill    | sag to 43.1 V (below 43.33 V cutback, alarm), 18 mph |
/// | 40-45   | crest   | back to 25 mph                                      |
/// | 45-55   | regen   | throttle off, 25 -> 0 mph, pack current negative     |
/// | 55-60   | parked  | stopped                                             |
///
/// The scenario loops every [length] seconds.
class DriveScenario {
  DriveScenario({this.gearRatio = 14.2, this.tyreDiameterM = 0.58});

  final double gearRatio;
  final double tyreDiameterM;
  static const double length = 60;
  static const double restV = 50.4;

  double rpmForKmh(double kmh) =>
      kmh * 1000 / 60 / (math.pi * tyreDiameterM) * gearRatio;

  static double _lerp(double a, double b, double x) =>
      a + (b - a) * x.clamp(0.0, 1.0);

  DriveFrame at(double tAbs) {
    final t = tAbs % length;
    if (t < 3) {
      return DriveFrame(
          t: t,
          mph: 0,
          throttlePct: 0,
          packV: restV,
          packA: 0,
          motorA: 0,
          phase: 'parked');
    }
    if (t < 8) {
      final x = (t - 3) / 5;
      final mph = 20 * (1 - math.pow(1 - x, 2)).toDouble();
      return DriveFrame(
          t: t,
          mph: mph,
          throttlePct: 100,
          packV: _lerp(47.2, 46.5, x),
          packA: _lerp(210, 180, x),
          motorA: _lerp(350, 260, x),
          phase: 'launch');
    }
    if (t < 20) {
      final x = (t - 8) / 12;
      final mph = 20 + 5 * (1 - math.exp(-4 * x)) / (1 - math.exp(-4));
      return DriveFrame(
          t: t,
          mph: mph,
          throttlePct: 100,
          packV: _lerp(46.5, 47.8, x),
          packA: _lerp(170, 95, x),
          motorA: _lerp(240, 167, x),
          phase: 'creep');
    }
    if (t < 30) {
      return DriveFrame(
          t: t,
          mph: 25,
          throttlePct: 70,
          packV: 48.0,
          packA: 80,
          motorA: 140,
          phase: 'cruise');
    }
    if (t < 40) {
      final x = (t - 30) / 10;
      final sag = math.sin(x * math.pi); // 0 -> 1 -> 0
      final v = 48.0 - 4.9 * sag;
      return DriveFrame(
          t: t,
          mph: 25 - 7 * sag,
          throttlePct: 100,
          packV: v,
          packA: 80 + 170 * sag,
          motorA: 140 + 180 * sag,
          phase: 'hill',
          uvCutbackAlarm: v < 43.33);
    }
    if (t < 45) {
      final x = (t - 40) / 5;
      return DriveFrame(
          t: t,
          mph: _lerp(24, 25, x),
          throttlePct: 70,
          packV: 48.0,
          packA: 85,
          motorA: 145,
          phase: 'crest');
    }
    if (t < 55) {
      final x = (t - 45) / 10;
      return DriveFrame(
          t: t,
          mph: 25 * (1 - x),
          throttlePct: 0,
          packV: _lerp(51.8, 50.6, x),
          packA: -60 * math.sin(x * math.pi).abs() - 2,
          motorA: _lerp(120, 10, x),
          phase: 'regen');
    }
    return DriveFrame(
        t: t,
        mph: 0,
        throttlePct: 0,
        packV: restV,
        packA: 0,
        motorA: 0,
        phase: 'parked');
  }

  /// Distance covered from 0 to [tAbs] seconds, in km (numeric integral).
  double distanceKm(double tAbs) {
    var d = 0.0;
    const dt = 0.1;
    for (var t = 0.0; t < tAbs; t += dt) {
      d += at(t).kmh * dt / 3600;
    }
    return d;
  }
}

/// Writes [DriveScenario] frames into a [SimTarget]'s RAM using the table's
/// addresses and scales (raw = value / scale).
class ScenarioDriver {
  ScenarioDriver(this.target, this.table, {DriveScenario? scenario})
      : scenario = scenario ?? DriveScenario() {
    int a(String n) => table[n].addr;
    _base = {
      for (final n in [
        'TotalMeater',
        'OperatingTime',
        'BatBdiPercentage',
        'IGBTTemperature',
        'MotorTemperature'
      ])
        n: n == 'TotalMeater' || n == 'OperatingTime'
            ? target.u32(a(n))
            : target.u16(a(n))
    };
    _alarmStatus = target.u16(table['AlarmStatusPointer'].addr);
    _voltScale = target.u16(table['VoltageScale'].addr);
    _curScale = target.u16(table['CurrentScale'].addr);
    _rpmScale = target.u16(table['RpmScale'].addr);
  }

  final SimTarget target;
  final VarTable table;
  final DriveScenario scenario;
  late final Map<String, int> _base;
  late final int _alarmStatus;
  late final int _voltScale, _curScale, _rpmScale;
  double _lastT = 0;
  double _distKm = 0;

  /// Distance driven since the scenario started (km).
  double get distanceKm => _distKm;

  /// UnderVoltageCutback alarm bit (TFW-P0301 AlarmIndex 4).
  static const int uvCutbackAlarmBit = 4;

  void apply(double t) {
    final f = scenario.at(t);
    int a(String n) => table[n].addr;
    final kmh = f.kmh;
    target.setU16(a('DCVoltage'), (f.packV * _voltScale).round());
    target.setU16(a('KSIVoltage'), ((f.packV - 0.2) * _voltScale).round());
    target.setI16(a('DCCurrent'), (f.packA * _curScale).round());
    target.setU16(a('MotorCurrent'), (f.motorA * _curScale).round());
    target.setI16(
        a('MotorSpeed'), (scenario.rpmForKmh(kmh) * _rpmScale).round());
    target.setI16(a('VehSpeedKmh'), (kmh * 10).round());
    target.setI16(a('ThroOpening'), f.throttlePct.round());
    target.setU16(a('FwdDI'), 1);
    target.setU16(a('RevDI'), 0);
    // DISignal as on the owner's cart: bits 0, 2, 5 steady, bit 3 = forward,
    // bit 14 = parking brake released (active-low). The park brake is set
    // while stopped without throttle and released to drive.
    if (table.contains('DISignal')) {
      final parked = kmh < 0.1 && f.throttlePct == 0;
      target.setU16(a('DISignal'), 0x002D | (parked ? 0 : 0x4000));
    }
    final heat = (t / 60).clamp(0, 30);
    target.setI16(
        a('IGBTTemperature'), _base['IGBTTemperature']! + heat.round());
    target.setI16(a('MotorTemperature'),
        _base['MotorTemperature']! + (heat * 1.5).round());
    // SOC drops ~1 % per 4 minutes of this cycle; odo and runtime advance.
    target.setU16(a('BatBdiPercentage'),
        (_base['BatBdiPercentage']! - t * 100 / 240).round().clamp(0, 10000));
    if (t < _lastT) {
      _lastT = 0;
      _distKm = 0;
    }
    for (var x = _lastT; x < t; x += 0.1) {
      _distKm += scenario.at(x).kmh * ((t - x) < 0.1 ? (t - x) : 0.1) / 3600;
    }
    _lastT = t;
    target.setU32(
        a('TotalMeater'), _base['TotalMeater']! + (_distKm * 10).floor());
    target.setU32(a('OperatingTime'), _base['OperatingTime']! + t.floor());
    final mask = target.u32(_alarmStatus);
    target.setU32(
        _alarmStatus,
        f.uvCutbackAlarm
            ? mask | (1 << uvCutbackAlarmBit)
            : mask & ~(1 << uvCutbackAlarmBit));
  }
}
