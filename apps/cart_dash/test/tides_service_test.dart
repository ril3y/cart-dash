import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/tides/tide_service.dart';
import 'package:cart_dash/src/tides/tide_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'tide_fixtures.dart';

void main() {
  late DateTime now;
  late bool online;
  late FakeTideApi api;
  late MemoryTideStore store;

  setUp(() {
    now = DateTime.utc(2026, 10, 26, 15);
    online = false;
    api = FakeTideApi();
    store = MemoryTideStore();
  });

  Future<TideService> make({bool sim = true}) async {
    final s = TideService(
        store: store,
        api: api,
        network: () async => online,
        now: () => now,
        acceptSimulatedFix: sim,
        chunkPause: Duration.zero);
    await s.ready;
    await pumpEventQueue();
    return s;
  }

  test('first run, no fix: nothing to fetch, nothing shown', () async {
    online = true;
    final s = await make();
    expect(s.station, isNull);
    expect(s.current, isNull);
    expect(api.calls, isEmpty);
    expect(s.sync, TideSync.ok);
  });

  test('a fix while offline (or metered) waits for Wi-Fi', () async {
    final s = await make();
    s.noteFix(kHarbor.lat, kHarbor.lon);
    await pumpEventQueue();
    expect(s.sync, TideSync.waitingForNetwork);
    expect(api.calls, isEmpty);
    expect(s.position, isNotNull);
    // The fix is kept, rounded to about a kilometre.
    expect(store.prefs.lastLat, (kHarbor.lat * 100).round() / 100);
  });

  test('online: stations, then a year of predictions for the nearest',
      () async {
    online = true;
    final s = await make();
    s.noteFix(kInlet.lat + .001, kInlet.lon);
    await pumpEventQueue();
    expect(api.calls, ['stations', 'hilo ${kInlet.id}', 'hilo ${kInlet.id}']);
    expect(s.sync, TideSync.ok);
    expect(s.station, kInlet);
    expect(s.table!.station, kInlet);
    expect(s.table!.aheadOf(now), greaterThan(const Duration(days: 390)));
    expect(store.table, same(s.table));
    expect(store.stations!.stations, hasLength(3));
    final n = s.current!;
    expect(n.station, kInlet);
    expect(s.context['tide.stationId'], kInlet.id);
    expect(s.distanceKm()!, lessThan(.5));
  });

  test('offline restart: everything from the cache, no network', () async {
    online = true;
    await (await make()).ready;
    final first = await make();
    first.noteFix(kHarbor.lat, kHarbor.lon);
    await pumpEventQueue();
    api.calls.clear();
    online = false;
    final again = await make();
    expect(again.current, isNotNull);
    expect(again.station, kHarbor);
    expect(again.position, isNotNull); // the saved fix
    expect(api.calls, isEmpty);
    expect(again.sync, TideSync.ok);
  });

  test('refreshes when the cache runs low, only on Wi-Fi', () async {
    store
      ..stations = StationList(sampleStations(), now)
      ..table = syntheticTable(now, ahead: 40)
      ..prefs = TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon);
    final s = await make();
    expect(s.current, isNotNull);
    expect(s.sync, TideSync.waitingForNetwork);
    expect(api.calls, isEmpty);
    online = true;
    // A relaxed refresh waits its retry time ...
    await s.syncNow();
    expect(api.calls, ['hilo ${kHarbor.id}', 'hilo ${kHarbor.id}']);
    expect(s.table!.aheadOf(now), greaterThan(const Duration(days: 390)));
    expect(store.tableWrites, 1);
  });

  test(
      'review 2026-12-14: NOAA sends nothing for one chunk: the fetch fails '
      'and the old table stays', () async {
    final old = syntheticTable(now, ahead: 40);
    store
      ..stations = StationList(sampleStations(), now)
      ..table = old
      ..prefs = TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon);
    api.emptyChunks = {1};
    final s = await make(); // offline: no fetch yet
    online = true;
    await s.syncNow();
    expect(api.calls, ['hilo ${kHarbor.id}', 'hilo ${kHarbor.id}']);
    expect(s.sync, TideSync.failed);
    expect(s.error, startsWith('NOAA sent no predictions for '));
    expect(
        identical(s.table, old) || s.table!.fetchedAt == old.fetchedAt, isTrue);
    expect(store.tableWrites, 0);
    expect(s.current, isNotNull, reason: 'the old table still serves now');
  });

  test(
      'review 2026-12-14 (Codex probe): a truncated download (one '
      'prediction per chunk) never replaces a working table', () async {
    final old = syntheticTable(now, ahead: 40);
    store
      ..stations = StationList(sampleStations(), now)
      ..table = old
      ..prefs = TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon);
    api.truncate = true;
    final s = await make(); // offline: no fetch yet
    online = true;
    await s.syncNow();
    expect(s.sync, TideSync.failed);
    expect(s.error, startsWith('NOAA sent incomplete data'));
    expect(store.tableWrites, 0);
    expect(s.table!.fetchedAt, old.fetchedAt);
    expect(s.current, isNotNull);
    // Reloaded from the store: still the old table.
    final again = await make();
    expect(again.table!.fetchedAt, old.fetchedAt);
    expect(again.current, isNotNull);
  });

  test("the owner's station sticks wherever the cart goes", () async {
    online = true;
    final s = await make();
    s.noteFix(kHarbor.lat, kHarbor.lon);
    await pumpEventQueue();
    await s.choose(kBay);
    expect(s.manual, isTrue);
    expect(s.station, kBay);
    expect(s.table!.station, kBay);
    s.noteFix(kInlet.lat, kInlet.lon);
    await pumpEventQueue();
    expect(s.station, kBay);
    expect(store.prefs.stationId, kBay.id);
    // Back to the nearest.
    await s.choose(null);
    expect(s.manual, isFalse);
    expect(s.station, kInlet);
    expect(s.table!.station, kInlet);
  });

  test('a failed download says why and backs off', () async {
    online = true;
    api.fail = const SocketException('no route');
    final s = await make();
    s.noteFix(kHarbor.lat, kHarbor.lon);
    await pumpEventQueue();
    expect(s.sync, TideSync.failed);
    expect(s.error, 'No connection');
    api.calls.clear();
    s.noteFix(kBay.lat, kBay.lon); // moved: tries again only after 15 min
    await pumpEventQueue();
    expect(api.calls, isEmpty);
    now = now.add(const Duration(minutes: 16));
    api.fail = null;
    await s.syncNow();
    expect(s.sync, TideSync.ok);
    expect(s.current, isNotNull);
  });

  test('the chooser asks for the list even with a station chosen', () async {
    store
      ..table = syntheticTable(now, ahead: 300)
      ..prefs = TidePrefs(stationId: kHarbor.id);
    online = true;
    final s = await make();
    expect(api.calls, isEmpty);
    expect(s.nearby(), isEmpty);
    await s.wantStations();
    expect(api.calls, ['stations']);
    expect(s.nearby().map((e) => e.$1).first, kHarbor);
  });

  test('simulated GPS is ignored unless asked for', () async {
    online = true;
    final b = FakeBackend(values: gpsAt(0));
    final bus = BusModel(b.bus);
    addTearDown(bus.dispose);
    final s = await make(sim: false);
    s.follow(bus);
    await pumpEventQueue();
    expect(s.position, isNull);
    final t = await make(sim: true);
    t.follow(bus);
    await pumpEventQueue();
    expect(t.position, isNotNull);
    expect(bus.flag(Keys.gpsFix), isTrue);
  });
}
