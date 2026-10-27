// The moon's position, rise and set, and the new and full moons against
// published values. Places are public (city halls, monuments, a town
// centre), never anyone's home.
import 'dart:math' as math;

import 'package:sky/sky.dart';
import 'package:test/test.dart';

/// USNO gives moonrise and moonset to the minute; we ask for 2.
const _slack = Duration(minutes: 2);

Matcher near(DateTime expected, [Duration slack = _slack]) =>
    predicate<DateTime?>(
        (t) => t != null && t.difference(expected).abs() <= slack,
        'within ${slack.inSeconds} s of $expected');

const tampa = (27.9506, -82.4572); // Tampa city hall
const dc = (38.8895, -77.0353); // Washington Monument
const tromso = (69.6492, 18.9553); // Tromsø town centre
const sydney = (-33.8568, 151.2153); // Sydney Opera House

/// One day of USNO "Sun and Moon Data for One Day" (Astronomical
/// Applications Dept., aa.usno.navy.mil/api/rstt/oneday, queried with
/// tz=-5, dst=false), its local times turned into UTC here. A null is a
/// phenomenon USNO lists as not happening that day.
class _Usno {
  const _Usno(
      this.place, this.pos, this.day, this.rise, this.transit, this.set);
  final String place;
  final (double, double) pos;
  final DateTime day; // local (UTC-5) midnight, as a UTC date
  final String? rise, transit, set; // "HH:MM" local
  DateTime? utc(String? hm) {
    if (hm == null) return null;
    final p = hm.split(':');
    return day
        .add(Duration(hours: int.parse(p[0]) + 5, minutes: int.parse(p[1])));
  }
}

final _days = [
  _Usno('Tampa', tampa, DateTime.utc(2024, 12, 21), '23:53', '05:30', '11:54'),
  // No moonrise on the 22nd: it slips to 00:45 on the 23rd.
  _Usno('Tampa', tampa, DateTime.utc(2024, 12, 22), null, '06:10', '12:21'),
  _Usno('Tampa', tampa, DateTime.utc(2024, 12, 23), '00:45', '06:49', '12:47'),
  _Usno('Tampa', tampa, DateTime.utc(2025, 3, 14), '19:11', '00:37', '06:50'),
  _Usno('Tampa', tampa, DateTime.utc(2026, 10, 26), '18:03', '00:09', '07:05'),
  _Usno('Tampa', tampa, DateTime.utc(2026, 10, 27), '18:52', '01:05', '08:14'),
  _Usno(
      'Washington DC', dc, DateTime.utc(2024, 4, 8), '05:36', '12:07', '18:51'),
  // The October 2024 supermoon: no upper transit that day.
  _Usno(
      'Washington DC', dc, DateTime.utc(2024, 10, 17), '17:29', null, '06:26'),
  _Usno('Washington DC', dc, DateTime.utc(2025, 1, 15), '19:06', '01:29',
      '08:50'),
  _Usno('Washington DC', dc, DateTime.utc(2026, 10, 27), '17:58', '00:43',
      '08:21'),
];

/// The direction (degrees clockwise from the zenith, as the observer sees
/// it) from horizontal place 1 to place 2 along the great circle.
double bearing(double az1, double h1, double az2, double h2) {
  double r(double d) => d * math.pi / 180;
  final da = r(az2 - az1);
  final y = math.sin(da) * math.cos(r(h2));
  final x = math.cos(r(h1)) * math.sin(r(h2)) -
      math.sin(r(h1)) * math.cos(r(h2)) * math.cos(da);
  return (math.atan2(y, x) * 180 / math.pi) % 360;
}

