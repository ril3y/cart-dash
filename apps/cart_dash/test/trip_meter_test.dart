import 'dart:convert';

import 'package:cart_dash/src/trip/trip_meter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const cfg = TripConfig(usableWh: 5280, defaultWhPerMile: 150);
const kmPerMile = 1.609344;
final t0 = DateTime(2026, 10, 17, 9);

/// Feeds [seconds] of samples every [step] from [from], [f] giving the
/// values at each second offset; returns the time after the last sample.
DateTime drive(
  TripMeter m,
  DateTime from,
  double seconds,
  TripSample Function(DateTime at, double t) f, {
  double step = .1,
}) {
  var t = 0.0;
  while (t <= seconds + 1e-9) {
    m.add(f(from.add(Duration(microseconds: (t * 1e6).round())), t));
    t += step;
  }
  return from.add(Duration(microseconds: (seconds * 1e6).round()));
}

TripSample s(DateTime at,
        {double? mph,
        double? odo,
        double? v = 48,
        double? a,
        double? soc,
        bool? charging = false,
        bool? plugged = false,
        DateTime? completed}) =>
    TripSample(
        at: at,
        speedMph: mph,
        odometerKm: odo,
        packVolts: v,
        packAmps: a,
        socPct: soc,
        charging: charging,
        pluggedIn: plugged,
        chargeCompletedAt: completed);

