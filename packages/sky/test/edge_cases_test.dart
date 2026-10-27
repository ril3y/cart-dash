// Edge cases of the sun and moon math: the poles, the date line, the
// boundaries of the ΔT segments, phase names at the wrap, and searches that
// start exactly on the event they look for.
import 'dart:math' as math;

import 'package:sky/sky.dart';
import 'package:test/test.dart';

void main() {
  group('sun position', () {
    test('at the north pole the azimuth is pinned, elevation ≈ declination',
        () {
      // cos(lat) is ~0, so the azimuth formula divides by ~0: the code pins
      // it to east/west by the hour angle instead of returning NaN.
      for (final h in [0, 6, 12, 18]) {
        final t = DateTime.utc(2025, 6, 21, h);
        final p = sunPosition(t, 90, 0);
        expect(p.azimuthDeg, anyOf(90, 270), reason: 'hour $h');
        expect(p.azimuthDeg.isNaN, isFalse);
        // Near the June solstice the declination is about +23.4°.
        expect(sunElevationGeometric(t, 90, 0),
            closeTo(sunDeclinationDeg(t), 0.01));
      }
    });

    test('azimuth and elevation are finite and in range everywhere', () {
      final rnd = math.Random(7);
      for (var i = 0; i < 500; i++) {
        final lat = rnd.nextDouble() * 180 - 90;
        final lon = rnd.nextDouble() * 360 - 180;
        final t = DateTime.utc(2020 + rnd.nextInt(10), 1 + rnd.nextInt(12),
            1 + rnd.nextInt(28), rnd.nextInt(24), rnd.nextInt(60));
        final p = sunPosition(t, lat, lon);
        expect(p.azimuthDeg, inInclusiveRange(0, 360), reason: '$lat $lon $t');
        expect(p.elevationDeg, inInclusiveRange(-91, 91),
            reason: '$lat $lon $t');
      }
    });

    test('toString names both angles', () {
      final p = sunPosition(DateTime.utc(2025, 3, 20, 12), 0, 0);
      expect(p.toString(), allOf(contains('el '), contains('az ')));
    });
  });

  group('solar day', () {
    test('near the date line the day is still the one around the instant', () {
      for (final lon in [179.9, -179.9, 180.0, -180.0]) {
        for (final h in [0, 5, 11, 12, 13, 23]) {
          final t = DateTime.utc(2026, 1, 15, h, 30);
          final d = SunDay.around(t, 0, lon);
          // Within half a day, plus the equation of time (< 17 min).
          expect(d.solarNoon.difference(t).abs(),
              lessThanOrEqualTo(const Duration(hours: 12, minutes: 17)),
              reason: 'lon $lon, $t');
          expect(d.sunrise, isNotNull);
          expect(d.sunset, isNotNull);
        }
      }
    });

    test('on the equator at the equinox the day is about 12 h', () {
      final d = SunDay.around(DateTime.utc(2025, 3, 20, 12), 0, 0);
      // Refraction and the disc's radius add a few minutes either end.
      expect(d.daylight!.inMinutes, inInclusiveRange(720, 735));
      expect(d.alwaysUp, isFalse);
      expect(d.alwaysDown, isFalse);
      expect(d.elevationAt(d.solarNoon), greaterThan(85));
      expect(d.toString(), contains('noon'));
    });

    test('a polar day or night has no daylight figure', () {
      final summer = SunDay.around(DateTime.utc(2025, 6, 21, 12), 78.2, 15.6);
      final winter = SunDay.around(DateTime.utc(2025, 12, 21, 12), 78.2, 15.6);
      expect(summer.alwaysUp, isTrue);
      expect(summer.daylight, isNull);
      expect(winter.alwaysDown, isTrue);
      expect(winter.daylight, isNull);
      // Svalbard in December: not even civil twilight.
      expect(winter.civilDawn, isNull);
    });

    test(
        'next sunrise during a polar night is null, during a polar day the '
        'next sunset is', () {
      expect(nextSunrise(DateTime.utc(2025, 12, 21), 78.2, 15.6), isNull);
      expect(nextSunset(DateTime.utc(2025, 6, 21), 78.2, 15.6), isNull);
    });

    test('next sunrise is strictly after the instant, even at sunrise', () {
      const lat = 27.9506, lon = -82.4572;
      final rise = nextSunrise(DateTime.utc(2026, 10, 26), lat, lon)!;
      final again = nextSunrise(rise, lat, lon)!;
      expect(again.isAfter(rise), isTrue);
      expect(again.difference(rise).inHours, inInclusiveRange(23, 25));
    });
  });

  group('sun phase', () {
    test('thresholds: night, dawn/dusk, golden, day', () {
      expect(sunPhase(-6.01, rising: true), SunPhase.night);
      expect(sunPhase(-3, rising: true), SunPhase.dawn);
      expect(sunPhase(-3, rising: false), SunPhase.dusk);
      expect(sunPhase(3, rising: true), SunPhase.golden);
      expect(sunPhase(3, rising: false), SunPhase.golden);
      expect(sunPhase(30, rising: false), SunPhase.day);
      expect(SunPhase.night.isNight, isTrue);
      expect(SunPhase.dusk.isNight, isFalse);
    });
  });

  group('ΔT', () {
    // Espenak & Meeus' polynomials are piecewise; at each joint used by
    // dates the dash can see (1986, 2005, 2050) they agree to about a
    // second, so the moon does not jump on New Year's Day.
    for (final y in [1986.0, 2005.0, 2050.0]) {
      test('continuous at $y', () {
        expect(deltaTSeconds(y - 1e-9), closeTo(deltaTSeconds(y), 1.0));
      });
    }

    test('known values', () {
      expect(deltaTSeconds(2000), closeTo(63.86, 0.01));
      expect(deltaTSeconds(1975), closeTo(45.45, 0.01));
      // Outside the fitted segments: the long-term parabola (−20 s at 1820).
      expect(deltaTSeconds(1820), closeTo(-20, 1e-9));
      expect(deltaTSeconds(2200), greaterThan(deltaTSeconds(2100)));
      // Now: about 69-75 s.
      expect(deltaTSeconds(2026.8), inInclusiveRange(65, 80));
    });
  });

  group('moon phase names', () {
    test('wrap at a full turn and at negative input', () {
      expect(MoonPhaseName.of(0), MoonPhaseName.newMoon);
      expect(MoonPhaseName.of(0.999), MoonPhaseName.newMoon);
      expect(MoonPhaseName.of(1.0), MoonPhaseName.newMoon);
      expect(MoonPhaseName.of(-0.01), MoonPhaseName.newMoon);
      expect(MoonPhaseName.of(0.5), MoonPhaseName.fullMoon);
    });

    test(
        'a principal name holds for a day either side, then the in-between '
        'one', () {
      const day = 1 / kSynodicMonthDays;
      expect(MoonPhaseName.of(0.25 - day * 0.99), MoonPhaseName.firstQuarter);
      expect(MoonPhaseName.of(0.25 + day * 0.99), MoonPhaseName.firstQuarter);
      expect(MoonPhaseName.of(0.25 - day * 1.01), MoonPhaseName.waxingCrescent);
      expect(MoonPhaseName.of(0.25 + day * 1.01), MoonPhaseName.waxingGibbous);
      expect(MoonPhaseName.of(0.75 + day * 1.01), MoonPhaseName.waningCrescent);
      expect(MoonPhaseName.of(0.5 + day * 1.01), MoonPhaseName.waningGibbous);
      expect(MoonPhaseName.of(day * 1.01), MoonPhaseName.waxingCrescent);
    });

    test('age follows the phase', () {
      final m = moonPhase(DateTime.utc(2026, 10, 26));
      expect(m.ageDays, closeTo(m.phase * kSynodicMonthDays, 1e-9));
      expect(m.ageDays, inInclusiveRange(0, kSynodicMonthDays));
      expect(m.illumination, inInclusiveRange(0, 1));
    });
  });

  group('new and full moon search', () {
    test('around a full moon instant: the same one, then the next', () {
      final f = nextFullMoon(DateTime.utc(2026, 10, 1));
      // The search refines to within ½ s, so from the instant itself (or a
      // minute before) it finds the same full moon again ...
      for (final from in [f.at, f.at.subtract(const Duration(minutes: 1))]) {
        final same = nextFullMoon(from);
        expect(same.at.difference(f.at).inSeconds.abs(), lessThanOrEqualTo(1));
      }
      // ... and from a second after it, the next lunation's.
      final g = nextFullMoon(f.at.add(const Duration(seconds: 2)));
      expect(g.at.difference(f.at).inHours / 24, closeTo(29.5, 0.6));
      expect(g.isFull, isTrue);
    });

    test('new moons alternate with full moons', () {
      var t = DateTime.utc(2026, 1, 1);
      for (var i = 0; i < 6; i++) {
        final n = nextNewMoon(t);
        final f = nextFullMoon(n.at);
        expect(n.isFull, isFalse);
        expect(f.at.difference(n.at).inHours / 24, inInclusiveRange(13.5, 16));
        expect(f.toString(), contains('perigee'));
        t = f.at;
      }
    });
  });

  group('moon day', () {
    test('altitude at transit is the day\'s highest, toString lists events',
        () {
      // About once a lunation a day has no upper transit; take the first
      // day from the 20th that has one.
      var day = DateTime.utc(2026, 10, 20, 17);
      var d = MoonDay.around(day, 27.9506, -82.4572);
      while (d.transit == null) {
        day = day.add(const Duration(days: 1));
        d = MoonDay.around(day, 27.9506, -82.4572);
      }
      final transit = d.transit!;
      final atTransit = d.altitudeAt(transit);
      expect(atTransit,
          greaterThan(d.altitudeAt(transit.add(const Duration(hours: 1)))));
      expect(
          atTransit,
          greaterThan(
              d.altitudeAt(transit.subtract(const Duration(hours: 1)))));
      expect(d.toString(), contains('transit'));
    });
  });
}
