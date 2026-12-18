// Goldens at 1280x720, ratio 1.0: every pane parked (the focused ones full
// width under the driving HUD), Home and Trips while driving (panes look
// the same moving; only the stage or HUD differs), day and night,
// plus charging, a fault, and a red cart.
// Night comes from body.lights (theme Auto), as in the car.
import 'dart:async';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/controller/power_monitor.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/lighting/lighting_auto_settings.dart';
import 'package:cart_dash/src/map/offline/offline_layer.dart';
import 'package:cart_dash/src/map/offline/offline_maps.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// flutter_map's Tile widget (it holds the exported TileImage) is not
// exported. flutter_map is pinned to one exact version in pubspec.yaml, so
// a change here fails to compile instead of passing quietly.
// ignore: implementation_imports
import 'package:flutter_map/src/layer/tile_layer/tile.dart' show Tile;
import 'package:flutter_test/flutter_test.dart';
import 'package:location_source/location_source.dart';

import 'helpers.dart';

typedef Values = Map<String, Object?> Function(bool lights);

class Shot {
  const Shot(this.app, this.values,
      {this.page,
      this.readHistory = false,
      this.trip = false,
      this.charges = false,
      this.trips = false,
      this.side = InfoSide.left,
      this.ended = false,
      this.beside = false,
      this.pickTrend = false,
      this.taps = const []});
  final String app;
  final Values values;
  final String? page;
  final bool readHistory;

  /// Seed the trip meter with [sampleTrip] (else it is new: default Wh/mi).
  final bool trip;

  /// Seed recorded charges ([sampleChargeLog]), one still running.
  final bool charges;

  /// Seed recorded trips ([sampleTripLog]), one still running.
  final bool trips;

  /// Keys tapped before the shot.
  final List<String> taps;

  /// With [trips]: every trip has ended (Trips › Now between drives).
  final bool ended;

  /// The app beside the stage (about 600 px), not full width.
  final bool beside;

  /// After [taps]: tap the newest trip's dot on Trends' voltage chart.
  final bool pickTrend;

  /// The driver-info side (Settings › Display).
  final InfoSide side;
}

Map<String, Object?> withFault(bool l) => {
      ...parked(lights: l),
      Keys.faultCodes: [17],
      Keys.alarmCodes: [23],
    };

