// The sun context, real day/night at civil dusk and dawn, the theme packs
// (Classic unchanged, Island's sky), the sun widget at every span, and
// their goldens. Positions are public places (Tampa city hall), never the
// owner's.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/sun_widget.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/display/idle_dim.dart';
import 'package:cart_dash/src/head_unit_frame.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/car_stage.dart';
import 'package:cart_dash/src/shell/dim_layer.dart';
import 'package:cart_dash/src/shell/shell_scaffold.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_dash/src/sky/sky_context.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// Tampa city hall (public).
const kLat = 27.9506, kLon = -82.4572;

/// USNO for Tampa on 2026-10-26 (EDT): civil dawn 07:13, sunrise 07:37,
/// sunset 18:50, civil dusk 19:14; the 27th's dawn is a minute later.
final kNoon = DateTime.utc(2026, 10, 26, 16); // 12:00 EDT
final kGolden = DateTime.utc(2026, 10, 26, 22, 25); // 18:25, sun ~4°
final kDusk = DateTime.utc(2026, 10, 26, 23, 2); // 19:02, sun ~-3°
final kNight = DateTime.utc(2026, 10, 27, 2); // 22:00
final kSunset = DateTime.utc(2026, 10, 26, 22, 50);

Map<String, Object?> tampa({bool fix = true}) => {
      Keys.gpsFix: fix,
      Keys.gpsLat: kLat,
      Keys.gpsLon: kLon,
      Keys.gpsHeadingDeg: 0.0,
      Keys.gpsSpeedMph: 0.0,
      Keys.gpsAccuracyM: 4.0,
    };

/// Parked in Tampa (lights off unless [lights]); no GPS with [gps] false.
Map<String, Object?> parkedTampa({bool gps = true, bool lights = false}) {
  final v = {...parked(lights: lights)};
  v.removeWhere((k, _) => k.startsWith('gps.'));
  return {...v, if (gps) ...tampa()};
}

DashController controllerAt(DateTime Function() clock,
        {bool gps = true,
        String pack = 'classic',
        ThemeChoice theme = ThemeChoice.auto,
        String app = 'builtin.home',
        String? page,
        AppRegistry? registry}) =>
    controllerFor(FakeBackend(values: parkedTampa(gps: gps)),
        clock: clock,
        app: app,
        page: page,
        registry: registry,
        settings: DashSettings.memory(
            theme: theme, themePack: pack, timeZone: 'America/New_York'));

bool nightOf(WidgetTester tester) =>
    tester.widget<CartTheme>(find.byType(CartTheme).first).palette.isNight;

