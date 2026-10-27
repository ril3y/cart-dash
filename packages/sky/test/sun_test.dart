// The sun against published values. Places are public (a city hall, the
// Royal Observatory, NREL), never anyone's home.
import 'package:sky/sky.dart';
import 'package:test/test.dart';

/// USNO times are rounded to the minute; NOAA's algorithm is good to about
/// a minute at these latitudes.
const _slack = Duration(seconds: 90);

Matcher near(DateTime expected, [Duration slack = _slack]) =>
    predicate<DateTime?>(
        (t) => t != null && t.difference(expected).abs() <= slack,
        'within ${slack.inSeconds} s of $expected');

/// One day of USNO's "Sun and Moon Data for One Day" (Astronomical
/// Applications Dept., aa.usno.navy.mil/api/rstt/oneday), converted to UTC.
class _Usno {
  const _Usno(this.place, this.lat, this.lon, this.dawn, this.rise, this.noon,
      this.set, this.dusk);
  final String place;
  final double lat, lon;
  final DateTime dawn, rise, noon, set, dusk;
}

final _days = [
  // Washington, DC (the Mall), 2024-06-21, EDT (UTC-4): civil twilight
  // 05:11, rise 05:43, transit 13:10, set 20:37, end of civil 21:09.
  _Usno(
      'Washington DC, June solstice',
      38.8895,
      -77.0353,
      DateTime.utc(2024, 6, 21, 9, 11),
      DateTime.utc(2024, 6, 21, 9, 43),
      DateTime.utc(2024, 6, 21, 17, 10),
      DateTime.utc(2024, 6, 22, 0, 37),
      DateTime.utc(2024, 6, 22, 1, 9)),
  // Tampa, FL (city hall), 2024-12-21, EST (UTC-5): 06:51, 07:17, 12:28,
  // 17:39, 18:05.
  _Usno(
      'Tampa, December solstice',
      27.9506,
      -82.4572,
      DateTime.utc(2024, 12, 21, 11, 51),
      DateTime.utc(2024, 12, 21, 12, 17),
      DateTime.utc(2024, 12, 21, 17, 28),
      DateTime.utc(2024, 12, 21, 22, 39),
      DateTime.utc(2024, 12, 21, 23, 5)),
  // Royal Observatory Greenwich, 2025-03-20, UTC: 05:29, 06:02, 12:07,
  // 18:13, 18:47.
  _Usno(
      'Greenwich, March equinox',
      51.4779,
      -0.0015,
      DateTime.utc(2025, 3, 20, 5, 29),
      DateTime.utc(2025, 3, 20, 6, 2),
      DateTime.utc(2025, 3, 20, 12, 7),
      DateTime.utc(2025, 3, 20, 18, 13),
      DateTime.utc(2025, 3, 20, 18, 47)),
  // Tampa, 2026-10-26, EDT (UTC-4): 07:13, 07:37, 13:14, 18:50, 19:14.
  _Usno(
      'Tampa, late October',
      27.9506,
      -82.4572,
      DateTime.utc(2026, 10, 26, 11, 13),
      DateTime.utc(2026, 10, 26, 11, 37),
      DateTime.utc(2026, 10, 26, 17, 14),
      DateTime.utc(2026, 10, 26, 22, 50),
      DateTime.utc(2026, 10, 26, 23, 14)),
];

