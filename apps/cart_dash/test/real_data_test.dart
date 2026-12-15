// Simulated data never mixes with real data (owner, 2026-10-18: "remove all
// fake data only in sim"): the saved trip, media and the dropped trip.v1.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/legacy_state.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_source/media_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

const _cfg = TripConfig(usableWh: 5280, defaultWhPerMile: 150);

DashController _dash(FakeBackend b, TripTracker live, TripTracker sim,
        MediaSource liveMedia, MediaSource simMedia) =>
    DashController(
      backend: b,
      settings: DashSettings.memory(),
      registry: AppRegistry.memory(builtInApps()),
      profile: loadProfile(),
      clock: () => kNow,
      trip: live,
      simTrip: sim,
      media: liveMedia,
      simMedia: simMedia,
      backendFactory: (c) => FakeBackend(config: c),
    );

void main() {
  test('simulated cart data uses the throwaway trip and the media sim', () {
    final live = TripTracker.memory(_cfg), sim = TripTracker.memory(_cfg);
    final liveMedia = NoMediaSource(), simMedia = SimMediaSource();
    final d = _dash(FakeBackend(), live, sim, liveMedia, simMedia);
    addTearDown(d.dispose);
    expect(d.simulated, isTrue);
    expect(d.trip, same(sim));
    expect(d.media, same(simMedia));
  });

  test('real cart data uses the saved trip and no media simulator', () {
    final live = TripTracker.memory(_cfg), sim = TripTracker.memory(_cfg);
    final liveMedia = NoMediaSource(), simMedia = SimMediaSource();
    final d = _dash(
        FakeBackend(
            config: const SourceConfig(
                excar: SourceMode.bridge, charger: SourceMode.live)),
        live,
        sim,
        liveMedia,
        simMedia);
    addTearDown(d.dispose);
    expect(d.simulated, isFalse);
    expect(d.trip, same(live));
    expect(d.media, same(liveMedia));
    expect(liveMedia.state.value.track, isNull);
    expect(sourceMarker(d.backend.config), isNull);
  });

  testWidgets('switching sources moves the dash to the other trip',
      (tester) async {
    final live = TripTracker.memory(_cfg), sim = TripTracker.memory(_cfg);
    final d =
        _dash(FakeBackend(), live, sim, NoMediaSource(), SimMediaSource());
    expect(d.trip, same(sim));
    await d.applySources(const SourceConfig(excar: SourceMode.bridge));
    expect(d.trip, same(live));
    await d.applySources(const SourceConfig());
    expect(d.trip, same(sim));
    d.dispose();
    await tester.pump();
  });

  test('the old mixed trip.v1 is excluded from adoption', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    await prefs.setString('trip.v1', '{"v":1,"total":{"km":415.0}}');
    final legacy = await readLegacyState(prefs, _cfg);
    expect(legacy.cart, isEmpty);
    expect(legacy.pack, isEmpty);
    expect(legacy.odometerKm, isNull);
  });

  testWidgets('the title is the cart name, BINTELLI by default',
      (tester) async {
    final settings = DashSettings.memory();
    final c = await pumpDash(
        tester,
        DashController(
          backend: FakeBackend(values: parked()),
          settings: settings,
          registry: AppRegistry.memory(builtInApps()),
          profile: loadProfile(),
          clock: () => kNow,
          media: SimMediaSource(),
          mapTiles: const MapTiles.grid(),
        ));
    expect(find.text('BINTELLI'), findsOneWidget);
    settings.cartName = 'Porter Cart';
    await tester.pump();
    expect(find.text('PORTER CART'), findsOneWidget);
    settings.cartName = '  ';
    await tester.pump();
    expect(find.text('BINTELLI'), findsOneWidget);
    c.dispose();
  });
}
