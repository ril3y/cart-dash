// The tide cache on disk (DiskTideStore) and the NOAA client's HTTP edge:
// round trips, a missing or corrupt file, and failed requests.
import 'dart:io';

import 'package:cart_dash/src/tides/tide_api.dart';
import 'package:cart_dash/src/tides/tide_model.dart';
import 'package:cart_dash/src/tides/tide_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'tide_fixtures.dart';

void main() {
  late Directory tmp;
  late DiskTideStore store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tides');
    // A folder that does not exist yet: the first write creates it.
    store = DiskTideStore(Future.value(Directory('${tmp.path}/tides')));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File file(String name) => File('${tmp.path}/tides/$name');

  group('DiskTideStore', () {
    test('nothing written yet: no table, no stations, default prefs', () async {
      expect(await store.readTable(), isNull);
      expect(await store.readStations(), isNull);
      final p = await store.readPrefs();
      expect(p.stationId, isNull);
      expect(p.lastLat, isNull);
    });

    test('table round trip, written through a temp file', () async {
      final t = syntheticTable(DateTime.utc(2026, 10, 26), back: 1, ahead: 3);
      await store.writeTable(t);
      expect(file('table.json').existsSync(), isTrue);
      expect(file('table.json.tmp').existsSync(), isFalse);
      final back = (await store.readTable())!;
      expect(back.station.id, t.station.id);
      expect(back.extremes, t.extremes);
      expect(back.from, t.from);
      expect(back.to, t.to);
      expect(back.heightAt(DateTime.utc(2026, 10, 26, 6)),
          closeTo(t.heightAt(DateTime.utc(2026, 10, 26, 6))!, 1e-9));
    });

    test('stations round trip, fetchedAt in UTC', () async {
      final at = DateTime.utc(2026, 10, 1, 8);
      await store.writeStations(StationList(sampleStations(), at));
      final back = (await store.readStations())!;
      expect([for (final s in back.stations) s.id],
          [for (final s in sampleStations()) s.id]);
      expect(back.fetchedAt, at);
      expect(back.fetchedAt.isUtc, isTrue);
      expect(back.byId(kInlet.id)!.name, kInlet.name);
      expect(back.byId('nope'), isNull);
    });

    test('prefs round trip; an empty prefs file is the default', () async {
      await store.writePrefs(const TidePrefs(
          stationId: '8724580', lastLat: 24.55, lastLon: -81.8));
      final p = await store.readPrefs();
      expect(p.stationId, '8724580');
      expect(p.lastLat, 24.55);
      expect(p.lastLon, -81.8);
      await store.writePrefs(const TidePrefs());
      expect(file('prefs.json').readAsStringSync(), '{}');
      expect((await store.readPrefs()).stationId, isNull);
    });

    test('corrupt or wrong-shaped files read as nothing, never throw',
        () async {
      await store.writePrefs(const TidePrefs());
      file('table.json').writeAsStringSync('{"station": 3');
      file('stations.json').writeAsStringSync('{"stations": "many"}');
      file('prefs.json').writeAsStringSync('[1, 2]');
      expect(await store.readTable(), isNull);
      expect(await store.readStations(), isNull);
      expect((await store.readPrefs()).stationId, isNull);
      // Valid JSON, not a table.
      file('table.json').writeAsStringSync('{"station": {}}');
      expect(await store.readTable(), isNull);
      file('table.json').writeAsStringSync('[]');
      expect(await store.readTable(), isNull);
    });

    test('a write that cannot happen is logged, not thrown', () async {
      // The cache folder's place is taken by a file.
      File('${tmp.path}/blocked').writeAsStringSync('x');
      final s = DiskTideStore(Future.value(Directory('${tmp.path}/blocked')));
      await s.writePrefs(const TidePrefs(stationId: 'a'));
      expect((await s.readPrefs()).stationId, isNull);
    });
  });

  group('NoaaTideApi', () {
    test('stations and highs/lows from 200 responses', () async {
      final asked = <Uri>[];
      final api = NoaaTideApi(client: MockClient((r) async {
        asked.add(r.url);
        if (r.url.path.contains('stations')) {
          return http.Response(
              File('test/fixtures/tides/stations_excerpt.json')
                  .readAsStringSync(),
              200);
        }
        return http.Response(
            File('test/fixtures/tides/boston_hilo_gmt.json').readAsStringSync(),
            200);
      }));
      expect(await api.stations(), isNotEmpty);
      final from = DateTime.utc(2026, 10, 26), to = DateTime.utc(2026, 10, 27);
      expect(await api.hiLo('8443970', from, to), isNotEmpty);
      expect(asked.last, NoaaTideApi.hiLoUri('8443970', from, to));
    });

    test('a non-200 answer is an HttpException naming the status', () async {
      final api = NoaaTideApi(
          client: MockClient((_) async => http.Response('busy', 503)));
      await expectLater(
          api.stations(),
          throwsA(isA<HttpException>()
              .having((e) => e.message, 'message', contains('503'))));
    });

    test('a slow answer times out', () async {
      final api = NoaaTideApi(
          timeout: const Duration(milliseconds: 20),
          client: MockClient((_) async {
            await Future<void>.delayed(const Duration(seconds: 1));
            return http.Response('{}', 200);
          }));
      await expectLater(
          api.hiLo('1', DateTime.utc(2026), DateTime.utc(2026, 1, 2)),
          throwsA(anything));
    });

    test('a 200 that is not tide data is a TideDataException', () async {
      final api = NoaaTideApi(
          client: MockClient((_) async => http.Response('<html>', 200)));
      await expectLater(api.stations(), throwsA(isA<TideDataException>()));
    });
  });
}