void main() {
  group('position', () {
    test('NREL SPA reference: Golden, CO, 2003-10-17 12:30:30 MST', () {
      // Reda & Andreas, "Solar Position Algorithm for Solar Radiation
      // Applications", NREL/TP-560-34302 (2008), table A4.1: topocentric
      // zenith 50.11162° (elevation 39.88838°), azimuth 194.34024°. SPA
      // is far finer than NOAA's fit and uses 820 mbar for refraction, so
      // a few hundredths of a degree apart is expected.
      final s = sunPosition(
          DateTime.utc(2003, 10, 17, 19, 30, 30), 39.742476, -105.1786);
      expect(s.elevationDeg, closeTo(39.88838, .05));
      expect(s.azimuthDeg, closeTo(194.34024, .05));
    });

    test('Meeus example 25.a / 28.b: 1992 October 13, 0h', () {
      // Meeus, Astronomical Algorithms (2nd ed.): apparent longitude
      // 199.90895° and declination -7.78507° (low accuracy, ex. 25.a),
      // equation of time 13 m 42.6 s (ex. 28.b).
      final t = DateTime.utc(1992, 10, 13);
      expect(sunLongitudeDeg(t), closeTo(199.90895, .01));
      expect(sunDeclinationDeg(t), closeTo(-7.78507, .01));
      expect(equationOfTimeMinutes(t), closeTo(13 + 42.6 / 60, .05));
    });

    test('below the horizon at night, azimuth west after noon', () {
      final night =
          sunPosition(DateTime.utc(2026, 10, 27, 4), 27.9506, -82.4572);
      expect(night.elevationDeg, lessThan(-30));
      final afternoon =
          sunPosition(DateTime.utc(2026, 10, 26, 21), 27.9506, -82.4572);
      expect(afternoon.elevationDeg, inInclusiveRange(10, 40));
      expect(afternoon.azimuthDeg, inInclusiveRange(200, 260));
    });
  });

  group('events match USNO', () {
    for (final d in _days) {
      test(d.place, () {
        final day = SunDay.around(d.noon, d.lat, d.lon);
        expect(day.solarNoon, near(d.noon));
        expect(day.civilDawn, near(d.dawn));
        expect(day.sunrise, near(d.rise));
        expect(day.sunset, near(d.set));
        expect(day.civilDusk, near(d.dusk));
        // Golden hour sits between sunrise/sunset and noon.
        expect(day.goldenHourEnd!.isAfter(day.sunrise!), isTrue);
        expect(day.goldenHourStart!.isBefore(day.sunset!), isTrue);
        expect(day.goldenHourStart!.isAfter(day.solarNoon), isTrue);
        expect(day.alwaysUp || day.alwaysDown, isFalse);
      });
    }

    test('the same day from any instant within it', () {
      final d = _days.last;
      for (final h in [-11, -6, 0, 6, 11]) {
        final day = SunDay.around(d.noon.add(Duration(hours: h)), d.lat, d.lon);
        expect(day.sunset, near(d.set), reason: '$h h from noon');
      }
    });
  });

  group('polar', () {
    test('Tromsø midsummer: the sun never sets (USNO: continuously up)', () {
      final day =
          SunDay.around(DateTime.utc(2024, 6, 21, 10, 46), 69.6492, 18.9553);
      expect(day.sunrise, isNull);
      expect(day.sunset, isNull);
      expect(day.alwaysUp, isTrue);
      expect(day.alwaysDown, isFalse);
      expect(nextSunset(DateTime.utc(2024, 6, 21), 69.6492, 18.9553), isNull);
    });

    test('Tromsø midwinter: the sun never rises, civil twilight still comes',
        () {
      final day =
          SunDay.around(DateTime.utc(2024, 12, 21, 10, 46), 69.6492, 18.9553);
      expect(day.alwaysDown, isTrue);
      expect(day.sunrise, isNull);
      expect(day.civilDawn, isNotNull);
    });
  });

  test('next sunrise and sunset', () {
    final d = _days.last;
    // An hour before sunset: today's sunset, tomorrow's sunrise.
    final t = d.set.subtract(const Duration(hours: 1));
    expect(nextSunset(t, d.lat, d.lon), near(d.set));
    final rise = nextSunrise(t, d.lat, d.lon)!;
    expect(rise.difference(d.rise).inMinutes, closeTo(24 * 60, 3));
    // Before dawn: today's sunrise.
    expect(nextSunrise(d.dawn.subtract(const Duration(hours: 3)), d.lat, d.lon),
        near(d.rise));
  });

  group('phase', () {
    test('by elevation and direction', () {
      expect(sunPhase(-12, rising: true), SunPhase.night);
      expect(sunPhase(-3, rising: true), SunPhase.dawn);
      expect(sunPhase(-3, rising: false), SunPhase.dusk);
      expect(sunPhase(3, rising: false), SunPhase.golden);
      expect(sunPhase(30, rising: false), SunPhase.day);
      expect(SunPhase.night.isNight, isTrue);
      expect(SunPhase.dusk.isNight, isFalse);
    });

    test('Sky.at follows the USNO day in Tampa', () {
      final d = _days.last;
      Sky at(DateTime t) => Sky.at(t, d.lat, d.lon);
      expect(at(d.noon).phase, SunPhase.day);
      expect(at(d.set.subtract(const Duration(minutes: 10))).phase,
          SunPhase.golden);
      expect(at(d.set.add(const Duration(minutes: 10))).phase, SunPhase.dusk);
      expect(at(d.dusk.add(const Duration(minutes: 5))).phase, SunPhase.night);
      expect(at(d.dawn.add(const Duration(minutes: 5))).phase, SunPhase.dawn);
      expect(at(d.noon).sunUp, isTrue);
      expect(at(d.noon).nextSunset, near(d.set));
    });
  });
}