void main() {
  group('energy', () {
    test('V x A x dt: 100 A at 48 V for an hour is 100 Ah, 4.8 kWh', () {
      final m = TripMeter(cfg);
      // Seconds-apart samples for an hour.
      drive(m, t0, 3600, (at, _) => s(at, a: 100), step: 1);
      expect(m.drive.ahOut, closeTo(100, .01));
      expect(m.drive.whOut, closeTo(4800, .5));
      expect(m.drive.whIn, 0);
      expect(m.sinceCharge.whOut, closeTo(4800, .5));
    });

    test('regen is counted separately: out, in, net, share', () {
      final m = TripMeter(cfg);
      final t1 = drive(m, t0, 60, (at, _) => s(at, a: 120, v: 47));
      drive(m, t1, 30, (at, _) => s(at, a: -40, v: 51));
      expect(m.drive.ahOut, closeTo(120 * 60 / 3600, .01));
      expect(m.drive.ahIn, closeTo(40 * 30 / 3600, .01));
      expect(m.drive.whOut, closeTo(47 * 120 * 60 / 3600, .5));
      expect(m.drive.whIn, closeTo(51 * 40 * 30 / 3600, .5));
      expect(m.drive.whNet, closeTo(m.drive.whOut - m.drive.whIn, 1e-9));
      expect(
          m.drive.regenPct, closeTo(m.drive.whIn / m.drive.whOut * 100, 1e-9));
    });

    test('stale (null) values, long gaps and the first sample: not integrated',
        () {
      final m = TripMeter(cfg);
      m.add(s(t0, a: 100)); // first: no dt
      m.add(s(t0.add(const Duration(seconds: 1)), a: null)); // stale A
      m.add(s(t0.add(const Duration(seconds: 2)), a: 100, v: null));
      expect(m.drive.whOut, 0);
      // A 5 s gap is not integrated; the next 1 s is.
      m.add(s(t0.add(const Duration(seconds: 7)), a: 100));
      expect(m.drive.whOut, 0);
      m.add(s(t0.add(const Duration(seconds: 8)), a: 100));
      expect(m.drive.whOut, closeTo(48 * 100 / 3600, 1e-9));
    });

    test('implausible currents (outside -500..700 A) are rejected', () {
      final m = TripMeter(cfg);
      m.add(s(t0, a: 0));
      m.add(s(t0.add(const Duration(seconds: 1)), a: 900));
      m.add(s(t0.add(const Duration(seconds: 2)), a: -650));
      expect(m.drive.ahOut, 0);
      expect(m.drive.ahIn, 0);
      m.add(s(t0.add(const Duration(seconds: 3)), a: 700));
      expect(m.drive.ahOut, closeTo(700 / 3600, 1e-9));
    });

    test('nothing counts while charging or plugged in', () {
      final m = TripMeter(cfg);
      drive(m, t0, 60, (at, _) => s(at, a: -20, mph: 0, charging: true));
      expect(m.drive.whIn, 0);
      drive(m, t0.add(const Duration(minutes: 2)), 60,
          (at, _) => s(at, a: -3, charging: false, plugged: true));
      expect(m.drive.whIn, 0);
      // Stale charger flags (null) after an unplug do not block the trip.
      drive(m, t0.add(const Duration(minutes: 4)), 10,
          (at, _) => s(at, a: 50, charging: null, plugged: null));
      expect(m.drive.whOut, greaterThan(0));
    });
  });

  group('distance', () {
    test('speed alone (no odometer): integrated, with moving time', () {
      final m = TripMeter(cfg);
      drive(m, t0, 360, (at, _) => s(at, mph: 20)); // 6 min at 20 mph
      expect(m.drive.miles, closeTo(2, .01));
      expect(m.drive.movingTime.inSeconds, closeTo(360, 1));
      expect(m.drive.avgMph, closeTo(20, .1));
    });

    test('reverse counts by magnitude; creep under 1 mph is not moving', () {
      final m = TripMeter(cfg);
      drive(m, t0, 60, (at, _) => s(at, mph: -6));
      expect(m.drive.miles, closeTo(.1, .002));
      final t = m.drive.movingTime;
      drive(
          m, t0.add(const Duration(minutes: 2)), 60, (at, _) => s(at, mph: .5));
      expect(m.drive.movingTime, t);
    });

    test('the odometer wins over a mis-calibrated speed', () {
      final m = TripMeter(cfg);
      // Speed reads 10 % high; the odometer counts true 18 mph in 0.1 km
      // steps once a second.
      drive(m, t0, 600, (at, t) {
        final trueKm = 18 * kmPerMile * t / 3600;
        final odo = 1000 + (trueKm * 10).floor() / 10;
        return s(at, mph: 19.8, odo: (t * 10).round() % 10 == 0 ? odo : null);
      });
      expect(m.drive.miles, closeTo(3, .07)); // true 3.0, speed says 3.3
    });

    test('stuck or stale odometer: speed carries on (fallback)', () {
      final m = TripMeter(cfg);
      drive(m, t0, 360, (at, _) => s(at, mph: 20, odo: 500)); // never moves
      expect(m.drive.miles, closeTo(2, .01));
    });

    test('an implausible odometer jump is not believed', () {
      final m = TripMeter(cfg);
      m.add(s(t0, mph: 10, odo: 500));
      m.add(s(t0.add(const Duration(seconds: 1)), mph: 10, odo: 512)); // 12 km
      expect(m.drive.miles, closeTo(10 / 3600, 1e-6));
      m.add(s(t0.add(const Duration(seconds: 2)), mph: 10, odo: 511)); // back
      expect(m.drive.miles, closeTo(20 / 3600, 1e-6));
    });

    test('distance is not counted across a gap', () {
      final m = TripMeter(cfg);
      m.add(s(t0, mph: 10, odo: 500));
      m.add(s(t0.add(const Duration(minutes: 5)), mph: 10, odo: 501.3));
      expect(m.drive.miles, 0);
    });
  });

  group('resets', () {
    test('key off for over 30 min ends This drive, not Since charge', () {
      final m = TripMeter(cfg, startedAt: t0);
      final t1 = drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80));
      final miles = m.drive.miles;
      // 20 min off: same drive.
      drive(m, t1.add(const Duration(minutes: 20)), 1,
          (at, _) => s(at, mph: 0, a: 0));
      expect(m.drive.miles, miles);
      // Charger-only samples (no controller data) do not count as data.
      final t2 = t1.add(const Duration(minutes: 21));
      m.add(
          TripSample(at: t2.add(const Duration(minutes: 20)), charging: false));
      // 31 min after the last controller data: new drive.
      final back = t2.add(const Duration(minutes: 32));
      m.add(s(back, mph: 0, a: 0));
      expect(m.drive.miles, 0);
      expect(m.drive.startedAt, back);
      expect(m.sinceCharge.miles, closeTo(miles, 1e-9));
      expect(m.sinceCharge.startedAt, t0);
    });

    test('a completed charge resets both; a partial one neither', () {
      final m = TripMeter(cfg, startedAt: t0);
      final t1 = drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80, soc: 70));
      // Partial: stops at 80 %, no outcome complete.
      final t2 = drive(m, t1.add(const Duration(seconds: 1)), 10,
          (at, _) => s(at, soc: 80, charging: true, plugged: true));
      m.add(s(t2.add(const Duration(seconds: 1)), soc: 80, plugged: true));
      expect(m.sinceCharge.miles, greaterThan(0));
      // A percentage of 100 is not a completed charge (a charger says 100
      // from plug-in, 2026-12-14).
      final t3 = drive(m, t2.add(const Duration(seconds: 5)), 10,
          (at, _) => s(at, soc: 100, charging: true, plugged: true));
      m.add(s(t3.add(const Duration(seconds: 1)), soc: 100, plugged: true));
      expect(m.sinceCharge.miles, greaterThan(0));
      // Its device says complete.
      final done = t3.add(const Duration(seconds: 2));
      final before = m.resets;
      m.add(s(done.add(const Duration(seconds: 1)),
          soc: 96, plugged: true, completed: done));
      expect(m.resets, greaterThan(before));
      expect(m.sinceCharge.miles, 0);
      expect(m.sinceCharge.startedAt, done);
      expect(m.drive.startedAt, done);
      // The same outcome again (it stays on the bus): no second reset.
      final again = m.resets;
      m.add(s(done.add(const Duration(seconds: 2)),
          soc: 96, plugged: true, completed: done));
      expect(m.resets, again);
    });

    test('chargeSeen: false when fresh, true after a completed charge', () {
      final m = TripMeter(cfg, startedAt: t0);
      expect(m.chargeSeen, isFalse);
      expect(TripMeter.fromJson(cfg, m.toJson()).chargeSeen, isFalse);
      final legacy = m.toJson()..remove('chargeSeen');
      expect(TripMeter.fromJson(cfg, legacy).chargeSeen, isFalse);
      final t1 = drive(
          m, t0, 10, (at, _) => s(at, soc: 100, charging: true, plugged: true));
      expect(m.chargeSeen, isFalse);
      m.add(s(t1.add(const Duration(seconds: 1)),
          soc: 100, plugged: true, completed: t1));
      expect(m.chargeSeen, isTrue);
      expect(TripMeter.fromJson(cfg, m.toJson()).chargeSeen, isTrue);
    });

    test('a saved meter does not take a completion older than its start', () {
      final m = TripMeter(cfg, startedAt: t0);
      drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80, soc: 70));
      final restored =
          TripMeter.fromJson(cfg, m.toJson()..remove('completionTaken'));
      final miles = restored.sinceCharge.miles;
      restored.add(s(t0.add(const Duration(minutes: 2)),
          soc: 70, completed: t0.subtract(const Duration(hours: 1))));
      expect(restored.sinceCharge.miles, miles);
      expect(restored.chargeSeen, isFalse);
    });

    test('...nor one inside the interval it had already counted', () {
      final m = TripMeter(cfg, startedAt: t0);
      final t1 = drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80, soc: 70));
      final restored =
          TripMeter.fromJson(cfg, m.toJson()..remove('completionTaken'));
      final miles = restored.sinceCharge.miles;
      expect(miles, greaterThan(0));
      restored.add(s(t1.add(const Duration(minutes: 1)),
          soc: 70, completed: t0.add(const Duration(seconds: 30))));
      expect(restored.sinceCharge.miles, miles);
      // A completion after it is new.
      final done = t1.add(const Duration(minutes: 2));
      restored.add(s(done.add(const Duration(seconds: 1)),
          soc: 96, plugged: true, completed: done));
      expect(restored.sinceCharge.startedAt, done);
      expect(restored.chargeInferred, isFalse);
    });

    test(
        'review 2026-12-14: a device completion on wake is not also inferred '
        'from the SOC jump (Codex probe)', () {
      final m = TripMeter(cfg, startedAt: t0);
      m.add(s(t0, mph: 0, a: 1, soc: 30));
      final wake = t0.add(const Duration(hours: 1));
      m.add(s(wake,
          mph: 0,
          a: 1,
          soc: 99,
          completed: wake.subtract(const Duration(seconds: 1))));
      expect(m.chargeInferred, isFalse);
      expect(
          m.sinceCharge.startedAt, wake.subtract(const Duration(seconds: 1)));
    });

    test('...nor when the pack stays plugged in until a later sample', () {
      final m = TripMeter(cfg, startedAt: t0);
      m.add(s(t0, mph: 0, a: 1, soc: 30));
      final wake = t0.add(const Duration(hours: 1));
      final done = wake.subtract(const Duration(seconds: 1));
      m.add(s(wake, mph: 0, a: 1, soc: 99, plugged: true, completed: done));
      m.add(s(wake.add(const Duration(minutes: 5)),
          mph: 0, a: 1, soc: 99, completed: done));
      expect(m.chargeInferred, isFalse);
      expect(m.sinceCharge.startedAt, done);
    });

    test(
        'review 2026-12-14: the device completion one sample after the '
        'inference confirms it; miles since wake are kept', () {
      final m = TripMeter(cfg, startedAt: t0);
      m.add(s(t0, mph: 0, a: 1, soc: 30));
      final wake = t0.add(const Duration(hours: 1));
      final done = wake.subtract(const Duration(seconds: 1));
      final t1 = drive(m, wake, 30, (at, _) => s(at, mph: 20, a: 50, soc: 99));
      expect(m.chargeInferred, isTrue);
      final miles = m.sinceCharge.miles;
      m.add(s(t1.add(const Duration(milliseconds: 100)),
          mph: 20, a: 50, soc: 99, completed: done));
      expect(m.chargeInferred, isFalse);
      expect(m.sinceCharge.startedAt, done);
      expect(m.sinceCharge.miles, greaterThanOrEqualTo(miles));
      // An unrelated older completion later: still rejected.
      m.add(s(t1.add(const Duration(milliseconds: 200)),
          mph: 20,
          a: 50,
          soc: 99,
          completed: t0.subtract(const Duration(days: 1))));
      expect(m.sinceCharge.startedAt, done);
      expect(m.chargeInferred, isFalse);
    });

    test('...but one from before the key-off gap does not confirm it', () {
      final m = TripMeter(cfg, startedAt: t0);
      m.add(s(t0, mph: 0, a: 1, soc: 30));
      final wake = t0.add(const Duration(hours: 1));
      m.add(s(wake, mph: 0, a: 1, soc: 99));
      expect(m.chargeInferred, isTrue);
      m.add(s(wake.add(const Duration(milliseconds: 100)),
          mph: 0,
          a: 1,
          soc: 99,
          completed: t0.subtract(const Duration(minutes: 1))));
      expect(m.chargeInferred, isTrue);
      expect(m.sinceCharge.startedAt, wake);
    });

    test('charged while the dash was off: the SOC jump after key off', () {
      final m = TripMeter(cfg, startedAt: t0);
      final t1 = drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80, soc: 42));
      final back = t1.add(const Duration(hours: 9));
      // Speed first, SOC on a later sample (slow lane).
      m.add(s(back, mph: 0));
      expect(m.sinceCharge.startedAt, t0);
      final soc = back.add(const Duration(seconds: 1));
      m.add(s(soc, mph: 0, soc: 99));
      expect(m.sinceCharge.startedAt, soc);
      expect(m.sinceCharge.miles, 0);
      expect(m.chargeInferred, isTrue,
          reason: 'inferred, not a charge its device reported');
    });

    test('no SOC jump after key off: Since charge keeps going', () {
      final m = TripMeter(cfg, startedAt: t0);
      final t1 = drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80, soc: 90));
      m.add(s(t1.add(const Duration(hours: 2)), mph: 0, soc: 96));
      expect(m.sinceCharge.startedAt, t0);
    });

    test('manual reset of This drive', () {
      final m = TripMeter(cfg, startedAt: t0);
      final t1 = drive(m, t0, 60, (at, _) => s(at, mph: 20, a: 80));
      m.resetDrive(t1);
      expect(m.drive.miles, 0);
      expect(m.drive.whOut, 0);
      expect(m.sinceCharge.miles, greaterThan(.3));
    });
  });

  group('range', () {
    test('null until meaningful: no SOC (unknown or stale)', () {
      final m = TripMeter(cfg);
      expect(m.rangeMiles(null), isNull);
      expect(
          TripMeter(const TripConfig(usableWh: 0, defaultWhPerMile: 150))
              .rangeMiles(80),
          isNull);
    });

    test('the default Wh/mi until a mile has been driven, then the learned',
        () {
      final m = TripMeter(cfg);
      expect(m.recentWhPerMile, isNull);
      expect(m.rangeMiles(50), closeTo(.5 * 5280 / 150, 1e-9));
      // 20 mph at 100 A, 48 V: 4800 W / 20 mph = 240 Wh/mi.
      drive(m, t0, 90, (at, _) => s(at, mph: 20, a: 100)); // 0.5 mi
      expect(m.recentWhPerMile, isNull);
      drive(m, t0.add(const Duration(seconds: 91)), 120,
          (at, _) => s(at, mph: 20, a: 100));
      expect(m.learnedMiles, greaterThanOrEqualTo(1));
      expect(m.recentWhPerMile, closeTo(240, 3));
      expect(m.rangeMiles(50), closeTo(.5 * 5280 / m.recentWhPerMile!, 1e-9));
    });

    test('recent Wh/mi follows a change in driving', () {
      final m = TripMeter(cfg);
      final t1 = drive(m, t0, 1800, (at, _) => s(at, mph: 20, a: 100),
          step: .5); // 10 mi at 240
      drive(m, t1.add(const Duration(milliseconds: 500)), 1800,
          (at, _) => s(at, mph: 20, a: 50),
          step: .5); // 10 mi at 120
      expect(m.recentWhPerMile, lessThan(170));
      expect(m.recentWhPerMile, greaterThan(120));
    });

    test(
        'review 2026-12-14: miles without pack volts/amps do not inflate the '
        'range (Codex probe: was 20 -> 98 mi)', () {
      const c6 = TripConfig(usableWh: 6000, defaultWhPerMile: 150);
      final m = TripMeter(c6);
      // 1 mi at 20 mph, 50 V x 60 A = 3000 W: 150 Wh/mi.
      final t1 =
          drive(m, t0, 180, (at, _) => s(at, mph: 20, v: 50, a: 60), step: .5);
      expect(m.rangeMiles(50), closeTo(20, .5));
      // 4 more miles, speed only (pack data missing or stale).
      final t2 = drive(m, t1.add(const Duration(milliseconds: 500)), 720,
          (at, _) => s(at, mph: 20, v: null, a: null),
          step: .5);
      expect(m.rangeMiles(50), closeTo(20, .5), reason: 'basis kept');
      expect(m.drive.miles, closeTo(5, .05));
      expect(m.drive.meteredMiles, closeTo(1, .02));
      expect(m.drive.energyCoverage, closeTo(.2, .01));
      expect(m.drive.whPerMile, closeTo(150, 2),
          reason: 'over the metered mile only');
      // Pack data back: learning resumes from metered miles only.
      drive(m, t2.add(const Duration(milliseconds: 500)), 360,
          (at, _) => s(at, mph: 20, v: 50, a: 120),
          step: .5); // 2 mi at 300 Wh/mi
      expect(m.recentWhPerMile, greaterThan(200));
      expect(m.drive.meteredMiles, closeTo(3, .03));
    });

    for (final step in [.1, .05]) {
      test(
          'review 2026-12-14: the odometer first read mid-drive does not '
          'corrupt metered miles (step ${step * 1000} m)', () {
        const c6 = TripConfig(usableWh: 6000, defaultWhPerMile: 150);
        final m = TripMeter(c6);
        // 1 metered mile; the odometer appears on the last sample.
        final t1 = drive(
            m,
            t0,
            180,
            (at, t) =>
                s(at, mph: 20, v: 50, a: 60, odo: t >= 180 ? 100.0 : null),
            step: .5);
        // Then a step, speed still there, no pack data.
        m.add(s(t1.add(const Duration(milliseconds: 500)),
            mph: 20, v: null, a: null, odo: 100.0));
        m.add(s(t1.add(const Duration(seconds: 1)),
            mph: 20, v: null, a: null, odo: 100.0 + step));
        expect(m.drive.meteredMiles, lessThanOrEqualTo(m.drive.miles + 1e-9));
        expect(m.drive.meteredMiles, closeTo(1, .02));
        expect(m.rangeMiles(50), closeTo(20, .5));
      });
    }

    test('energy without speed is counted, but not learned per mile', () {
      final m = TripMeter(cfg);
      drive(m, t0, 360, (at, _) => s(at, mph: null, a: 100), step: .5);
      expect(m.drive.whOut, closeTo(48 * 100 * .1, 1));
      expect(m.drive.whPerMile, isNull);
      expect(m.learnedMiles, 0);
    });

    test('an odometer step is metered in the share its speed estimate was', () {
      final m = TripMeter(cfg);
      // Speed reads 10 % low; half the time without pack data.
      var odo = 100.0;
      var t = t0;
      for (var i = 0; i < 40; i++) {
        final pack = i.isEven;
        t = drive(
            m,
            t,
            18,
            (at, _) => s(at,
                mph: 18, odo: odo, v: pack ? 48 : null, a: pack ? 100 : null),
            step: .5);
        odo += .16093; // 0.1 mi true per 18 s at 20 mph
        t = t.add(const Duration(milliseconds: 500));
      }
      expect(m.drive.energyCoverage, closeTo(.5, .05));
    });

    test('the profile gives the usable energy', () {
      final p = loadProfile();
      expect(p.battery.nominalV, 48);
      expect(p.battery.usableWh, closeTo(220 * 48 * .5, 1e-9));
    });
  });

  test(
      'review 2026-12-14: a meter saved by the older build: its distance '
      'has unknown coverage and its (inflated) learner is not kept, across '
      'a second restart', () {
    const c6 = TripConfig(usableWh: 6000, defaultWhPerMile: 150);
    final m = TripMeter.fromJson(c6, {
      'v': 1,
      'total': {'km': 8.04672, 'whOut': 245, 'whIn': 0},
      'drive': {
        'startedAt': t0.toIso8601String(),
        'base': {'km': 0, 'whOut': 0, 'whIn': 0},
      },
      'sinceCharge': {
        'startedAt': t0.toIso8601String(),
        'base': <String, Object?>{},
      },
      'whPerMile': 30.5, // the bad learned value: 98 mi at 50 %
      'learnedMiles': 5.0,
    });
    expect(m.recentWhPerMile, isNull);
    expect(m.rangeMiles(50), closeTo(20, 1e-9), reason: 'profile default');
    expect(m.drive.miles, closeTo(5, 1e-6), reason: 'totals kept');
    expect(m.drive.whOut, 245);
    expect(m.drive.unknownMiles, closeTo(5, 1e-6));
    expect(m.drive.energyCoverage, isNull, reason: 'unknown, not 100 %');
    expect(m.drive.whPerMile, isNull);
    // Second restart: the saved (new-format) meter stays reset.
    final again = TripMeter.fromJson(
        c6, jsonDecode(jsonEncode(m.toJson())) as Map<String, Object?>);
    expect(again.recentWhPerMile, isNull);
    expect(again.rangeMiles(50), closeTo(20, 1e-9));
    expect(again.drive.unknownMiles, closeTo(5, 1e-6));
    // New metered miles count; coverage is over them only.
    drive(again, t0.add(const Duration(days: 1)), 90,
        (at, _) => s(at, mph: 20, v: 50, a: 60),
        step: .5);
    expect(again.drive.energyCoverage, closeTo(1, .02));
    expect(again.drive.whPerMile, closeTo(150, 3));
  });

  test('persistence: JSON round trip keeps both trips and the learning', () {
    final m = TripMeter(cfg, startedAt: t0);
    final t1 = drive(m, t0, 240, (at, _) => s(at, mph: 20, a: 100, soc: 80));
    m.resetDrive(t1.subtract(const Duration(seconds: 30)));
    drive(m, t1.add(const Duration(milliseconds: 100)), 30,
        (at, _) => s(at, mph: 15, a: -30, soc: 79));
    final back = TripMeter.fromJson(
        cfg, (jsonDecode(jsonEncode(m.toJson())) as Map).cast());
    for (final (a, b) in [
      (m.drive, back.drive),
      (m.sinceCharge, back.sinceCharge)
    ]) {
      expect(b.miles, closeTo(a.miles, 1e-9));
      expect(b.whOut, closeTo(a.whOut, 1e-9));
      expect(b.whIn, closeTo(a.whIn, 1e-9));
      expect(b.ahOut, closeTo(a.ahOut, 1e-9));
      expect(b.ahIn, closeTo(a.ahIn, 1e-9));
      expect(b.movingTime, a.movingTime);
      expect(b.startedAt, a.startedAt);
    }
    expect(back.recentWhPerMile, m.recentWhPerMile);
    expect(back.learnedMiles, m.learnedMiles);
    // Keeps counting after the restore, and the key-off rule still sees the
    // last data time.
    final later = t1.add(const Duration(hours: 1));
    back.add(s(later, mph: 0, soc: 79));
    expect(back.drive.startedAt, later);
  });
}
