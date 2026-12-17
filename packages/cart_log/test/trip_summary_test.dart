import 'package:cart_log/cart_log.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

final t0 = DateTime(2026, 10, 26, 9);
DateTime at(num s) => t0.add(Duration(milliseconds: (s * 1000).round()));

List<SamplePoint> series(List<(num, double)> pts) =>
    [for (final (t, v) in pts) SamplePoint(at(t), value: v)];

List<SamplePoint> every(int seconds, double Function(int t) f,
        {int step = 1}) =>
    [for (var t = 0; t <= seconds; t += step) SamplePoint(at(t), value: f(t))];

SessionRecord trip(int seconds, {double? startSoc}) => SessionRecord(
    id: 1,
    type: SessionTypes.trip,
    sim: false,
    startedAt: at(0),
    lastSeenAt: at(seconds),
    endedAt: at(seconds),
    startKnown: true,
    startSoc: startSoc);

void main() {
  const a = TripAnalyzer();

  test('50 A at 50 V for an hour, 10 mi on the odometer: 2.5 kWh, 250 Wh/mi',
      () {
    final m = a.summarize(trip(3600, startSoc: 90), {
      Keys.packVoltage: every(3600, (_) => 50, step: 5),
      Keys.packCurrent: every(3600, (_) => 50, step: 5),
      Keys.ctrlOdometerKm: series([(0, 100.0), (3600, 100 + 16.09344)]),
      Keys.speedMph: every(3600, (_) => 10, step: 5),
      Keys.packSocPct: series([(0, 90.0), (3600, 60.0)]),
    });
    expect(m[TripMetrics.whOut], closeTo(2500, 1e-6));
    expect(m[TripMetrics.ahOut], closeTo(50, 1e-6));
    expect(m[TripMetrics.whRegen], 0);
    expect(m[TripMetrics.whNet], closeTo(2500, 1e-6));
    expect(m[TripMetrics.distanceM], closeTo(16093.44, 1e-6));
    expect(m[TripMetrics.distanceSource], 1);
    expect(m[TripMetrics.whPerMi], closeTo(250, 1e-6));
    expect(m[TripMetrics.movingS], 3600);
    expect(m[TripMetrics.avgMph], closeTo(10, 1e-6));
    expect(m[TripMetrics.maxMph], 10);
    expect(m[TripMetrics.socStart], 90);
    expect(m[TripMetrics.socEnd], 60);
    expect(m[TripMetrics.durationS], 3600);
  });

  test("SOC from the dash's estimate; the BDI only for old trips", () {
    // The controller's BDI frozen at 87.5 (2026-11-06), the trip started
    // before the estimate was seeded, so the stored start is the BDI.
    final m = a.summarize(trip(600, startSoc: 87.5), {
      Keys.packSocPct: series([(0, 87.5), (600, 87.5)]),
      Keys.batterySocPct: series([(5, 71.0), (600, 64.5)]),
    });
    expect(m[TripMetrics.socStart], 71);
    expect(m[TripMetrics.socEnd], 64.5);
    // A trip stored before battery.soc_pct was recorded still summarises.
    final old = a.summarize(trip(600, startSoc: 90), {
      Keys.packSocPct: series([(0, 90.0), (600, 85.0)]),
    });
    expect(old[TripMetrics.socStart], 90);
    expect(old[TripMetrics.socEnd], 85);
  });

  test('regen is summed apart; net = out − regen; held values, no trapezoid',
      () {
    // 100 s at +40 A then 100 s at −20 A, 50 V throughout.
    final m = a.summarize(trip(200), {
      Keys.packVoltage: series([(0, 50.0)]),
      Keys.packCurrent: series([(0, 40.0), (100, -20.0)]),
    });
    // The volts are held from t=0, amps until the next sample, the last to
    // the end; but no interval longer than maxGap (30 s) counts.
    expect(m[TripMetrics.whOut], 0, reason: '100 s silences are gaps');
    final dense = a.summarize(trip(200), {
      Keys.packVoltage: every(200, (_) => 50, step: 10),
      Keys.packCurrent: every(200, (t) => t < 100 ? 40 : -20, step: 10),
    });
    expect(dense[TripMetrics.whOut], closeTo(50 * 40 * 100 / 3600, 1e-9));
    expect(dense[TripMetrics.whRegen], closeTo(50 * 20 * 100 / 3600, 1e-9));
    expect(
        dense[TripMetrics.whNet], closeTo(50 * (40 - 20) * 100 / 3600, 1e-9));
    expect(dense[TripMetrics.ahRegen], closeTo(20 * 100 / 3600, 1e-9));
    expect(dense[TripMetrics.peakRegenA], 20);
  });

  test("the profile's current sign is applied", () {
    const inv = TripAnalyzer(legacy: LegacyPackMap(invertPackCurrent: true));
    final m = inv.summarize(trip(100), {
      Keys.packVoltage: every(100, (_) => 50, step: 10),
      Keys.packCurrent: every(100, (_) => -30, step: 10),
    });
    expect(m[TripMetrics.peakA], 30);
    expect(m[TripMetrics.whRegen], 0);
  });

  test('sag: the lowest voltage while drawing, not at rest', () {
    final m = a.summarize(trip(10), {
      Keys.packVoltage: series(
          [(0, 51.0), (1, 47.2), (2, 46.1), (3, 45.8), (4, 50.6), (10, 50.8)]),
      Keys.packCurrent: series(
          [(0, 0.0), (1, 80.0), (2, 120.0), (3, 10.0), (4, 2.0), (10, 0.0)]),
    });
    // 45.8 V came with only 10 A: not under load.
    expect(m[TripMetrics.minVLoad], 46.1);
    expect(m[TripMetrics.vRestStart], 51.0);
    expect(m[TripMetrics.vRestEnd], 50.8);
  });

  test('minVLoadAt: when the sag was, by the same rule as minVLoad', () {
    final rec = {
      Keys.packVoltage: series(
          [(0, 51.0), (1, 47.2), (2, 46.1), (3, 45.8), (4, 50.6), (10, 50.8)]),
      Keys.packCurrent: series(
          [(0, 0.0), (1, 80.0), (2, 120.0), (3, 10.0), (4, 2.0), (10, 0.0)]),
    };
    expect(a.summarize(trip(10), rec)[TripMetrics.minVLoad], 46.1);
    // 46.1 V at 2 s; 45.8 V at 3 s came with only 10 A.
    expect(a.minVLoadAt(rec), (at: at(2), part: 0));
    // Never under load, or no current: no moment.
    expect(
        a.minVLoadAt({
          Keys.packVoltage: series([(0, 51.0), (1, 50.0)]),
          Keys.packCurrent: series([(0, 0.0), (1, 5.0)]),
        }),
        isNull);
    expect(
        a.minVLoadAt({
          Keys.packVoltage: series([(0, 51.0)])
        }),
        isNull);
    // A tie keeps the earliest moment.
    expect(
        a.minVLoadAt({
          Keys.packVoltage: series([(0, 47.0), (5, 47.0)]),
          Keys.packCurrent: series([(0, 90.0), (5, 90.0)]),
        }),
        (at: at(0), part: 0));
    // The part comes with it: a second recording part's sag is in part 1.
    SamplePoint inPart(num t, double v, int part) =>
        SamplePoint(at(t), value: v, part: part);
    expect(
        a.minVLoadAt({
          Keys.packVoltage: [inPart(0, 48.0, 0), inPart(0, 46.5, 1)],
          Keys.packCurrent: [inPart(0, 90.0, 0), inPart(0, 90.0, 1)],
        }),
        (at: at(0), part: 1));
  });

  test('resistance: median −ΔV/ΔI over current steps, only with enough', () {
    // A 25 mΩ pack: V = 51 − 0.025·I, current stepping 0 ↔ 100 A each
    // second, one odd step (a reading lag) in the middle.
    final volts = <(num, double)>[], amps = <(num, double)>[];
    for (var t = 0; t < 12; t++) {
      final i = t.isEven ? 0.0 : 100.0;
      amps.add((t, i));
      volts.add((t, t == 5 ? 51 - 0.025 * i + 1.5 : 51 - 0.025 * i));
    }
    final m = a.summarize(trip(12), {
      Keys.packVoltage: series(volts),
      Keys.packCurrent: series(amps),
    });
    expect(m[TripMetrics.rPackMohm], closeTo(25, 1e-6));
    expect(m[TripMetrics.rSteps], greaterThanOrEqualTo(5));

    // Two steps only: no estimate.
    final few = a.summarize(trip(3), {
      Keys.packVoltage: series([(0, 51.0), (1, 48.5), (2, 51.0)]),
      Keys.packCurrent: series([(0, 0.0), (1, 100.0), (2, 0.0)]),
    });
    expect(few.containsKey(TripMetrics.rPackMohm), isFalse);
  });

  test('steps further apart than 2 s or smaller than 30 A do not count', () {
    final r = a.resistance([
      for (var t = 0; t < 10; t++)
        (at(t * 5), 51.0 - (t.isOdd ? 2.5 : 0), t.isOdd ? 100.0 : 0.0),
    ]);
    expect(r, isNull);
    final small = a.resistance([
      for (var t = 0; t < 10; t++)
        (at(t), 51.0 - (t.isOdd ? 0.5 : 0), t.isOdd ? 20.0 : 0.0),
    ]);
    expect(small, isNull);
  });

  test('distance from GPS without an odometer; parked jitter adds nothing', () {
    final lat = <(num, double)>[], lon = <(num, double)>[];
    // Jitter of ±3 m for a minute.
    for (var t = 0; t < 60; t++) {
      lat.add((t, 40 + (t.isEven ? 0.00003 : -0.00003)));
      lon.add((t, -75.0));
    }
    // Then 1 km north.
    for (var t = 60; t <= 160; t++) {
      lat.add((t, 40 + 0.0089932 * (t - 60) / 100));
      lon.add((t, -75.0));
    }
    final m = a.summarize(trip(160), {
      Keys.gpsLat: series(lat),
      Keys.gpsLon: series(lon),
    });
    expect(m[TripMetrics.distanceSource], 2);
    expect(m[TripMetrics.distanceM], closeTo(1000, 15));
  });

  test('an odometer jump is not believed', () {
    final d = TripDistance()
      ..odometer(100, at(0))
      ..odometer(100.1, at(10))
      ..odometer(5000, at(20))
      ..odometer(5000.1, at(30));
    expect(d.meters, closeTo(200, 1e-6));
  });

  test('no current: no energy figures, and the gap says so', () {
    final m = a.summarize(trip(60), {
      Keys.packVoltage: every(60, (_) => 50),
      Keys.speedMph: every(60, (_) => 10),
    });
    expect(m.containsKey(TripMetrics.whOut), isFalse);
    expect(m.containsKey(TripMetrics.whPerMi), isFalse);
    final gaps = TripCapabilities.gaps(
        (k) => k == Keys.packVoltage || k == Keys.speedMph);
    expect(gaps.map((g) => g.id),
        containsAll(['current', 'distance', 'soc', 'temps', 'route']));
    expect(gaps.first.text, contains('No pack current'));
  });

  test('max temperatures', () {
    final m = a.summarize(trip(60), {
      Keys.ctrlMotorTempC: series([(0, 30.0), (30, 52.0), (60, 50.0)]),
      Keys.ctrlIgbtTempC: series([(0, 28.0), (60, 41.0)]),
    });
    expect(m[TripMetrics.motorTempMax], 52);
    expect(m[TripMetrics.ctrlTempMax], 41);
  });
}
