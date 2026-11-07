import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

void main() {
  group('conversions and tables', () {
    test('FwdSpeedLimit 5341 rpm = 25.5 mph -> "Speed cap 25"', () {
      expect(rpmToMph(5341), closeTo(25.55, 0.01));
      expect(mphToRpm(25), closeTo(5226, 1));
      expect(mphToRpm(20), closeTo(4181, 1));
      expect(speedCapLabel(), 'Speed cap 25');
      expect(LimitReason.speedCap.label(), 'Speed cap 25');
      // A lower cap changes the label (e.g. the 12 mph low-speed mode).
      expect(speedCapLabel(const LimitSettings(fwdSpeedLimitRpm: 2508)),
          'Speed cap 12');
    });

    test('motor current limit table (research-speed.md 2b)', () {
      expect(motorCurrentLimitA(0), 350);
      expect(motorCurrentLimitA(2400), 350);
      expect(motorCurrentLimitA(3000), 272.2);
      expect(motorCurrentLimitA(mphToRpm(12)), closeTo(336, 1));
      expect(motorCurrentLimitA(mphToRpm(15)), closeTo(263, 1));
      expect(motorCurrentLimitA(mphToRpm(20)), closeTo(211, 1));
      expect(motorCurrentLimitA(mphToRpm(25)), closeTo(167, 1));
      expect(motorCurrentLimitA(9000), 132.2);
      expect(motorCurrentLimitA(-3000), 272.2, reason: 'reverse uses |rpm|');
    });

    test('under-voltage derate 43.33 -> 40 V', () {
      expect(underVoltageDeratePct(50.4), 100);
      expect(underVoltageDeratePct(43.33), 100);
      expect(underVoltageDeratePct(42.83), closeTo(85, 0.01));
      expect(underVoltageDeratePct(42.33), 70);
      expect(underVoltageDeratePct(40.87), 20);
      expect(underVoltageDeratePct(40.00), 0);
      expect(underVoltageDeratePct(38), 0);
      expect(const LimitSettings().underVoltageStartV, 43.33);
    });

    test('interpolate rejects an empty table', () {
      expect(() => interpolate(const [], 1), throwsArgumentError);
    });
  });

  group('analyzeLimit on the scripted drive', () {
    LimitReason? reason(LimitInputs i) => analyzeLimit(i).reason;

    test('parked: nothing limits', () {
      final a = analyzeLimit(const LimitInputs(
          motorRpm: 0,
          motorCurrentA: 0,
          packVoltage: 50.4,
          packCurrentA: 0,
          throttlePct: 0,
          igbtTempC: 35,
          motorTempC: 30));
      expect(a.reason, isNull);
      expect(a.label, isNull);
      expect(a.all, isEmpty);
      expect(a.uvDeratePct, 100);
    });

    test('launch: 350 A at low speed with the pedal down = Power limited', () {
      final a = analyzeLimit(const LimitInputs(
          motorRpm: 500,
          motorCurrentA: 350,
          packVoltage: 47.2,
          packCurrentA: 210,
          throttlePct: 100));
      expect(a.reason, LimitReason.powerLimited);
      expect(a.label, 'Power limited');
      expect(a.packPowerKw, closeTo(9.91, 0.01));
    });

    test('20 mph creep: motor current on the tapered limit = Power limited',
        () {
      expect(
          reason(LimitInputs(
              motorRpm: mphToRpm(20),
              motorCurrentA: 205,
              packVoltage: 47.0,
              packCurrentA: 150,
              throttlePct: 100)),
          LimitReason.powerLimited);
      // Same current, half pedal: the driver is not asking for more.
      expect(
          reason(LimitInputs(
              motorRpm: mphToRpm(20),
              motorCurrentA: 205,
              packVoltage: 47.0,
              packCurrentA: 150,
              throttlePct: 50)),
          isNull);
    });

    test('pack current or power at its limit = Power limited', () {
      expect(
          reason(const LimitInputs(
              motorRpm: 1000,
              motorCurrentA: 100,
              packCurrentA: 240,
              throttlePct: 95)),
          LimitReason.powerLimited);
      expect(
          reason(const LimitInputs(
              motorRpm: 1000,
              motorCurrentA: 100,
              packVoltage: 48,
              packCurrentA: 195, // 9.36 kW of 9.6
              throttlePct: 95)),
          LimitReason.powerLimited);
    });

    test('at 24.9 mph with the pedal down = Speed cap 25 (beats power)', () {
      final a = analyzeLimit(LimitInputs(
          motorRpm: mphToRpm(24.9),
          motorCurrentA: 168,
          packVoltage: 47.8,
          packCurrentA: 95,
          throttlePct: 100));
      expect(a.reason, LimitReason.speedCap);
      expect(a.label, 'Speed cap 25');
      expect(a.all, [LimitReason.speedCap, LimitReason.powerLimited]);
    });

    test('25 mph cruise at 70 % pedal: no chip', () {
      expect(
          reason(LimitInputs(
              motorRpm: mphToRpm(25),
              motorCurrentA: 140,
              packVoltage: 48,
              packCurrentA: 80,
              throttlePct: 70)),
          isNull);
    });

    test('hill: a light sag below 43.33 V while drawing = Voltage sag', () {
      final a = analyzeLimit(LimitInputs(
          motorRpm: mphToRpm(18),
          motorCurrentA: 320,
          packVoltage: 43.1,
          packCurrentA: 250,
          throttlePct: 100));
      expect(a.reason, LimitReason.voltageSag);
      expect(a.label, 'Voltage sag');
      expect(a.uvDeratePct, closeTo(93.1, 0.1));
      expect(a.all, contains(LimitReason.powerLimited));
    });

    test('deep sag below 42.33 V while drawing = Battery sag', () {
      final a = analyzeLimit(const LimitInputs(
          motorRpm: 3000,
          motorCurrentA: 320,
          packVoltage: 42.0,
          packCurrentA: 260,
          throttlePct: 100));
      expect(a.reason, LimitReason.batterySag);
      expect(a.all, isNot(contains(LimitReason.voltageSag)));
    });

    test('low voltage during regen is not sag', () {
      expect(
          reason(const LimitInputs(
              motorRpm: 3000,
              motorCurrentA: 60,
              packVoltage: 43.0,
              packCurrentA: -40,
              throttlePct: 0)),
          isNull);
    });

    test('UnderVoltageCutback alarm or a live derate below 100 % = sag', () {
      expect(reason(const LimitInputs(activeAlarmCodes: {23})),
          LimitReason.batterySag);
      expect(reason(const LimitInputs(uvDegradeCoeffPct: 90)),
          LimitReason.voltageSag);
      expect(reason(const LimitInputs(uvDegradeCoeffPct: 70)),
          LimitReason.batterySag);
      expect(reason(const LimitInputs(uvDegradeCoeffPct: 100)), isNull);
    });

    test('thermal: cutback alarms or hot temperatures, highest priority', () {
      for (final code in kThermalAlarmCodes) {
        expect(
            reason(LimitInputs(activeAlarmCodes: {code})), LimitReason.thermal,
            reason: 'alarm $code');
      }
      expect(reason(const LimitInputs(igbtTempC: 80)), LimitReason.thermal);
      expect(reason(const LimitInputs(motorTempC: 141)), LimitReason.thermal);
      expect(reason(const LimitInputs(igbtTempC: 79, motorTempC: 139)), isNull);
      final a = analyzeLimit(LimitInputs(
          motorRpm: mphToRpm(25),
          motorCurrentA: 170,
          packVoltage: 43.0,
          packCurrentA: 200,
          throttlePct: 100,
          igbtTempC: 90));
      expect(a.all, [
        LimitReason.thermal,
        LimitReason.voltageSag,
        LimitReason.speedCap,
        LimitReason.powerLimited,
      ]);
      expect(a.label, 'Thermal');
    });

    test('missing inputs never fire a rule', () {
      expect(reason(const LimitInputs()), isNull);
      expect(reason(const LimitInputs(throttlePct: 100)), isNull);
    });
  });

  group('LimitReasonFilter', () {
    final t0 = DateTime.utc(2026, 10, 17, 12);
    DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

    test('shows at once, holds 1.5 s after it ends', () {
      final f = LimitReasonFilter();
      expect(f.update(null, at(0)), isNull);
      expect(f.update(LimitReason.powerLimited, at(100)),
          LimitReason.powerLimited);
      expect(f.update(null, at(200)), LimitReason.powerLimited);
      expect(f.update(null, at(1500)), LimitReason.powerLimited);
      expect(f.update(null, at(1700)), isNull);
    });

    test('higher priority replaces at once; lower waits for the hold', () {
      final f = LimitReasonFilter();
      f.update(LimitReason.powerLimited, at(0));
      expect(f.update(LimitReason.batterySag, at(100)), LimitReason.batterySag);
      expect(
          f.update(LimitReason.powerLimited, at(200)), LimitReason.batterySag);
      expect(f.update(LimitReason.powerLimited, at(1700)),
          LimitReason.powerLimited);
      f.reset();
      expect(f.shown, isNull);
    });

    test('a flickering reason stays shown', () {
      final f = LimitReasonFilter();
      for (var ms = 0; ms < 5000; ms += 100) {
        final raw = (ms ~/ 100).isEven ? LimitReason.speedCap : null;
        expect(f.update(raw, at(ms)), LimitReason.speedCap);
      }
    });
  });
}
