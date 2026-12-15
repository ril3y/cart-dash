import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/map_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/map/location_trail.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:location_source/location_source.dart';
import 'package:media_source/media_source.dart';

import 'helpers.dart';

/// Lets the 5 Hz gps.* batch land and the map follow.
Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

MapCamera camera(WidgetTester tester) => tester
    .widget<FlutterMap>(find.descendant(
        of: find.byKey(const Key('map.view')),
        matching: find.byType(FlutterMap)))
    .mapController!
    .camera;

LatLng loopPoint(int i) {
  final (lat, lon) = simLoop()[i];
  return LatLng(lat, lon);
}

void expectNear(LatLng a, LatLng b) {
  expect(distanceM(a.latitude, a.longitude, b.latitude, b.longitude),
      lessThan(0.5));
}

void main() {
  group('LocationTrail', () {
    final t0 = DateTime(2026, 10, 17, 14);
    (double, double) east(double m) =>
        offsetM(kSimCentreLat, kSimCentreLon, m, 0);

    test('keeps a point per few metres moved', () {
      final trail = LocationTrail(minStepM: 3);
      for (var i = 0; i < 10; i++) {
        final (lat, lon) = east(i * 1.1);
        trail.add(lat, lon, t0.add(Duration(seconds: i)));
      }
      // 0, 3.3, 6.6, 9.9 m.
      expect(trail.points, hasLength(4));
    });

    test('a long gap without a fix starts a new drive', () {
      final trail = LocationTrail();
      final (a, b) = east(0);
      final (c, d) = east(50);
      trail.add(a, b, t0);
      trail.add(c, d, t0.add(const Duration(minutes: 1)));
      expect(trail.points, hasLength(2));
      trail.add(a, b, t0.add(const Duration(hours: 1)));
      expect(trail.points, hasLength(1));
    });

    test('over the cap it simplifies, keeping the shape', () {
      final trail = LocationTrail(maxPoints: 100, minStepM: 1);
      // An L: 150 m east, then 150 m north, a point every 2 m.
      var i = 0;
      for (var m = 0.0; m <= 150; m += 2) {
        final (lat, lon) = offsetM(kSimCentreLat, kSimCentreLon, m, 0);
        trail.add(lat, lon, t0.add(Duration(seconds: i++)));
      }
      for (var m = 2.0; m <= 150; m += 2) {
        final (lat, lon) = offsetM(kSimCentreLat, kSimCentreLon, 150, m);
        trail.add(lat, lon, t0.add(Duration(seconds: i++)));
      }
      expect(trail.points.length, lessThanOrEqualTo(100));
      // The corner and both ends survive.
      final corner = offsetM(kSimCentreLat, kSimCentreLon, 150, 0);
      expect(
          trail.points.any((p) =>
              distanceM(p.latitude, p.longitude, corner.$1, corner.$2) < 2.5),
          isTrue);
      expectNear(
          trail.points.first, const LatLng(kSimCentreLat, kSimCentreLon));
    });

    test('simplify drops the middle of a straight line', () {
      final line = [
        for (var m = 0.0; m <= 100; m += 10)
          LatLng(offsetM(kSimCentreLat, kSimCentreLon, m, m).$1,
              offsetM(kSimCentreLat, kSimCentreLon, m, m).$2),
      ];
      expect(simplify(line, 0.5), [line.first, line.last]);
    });

    testWidgets('follows fresh fixes on the bus; ignores stale or no-fix',
        (tester) async {
      final b = FakeBackend(values: gpsAt(0));
      final c = controllerFor(b);
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.trail.points, hasLength(1));
      b.put(gpsAt(1));
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.trail.points, hasLength(2));
      b.put(gpsAt(2), stale: {Keys.gpsLat, Keys.gpsLon});
      await tester.pump(const Duration(milliseconds: 300));
      b.put(gpsAt(3, fix: false));
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.trail.points, hasLength(2));
      c.dispose();
    });
  });

  group('map pane', () {
    testWidgets('follows the cart; a pan stops it until Re-centre',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      await tick(tester);
      expectNear(camera(tester).center, loopPoint(4));
      expect(find.byKey(const Key('map.recentre')), findsNothing);

      b.put(gpsAt(5));
      await tick(tester);
      expectNear(camera(tester).center, loopPoint(5));

      await tester.drag(
          find.byKey(const Key('map.view')), const Offset(160, 40));
      await tick(tester);
      expect(find.byKey(const Key('map.recentre')), findsOneWidget);
      b.put(gpsAt(6));
      await tick(tester);
      final c6 = camera(tester).center;
      expect(
          distanceM(c6.latitude, c6.longitude, loopPoint(6).latitude,
              loopPoint(6).longitude),
          greaterThan(20),
          reason: 'not following after a pan');

      await tester.tap(find.byKey(const Key('map.recentre')));
      await tick(tester);
      expectNear(camera(tester).center, loopPoint(6));
      expect(find.byKey(const Key('map.recentre')), findsNothing);
      c.dispose();
    });

    testWidgets('zoom buttons; north-up / heading-up', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      await tick(tester);
      expect(camera(tester).zoom, MapPane.initialZoom);
      await tester.tap(find.byKey(const Key('map.zoomIn')));
      await tick(tester);
      expect(camera(tester).zoom, MapPane.initialZoom + 1);
      await tester.tap(find.byKey(const Key('map.zoomOut')));
      await tester.tap(find.byKey(const Key('map.zoomOut')));
      await tick(tester);
      expect(camera(tester).zoom, MapPane.initialZoom - 1);

      expect(camera(tester).rotation, 0);
      await tester.tap(find.byKey(const Key('map.orientation')));
      await tick(tester);
      final heading = gpsAt(4)[Keys.gpsHeadingDeg]! as double;
      expect(camera(tester).rotation, closeTo(-heading, 0.01));
      await tester.tap(find.byKey(const Key('map.orientation')));
      await tick(tester);
      expect(camera(tester).rotation, 0);
      c.dispose();
    });

    testWidgets('controls are 64 px touch targets', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      await tester.drag(
          find.byKey(const Key('map.view')), const Offset(100, 0));
      await tick(tester);
      for (final k in [
        'map.zoomIn',
        'map.zoomOut',
        'map.orientation',
        'map.recentre'
      ]) {
        final s = tester.getSize(find.byKey(Key(k)));
        expect(s.width, greaterThanOrEqualTo(64), reason: k);
        expect(s.height, greaterThanOrEqualTo(64), reason: k);
      }
      c.dispose();
    });

    testWidgets('attribution shown; the lat/lon readout toggles on tap',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      expect(find.byKey(const Key('map.attribution')), findsOneWidget);
      expect(find.text('Test grid'), findsOneWidget);
      Text readout() =>
          tester.widget<Text>(find.byKey(const Key('map.readout')));
      expect(readout().data, '±4 m');
      await tester.tap(find.byKey(const Key('map.coords')));
      await tester.pump();
      final p = loopPoint(4);
      expect(readout().data, contains(p.latitude.toStringAsFixed(5)));
      expect(readout().data, contains('W'));
      await tester.tap(find.byKey(const Key('map.coords')));
      await tester.pump();
      expect(readout().data, '±4 m');
      c.dispose();
    });

    test('the app tiles come from the profile, with OSM attribution', () {
      final tiles = MapTiles.network(loadProfile().map);
      expect(
          tiles.urlTemplate, 'https://tile.openstreetmap.org/{z}/{x}/{y}.png');
      expect(tiles.attribution, '© OpenStreetMap contributors');
      expect(kMapUserAgentPackage, 'com.ril3y.cartdash.cart_dash');
    });

    testWidgets('no fix: last position greyed, "No GPS" in the pane only',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      expect(find.byKey(const Key('map.noGps')), findsNothing);
      b.put({...gpsAt(4), Keys.gpsFix: false},
          stale: {Keys.gpsLat, Keys.gpsLon, Keys.gpsHeadingDeg});
      await tick(tester);
      expect(find.byKey(const Key('map.noGps')), findsOneWidget);
      final arrow = tester.widget<CartArrow>(find.byKey(const Key('map.cart')));
      expect(arrow.color, CartPalette.day.textFaint);
      // Quiet: nothing in the status bar right after the loss.
      expect(find.byKey(const Key('status.gps')), findsNothing);
      c.dispose();
    });

    test(
        'review 2026-12-14 (Codex probe) the offline map coordinate chip '
        'waits for a position in both states', () {
      const gps = GpsView();
      expect(gps.coordinateText(full: true), 'No GPS fix');
      expect(gps.coordinateText(full: false), 'No GPS fix');
    });

    testWidgets('never had a fix: just "No GPS", no map', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.gpsFix: false,
        Keys.gpsLat: null,
        Keys.gpsLon: null,
      });
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      expect(find.byKey(const Key('map.noGps')), findsOneWidget);
      expect(find.byType(FlutterMap), findsNothing);
      c.dispose();
    });
  });

  group('status bar GPS icon', () {
    Future<DashController> at(WidgetTester tester, Duration later,
        {bool fix = false}) {
      final b = FakeBackend(values: {...parked(), Keys.gpsFix: fix});
      return pumpDash(
          tester,
          DashController(
            backend: b,
            settings: DashSettings.memory(theme: ThemeChoice.day),
            registry: AppRegistry.memory(builtInApps()),
            profile: loadProfile(),
            clock: () => kNow.add(later),
            initialApp: 'builtin.battery',
            media: SimMediaSource(),
            mapTiles: const MapTiles.grid(),
          ));
    }

    testWidgets('only after two minutes without a fix', (tester) async {
      var c = await at(tester, const Duration(minutes: 1));
      expect(find.byKey(const Key('status.gps')), findsNothing);
      c.dispose();
      c = await at(tester, const Duration(minutes: 3));
      expect(find.byKey(const Key('status.gps')), findsOneWidget);
      c.dispose();
      c = await at(tester, const Duration(minutes: 3), fix: true);
      expect(find.byKey(const Key('status.gps')), findsNothing);
      c.dispose();
    });

    testWidgets('not while the map is on screen (it says so itself)',
        (tester) async {
      final c = await at(tester, const Duration(minutes: 3));
      c.open('builtin.map');
      await tick(tester);
      expect(find.byKey(const Key('status.gps')), findsNothing);
      c.dispose();
    });
  });

  testWidgets('home tile: a live mini-map that opens the Map app',
      (tester) async {
    final b = FakeBackend(values: parked());
    final c = await pumpDash(tester, controllerFor(b));
    expect(find.byKey(const Key('map.tile.view')), findsOneWidget);
    expect(find.byKey(const Key('map.cart')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const Key('map.tile.label'))).data,
        'Map');
    final s = tester.getSize(find.byKey(const Key('home.builtin.map.mini')));
    expect(s.height, greaterThanOrEqualTo(64));
    await tester.tap(find.byKey(const Key('home.builtin.map.mini')));
    await tick(tester);
    expect(c.currentApp, 'builtin.map');
    expect(find.byKey(const Key('map.view')), findsOneWidget);
    c.dispose();
  });
}