void main() {
  final shots = <String, Shot>{
    // Parked.
    'home': Shot('builtin.home', (l) => parked(lights: l)),
    'media': Shot('builtin.media', (l) => parked(lights: l)),
    'charging':
        Shot('builtin.charging', (l) => equalizing(lights: l), charges: true),
    'charging_history': Shot('builtin.charging', (l) => equalizing(lights: l),
        charges: true, taps: ['charging.view.history']),
    'charging_detail': Shot('builtin.charging', (l) => equalizing(lights: l),
        charges: true, taps: ['charging.view.history', 'charging.history.1']),
    'battery': Shot('builtin.battery', (l) => parked(lights: l)),
    'lighting': Shot('builtin.lighting', (l) => parked(lights: l)),
    'trip':
        Shot('builtin.trip', (l) => parked(lights: l), trip: true, trips: true),
    'trip_history': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true, taps: ['trips.view.history']),
    'trip_detail': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true, taps: ['trips.view.history', 'trips.history.1']),
    'trip_trends': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true, taps: ['trips.view.trends']),
    // Between drives: Now shows the last trip, not empty axes.
    'trip_last': Shot('builtin.trip', (l) => parked(lights: l),
        trip: true, trips: true, ended: true),
    // Beside the stage (about 600 px): each view stacks.
    'trip_beside': Shot('builtin.trip', (l) => parked(lights: l),
        trip: true, trips: true, beside: true),
    'trip_history_beside': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true, beside: true, taps: ['trips.view.history']),
    'trip_detail_beside': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true,
        beside: true,
        taps: ['trips.view.history', 'trips.history.1']),
    'trip_trends_beside': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true, beside: true, taps: ['trips.view.trends']),
    // A trip picked on Trends: its route, the sag pinned, its figures.
    'trip_trends_picked': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true, pickTrend: true, taps: ['trips.view.trends']),
    'trip_trends_picked_beside': Shot('builtin.trip', (l) => parked(lights: l),
        trips: true,
        beside: true,
        pickTrend: true,
        taps: ['trips.view.trends']),
    'apps': Shot('builtin.apps', (l) => parked(lights: l)),
    'settings': const Shot('builtin.settings', withFault),
    'settings_faults': const Shot('builtin.settings', withFault,
        page: 'faults', readHistory: true),
    'settings_display':
        Shot('builtin.settings', (l) => parked(lights: l), page: 'display'),
    'settings_topbar':
        Shot('builtin.settings', (l) => parked(lights: l), page: 'topbar'),
    // The parking-brake telltale beside the gear (the owner's verified
    // input map: DISignal bit 14 clear, as in the dump).
    'home_brake': Shot(
        'builtin.home',
        (l) => {
              ...parked(lights: l),
              Keys.ctrlInputsVerified: ['park_brake'],
              Keys.parkBrake: true,
            }),
    // Key off, head unit on ACC: the cable is there, the controller is
    // silent. Controller figures and the estimate's SOC are blank, and
    // the stage says "Cart off" (the status bar's key glyph too).
    'home_cart_off': Shot(
        'builtin.home',
        (l) => {
              ...parked(lights: l),
              Keys.ctrlLink: 'off',
              Keys.batterySocPct: 99.0,
              Keys.batterySocSource: 'estimate',
            }),
    // Charging seen from Home (the stage turns green).
    'home_charging': Shot('builtin.home', (l) => equalizing(lights: l)),
    // Moving: apps look the same as parked; only the stage differs (blue
    // arch while driving).
    'home_moving': Shot('builtin.home', (l) => cruising(lights: l), trip: true),
    // A focused app while driving: the HUD's speed and limit.
    'trip_moving': Shot('builtin.trip', (l) => cruising(lights: l),
        trip: true, trips: true),
    // The driver info on the right (this cart's profile default): Home
    // parked and moving, and a focused app while driving.
    'home_right':
        Shot('builtin.home', (l) => parked(lights: l), side: InfoSide.right),
    'home_moving_right': Shot('builtin.home', (l) => cruising(lights: l),
        trip: true, side: InfoSide.right),
    'trip_moving_right': Shot('builtin.trip', (l) => cruising(lights: l),
        trip: true, trips: true, side: InfoSide.right),
    // The HUD over the map and a list, on this cart's side.
    'map_moving_right':
        Shot('builtin.map', (l) => cruising(lights: l), side: InfoSide.right),
    'settings_right': Shot('builtin.settings', (l) => parked(lights: l),
        side: InfoSide.right),
  };

  for (final e in shots.entries) {
    for (final night in [false, true]) {
      final mode = night ? 'night' : 'day';
      testWidgets('${e.key} ($mode)', (tester) async {
        final s = e.value;
        final b = FakeBackend(
            values: s.values(night),
            health: sampleHealth(),
            history: sampleHistory());
        final c = controllerFor(b,
            app: s.app,
            page: s.page,
            trip: s.trip ? sampleTrip() : null,
            sessionLog: s.charges
                ? sampleChargeLog()
                : (s.trips ? sampleTripLog(open: !s.ended) : null),
            settings: DashSettings.memory(
                theme: night ? ThemeChoice.auto : ThemeChoice.day,
                infoSide: s.side));
        // One recorder step: it resumes the running charge.
        if (s.charges || s.trips) c.sessionLog.recorder.tick(kNow);
        await pumpDash(tester, c);
        if (s.beside) {
          c.registry.setFocus(s.app, false);
          await tester.pump();
        }
        for (final k in s.taps) {
          await tester.tap(find.byKey(Key(k)));
          await tester.pump();
        }
        if (s.pickTrend) {
          final f = find.byKey(const Key('trips.trends.volts'));
          final chart = tester.widget<TimeSeriesChart>(f);
          final o = TimeSeriesChart.dotOffsetOf(
              tester.state<State<TimeSeriesChart>>(f),
              chart.lines.single.points.last.id!)!;
          await tester.tapAt(tester.getTopLeft(f) + o);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
        }
        // The route map fits its camera on its first layout; tiles and the
        // route paint on the next frame.
        if (s.trips) await tester.pump(const Duration(milliseconds: 50));
        if (s.readHistory) {
          await tester.tap(find.byKey(const Key('faults.readHistory')));
          await settle(tester);
        }
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/${e.key}_$mode.png'));
        c.dispose();
      });
    }
  }

  // Controller app: Live with every reading, Power after a hill pull,
  // Settings with battery protection. (Regenerated 2026-10-27: the images
  // dated from before the focus layout, the Changes tab and the status-bar
  // gear/battery, so they still showed the full stage beside the pane.)
  for (final tab in [
    ControllerTab.live,
    ControllerTab.mode,
    ControllerTab.power,
    ControllerTab.settings
  ]) {
    for (final night in [false, true]) {
      final mode = night ? 'night' : 'day';
      testWidgets('controller ${tab.name} ($mode)', (tester) async {
        final b = FakeBackend(
            config: const SourceConfig(
                excar: SourceMode.bridge, charger: SourceMode.live),
            values: {
              ...parked(lights: night),
              Keys.ctrlKsiVoltage: 49.27,
              Keys.ctrlSupplyVoltage: 13.11,
              Keys.ctrlBoardTempC: 61,
              Keys.ctrlUvDeratePct: 100.0,
              Keys.throttlePct: 0.0,
              Keys.ctrlMotorCurrent: 0.1,
            })
          ..settingsReadout = sampleSettings()
          ..liveReadout = sampleLive();
        if (tab == ControllerTab.mode) {
          // A writable controller in Standard (the drive-mode buttons on).
          b.driveModes = DriveModeService(
              GoldenTuningIo(), MemoryTuningBaselineStore(durable: true));
        }
        final c = controllerFor(b,
            app: 'builtin.controller',
            theme: night ? ThemeChoice.auto : ThemeChoice.day);
        if (tab == ControllerTab.power) {
          final t0 = kNow.subtract(const Duration(seconds: 60));
          for (var i = 0; i <= 120; i++) {
            final a = i < 40 ? 0.0 : (i < 80 ? 20.0 + (i - 40) * 4 : 0.0);
            c.powerMonitor.add(PowerSample(
                t0.add(Duration(milliseconds: 500 * i)),
                a == 0 ? 50.3 : 50.3 - 0.062 * a,
                a));
          }
        }
        await pumpDash(tester, c);
        if (tab != ControllerTab.live) {
          await tester.tap(find.descendant(
              of: find.byKey(const Key('controller.tabs')),
              matching: find.text(switch (tab) {
                ControllerTab.mode => 'Mode',
                ControllerTab.power => 'Power',
                _ => 'Settings',
              })));
          await settle(tester);
        }
        await tester.pump(const Duration(milliseconds: 50));
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/controller_${tab.name}_$mode.png'));
        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.pump(const Duration(seconds: 3));
      });
    }
  }

  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('settings_wifi ($mode)', (tester) async {
      final wifi = SimWifiSource();
      final c = controllerFor(FakeBackend(values: parked(lights: night)),
          app: 'builtin.settings',
          page: 'wifi',
          wifi: wifi,
          theme: night ? ThemeChoice.auto : ThemeChoice.day);
      await pumpDash(tester, c);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/settings_wifi_$mode.png'));
      await tester.pumpWidget(const SizedBox());
      c.dispose();
    });
  }

  // Map on a downloaded offline area (real Protomaps tiles, z12-15, in
  // test/fixtures/offline_maps; OpenStreetMap data).
  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('map offline ($mode)', (tester) async {
      // vector_map_tiles asks path_provider for a temp folder.
      final tmp = Directory.systemTemp.createTempSync('vmt');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tmp.path);
      final maps = (await tester.runAsync(
          () => OfflineMaps.load(Directory('test/fixtures/offline_maps'))))!;
      final a = maps.areas.single;
      final b = FakeBackend(values: {
        ...parked(lights: night),
        Keys.gpsLat: a.center.latitude,
        Keys.gpsLon: a.center.longitude,
        Keys.gpsFix: true,
      });
      final c = controllerFor(b,
          app: 'builtin.map',
          offlineMaps: maps,
          theme: night ? ThemeChoice.auto : ThemeChoice.day);
      await pumpDash(tester, c);
      // Tiles load and rasterize asynchronously (real time, not fake).
      // Neither a fixed wait nor "the frame stopped changing" was enough:
      // under load one tile could stay the grid placeholder for longer
      // than the quiet window. Wait until every tile in view that the
      // fixture has is loaded, then for the frame to stop changing.
      await settleTiles(tester,
          ready: () => offlineTilesReady(tester), quiet: _tileQuiet);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/map_offline_$mode.png'));
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.pump(const Duration(seconds: 3));
    });
  }

  // Map: the cart on the sim loop with this drive's trail behind it, on the
  // drawn test grid (never the network).
  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('map with a trail ($mode)', (tester) async {
      final b = FakeBackend(values: parked(lights: night));
      final c = controllerFor(b,
          app: 'builtin.map',
          theme: night ? ThemeChoice.auto : ThemeChoice.day);
      driveTrail(c, upTo: 4);
      await pumpDash(tester, c);
      // The online grid's tiles alone never count as offline tiles ready.
      expect(find.byType(Tile), findsWidgets);
      expect(await offlineTilesReady(tester), isFalse);
      await expectLater(
          find.byType(MaterialApp), matchesGoldenFile('goldens/map_$mode.png'));
      c.dispose();
    });
  }

  testWidgets('settleTiles returns when the first frame is already final',
      (tester) async {
    await tester
        .pumpWidget(const MaterialApp(home: ColoredBox(color: Colors.teal)));
    await settleTiles(tester,
        ready: () async => true,
        quiet: const Duration(seconds: 1),
        max: const Duration(seconds: 10));
  });

  testWidgets('map without a fix: last position greyed (day)', (tester) async {
    final b = FakeBackend(
        values: {...parked(), Keys.gpsFix: false},
        stale: {Keys.gpsLat, Keys.gpsLon, Keys.gpsHeadingDeg});
    final c = controllerFor(b, app: 'builtin.map', theme: ThemeChoice.day);
    driveTrail(c, upTo: 4);
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/map_nofix_day.png'));
    c.dispose();
  });

  testWidgets('home with a fault, plugged in at 100 % (day)', (tester) async {
    final b = FakeBackend(values: {
      ...withFault(false),
      Keys.chargerAcPresent: true,
      Keys.chargerSocPct: 100,
      Keys.chargerStage: 'done',
      Keys.packSocPct: 100.0,
      Keys.batteryChargeOutcome: 'complete',
    });
    final c = controllerFor(b, theme: ThemeChoice.day);
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_fault_complete_day.png'));
    c.dispose();
  });

  // Lighting with the relay box (sim): every tile state on one screen
  // (docs/specs/relay-box-and-mesh-integration.md §8). Headlights On with
  // the ILL wire's "Lamps on", High beams Pending, Underglow On with the
  // "Changed remotely" chip, the horn's hold-to-sound, the fan's "Didn't
  // switch", and Aux 1 Unavailable. (Sent belongs to trigger accessories,
  // none of which is wired in v1.) Restore is on offer.
  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('lighting_relay ($mode)', (tester) async {
      final b = FakeBackend(
          config: const SourceConfig(relay: RelayMode.sim),
          values: {
            ...parked(lights: night),
            ...relayReady(on: {'light.low_beam': true, 'light.running': true}),
            Keys.bodyLights: true,
          });
      b.admin.setStatus(readyRelay());
      b.accessories
        ..unavailable['light.overhead'] = 'RELAY_6 is not on this box'
        ..chips['light.running'] = 'Changed remotely'
        ..restorableIds = ['light.rope'];
      final c = controllerFor(b,
          app: 'builtin.lighting',
          theme: night ? ThemeChoice.auto : ThemeChoice.day);
      await pumpDash(tester, c);
      b.accessories.outcome = AccessoryOutcome.notConfirmed;
      await tester.tap(find.byKey(const Key('lighting.tile.light.rope')));
      await tester.pump();
      b.accessories
        ..outcome = AccessoryOutcome.confirmed
        ..pending = Completer<void>();
      await tester.tap(find.byKey(const Key('lighting.tile.light.high_beam')));
      await tester.pump();
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/lighting_relay_$mode.png'));
      b.accessories.pending!.complete();
      await tester.pump();
      c.dispose();
    });
  }

  // Home with each light function the relay box reads back on: the cart
  // art draws it and the status bar shows its telltale (running lights and
  // low beams green, high beams blue). Night, where the beams show; and
  // one day shot with every function on.
  for (final (name, ids, night) in const [
    ('low_beam', ['light.low_beam'], true),
    ('high_beam', ['light.low_beam', 'light.high_beam'], true),
    ('running', ['light.running'], true),
    ('rope', ['light.rope'], true),
    ('underglow', ['light.underglow'], true),
    ('overhead', ['light.overhead'], true),
    (
      'all',
      [
        'light.low_beam',
        'light.high_beam',
        'light.running',
        'light.rope',
        'light.overhead',
      ],
      false
    ),
  ]) {
    final mode = night ? 'night' : 'day';
    testWidgets('home_light_$name ($mode)', (tester) async {
      final b = FakeBackend(
          config: const SourceConfig(relay: RelayMode.sim),
          values: {
            ...parked(lights: night),
            ...relayReady(on: {for (final id in ids) id: true}),
            // Not in the default map; on for its own shot only.
            if (ids.contains('light.underglow'))
              Keys.accessory('light.underglow'): true,
          });
      b.admin.setStatus(readyRelay());
      final c =
          controllerFor(b, theme: night ? ThemeChoice.auto : ThemeChoice.day);
      await pumpDash(tester, c);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/home_light_${name}_$mode.png'));
      c.dispose();
    });
  }

  // All lights off with the dash headlight switch still on: the relays
  // go off, the ILL input still reads the lamps lit, and the header says
  // to turn the cart's own switch off (they are wired in parallel).
  testWidgets('lighting_relay_dashswitch (day)', (tester) async {
    final b =
        FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
      ...parked(),
      ...relayReady(on: {'light.low_beam': true, 'light.rope': true}),
      Keys.bodyLights: true,
    });
    b.admin.setStatus(readyRelay());
    b.accessories.illStillOn = true;
    final c = controllerFor(b, app: 'builtin.lighting', theme: ThemeChoice.day);
    await pumpDash(tester, c);
    await tester.tap(find.byKey(const Key('lighting.allOff')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/lighting_relay_dashswitch_day.png'));
    c.dispose();
  });

  // Lighting's rules: the status line (running lights on with the key, by
  // default), and Lighting settings (Sensing, then per-light chips).
  for (final dialog in [false, true]) {
    final name = dialog ? 'lighting_auto_settings_day' : 'lighting_auto_day';
    testWidgets(name, (tester) async {
      final b = FakeBackend(
          config: const SourceConfig(relay: RelayMode.sim),
          values: {...parked(), ...relayReady()});
      b.admin.setStatus(readyRelay());
      final c = controllerFor(b,
          app: 'builtin.lighting',
          theme: ThemeChoice.day,
          lightingAuto: LightingAutoSettings.memory());
      await pumpDash(tester, c);
      await tester.pump(const Duration(milliseconds: 600));
      if (dialog) {
        await tester.tap(find.byKey(const Key('lighting.auto.settings')));
        await tester.pumpAndSettle();
      }
      await expectLater(
          find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
      c.dispose();
    });
  }

  // The shipped map (owner, 2026-10-27): running lights (inverted, on
  // through NC) and rope lights on the box; sensed headlights are no tile,
  // only the status-bar telltale.
  testWidgets('lighting_default (night)', (tester) async {
    final b =
        FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
      ...parked(lights: true),
      Keys.relayLink: 'ready',
      Keys.accessory('light.running'): true,
      Keys.accessory('light.rope'): false,
    });
    b.accessories.map = AccessoryMap.defaults;
    b.admin.setStatus(readyRelay());
    final c = controllerFor(b, app: 'builtin.lighting');
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/lighting_default_night.png'));
    c.dispose();
  });

  // The box offline: every tile Stale (hatched, with its age), the header
  // says the dash switch still works.
  testWidgets('lighting_relay_offline (day)', (tester) async {
    final b =
        FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
      ...parked(),
      ...relayReady(on: {'light.low_beam': true}),
    }, stale: {
      for (final a in kSix.accessories) Keys.accessory(a.id)
    });
    b
      ..put({Keys.relayLink: 'offline'})
      ..admin.setStatus(readyRelay());
    final c = controllerFor(b,
        app: 'builtin.lighting',
        theme: ThemeChoice.day,
        clock: () => kNow.add(const Duration(seconds: 12)));
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/lighting_relay_offline_day.png'));
    c.dispose();
  });

  // Settings › Relay box: the status card and the channel list.
  testWidgets('settings_relaybox (day)', (tester) async {
    final b = FakeBackend(
        config: const SourceConfig(relay: RelayMode.sim),
        values: {...parked(), ...relayReady()});
    b.admin.setStatus(readyRelay());
    final c = controllerFor(b,
        app: 'builtin.settings', page: kRelayBoxPage, theme: ThemeChoice.day);
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_relaybox_day.png'));
    c.dispose();
  });

  // Settings › Relay box with a draft (owner, 2026-10-30): an edited row,
  // the bar under the page ("1 change · Discard · Save"), and the click
  // test off with its reason under it.
  testWidgets('settings_relaybox_draft (day)', (tester) async {
    final b = FakeBackend(
        config: const SourceConfig(relay: RelayMode.sim),
        values: {...parked(), ...relayReady()});
    b.admin.setStatus(readyRelay());
    b.admin.clickBlocked = 'Only while stopped: no speed reading';
    final c = controllerFor(b,
        app: 'builtin.settings', page: kRelayBoxPage, theme: ThemeChoice.day);
    await pumpDash(tester, c);
    final row = find.byKey(const Key('relay.channel.RELAY_5'));
    await tester.scrollUntilVisible(row, 200,
        scrollable: find
            .descendant(
                of: find.byKey(const Key('relay.list')),
                matching: find.byType(Scrollable))
            .first);
    await tester.tap(find.descendant(of: row, matching: find.text('CH 5')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('relay.edit.label')), 'Cooler');
    await tester.pump();
    await tester.runAsync(
        () => Scrollable.ensureVisible(tester.element(row), alignment: 0.15));
    await tester.pump();
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/settings_relaybox_draft_day.png'));
    c.dispose();
  });

  testWidgets('regen while moving (day)', (tester) async {
    final b = FakeBackend(values: {
      ...cruising(),
      Keys.speedMph: 14.2,
      Keys.powerKw: -3.1,
      Keys.ctrlLimitReason: null,
    });
    final c = controllerFor(b, theme: ThemeChoice.day);
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_regen_day.png'));
    c.dispose();
  });

  testWidgets('a red cart in low-battery derate, regen (night)',
      (tester) async {
    final b = FakeBackend(values: {
      ...cruising(lights: true),
      Keys.speedMph: 9.6,
      Keys.powerKw: -2.4,
      Keys.packSocPct: 18.0,
      Keys.ctrlLimitReason: 'Battery sag',
    });
    final c = controllerFor(b, color: const Color(0xFFC6262E));
    await pumpDash(tester, c);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_red_derate_night.png'));
    c.dispose();
  });

  // The Lighting widget on Home at every kind of size (owner, 2026-10-30):
  // six toggles marked for Home; a small one ends in "+N more", a large
  // one shows them all.
  for (final (name, span) in const [
    ('small', GridSpan.small),
    ('tall', GridSpan.tall),
    ('large', GridSpan.large),
  ]) {
    testWidgets('home_lighting_${name}_day', (tester) async {
      final b = FakeBackend(
          config: const SourceConfig(relay: RelayMode.sim),
          values: {
            ...parked(),
            ...relayReady(on: {'light.rope': true}),
            for (final id in ['light.underglow', 'aux.fan', 'aux.1'])
              Keys.accessory(id): false,
          });
      b.admin.setStatus(readyRelay());
      b.accessories.map = AccessoryMap([
        for (final (id, role) in const [
          ('light.running', 'RELAY_1'),
          ('light.rope', 'RELAY_2'),
          ('light.overhead', 'RELAY_3'),
          ('light.underglow', 'RELAY_4'),
          ('aux.fan', 'RELAY_5'),
          ('aux.1', 'RELAY_6'),
        ])
          AccessoryCatalog.config(id, RelayChannel(role))
              .copyWith(activeLow: false, showOnHome: true),
      ]);
      final registry = AppRegistry.memory(builtInApps());
      final c = controllerFor(b,
          app: kHomeAppId,
          theme: ThemeChoice.day,
          registry: registry,
          homeLayout: HomeLayout.memory(registry, [
            Placement('builtin.lighting.toggles', span: span),
          ]));
      await pumpDash(tester, c);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/home_lighting_${name}_day.png'));
      c.dispose();
    });
  }

  // Each built-in widget at both sizes, with live data and with nothing on
  // the bus ("—"), day and night: one small golden per widget and state.
  const widgetShots = {
    'media': 'builtin.media.nowplaying',
    'map': 'builtin.map.mini',
    'battery': 'builtin.battery.health',
    'charging': 'builtin.charging.status',
    'trip': 'builtin.trip.summary',
  };
  for (final e in widgetShots.entries) {
    for (final live in [true, false]) {
      for (final night in [false, true]) {
        final name =
            'widget_${e.key}_${live ? 'live' : 'missing'}_${night ? 'night' : 'day'}';
        testWidgets(name, (tester) async {
          final spec = builtInApps()
              .expand((a) => a.widgets)
              .firstWhere((w) => w.id == e.value);
          Widget cell(BuildContext context, GridSpan size) => SizedBox(
                width: size == GridSpan.wide ? 512 : 248,
                height: 180,
                child: CartTile(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                  child: spec.builder(context, size),
                ),
              );
          final host = AppEntry(
            id: 'test.board',
            label: 'Board',
            icon: Icons.crop_square,
            pane: (context) => Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: const Key('board'),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (spec.spans.contains(GridSpan.small))
                    cell(context, GridSpan.small),
                  const SizedBox(height: 16),
                  if (spec.spans.contains(GridSpan.wide))
                    cell(context, GridSpan.wide),
                ]),
              ),
            ),
          );
          final values = live
              ? (e.key == 'charging'
                  ? equalizing(lights: night)
                  : parked(lights: night))
              : <String, Object?>{Keys.bodyLights: night};
          final b = FakeBackend(
              values: values,
              health: live ? sampleHealth() : null,
              history: live ? sampleHistory() : null);
          final c = controllerFor(b,
              app: 'test.board',
              trip: live ? sampleTrip() : null,
              theme: night ? ThemeChoice.auto : ThemeChoice.day,
              registry: AppRegistry.memory([...builtInApps(), host]));
          await pumpDash(tester, c);
          await tester.pump();
          await expectLater(find.byKey(const Key('board')),
              matchesGoldenFile('goldens/$name.png'));
          c.dispose();
        });
      }
    }
  }

  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('home edit ($mode)', (tester) async {
      final c = controllerFor(FakeBackend(values: parked(lights: night)),
          theme: night ? ThemeChoice.auto : ThemeChoice.day);
      await pumpDash(tester, c);
      c.editHome();
      await tester.pump();
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/home_edit_$mode.png'));
      c.dispose();
    });
  }

  // Bigger spans: Media at 2x2 and This drive at 2x1 on page 1; what they
  // pushed is on page 2 (the dots).
  testWidgets('home spans (day)', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        trip: sampleTrip(), theme: ThemeChoice.day);
    await pumpDash(tester, c);
    c.homeLayout.resize('builtin.media.nowplaying', GridSpan.large);
    c.homeLayout.move('builtin.trip.summary', page: 0, col: 0, row: 2);
    c.homeLayout.resize('builtin.trip.summary', GridSpan.wide);
    await tester.pump();
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_spans_day.png'));
    c.dispose();
  });

  testWidgets('home picker (day)', (tester) async {
    final c =
        controllerFor(FakeBackend(values: parked()), theme: ThemeChoice.day);
    await pumpDash(tester, c);
    c.homeLayout.remove('builtin.battery.health');
    c.homeLayout.remove('builtin.trip.summary');
    c.editHome();
    await tester.pump();
    await tester.tap(find.byKey(const Key('home.add')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_picker_day.png'));
    c.dispose();
  });
}

/// The trail along the sim loop from its start to waypoint [upTo], a point
/// every 5 m.
void driveTrail(DashController c, {required int upTo}) {
  final loop = simLoop();
  c.trail.clear(); // drop the bus's current fix; the drive ends there
  var i = 0;
  for (var w = 0; w < upTo; w++) {
    final (a, b) = loop[w];
    final (d, e) = loop[w + 1];
    final n = (distanceM(a, b, d, e) / 5).ceil();
    for (var k = 0; k < n; k++) {
      c.trail.add(a + (d - a) * k / n, b + (e - b) * k / n,
          kNow.add(Duration(seconds: i++)));
    }
  }
  final (a, b) = loop[upTo];
  c.trail.add(a, b, kNow.add(Duration(seconds: i)));
}

/// Quiet time once every offline tile is ready: the last tiles paint
/// within a few frames.
const _tileQuiet = Duration(seconds: 2);

/// Whether the offline layer's tiles are all on screen: at least one, and
/// each one ready to display (faded in, or a terminal error such as a tile
/// the offline area lacks, drawn transparent). Only tiles under
/// [OfflineMapLayer] count: the online grid stacked beneath it has tiles of
/// its own.
Future<bool> offlineTilesReady(WidgetTester tester) async {
  final tiles = tester
      .widgetList<Tile>(find.descendant(
          of: find.byType(OfflineMapLayer), matching: find.byType(Tile)))
      .toList();
  return tiles.isNotEmpty && tiles.every((t) => t.tileImage.readyToDisplay);
}

/// Pumps, in real time, until the tiles are drawn and the frame has then
/// not changed for [quiet]: the offline map's vector tiles decode and
/// rasterize off the fake clock. With [ready], drawn means ready() holds on
/// each of those frames (the first frame may already be final). Without
/// it, drawn means the frame moved off the first one (the bare test grid).
/// Fails after [max].
Future<void> settleTiles(WidgetTester tester,
    {Future<bool> Function()? ready,
    Duration quiet = const Duration(seconds: 5),
    Duration max = const Duration(seconds: 60)}) async {
  final watch = Stopwatch()..start();
  final quietFor = Stopwatch();
  Uint8List? first, last;
  while (watch.elapsed < max) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump(const Duration(milliseconds: 500));
    final frame = await tester.runAsync(() async {
      final image =
          await captureImage(find.byType(MaterialApp).evaluate().single);
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!.buffer.asUint8List();
    });
    first ??= frame;
    final drawn = ready != null ? await ready() : !listEquals(first, frame);
    if (drawn && last != null && listEquals(last, frame)) {
      if (!quietFor.isRunning) quietFor.start();
      if (quietFor.elapsed >= quiet) return;
    } else {
      quietFor
        ..stop()
        ..reset();
    }
    last = frame;
  }
  fail('the map tiles did not settle within $max');
}