double angleGap(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

void main() {
  group('Meeus', () {
    test('example 47.a: 1992 April 12, 0h TD', () {
      // Meeus, Astronomical Algorithms (2nd ed.), p. 342-343: λ =
      // 133.162655°, β = −3.229126°, Δ = 368409.7 km, π = 0.991990°;
      // apparent λ = 133.167265°, α = 134.688470°, δ = 13.768368°.
      final g = moonGeocentricJde(2448724.5);
      expect(g.geometricLongitudeDeg, closeTo(133.162655, 1e-5));
      expect(g.latitudeDeg, closeTo(-3.229126, 1e-5));
      expect(g.distanceKm, closeTo(368409.7, 0.5));
      expect(g.parallaxDeg, closeTo(0.991990, 1e-5));
      // Low-precision nutation (0.5"): to about 0.2" here.
      expect(g.longitudeDeg, closeTo(133.167265, 2e-4));
      expect(g.rightAscensionDeg, closeTo(134.688470, 2e-4));
      expect(g.declinationDeg, closeTo(13.768368, 2e-4));
    });

    test('example 48.a: bright limb χ = 285.0°, k = 0.6786', () {
      final p = moonPosition(DateTime.utc(1992, 4, 12), 0, 0);
      expect(p.brightLimbAngleDeg, closeTo(285.0, .2));
      expect(p.illumination, closeTo(.6786, .0005));
      expect(p.phaseAngleDeg, closeTo(69.0756, .05));
      expect(p.waxing, isTrue);
    });
  });

  group('position', () {
    test('the bright limb faces the sun, north and south', () {
      for (final (lat, lon) in [tampa, dc, sydney, tromso]) {
        for (final at in [
          DateTime.utc(2024, 4, 11, 0, 30), // waxing crescent, evening US
          DateTime.utc(2024, 4, 11, 8, 30), // the same, evening Sydney
          DateTime.utc(2024, 12, 22, 14), // last quarter, US morning
          DateTime.utc(2025, 1, 15, 10),
        ]) {
          final m = moonPosition(at, lat, lon);
          final s = sunPosition(at, lat, lon);
          final toSun = bearing(
              m.azimuthDeg, m.altitudeDeg, s.azimuthDeg, s.elevationDeg);
          // Refraction and the sun's low-precision place: a degree or two.
          expect(angleGap(m.brightLimbScreenDeg, toSun), lessThan(3),
              reason: '$lat,$lon $at $m');
        }
      }
    });

    test('evening crescent: lit low on the right in Tampa, left in Sydney', () {
      // 2024-04-11, a 2-3 day moon after sunset in each place.
      final t =
          moonPosition(DateTime.utc(2024, 4, 11, 0, 30), tampa.$1, tampa.$2);
      expect(t.altitudeDeg, greaterThan(10));
      expect(t.brightLimbScreenDeg, inInclusiveRange(90, 180)); // lower right
      final s =
          moonPosition(DateTime.utc(2024, 4, 11, 8, 10), sydney.$1, sydney.$2);
      expect(s.altitudeDeg, greaterThan(4));
      expect(s.brightLimbScreenDeg, inInclusiveRange(180, 270)); // lower left
    });

    test('distance, size and parallax', () {
      final p = moonPosition(DateTime.utc(2024, 10, 17, 12, 0), dc.$1, dc.$2);
      expect(p.geocentricDistanceKm, closeTo(357370, 300));
      // Parallax: an Earth radius nearer at the zenith, about level at the
      // horizon (Meeus ch. 40).
      expect(
          p.distanceKm - p.geocentricDistanceKm,
          closeTo(
              -6378 * math.sin(p.geometricAltitudeDeg * math.pi / 180), 60));
      expect(p.angularDiameterDeg, inInclusiveRange(.54, .57));
      // Washington at 07:00 EST-equivalent (12:00 UTC) on 17 Oct 2024: the
      // full moon set at 06:26 EST (USNO), half an hour before.
      expect(p.isUp, isFalse);
      expect(p.illumination, greaterThan(.99));
    });

    test('up at transit, refraction lifts it, azimuth south of Tampa', () {
      final day = MoonDay.around(
          DateTime.utc(2026, 10, 27, 12), tampa.$1, tampa.$2,
          utcOffset: const Duration(hours: -5));
      final p = moonPosition(day.transit!, tampa.$1, tampa.$2);
      expect(p.isUp, isTrue);
      expect(angleGap(p.azimuthDeg, 180), lessThan(1));
      expect(p.hourAngleDeg.abs(), lessThan(.01));
      expect(p.parallacticAngleDeg.abs(), lessThan(.1));
      expect(p.altitudeDeg, greaterThan(p.geometricAltitudeDeg));
    });
  });

  group('USNO moonrise / transit / moonset', () {
    for (final d in _days) {
      test('${d.place} ${d.day.toIso8601String().substring(0, 10)}', () {
        final day = MoonDay.around(
            d.day.add(const Duration(hours: 17)), d.pos.$1, d.pos.$2,
            utcOffset: const Duration(hours: -5));
        for (final (name, got, want) in [
          ('rise', day.rise, d.utc(d.rise)),
          ('transit', day.transit, d.utc(d.transit)),
          ('set', day.set, d.utc(d.set)),
        ]) {
          if (want == null) {
            expect(got, isNull, reason: name);
          } else {
            expect(got, near(want), reason: name);
          }
        }
        expect(day.alwaysUp || day.alwaysDown, isFalse);
      });
    }

    test('Tromsø: below all day in June, above all day in December', () {
      // USNO (tz=-5): 2025-06-11 "Object continuously below the
      // Horizon"; 2025-12-04 "Object continuously above the Horizon",
      // upper transit 17:30.
      const off = Duration(hours: -5);
      final june = MoonDay.around(
          DateTime.utc(2025, 6, 11, 17), tromso.$1, tromso.$2,
          utcOffset: off);
      expect(june.alwaysDown, isTrue);
      expect(june.rise, isNull);
      expect(june.set, isNull);
      final dec = MoonDay.around(
          DateTime.utc(2025, 12, 4, 17), tromso.$1, tromso.$2,
          utcOffset: off);
      expect(dec.alwaysUp, isTrue);
      expect(dec.rise, isNull);
      expect(dec.set, isNull);
      expect(dec.transit, near(DateTime.utc(2025, 12, 4, 22, 30)));
      expect(nextMoonrise(DateTime.utc(2025, 12, 4), tromso.$1, tromso.$2),
          isNull);
    });

    test('next moonrise skips the day without one', () {
      // From Tampa noon on 2024-12-22 (no rise that day) to 00:45 EST on
      // the 23rd.
      final at = DateTime.utc(2024, 12, 22, 17);
      expect(nextMoonrise(at, tampa.$1, tampa.$2),
          near(DateTime.utc(2024, 12, 23, 5, 45)));
      expect(nextMoonset(at, tampa.$1, tampa.$2),
          near(DateTime.utc(2024, 12, 22, 17, 21)));
    });

    test('default day: local mean solar time', () {
      final day = MoonDay.around(DateTime.utc(2026, 10, 27, 17), dc.$1, dc.$2);
      expect(day.start, DateTime.utc(2026, 10, 27, 5, 8, 8, 472));
    });
  });

  group('new and full moons', () {
    // USNO "Phases of the Moon" (aa.usno.navy.mil/api/moon/phases/date).
    test('USNO phase times', () {
      final from = DateTime.utc(2024, 8, 1);
      expect(nextNewMoon(from).at, near(DateTime.utc(2024, 8, 4, 11, 13)));
      expect(nextFullMoon(from).at, near(DateTime.utc(2024, 8, 19, 18, 26)));
      expect(nextFullMoon(DateTime.utc(2024, 10, 1)).at,
          near(DateTime.utc(2024, 10, 17, 11, 26)));
      expect(nextNewMoon(DateTime.utc(2024, 4, 1)).at,
          near(DateTime.utc(2024, 4, 8, 18, 21)));
      // Strictly after: from the full moon itself to the next one.
      final f = nextFullMoon(DateTime.utc(2024, 10, 17, 11, 30));
      expect(f.at, near(DateTime.utc(2024, 11, 15, 21, 28)));
    });

    test('the closest full moon since 1948: 2016-11-14', () {
      // NASA / Fourmilab: full moon 13:52 UTC, perigee 11:23 UTC at
      // 356,509 km.
      final s = nextFullMoon(DateTime.utc(2016, 11, 7));
      expect(s.at, near(DateTime.utc(2016, 11, 14, 13, 52)));
      expect(
          s.perigeeAt,
          near(
              DateTime.utc(2016, 11, 14, 11, 23), const Duration(minutes: 15)));
      expect(s.perigeeKm, closeTo(356509, 20));
      expect(s.isSupermoon, isTrue);
      expect(s.perigeeFraction, greaterThan(.99));
    });

    test('2024: four supermoons in a row, Aug to Nov', () {
      // NASA, "Supermoons" (2024): 19 Aug, 18 Sep, 17 Oct, 15 Nov. The
      // October one was the closest (perigee 357,175 km, 17 Oct 00:51
      // UTC). The April full moon was not one; the 24 Feb full moon was a
      // micromoon.
      final oct = nextFullMoon(DateTime.utc(2024, 10, 10));
      expect(oct.perigeeKm, closeTo(357175, 20));
      expect(oct.perigeeAt,
          near(DateTime.utc(2024, 10, 17, 0, 51), const Duration(minutes: 15)));
      for (final from in [
        DateTime.utc(2024, 8, 10),
        DateTime.utc(2024, 9, 10),
        DateTime.utc(2024, 10, 10),
        DateTime.utc(2024, 11, 10),
      ]) {
        expect(nextFullMoon(from).isSupermoon, isTrue, reason: '$from');
      }
      final apr = nextFullMoon(DateTime.utc(2024, 4, 1));
      expect(apr.isSupermoon, isFalse);
      expect(apr.isMicromoon, isFalse);
      final feb = nextFullMoon(DateTime.utc(2024, 2, 15));
      expect(feb.isMicromoon, isTrue);
      expect(feb.isSupermoon, isFalse);
    });

    test('the kind and its label', () {
      expect(nextNewMoon(DateTime.utc(2024, 4, 1)).kind, SyzygyKind.newMoon);
      expect(SyzygyKind.fullMoon.label, 'Full moon');
    });
  });
}
