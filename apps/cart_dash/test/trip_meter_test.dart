import 'dart:convert';

import 'package:cart_dash/src/cart_profile.dart';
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
        bool? plugged = false}) =>
    TripSample(
        at: at,
        speedMph: mph,
        odometerKm: odo,
        packVolts: v,
        packAmps: a,
        socPct: soc,
        charging: charging,
        pluggedIn: plugged);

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

    test('packSign: an inverted profile turns the draw into regen', () {
      final inv = CartProfile.parse(jsonEncode({
        ...jsonDecode(loadProfileJson()) as Map<String, dynamic>,
        'limits': {'invertPackCurrent': true},
      }));
      final m = TripMeter(cfg);
      drive(m, t0, 10, (at, _) => s(at, a: inv.packSign(30)));
      expect(m.drive.whOut, 0);
      expect(m.drive.whIn, greaterThan(0));
      expect(loadProfile().packSign(30), 30);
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
      // Partial: stops at 80 %.
      final t2 = drive(m, t1.add(const Duration(seconds: 1)), 10,
          (at, _) => s(at, soc: 80, charging: true, plugged: true));
      m.add(s(t2.add(const Duration(seconds: 1)), soc: 80, plugged: true));
      expect(m.sinceCharge.miles, greaterThan(0));
      // Full: charging true -> false at 100 %.
      final t3 = drive(m, t2.add(const Duration(seconds: 5)), 10,
          (at, _) => s(at, soc: 100, charging: true, plugged: true));
      final done = t3.add(const Duration(seconds: 1));
      final before = m.resets;
      m.add(s(done, soc: 100, plugged: true));
      expect(m.resets, greaterThan(before));
      expect(m.sinceCharge.miles, 0);
      expect(m.sinceCharge.startedAt, done);
      expect(m.drive.startedAt, done);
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
      m.add(s(t1.add(const Duration(seconds: 1)), soc: 100, plugged: true));
      expect(m.chargeSeen, isTrue);
      expect(TripMeter.fromJson(cfg, m.toJson()).chargeSeen, isTrue);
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

    test('the profile gives the usable energy', () {
      final p = loadProfile();
      expect(p.battery.nominalV, 48);
      expect(p.battery.usableWh, closeTo(220 * 48 * .5, 1e-9));
    });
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