void main() {
  group('autoNight', () {
    test('headlights first, then the sun, then the schedule', () {
      expect(autoNight(lights: true, sunNight: false, scheduleNight: false),
          isTrue);
      // The sun wins over the clock rule either way.
      expect(autoNight(lights: false, sunNight: false, scheduleNight: true),
          isFalse);
      expect(autoNight(lights: false, sunNight: true, scheduleNight: false),
          isTrue);
      // No sun data: the schedule.
      expect(autoNight(lights: false, scheduleNight: true), isTrue);
      expect(autoNight(lights: false, scheduleNight: false), isFalse);
    });
  });

  group('SkyContext', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    test('no fix and nothing saved: no sun data, nothing made up', () {
      final s = SkyContext(clock: () => kNoon);
      expect(s.source, SkyFixSource.none);
      expect(s.sky, isNull);
      expect(s.path, isNull);
      expect(s.civilNight.value, isNull);
      s.dispose();
    });

    test('the moon: place, tilt, rise and set, next full and new', () {
      // USNO for Tampa (tz=-5, no DST): 26 Oct 2026 full moon 04:11 UTC
      // (the 25th's, 99 % lit on the 26th); moonset 08:14 and moonrise
      // 18:52 EST on the 27th.
      final s =
          SkyContext(clock: () => kNight, saved: const SkyFix(kLat, kLon));
      final m = s.moon!;
      expect(m.up, isTrue);
      expect(m.altitudeDeg, greaterThan(20));
      expect(m.azimuthDeg, inInclusiveRange(60, 180)); // up in the east
      expect(m.illumination, greaterThan(.95));
      expect(m.brightLimbDeg, inInclusiveRange(0, 360));
      expect(m.nextSet!.difference(DateTime.utc(2026, 10, 27, 13, 14)).abs(),
          lessThan(const Duration(minutes: 2)));
      expect(m.nextRise!.difference(DateTime.utc(2026, 10, 27, 23, 52)).abs(),
          lessThan(const Duration(minutes: 2)));
      expect(m.nearFull!.at.difference(DateTime.utc(2026, 10, 26, 4, 12)).abs(),
          lessThan(const Duration(minutes: 3)));
      expect(m.supermoon, isFalse);
      expect(m.nextFull.at.isAfter(kNight), isTrue);
      expect(m.nextNew.at.difference(DateTime.utc(2026, 11, 9, 7, 2)).abs(),
          lessThan(const Duration(minutes: 3)));
      // Tonight's path: sunset on the 26th to sunrise on the 27th.
      expect(m.path.start.difference(kSunset).abs(),
          lessThan(const Duration(minutes: 2)));
      expect(m.path.samples, hasLength(49));
      s.dispose();
    });

    test('the moon needs a position too', () {
      final s = SkyContext(clock: () => kNight);
      expect(s.moon, isNull);
      s.dispose();
    });

    test('the saved fix stands in until GPS has one', () {
      final s = SkyContext(clock: () => kNoon, saved: const SkyFix(kLat, kLon));
      expect(s.source, SkyFixSource.saved);
      expect(s.sky!.nextSunset!.difference(kSunset).inSeconds.abs(),
          lessThan(120));
      expect(s.civilNight.value, isFalse);
      expect(s.path!.samples, hasLength(97));
      s.dispose();
    });

    Future<(SkyContext, BusWriter, BusModel)> onBus(
        {SkyFix? saved, DateTime Function()? clock}) async {
      final bus = VehicleBus();
      final w = bus.claimWriter();
      final model = BusModel(bus);
      final s =
          SkyContext(clock: clock ?? () => kNoon, saved: saved, prefs: prefs)
            ..attach(model);
      return (s, w, model);
    }

    void publish(BusWriter w, Map<String, Object?> v, SignalQuality q) {
      for (final e in v.entries) {
        w.publish(Signal(
            key: e.key,
            value: e.value,
            quality: q,
            timestamp: kNoon,
            source: 'test'));
      }
    }

    test('a live fix is used and saved rounded; a simulated one is not saved',
        () async {
      final (s, w, model) = await onBus();
      publish(w, tampa(), SignalQuality.sim);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.source, SkyFixSource.gps);
      expect(s.sky, isNotNull);
      expect(await prefs.getString(SkyContext.key), isNull);

      publish(w, {Keys.gpsLat: kLat + .0003, Keys.gpsLon: kLon - .0004},
          SignalQuality.live);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
          await prefs.getString(SkyContext.key), '{"lat":27.95,"lon":-82.46}');
      final again = await SkyContext.load(prefs, clock: () => kNoon);
      expect(again.source, SkyFixSource.saved);
      expect(again.fix!.lat, 27.95);
      again.dispose();
      s.dispose();
      model.dispose();
    });

    test('a lost fix keeps the last position; once a minute it moves on',
        () async {
      var now = kNoon;
      final (s, w, model) = await onBus(clock: () => now);
      publish(w, tampa(), SignalQuality.live);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      publish(w, {Keys.gpsFix: false}, SignalQuality.live);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(s.source, SkyFixSource.gps);
      final el = s.sky!.sun.elevationDeg;
      now = now.add(const Duration(hours: 3));
      s.update();
      expect(s.sky!.sun.elevationDeg, lessThan(el));
      s.dispose();
      model.dispose();
    });
  });

  group('auto day/night at the real dusk and dawn', () {
    testWidgets('dusk: day until civil dusk though the schedule says night',
        (tester) async {
      var now = DateTime.utc(2026, 10, 26, 23, 10); // 19:10 EDT
      final c = await pumpDash(tester, controllerAt(() => now));
      expect(c.sky.source, SkyFixSource.gps);
      expect(nightOf(tester), isFalse);
      now = DateTime.utc(2026, 10, 26, 23, 17); // 19:17, past civil dusk
      await tester.pump(const Duration(minutes: 1));
      await tester.pump();
      expect(nightOf(tester), isTrue);
      c.dispose();
    });

    testWidgets('dawn: night until civil dawn though the schedule says day',
        (tester) async {
      var now = DateTime.utc(2026, 10, 27, 11, 5); // 07:05 EDT
      final c = await pumpDash(tester, controllerAt(() => now));
      expect(nightOf(tester), isTrue);
      now = DateTime.utc(2026, 10, 27, 11, 20); // 07:20, past civil dawn
      await tester.pump(const Duration(minutes: 1));
      await tester.pump();
      expect(nightOf(tester), isFalse);
      c.dispose();
    });

    testWidgets('no sun data: the fixed schedule, as before', (tester) async {
      final c = await pumpDash(tester,
          controllerAt(() => DateTime.utc(2026, 10, 26, 23, 10), gps: false));
      expect(c.sky.source, SkyFixSource.none);
      expect(nightOf(tester), isTrue); // 19:10 is night by the schedule
      c.dispose();
    });

    testWidgets('headlights still mean night at noon', (tester) async {
      final c = await pumpDash(tester, controllerAt(() => kNoon));
      expect(nightOf(tester), isFalse);
      (c.backend as FakeBackend).put({Keys.bodyLights: true});
      await tester.pump(const Duration(seconds: 1));
      expect(nightOf(tester), isTrue);
      c.dispose();
    });
  });

  group('theme packs', () {
    test("Classic is today's palettes; unknown ids fall back to it", () {
      expect(identical(ThemePack.classic.day, CartPalette.day), isTrue);
      expect(identical(ThemePack.classic.night, CartPalette.night), isTrue);
      expect(ThemePack.classic.scene, StageScene.grid);
      final themes = ThemeRegistry();
      expect(themes.byId('nope'), ThemePack.classic);
      expect(themes.byId(null), ThemePack.classic);
      expect(DashSettings.memory().themePack, ThemePack.classic);
    });

    testWidgets('Classic draws the grid floor, Island the sea and sky',
        (tester) async {
      final c = await pumpDash(tester, controllerAt(() => kNoon));
      expect(find.byType(GroundGrid), findsOneWidget);
      expect(find.byType(IslandScene), findsNothing);
      c.settings.themePack = ThemePack.island;
      await tester.pump();
      expect(find.byType(GroundGrid), findsNothing);
      expect(find.byType(IslandScene), findsOneWidget);
      final palette = tester.widget<CartTheme>(find.byType(CartTheme).first);
      expect(palette.palette, ThemePack.islandDay);
      c.dispose();
    });

    testWidgets('Settings › Display: tapping a swatch picks the theme',
        (tester) async {
      final c = await pumpDash(tester,
          controllerAt(() => kNoon, app: 'builtin.settings', page: 'display'));
      // Each theme shows both its looks, day | night.
      expect(find.byType(ThemePreview), findsNWidgets(4));
      for (final id in ['classic', 'island']) {
        for (final look in ['day', 'night']) {
          expect(
              find.byKey(Key('settings.themePack.$id.$look')), findsOneWidget);
        }
      }
      await tester.tap(find.byKey(const Key('settings.themePack.island')));
      await tester.pump();
      expect(c.settings.themePack, ThemePack.island);
      expect(find.byType(IslandScene), findsWidgets);
      c.dispose();
    });

    testWidgets('the Island motion stops under reduced motion', (tester) async {
      Widget scene(bool still) => Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: MediaQueryData(disableAnimations: still),
              child: CartTheme(
                  palette: ThemePack.islandDay,
                  pack: ThemePack.island,
                  child: const IslandScene(
                      light: SceneLight(sunElevationDeg: 20))),
            ),
          );
      bool running() =>
          (tester.state(find.byType(IslandScene)) as dynamic).running as bool;
      await tester.pumpWidget(scene(false));
      expect(running(), isTrue);
      await tester.pumpWidget(scene(true));
      expect(running(), isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
        'Island: auto-dim and the saver still work, and the saver '
        'stops the motion', (tester) async {
      final c =
          await pumpDash(tester, controllerAt(() => kNoon, pack: 'island'));
      bool running() =>
          (tester.state(find.byType(IslandScene)) as dynamic).running as bool;
      IdleDim idle() => tester.state<DimLayerState>(find.byType(DimLayer)).idle;
      expect(running(), isTrue);
      await tester.pump(const Duration(minutes: 5, seconds: 5));
      expect(idle().state, DimState.dim);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(kSaverAfterDim);
      await tester.pump(const Duration(seconds: 1));
      expect(idle().state, DimState.saver);
      expect(running(), isFalse);
      c.dispose();
    });
  });

  group('sun widget', () {
    Future<DashController> pumpSun(WidgetTester tester, GridSpan span,
        {required DateTime at, bool gps = true, bool night = false}) async {
      final spec = builtInApps()
          .expand((a) => a.widgets)
          .firstWhere((w) => w.id == 'builtin.map.sun');
      final host = AppEntry(
        id: 'test.host',
        label: 'Host',
        icon: Icons.crop_square,
        pane: (context) => Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: const Key('board'),
            child: SizedBox(
              width: span.cols * 248 + (span.cols - 1) * 16,
              height: span.rows * 180 + (span.rows - 1) * 16,
              child: CartTile(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                child: spec.builder(context, span),
              ),
            ),
          ),
        ),
      );
      return pumpDash(
          tester,
          controllerAt(() => at,
              gps: gps,
              app: 'test.host',
              theme: night ? ThemeChoice.night : ThemeChoice.day,
              registry: AppRegistry.memory([...builtInApps(), host])));
    }

    String text(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(Key(key))).data!;

    test('countdown text', () {
      final t = DateTime.utc(2026, 1, 1, 18);
      expect(
          untilText(t, t.subtract(const Duration(minutes: 72))), 'in 1 h 12 m');
      expect(untilText(t, t.subtract(const Duration(minutes: 5))), 'in 5 m');
      expect(untilText(t, t.subtract(const Duration(seconds: 20))), 'now');
    });

    testWidgets('day: sunset and its countdown, the arc', (tester) async {
      final c = await pumpSun(tester, GridSpan.large, at: kGolden);
      expect(text(tester, 'widget.sun.headline'), 'Sunset 6:50 · in 25 m');
      expect(text(tester, 'widget.sun.rise'), '7:37');
      expect(text(tester, 'widget.sun.set'), '6:50');
      expect(text(tester, 'widget.sun.dusk'), '7:14');
      expect(find.byKey(const Key('widget.sun.arc')), findsOneWidget);
      c.dispose();
    });

    testWidgets('after dark: sunrise and the moon', (tester) async {
      final c = await pumpSun(tester, GridSpan.small, at: kNight);
      expect(text(tester, 'widget.sun.label'), 'Sunrise');
      expect(text(tester, 'widget.sun.time'), '7:38');
      expect(text(tester, 'widget.sun.in'), startsWith('in 9 h'));
      expect(find.byKey(const Key('widget.sun.moon')), findsOneWidget);
      expect(find.byKey(const Key('widget.sun.arc')), findsNothing);
      c.dispose();
    });

    testWidgets('night 2x2: the moon arc, its rise and set', (tester) async {
      final c = await pumpSun(tester, GridSpan.large, at: kNight, night: true);
      expect(find.byKey(const Key('widget.sun.moonArc')), findsOneWidget);
      expect(text(tester, 'widget.sun.moonEvent'), 'Moonset 9:14 · rise 7:52');
      expect(find.byKey(const Key('widget.sun.supermoon')), findsNothing);
      c.dispose();
    });

    testWidgets('by day no moon arc, the plain glyph', (tester) async {
      final c = await pumpSun(tester, GridSpan.large, at: kGolden);
      expect(find.byKey(const Key('widget.sun.moonArc')), findsNothing);
      expect(find.byKey(const Key('widget.sun.moon')), findsOneWidget);
      c.dispose();
    });

    // The supermoon of 17 Oct 2024 (NASA), the evening before; and a
    // night with the moon down (new moon 9 Nov 2026).
    final kSuper = DateTime.utc(2024, 10, 17, 2); // 22:00 EDT on the 16th
    final kMoonDown = DateTime.utc(2026, 11, 10, 2); // 21:00 EST
    for (final (name, span) in [
      ('small', GridSpan.small),
      ('wide', GridSpan.wide),
      ('large', GridSpan.large),
    ]) {
      testWidgets('$name supermoon', (tester) async {
        final c = await pumpSun(tester, span, at: kSuper, night: true);
        expect(tester.takeException(), isNull);
        if (span == GridSpan.small) {
          expect(text(tester, 'widget.sun.moonText'), 'Supermoon');
        } else {
          expect(find.byKey(const Key('widget.sun.supermoon')), findsOneWidget);
        }
        c.dispose();
      });
      testWidgets('$name moon down', (tester) async {
        final c = await pumpSun(tester, span, at: kMoonDown, night: true);
        expect(tester.takeException(), isNull);
        expect(text(tester, 'widget.sun.moonEvent'), startsWith('Moonrise '));
        expect(find.byKey(const Key('widget.sun.supermoon')), findsNothing);
        c.dispose();
      });
    }

    testWidgets('no position: says so, no made-up times', (tester) async {
      final c = await pumpSun(tester, GridSpan.wide, at: kNoon, gps: false);
      expect(text(tester, 'widget.sun.time'), '—');
      expect(text(tester, 'widget.sun.missing'), 'Waiting for GPS');
      c.dispose();
    });

    // Every span at every time of day, without overflow (an overflow
    // fails the test), and the goldens.
    for (final (name, span) in [
      ('small', GridSpan.small),
      ('wide', GridSpan.wide),
      ('large', GridSpan.large),
    ]) {
      for (final (time, at, night) in [
        ('day', kGolden, false),
        ('night', kNight, true),
      ]) {
        testWidgets('$name $time', (tester) async {
          final c = await pumpSun(tester, span, at: at, night: night);
          expect(tester.takeException(), isNull);
          await expectLater(find.byKey(const Key('board')),
              matchesGoldenFile('goldens/widget_sun_${name}_$time.png'));
          c.dispose();
        });
      }
      testWidgets('$name without a position', (tester) async {
        final c = await pumpSun(tester, span, at: kNoon, gps: false);
        expect(tester.takeException(), isNull);
        c.dispose();
      });
    }
  });

  group('the scene behind the whole screen', () {
    DashController sceneAt(
      DateTime at, {
      String pack = 'island',
      String app = 'builtin.home',
      InfoSide side = InfoSide.left,
      FakeBackend? backend,
    }) =>
        controllerFor(backend ?? FakeBackend(values: parkedTampa()),
            clock: () => at,
            app: app,
            settings: DashSettings.memory(
                themePack: pack, infoSide: side, timeZone: 'America/New_York'));

    for (final pack in ['classic', 'island']) {
      for (final side in InfoSide.values) {
        testWidgets(
            '$pack, info on the ${side.name}: full screen, the cart '
            'on its ground', (tester) async {
          final c =
              await pumpDash(tester, sceneAt(kNoon, pack: pack, side: side));
          final scenery = find.byKey(const Key('shell.scenery'));
          expect(tester.getRect(scenery), Offset.zero & kHeadUnitSize);
          expect(
              find.descendant(
                  of: scenery,
                  matching:
                      find.byType(pack == 'island' ? IslandScene : GroundGrid)),
              findsOneWidget);
          // Behind the status bar, the stage, the widgets and the rail:
          // the first child of the shell's ground.
          final behind = tester.widget<Stack>(find
              .descendant(
                  of: find.byType(SceneBehind), matching: find.byType(Stack))
              .first);
          expect(behind.children.first, isA<ShellScenery>());
          // The stage draws no scene of its own.
          expect(
              find.descendant(
                  of: find.byType(CarStage),
                  matching: find.byType(StageBackdrop)),
              findsNothing);
          // The scene's frame is where the cart is.
          final art = tester.getRect(find.byKey(const Key('stage.art')));
          final frame = ShellScenery.frameFor(kHeadUnitSize, side);
          expect(frame.focusX * 1280, closeTo(art.center.dx, 1));
          expect(frame.ground * 720,
              closeTo(StatusBar.height + CarStage.cartBottom, .01));
          if (pack == 'island') {
            // On sand: the waterline well above the cart's wheels.
            final g = IslandGeometry(kHeadUnitSize, frame);
            for (var x = art.left; x <= art.right; x += 4) {
              expect(g.shoreAt(x) + IslandGeometry.wash,
                  lessThan(art.bottom - 100),
                  reason: 'x $x');
            }
          }
          c.dispose();
        });
      }
    }

    testWidgets('Home widgets and panes are see-through cards; tables denser',
        (tester) async {
      final c = await pumpDash(tester, sceneAt(kNoon));
      final tiles = tester.widgetList<CartTile>(find.descendant(
          of: find.byKey(const Key('shell.pane')),
          matching: find.byType(CartTile)));
      expect(tiles, isNotEmpty);
      for (final t in tiles) {
        expect(t.color!.a, inExclusiveRange(.5, 1));
      }
      // Home has no card of its own: its widgets are the cards.
      expect(find.byKey(const Key('shell.paneCard')), findsNothing);
      double card() => (tester
              .widget<DecoratedBox>(find.byKey(const Key('shell.paneCard')))
              .decoration as BoxDecoration)
          .color!
          .a;
      c.open('builtin.settings');
      await tester.pump();
      final pane = card();
      expect(pane, inExclusiveRange(.5, 1));
      c.open('builtin.controller');
      await tester.pump();
      expect(card(), inExclusiveRange(pane, 1));
      c.dispose();
    });

    testWidgets('the widgets over it never repaint the still scene',
        (tester) async {
      final b = FakeBackend(values: {...parkedTampa(), Keys.speedMph: 0.0});
      final c = await pumpDash(tester, sceneAt(kNight, backend: b));
      await tester.pump(const Duration(seconds: 1));
      final before = IslandSkyPainter.paints;
      expect(before, greaterThan(0), reason: 'the scene has painted');
      // The speed, the SOC and the power change; an app opens and Home
      // comes back; the motion layer runs all the while.
      for (final mph in [4.0, 9.0, 13.0]) {
        b.put({Keys.speedMph: mph, Keys.powerKw: mph / 2});
        await tester.pump(const Duration(milliseconds: 500));
      }
      c.open('builtin.settings');
      await tester.pump(const Duration(milliseconds: 500));
      c.goHome();
      await tester.pump(const Duration(milliseconds: 500));
      expect(IslandSkyPainter.paints, before);
      expect(
          (tester.state(find.byType(IslandScene)) as dynamic).running as bool,
          isTrue);
      c.dispose();
    });

    testWidgets('reduced motion: the full-screen scene is still',
        (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final c = await pumpDash(tester, sceneAt(kNight));
      expect(
          (tester.state(find.byType(IslandScene)) as dynamic).running as bool,
          isFalse);
      c.dispose();
    });

    // Every app on Island, both sides, day and night: no overflow with the
    // cards' margins.
    for (final side in InfoSide.values) {
      for (final (time, at) in [('day', kNoon), ('night', kNight)]) {
        testWidgets('every app fits its card: ${side.name}, $time',
            (tester) async {
          final c = await pumpDash(tester, sceneAt(at, side: side));
          for (final app in builtInApps()) {
            c.open(app.id);
            await tester.pump();
            expect(tester.takeException(), isNull, reason: app.id);
          }
          c.dispose();
        });
      }
    }
  });

  group('Island goldens', () {
    for (final (name, at) in [
      ('day', kNoon),
      ('golden', kGolden),
      ('dusk', kDusk),
      ('night', kNight),
    ]) {
      testWidgets('island $name', (tester) async {
        final c =
            await pumpDash(tester, controllerAt(() => at, pack: 'island'));
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/island_$name.png'));
        c.dispose();
      });
    }

    testWidgets('island settings display', (tester) async {
      final c = await pumpDash(
          tester,
          controllerAt(() => kNoon,
              pack: 'island', app: 'builtin.settings', page: 'display'));
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/island_settings_display_day.png'));
      c.dispose();
    });
  });
}
