import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cart_dash/src/tides/tide_api.dart';
import 'package:cart_dash/src/tides/tide_model.dart';
import 'package:flutter_test/flutter_test.dart';

import 'tide_fixtures.dart';

DateTime utc(int d, int h, [int m = 0]) => DateTime.utc(2026, 10, d, h, m);

void main() {
  group('parsing', () {
    // Recorded 2026-10-26 from the public NOAA station 8443970 (Boston):
    // product=predictions, interval=hilo, datum=MLLW, units=english,
    // time_zone=gmt, 2026-10-25..2026-11-01.
    final boston =
        File('test/fixtures/tides/boston_hilo_gmt.json').readAsStringSync();

    test('a recorded hilo response', () {
      final x = parseHiLo(boston);
      expect(x.length, greaterThan(25));
      expect(x.first, TideExtreme(utc(25, 2, 40), 9.981, TideKind.high));
      expect(x[1], TideExtreme(utc(25, 8, 47), 0.291, TideKind.low));
      expect(x[3].ft, -0.451);
      // Highs and lows alternate, oldest first.
      for (var i = 1; i < x.length; i++) {
        expect(x[i].at.isAfter(x[i - 1].at), isTrue);
        expect(x[i].kind, isNot(x[i - 1].kind));
      }
    });

    test('an error body throws its message', () {
      expect(
          () => parseHiLo('{"error": {"message":"No Predictions data was '
              'found. Please make sure the Datum input is valid."}}'),
          throwsA(isA<TideDataException>().having(
              (e) => e.message, 'message', startsWith('No Predictions'))));
      expect(() => parseHiLo('<html>'), throwsA(isA<TideDataException>()));
    });

    test('NOAA times are UTC; older HH/LL types still parse', () {
      expect(parseNoaaTime('2026-10-26 04:50'), utc(26, 4, 50));
      expect(parseNoaaTime('2026-10-26T04:50'), isNull);
      final x = parseHiLo('{"predictions":[{"t":"2026-10-26 04:50", '
          '"v":"1.5","type":"HH"},{"t":"2026-10-26 12:05","v":"-0.1", '
          '"type":"LL"}]}');
      expect(x.map((e) => e.kind), [TideKind.high, TideKind.low]);
    });

    test('the station list (metadata API excerpt)', () {
      final s = parseStations(
          File('test/fixtures/tides/stations_excerpt.json').readAsStringSync());
      expect(s, hasLength(8));
      final boston = s.firstWhere((x) => x.id == '8443970');
      expect(boston.name, 'BOSTON');
      expect(boston.displayName, 'Boston');
      expect(boston.reference, isTrue);
      final sub = s.firstWhere((x) => !x.reference);
      expect(sub.referenceId, '8443970');
      expect(prettyStationName('PAGO PAGO Harbor, Tutuila Island'),
          'Pago Pago Harbor, Tutuila Island');
    });

    test('the API URLs', () {
      expect(NoaaTideApi.stationsUri().toString(),
          'https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations.json?type=tidepredictions');
      final u = NoaaTideApi.hiLoUri('8443970', utc(25, 0), utc(31, 0));
      expect(u.host, 'api.tidesandcurrents.noaa.gov');
      expect(u.path, '/api/prod/datagetter');
      expect(u.queryParameters, {
        'station': '8443970',
        'product': 'predictions',
        'datum': 'MLLW',
        'units': 'english',
        'time_zone': 'gmt',
        'interval': 'hilo',
        'begin_date': '20261025',
        'end_date': '20261031',
        'format': 'json',
        'application': 'cart_dash',
      });
    });
  });

  group('stations', () {
    test('nearest first, with distance', () {
      final n = nearestStations(
          sampleStations(), kHarbor.lat + .001, kHarbor.lon,
          n: 2);
      expect(n.map((e) => e.$1), [kHarbor, kInlet]);
      expect(n.first.$2, closeTo(.11, .02));
    });

    test('the pick sticks unless another is clearly nearer', () {
      final all = sampleStations();
      // Halfway between harbor and inlet, a little nearer the inlet.
      final lat = (kHarbor.lat + kInlet.lat) / 2 - .002;
      final lon = (kHarbor.lon + kInlet.lon) / 2;
      expect(pickStation(all, lat, lon), kInlet);
      expect(pickStation(all, lat, lon, current: kHarbor), kHarbor);
      // At the inlet itself it switches.
      expect(
          pickStation(all, kInlet.lat, kInlet.lon, current: kHarbor), kInlet);
    });
  });

  test(
      'review 2026-12-14 (Codex probe): only a low on Dec 1 and a high on '
      'Dec 21: no tide is made up for Dec 11', () {
    final t = TideTable(
      station: kHarbor,
      extremes: [
        TideExtreme(DateTime.utc(2026, 12, 1), 0, TideKind.low),
        TideExtreme(DateTime.utc(2026, 12, 21), 6, TideKind.high),
      ],
      from: DateTime.utc(2026, 11, 30),
      to: DateTime.utc(2026, 12, 22),
      fetchedAt: DateTime.utc(2026, 11, 30),
    );
    final mid = DateTime.utc(2026, 12, 11);
    expect(t.covers(mid), isFalse);
    expect(t.heightAt(mid), isNull);
    expect(t.rateAt(mid), isNull);
    expect(tideSyncReason(t, kHarbor.id, mid), TideSyncReason.missing);
    // A normal table still covers its days.
    final ok = syntheticTable(mid);
    expect(ok.covers(mid), isTrue);
    expect(ok.heightAt(mid), isNotNull);
  });

  group('the table', () {
    final table = TideTable(
      station: kHarbor,
      from: utc(26, 0),
      to: utc(27, 0),
      fetchedAt: utc(26, 0),
      extremes: [
        TideExtreme(utc(26, 4), 2.0, TideKind.high),
        TideExtreme(utc(26, 10), 0.0, TideKind.low),
        TideExtreme(utc(26, 16), 1.6, TideKind.high),
        TideExtreme(utc(26, 22), 0.8, TideKind.low),
      ],
    );

    test('height: exact at a high or low, half-way at mid tide', () {
      expect(table.heightAt(utc(26, 4)), 2.0);
      expect(table.heightAt(utc(26, 10)), closeTo(0, 1e-9));
      expect(table.heightAt(utc(26, 7)), closeTo(1.0, 1e-9));
      // A quarter of the way: (1 - cos 45°) / 2 of the fall.
      expect(table.heightAt(utc(26, 5, 30)),
          closeTo(2 - 2 * (1 - math.cos(math.pi / 4)) / 2, 1e-9));
      expect(table.heightAt(utc(26, 3)), isNull);
      expect(table.heightAt(utc(26, 23)), isNull);
      expect(table.covers(utc(26, 12)), isTrue);
    });

    test('falling then rising, fastest at mid tide', () {
      expect(table.rateAt(utc(26, 7))!,
          closeTo(-2.0 * math.pi / 2 / 6, 1e-9)); // -0.52 ft/h
      expect(table.rateAt(utc(26, 4))!, closeTo(0, 1e-9));
      expect(table.rateAt(utc(26, 13))!, greaterThan(0));
      final n = table.now(utc(26, 7))!;
      expect(n.rising, isFalse);
      expect(n.next.kind, TideKind.low);
      expect(n.nextLow!.at, utc(26, 10));
      expect(n.nextHigh!.at, utc(26, 16));
      expect(n.previous.at, utc(26, 4));
      expect(n.slack, isFalse);
      expect(table.now(utc(26, 10, 10))!.slack, isTrue);
      final r = table.now(utc(26, 12))!;
      expect(r.rising, isTrue);
      expect(r.next, table.extremes[2]);
    });

    test('context keys for other widgets', () {
      final c = table.now(utc(26, 12))!.toContext();
      expect(c['tide.rising'], true);
      expect(c['tide.heightFt'], closeTo(.4, .01));
      expect(c['tide.nextKind'], 'high');
      expect(c['tide.nextHighAt'], utc(26, 16));
      expect(c['tide.nextLowAt'], utc(26, 22));
      expect(c['tide.stationName'], 'Example Harbor, Test Sound');
    });

    test('a day curve and the extremes in it', () {
      final c =
          table.curve(utc(26, 0), utc(27, 0), step: const Duration(hours: 1));
      expect(c.first.$1, utc(26, 4)); // nothing before the first extreme
      expect(c.last.$1, utc(26, 22));
      expect(c, hasLength(19));
      expect(
          table.between(utc(26, 4), utc(26, 16)).map((e) => e.ft), [2.0, 0.0]);
      expect(table.next(utc(26, 4))!.at, utc(26, 10));
    });

    test('between a high and a low the height stays between them', () {
      final t = syntheticTable(utc(26, 0));
      for (var m = 0; m < 48 * 60; m += 7) {
        final at = utc(26, 0).add(Duration(minutes: m));
        final p = t.previous(at)!, n = t.next(at)!;
        final h = t.heightAt(at)!;
        expect(
            h,
            inInclusiveRange(
                math.min(p.ft, n.ft) - 1e-9, math.max(p.ft, n.ft) + 1e-9));
        expect(t.rateAt(at)! >= 0, n.high || t.rateAt(at)! == 0);
      }
    });

    test('spring and neap from the daily range', () {
      final t =
          syntheticTable(DateTime.utc(2026, 10, 20, 6), back: 20, ahead: 40);
      final spring = t.trend(DateTime.utc(2026, 10, 20, 6))!;
      final neap = t.trend(DateTime.utc(2026, 10, 27, 23))!;
      expect(spring.phase, RangePhase.spring);
      expect(neap.phase, RangePhase.neap);
      expect(spring.rangeFt, greaterThan(neap.rangeFt + .4));
      final building = t.trend(DateTime.utc(2026, 10, 31, 12))!;
      expect(building.phase, anyOf(RangePhase.building, RangePhase.spring));
      expect(spring.label, 'Spring tides');
    });

    test('cache round trip', () {
      final t = syntheticTable(utc(26, 0));
      final back = TideTable.fromJson(
          (jsonDecode(jsonEncode(t.toJson())) as Map).cast<String, Object?>());
      expect(back.station, t.station);
      expect(back.station.name, t.station.name);
      expect(back.from, t.from);
      expect(back.to, t.to);
      expect(back.fetchedAt, t.fetchedAt);
      expect(back.extremes, t.extremes);
    });
  });

  group('sync policy', () {
    final now = utc(26, 12);
    TideTable table({int ahead = 300, int age = 0, TideStation? s}) =>
        TideTable(
          station: s ?? kHarbor,
          // A real series (highs and lows ~6 h apart), not two far-apart
          // points: those would be a hole in the table.
          extremes: syntheticExtremes(now.subtract(const Duration(hours: 3)),
              now.add(Duration(days: ahead))),
          from: now.subtract(const Duration(days: 2)),
          to: now.add(Duration(days: ahead)),
          fetchedAt: now.subtract(Duration(days: age)),
        );

    test('missing, other station, past its end', () {
      expect(tideSyncReason(null, kHarbor.id, now), TideSyncReason.missing);
      expect(tideSyncReason(table(), kInlet.id, now), TideSyncReason.missing);
      expect(
          tideSyncReason(
              table(ahead: 0), kHarbor.id, now.add(const Duration(hours: 1))),
          TideSyncReason.missing);
      expect(tideSyncReason(null, null, now), isNull);
    });

    test('running low or old', () {
      expect(tideSyncReason(table(), kHarbor.id, now), isNull);
      expect(tideSyncReason(table(ahead: 59), kHarbor.id, now),
          TideSyncReason.runningLow);
      expect(tideSyncReason(table(ahead: 61), kHarbor.id, now), isNull);
      expect(tideSyncReason(table(age: 181), kHarbor.id, now),
          TideSyncReason.stale);
    });

    test('retries: soon when empty, hours when only refreshing', () {
      final last = now.subtract(const Duration(minutes: 20));
      expect(tideMayTry(TideSyncReason.missing, null, now), isTrue);
      expect(tideMayTry(TideSyncReason.missing, last, now), isTrue);
      expect(tideMayTry(TideSyncReason.runningLow, last, now), isFalse);
      expect(
          tideMayTry(TideSyncReason.runningLow,
              now.subtract(const Duration(hours: 6)), now),
          isTrue);
    });

    test('review 2026-12-14: a clock that went back makes a try due', () {
      expect(
          tideMayTry(
              TideSyncReason.runningLow, now.add(const Duration(days: 3)), now),
          isTrue);
    });

    test('fetch spans: two days back, 400 ahead, chunked', () {
      final s = tideFetchSpans(now);
      expect(s.first.$1, DateTime.utc(2026, 10, 24));
      expect(s.last.$2, DateTime.utc(2026, 10, 26).add(kFetchAhead));
      for (var i = 0; i < s.length; i++) {
        expect(s[i].$2.difference(s[i].$1).inDays, lessThan(366));
        if (i > 0) {
          expect(s[i].$1, s[i - 1].$2.add(const Duration(days: 1)));
        }
      }
      expect(s, hasLength(2));
    });
  });

  test('sunrise and sunset (Boston, midsummer)', () {
    // 2026-06-21: sunrise 5:07 EDT, sunset 8:25 EDT (NOAA calculator).
    final s = sunTimes(DateTime.utc(2026, 6, 21, 16, 44), 42.3539, -71.0503)!;
    expect(s.$1.difference(DateTime.utc(2026, 6, 21, 9, 7)).inMinutes.abs(),
        lessThan(5));
    expect(s.$2.difference(DateTime.utc(2026, 6, 22, 0, 25)).inMinutes.abs(),
        lessThan(5));
    expect(sunTimes(DateTime.utc(2026, 6, 21, 12), 80, 0), isNull);
  });
}
