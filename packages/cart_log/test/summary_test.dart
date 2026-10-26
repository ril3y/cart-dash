import 'package:cart_log/cart_log.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

final t0 = DateTime(2026, 10, 26, 20);
DateTime at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

List<SamplePoint> series(List<(num, double)> pts) =>
    [for (final (t, v) in pts) SamplePoint(at(t), value: v)];

void main() {
  const a = ChargeAnalyzer();
  final session = SessionRecord(
      id: 1,
      type: SessionTypes.charge,
      sim: false,
      startedAt: at(0),
      lastSeenAt: at(3600),
      endedAt: at(3600),
      startKnown: true,
      startSoc: 35);

  test('constant 10 A at 50 V for an hour: 10 Ah, 500 Wh', () {
    final amps = series([for (var t = 0; t <= 3600; t += 5) (t, 10.0)]);
    final volts = series([for (var t = 0; t <= 3600; t += 5) (t, 50.0)]);
    final m = a.summarize(session, {
      Keys.chargerAmps: amps,
      Keys.chargerVolts: volts,
    });
    expect(m[ChargeMetrics.ahIntegrated], closeTo(10, 1e-9));
    expect(m[ChargeMetrics.whIn], closeTo(500, 1e-9));
    expect(m[ChargeMetrics.durationS], 3600);
    expect(m[ChargeMetrics.peakA], 10);
    expect(m[ChargeMetrics.endV], 50);
    expect(m[ChargeMetrics.socStart], 35);
    expect(m[ChargeMetrics.coveredS], 3600);
  });

  test('a ramp integrates as a trapezoid; volts held between samples', () {
    // Amps 0 -> 20 over 1000 s (area 10000 A·s); volts only at 0 and 500.
    final amps = series([(0, 0.0), (1000, 20.0)]);
    final volts = series([(0, 48.0), (500, 52.0)]);
    const wide = ChargeAnalyzer(maxGap: Duration(hours: 1));
    final i = wide.integrate(amps, null);
    expect(i.area, closeTo(10000, 1e-9));
    // Product on the merged timeline: t=0: 0*48=0, t=500: 0*52=0 (amps held
    // at 0), t=1000: 20*52=1040.
    final w = wide.integrate(amps, volts);
    expect(w.area, closeTo(0 + (0 + 1040) / 2 * 500, 1e-9));
  });

  test('gaps longer than maxGap are not bridged', () {
    final amps = series([(0, 10.0), (60, 10.0), (600, 10.0), (660, 10.0)]);
    final i = a.integrate(amps, null);
    expect(i.area, closeTo(10 * 120, 1e-9));
    expect(i.covered, 120);
  });

  test('charger counter wins for Ah in; highest value even after a reset', () {
    final m = a.summarize(session, {
      Keys.chargerAmpHours:
          series([(0, 0.0), (1800, 40.0), (3500, 81.5), (3599, 0)]),
      Keys.chargerAmps: series([(0, 5.0), (60, 5.0)]),
    });
    expect(m[ChargeMetrics.ahCharger], 81.5);
    expect(chargeAhIn(m), 81.5);
    expect(chargeAhIn({ChargeMetrics.ahIntegrated: 3}), 3);
  });

  test('time per stage, AC volts, temperature, end SOC', () {
    final stage = [
      SamplePoint(at(0), text: 'bulk'),
      SamplePoint(at(60), text: 'bulk'),
      SamplePoint(at(1200), text: 'absorb'),
      SamplePoint(at(3000), text: 'equalize'),
    ];
    final m = a.summarize(session, {
      Keys.chargerStage: stage,
      Keys.chargerAcVolts: series([(0, 240.0), (100, 236.0), (200, 238.0)]),
      Keys.chargerBatteryTempC: series([(0, 20.0), (100, 27.0), (200, 25.0)]),
      Keys.chargerSocPct: series([(0, 35.0), (3600, 100.0)]),
    });
    expect(m[ChargeMetrics.stageS('bulk')], 1200);
    expect(m[ChargeMetrics.stageS('absorb')], 1800);
    expect(m[ChargeMetrics.stageS('equalize')], 600);
    expect(m[ChargeMetrics.acVAvg], closeTo(238, 1e-9));
    expect(m[ChargeMetrics.acVMin], 236);
    expect(m[ChargeMetrics.tempCMax], 27);
    expect(m[ChargeMetrics.tempCEnd], 25);
    expect(m[ChargeMetrics.socEnd], 100);
  });

  test('end volts: while current last flowed, not at rest', () {
    final m = a.summarize(session, {
      Keys.chargerVolts: series([(0, 50.0), (100, 62.4), (110, 52.4)]),
      Keys.chargerAmps: series([(0, 18.0), (100, 2.8), (110, 0.0)]),
    });
    expect(m[ChargeMetrics.endV], 62.4);
  });

  test('bands from stage samples', () {
    final b = bandsFrom(
        [
          SamplePoint(at(0), text: 'idle'),
          SamplePoint(at(10), text: 'bulk'),
          SamplePoint(at(20), text: 'bulk'),
          SamplePoint(at(100), text: 'absorb'),
        ],
        at(300),
        hidden: {'idle'});
    expect([
      for (final x in b) (x.label, x.from, x.to)
    ], [
      ('bulk', at(10), at(100)),
      ('absorb', at(100), at(300)),
    ]);
  });
}
