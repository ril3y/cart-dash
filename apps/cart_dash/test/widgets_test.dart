import 'dart:async';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/battery_app.dart';
import 'package:cart_dash/src/apps/charging_app.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/format.dart';
import 'package:cart_dash/src/head_unit_frame.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/car_stage.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_dash/src/trip/trip_tracker.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_log/cart_log.dart' show LeasedLogStore, MemoryLogStore;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

CartPalette shellPalette(WidgetTester t) => t
    .widget<CartTheme>(find
        .ancestor(
            of: find.byKey(const Key('status.clock')),
            matching: find.byType(CartTheme))
        .first)
    .palette;

/// Bus batches reach widgets on the next fake-async turn: pump twice, then
/// let eased values (SmoothNumber, ~130 ms) and the moving rule's 1 s stop
/// delay settle.
Future<void> tick(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump(const Duration(milliseconds: 200));
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> hold(WidgetTester tester, Finder f, Duration d) async {
  final g = await tester.startGesture(tester.getCenter(f));
  for (var i = 0; i < d.inMilliseconds ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await g.up();
  await tester.pump();
}

Future<void> tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Plain text of every RichText on screen (icons excluded).
List<String> screenTexts(WidgetTester tester) => [
      for (final e in find.byType(RichText).evaluate())
        if (!((e.widget as RichText).text.style?.fontFamily ?? '')
            .contains('MaterialIcons'))
          (e.widget as RichText).text.toPlainText().trim(),
    ];

String valueText(WidgetTester tester, String key) =>
    tester.widget<ValueText>(find.byKey(Key(key))).value ?? '—';

/// A Charging hero figure's number and unit ("98 %"), under its label.
String figureText(WidgetTester tester, String key) => tester
    .widget<RichText>(find
        .descendant(of: find.byKey(Key(key)), matching: find.byType(RichText))
        .at(1))
    .text
    .toPlainText();

String text(WidgetTester tester, String key) {
  final w = tester.widget<Text>(find.byKey(Key(key)));
  return w.data ?? w.textSpan!.toPlainText();
}

class _CannotStart extends FakeBackend {
  _CannotStart(SourceConfig config) : super(config: config);

  @override
  void start() => throw StateError('driver failed to start');
}

class _FailedAttachment extends FakeBackend {
  @override
  RelayStatus get relayStatus => throw StateError('relay view unavailable');
}

class _DelayedStop extends FakeBackend {
  final stopping = Completer<void>();
  @override
  Future<void> dispose() async {
    await stopping.future;
    await super.dispose();
  }
}

class _FailedStop extends FakeBackend {
  _FailedStop({this.failStart = false});
  final bool failStart;
  int stops = 0;

  @override
  void start() {
    if (failStart) throw StateError('failed to start');
    super.start();
  }

  @override
  Future<void> dispose() async {
    if (++stops == 1) throw StateError('hardware close failed');
    // Some drivers return immediately once a stop has been attempted.
  }
}

class _RetryableStop extends FakeBackend implements RetryableBackendShutdown {
  int failures = 2;
  int stops = 0;
  @override
  Future<void> dispose() async {
    stops++;
    if (failures-- > 0) throw StateError('hardware still held');
    await super.dispose();
  }
}

DashController _sourceController(DashBackend first, BackendFactory make) =>
    DashController(
        backend: first,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        clock: () => kNow,
        initialApp: 'builtin.settings',
        initialSettingsPage: 'sources',
        backendFactory: make);

void main() {
  group('status bar', () {
    testWidgets('clock, dev marker; headlamp in the bar only while lit',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.headlights')), findsNothing);
      b.put({Keys.bodyLights: true});
      await tick(tester);
      expect(find.byKey(const Key('status.headlights')), findsOneWidget);
      expect(find.text('2:41'), findsOneWidget);
      expect(find.text('SIM'), findsOneWidget);
      c.dispose();
    });

    test('source marker', () {
      expect(sourceMarker(const SourceConfig()), 'SIM');
      expect(sourceMarker(const SourceConfig(excar: SourceMode.bridge)),
          'LIVE · SIM');
      expect(
          sourceMarker(const SourceConfig(
              excar: SourceMode.live, charger: SourceMode.live)),
          isNull);
      expect(
          sourceMarker(const SourceConfig(
              excar: SourceMode.replay, charger: SourceMode.replay)),
          'REPLAY');
    });

    testWidgets('link icons only while a link is down', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.charger')), findsNothing);
      expect(find.byKey(const Key('status.controller')), findsNothing);
      b.put({Keys.chargerLink: 'released', Keys.ctrlLink: 'off'});
      await tick(tester);
      expect(find.bySemanticsLabel('Charger released'), findsOneWidget);
      expect(find.bySemanticsLabel('Cart off'), findsWidgets);
      b.put({Keys.ctrlLink: 'lost'});
      await tick(tester);
      expect(find.bySemanticsLabel('Controller lost'), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        'one alert slot: red for a fault, amber for alarms only; tap opens '
        'Settings > Faults, where the slot steps aside', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.alert')), findsNothing);
      b.put({
        Keys.alarmCodes: [23]
      });
      await tick(tester);
      Icon icon() => tester.widget<Icon>(find.descendant(
          of: find.byKey(const Key('status.alert')),
          matching: find.byType(Icon)));
      expect(icon().color, CartPalette.day.warn);
      b.put({
        Keys.faultCodes: [17]
      });
      await tick(tester);
      expect(icon().color, CartPalette.day.fault);
      await tap(tester, 'status.alert');
      expect(c.currentApp, kSettingsAppId);
      expect(c.settingsPage, 'faults');
      expect(find.text('Under voltage'), findsOneWidget);
      expect(find.byKey(const Key('status.alert')), findsNothing);
      c.dispose();
    });

    testWidgets(
        'over-voltage cutback is expected while charging or stopped: no '
        'alert, a calm note in Faults; driving it alerts', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: true,
        Keys.alarmCodes: [24],
      });
      final c = await pumpDash(tester, controllerFor(b));
      await tick(tester);
      expect(find.byKey(const Key('status.alert')), findsNothing);
      c.openSettings('faults');
      await tick(tester);
      expect(find.byKey(const Key('faults.expected.24')), findsOneWidget);
      c.goHome();
      b.put({Keys.chargerCharging: false, Keys.chargerAcPresent: false});
      await tick(tester);
      // Unplugged but parked: still no alert (regen needs motion).
      expect(find.byKey(const Key('status.alert')), findsNothing);
      b.put({
        ...cruising(),
        Keys.alarmCodes: [24]
      });
      await tick(tester);
      expect(find.byKey(const Key('status.alert')), findsOneWidget);
      c.dispose();
    });

    testWidgets('wordmark and dev marker leave while moving', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.wordmark')), findsOneWidget);
      b.put(cruising());
      await tick(tester);
      expect(find.byKey(const Key('status.wordmark')), findsNothing);
      expect(find.byKey(const Key('status.source')), findsNothing);
      c.dispose();
    });
  });

  group('theme', () {
    testWidgets('auto follows body.lights; day/night force it', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(shellPalette(tester).isNight, isFalse);
      b.put({Keys.bodyLights: true});
      await tick(tester);
      await tester.pump();
      expect(shellPalette(tester).isNight, isTrue);
      c.settings.theme = ThemeChoice.day;
      await tester.pump();
      expect(shellPalette(tester).isNight, isFalse);
      c.dispose();
    });

    testWidgets('the Lighting toggle drives the night theme', (tester) async {
      final b = FakeBackend(values: parked());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.lighting'));
      await tester.tap(find.byKey(const Key('lighting.headlights')));
      await tick(tester);
      await tester.pump();
      expect(b.simLights, isTrue);
      expect(shellPalette(tester).isNight, isTrue);
      // Top-level like the parking brake: shown in Lighting too.
      expect(find.byKey(const Key('status.headlights')), findsOneWidget);
      c.goHome();
      await tester.pump();
      expect(find.byKey(const Key('status.headlights')), findsOneWidget);
      c.dispose();
    });
  });

  group('shell, rail and registry', () {
    testWidgets('no bottom dock; rail order Home, Media, Apps, Settings',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      final ys = [
        for (final id in ['home', 'media', 'apps', 'settings'])
          tester.getCenter(find.byKey(Key('rail.builtin.$id'))).dy
      ];
      expect([...ys]..sort(), ys);
      for (final id in ['charging', 'battery', 'lighting']) {
        expect(find.byKey(Key('rail.builtin.$id')), findsNothing);
      }
      await tap(tester, 'rail.builtin.media');
      expect(c.currentApp, 'builtin.media');
      await tap(tester, 'rail.builtin.settings');
      expect(c.currentApp, 'builtin.settings');
      await tap(tester, 'rail.builtin.home');
      expect(c.currentApp, 'builtin.home');
      c.dispose();
    });

    testWidgets('home tiles open apps in the pane; back returns home',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      // The default layout.
      for (final id in [
        'media.nowplaying',
        'map.mini',
        'charging.status',
        'battery.health',
        'trip.summary'
      ]) {
        expect(find.byKey(Key('home.builtin.$id')), findsOneWidget);
      }
      await tester.tap(find.byKey(const Key('home.builtin.charging.status')));
      await tester.pump();
      expect(find.byType(ChargingPane), findsOneWidget);
      // Charging, parked, is full screen: no stage, HUD, bar or rail.
      expect(find.byKey(const Key('shell.fullScreen')), findsOneWidget);
      expect(find.byKey(const Key('stage.speed')), findsNothing);
      expect(find.byKey(const Key('hud.speed')), findsNothing);
      expect(find.byKey(const Key('rail.builtin.home')), findsNothing);
      await tap(tester, 'pane.back');
      expect(c.currentApp, 'builtin.home');
      expect(find.byKey(const Key('stage.speed')), findsOneWidget);
      expect(find.byKey(const Key('hud')), findsNothing);
      c.dispose();
    });

    testWidgets('disable and reorder from Apps > Edit', (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.apps'));
      expect(
          find.byKey(const Key('apps.open.builtin.battery')), findsOneWidget);
      await tap(tester, 'apps.edit');
      await tester.tap(find.byKey(const Key('apps.builtin.battery.enabled')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('apps.builtin.lighting.up')));
      await tester.pump();
      // Lighting moved up one, so it swaps with Controller.
      expect(c.registry.all.map((a) => a.id).take(8).toList(), [
        'builtin.home',
        'builtin.media',
        'builtin.map',
        'builtin.charging',
        'builtin.battery',
        'builtin.trip',
        'builtin.lighting',
        'builtin.controller',
      ]);
      // Locked apps have no switch: Home, Apps and Settings stay on.
      for (final id in ['home', 'apps', 'settings']) {
        expect(find.byKey(Key('apps.builtin.$id.enabled')), findsNothing);
      }
      await tap(tester, 'rail.builtin.home');
      expect(
          find.byKey(const Key('home.builtin.battery.health')), findsNothing);
      expect(
          find.byKey(const Key('home.builtin.trip.summary')), findsOneWidget);
      c.dispose();
    });

    testWidgets('disabling Media takes it off the rail and Home',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      c.registry.setEnabled('builtin.media', false);
      await tester.pump();
      expect(find.byKey(const Key('rail.builtin.media')), findsNothing);
      expect(
          find.byKey(const Key('home.builtin.media.nowplaying')), findsNothing);
      expect(find.byKey(const Key('rail.builtin.settings')), findsOneWidget);
      c.dispose();
    });

    test("can't lock yourself out", () {
      final r = AppRegistry.memory(builtInApps());
      for (final id in ['builtin.home', 'builtin.apps', 'builtin.settings']) {
        r.setEnabled(id, false);
        expect(r.isEnabled(id), isTrue, reason: id);
      }
      expect(r.enabled.where((a) => a.rail).map((a) => a.id),
          contains('builtin.settings'));
    });

    testWidgets(
        'registration API: a registered app gets widgets, a pane, a '
        'status widget and the same pane while moving', (tester) async {
      final extra = AppEntry(
        id: 'test.timer',
        label: 'Timer',
        icon: Icons.timer_outlined,
        pane: (_) => const Text('timer pane', key: Key('timer.pane')),
        widgets: [
          WidgetSpec(
              id: 'test.timer.laps',
              title: 'Laps',
              builder: (_, __) =>
                  const Text('Lap 3', key: Key('timer.widget'))),
        ],
        status: (_) =>
            const Icon(Icons.timer_outlined, key: Key('timer.status')),
      );
      final b = FakeBackend(values: parked());
      final c = await pumpDash(
          tester,
          controllerFor(b,
              registry: AppRegistry.memory([...builtInApps(), extra])));
      // A new app's widget is not on Home until the owner adds it.
      expect(find.byKey(const Key('timer.widget')), findsNothing);
      c.homeLayout.add('test.timer.laps');
      await tester.pump();
      // The sixth widget starts a second page.
      await tester.drag(find.byType(PageView), const Offset(-800, 0));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('timer.widget')), findsOneWidget);
      // On Home its widget is on screen, so no status widget.
      expect(find.byKey(const Key('timer.status')), findsNothing);
      c.open('test.timer');
      await tester.pump();
      expect(find.byKey(const Key('timer.pane')), findsOneWidget);
      expect(find.byKey(const Key('timer.status')), findsNothing);
      c.open('builtin.battery');
      await tester.pump();
      expect(find.byKey(const Key('timer.status')), findsOneWidget);
      c.open('test.timer');
      b.put(cruising());
      await tick(tester);
      expect(find.byKey(const Key('timer.pane')), findsOneWidget);
      c.dispose();
    });

    testWidgets('home pages: dots appear once the tiles need a second page',
        (tester) async {
      final more = [
        for (var i = 0; i < 3; i++)
          AppEntry(
              id: 'test.extra$i',
              label: 'Extra $i',
              icon: Icons.extension_outlined,
              pane: (_) => const SizedBox(),
              widgets: [
                WidgetSpec(
                    id: 'test.extra$i.w',
                    title: 'Extra $i',
                    builder: (_, __) => const Text('x'))
              ]),
      ];
      // The default layout fits one page (Media; Map + Charging; Battery
      // + Trip).
      final plain =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(find.byType(PageDots), findsNothing);
      plain.dispose();
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              registry: AppRegistry.memory([...builtInApps(), ...more])));
      for (var i = 0; i < 3; i++) {
        c.homeLayout.add('test.extra$i.w');
      }
      await tester.pump();
      expect(find.byType(PageDots), findsOneWidget);
      c.dispose();
    });

    test('registry and settings persist (shared_preferences)', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final r = await AppRegistry.load(prefs, builtInApps());
      r.setEnabled('builtin.battery', false);
      r.move('builtin.settings', -99); // clamps at the top
      r.setEnabled('builtin.settings', false); // locked: ignored
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      s.theme = ThemeChoice.night;
      s.cartColor = const Color(0xFFC6262E);
      s.sources = const SourceConfig(scenario: SimScenario.charging);
      final packWriter = LeasedLogStore(MemoryLogStore());
      s.attachWatering(packWriter);
      s.logWatering(WateringLog(DateTime(2026, 10, 1), chargeCount: 20));
      await Future<void>.delayed(Duration.zero);

      final r2 = await AppRegistry.load(prefs, builtInApps());
      expect(r2.isEnabled('builtin.battery'), isFalse);
      expect(r2.isEnabled('builtin.settings'), isTrue);
      expect(r2.all.first.id, 'builtin.settings', reason: 'moved to the top');
      expect(r2.all[1].id, 'builtin.home');
      final s2 =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s2.theme, ThemeChoice.night);
      expect(s2.cartColor.toARGB32(), 0xFFC6262E);
      expect(s2.sources!.scenario, SimScenario.charging);
      s2.attachWatering(packWriter);
      expect(s2.watering.single.chargeCount, 20);
    });
  });

  group('car stage', () {
    testWidgets(
        'the limit reason: one quiet line under MPH, only while limiting',
        (tester) async {
      final b = FakeBackend(values: cruising());
      final c = await pumpDash(tester, controllerFor(b));
      expect(text(tester, 'stage.limit'), 'Limited to 25 mph');
      expect(
          screenTexts(tester).where((t) => t.contains('25 mph')), hasLength(1));
      expect(find.textContaining('Speed cap'), findsNothing);
      // Under MPH.
      expect(tester.getTopLeft(find.byKey(const Key('stage.limit'))).dy,
          greaterThan(tester.getBottomLeft(find.text('MPH')).dy));
      b.put({Keys.ctrlLimitReason: 'Battery sag'});
      await tick(tester);
      final line = tester.widget<Text>(find.byKey(const Key('stage.limit')));
      expect(line.data, 'Low voltage: less power');
      expect(line.style!.color, CartPalette.day.warn);
      // A light sag on a hard pull says so without warning.
      b.put({Keys.ctrlLimitReason: 'Voltage sag'});
      await tick(tester);
      final light = tester.widget<Text>(find.byKey(const Key('stage.limit')));
      expect(light.data, 'Voltage sag: a little less power');
      expect(light.style!.color, isNot(CartPalette.day.warn));
      b.put({Keys.ctrlLimitReason: null});
      await tick(tester);
      expect(find.byKey(const Key('stage.limit')), findsNothing);
      c.dispose();
    });

    test('limit lines', () {
      expect(limitLine(null), isNull);
      expect(limitLine('Speed cap 25')!.text, 'Limited to 25 mph');
      expect(limitLine('Speed cap 25')!.warning, isFalse);
      expect(limitLine('Thermal')!.warning, isTrue);
      expect(limitLine('Power limited')!.text, 'At full power');
    });

    testWidgets(
        'each fact once: speed, SOC, gear, volts and the limit on any '
        'pane; no state badges', (tester) async {
      final b = FakeBackend(values: {
        ...cruising(),
        Keys.speedMph: 0.0,
        Keys.gear: 'R',
      }, health: sampleHealth());
      final c = await pumpDash(tester, controllerFor(b));
      for (final id in c.registry.enabled.map((a) => a.id)) {
        c.open(id);
        await tick(tester);
        final texts = screenTexts(tester);
        // Charging, stopped, is full screen: no speed, gear or bars at
        // all; the SOC is its first figure.
        if (c.fullScreenApp) {
          expect(texts.where((t) => t == '0'), isEmpty, reason: '$id speed');
          expect(figureText(tester, 'charging.soc'), '88 %', reason: '$id SOC');
          continue;
        }
        final focus = c.registry.wantsFocus(id);
        expect(texts.where((t) => t == '0'), hasLength(1), reason: '$id speed');
        // The HUD has no SOC (owner, 2026-10-26: the battery is in the
        // top bar); a pane may still show it.
        expect(texts.where((t) => t == '88%'),
            hasLength(focus ? lessThanOrEqualTo(1) : 1),
            reason: '$id SOC');
        // Reverse is the one deliberate repeat: the HUD's clear "R"
        // state (the owner asked for it) beside the status-bar gear.
        expect(texts.where((t) => t == 'R'), hasLength(focus ? 2 : 1),
            reason: '$id gear');
        // Pack volts are pinned to the top bar by default; the figure
        // steps aside on the Battery and Controller panes, which show it.
        expect(texts.where((t) => t.contains('47.9')), hasLength(1),
            reason: '$id volts (top bar, or the Battery/Controller pane)');
        expect(
            texts.where((t) => t.replaceAll('\u00A0', ' ').contains('25 mph')),
            hasLength(1),
            reason: '$id limit');
        for (final badge in ['Driving', 'Parked', 'Key off', 'Speed cap 25']) {
          expect(texts.where((t) => t == badge), isEmpty,
              reason: '$id shows "$badge"');
        }
      }
      c.dispose();
    });

    testWidgets('speed and kW ease between bus updates; gear does not',
        (tester) async {
      final b = FakeBackend(values: {...cruising(), Keys.speedMph: 10.0});
      final c = await pumpDash(tester, controllerFor(b));
      String gear() => tester
          .widget<Text>(find.descendant(
              of: find.byKey(const Key('status.gear')),
              matching: find.byType(Text)))
          .data!;
      expect(text(tester, 'stage.speed'), '10');
      b.put({Keys.speedMph: 14.0, Keys.powerKw: 8.0, Keys.gear: 'R'});
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 16));
      expect(gear(), 'R', reason: 'discrete: no easing');
      expect(int.parse(text(tester, 'stage.speed')), lessThan(14));
      final seen = <String>{};
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        seen.add(text(tester, 'stage.speed'));
      }
      expect(seen, containsAll(['11', '12', '13', '14']));
      await tick(tester);
      expect(text(tester, 'stage.speed'), '14');
      expect(valueText(tester, 'stage.kw'), '8.0');
      c.dispose();
    });

    testWidgets('regen shows a negative kW in green', (tester) async {
      final b = FakeBackend(values: {...cruising(), Keys.powerKw: -2.4});
      final c = await pumpDash(tester, controllerFor(b));
      final kw = tester.widget<ValueText>(find.byKey(const Key('stage.kw')));
      expect(kw.value, '−2.4');
      expect(kw.color, CartPalette.day.charge);
      c.dispose();
    });

    group('power line', () {
      PowerLine line(WidgetTester tester) =>
          tester.widget<PowerLine>(find.byKey(const Key('stage.power')));

      testWidgets('draw fills the draw side in ink, scaled to maxDrawKw',
          (tester) async {
        final b = FakeBackend(values: {...cruising(), Keys.powerKw: 6.4});
        final c = await pumpDash(tester, controllerFor(b));
        final l = line(tester);
        expect(l.draw, closeTo(6.4 / c.profile.maxDrawKw, 1e-9));
        expect(l.regen, 0);
        expect(l.drawColor, CartPalette.day.text);
        c.dispose();
      });

      testWidgets('regen fills the regen side in green, scaled to maxRegenKw',
          (tester) async {
        final b = FakeBackend(values: {...cruising(), Keys.powerKw: -2.4});
        final c = await pumpDash(tester, controllerFor(b));
        final l = line(tester);
        expect(l.draw, 0);
        expect(l.regen, closeTo(2.4 / c.profile.maxRegenKw, 1e-9));
        expect(l.regenColor, CartPalette.day.charge);
        c.dispose();
      });

      testWidgets('clamps at the profile max both ways', (tester) async {
        final b = FakeBackend(values: {...cruising(), Keys.powerKw: 25.0});
        final c = await pumpDash(tester, controllerFor(b));
        expect(line(tester).draw, 1);
        b.put({Keys.powerKw: -12.0});
        await tick(tester);
        expect(line(tester).regen, 1);
        expect(line(tester).draw, 0);
        c.dispose();
      });

      testWidgets('about zero and stale: no fill, just the tick',
          (tester) async {
        final b = FakeBackend(values: parked());
        final c = await pumpDash(tester, controllerFor(b));
        expect(line(tester).draw, 0);
        expect(line(tester).regen, 0);
        b.put({Keys.powerKw: 6.4}, stale: {Keys.powerKw});
        await tick(tester);
        final l = line(tester);
        expect(l.draw, 0);
        expect(l.regen, 0);
        expect(l.tick, CartPalette.day.textFaint);
        c.dispose();
      });

      testWidgets('kW is shown once, moving and parked', (tester) async {
        final b = FakeBackend(values: {...cruising(), Keys.powerKw: -2.4});
        final c = await pumpDash(tester, controllerFor(b));
        expect(find.byKey(const Key('stage.kw')), findsOneWidget);
        expect(find.byKey(const Key('stage.power')), findsOneWidget);
        expect(find.textContaining('2.4', findRichText: true), findsOneWidget);
        b.put(parked());
        await tester.pump(const Duration(seconds: 2));
        await tick(tester);
        expect(find.byKey(const Key('stage.kw')), findsOneWidget);
        expect(find.byKey(const Key('stage.power')), findsOneWidget);
        c.dispose();
      });

      testWidgets(
          "invertPackCurrent is cart_core's (applied at the source): the "
          'dash shows the bus as it is', (tester) async {
        final json = File(CartProfile.assetPath)
            .readAsStringSync()
            .replaceFirst(
                '"invertPackCurrent": false', '"invertPackCurrent": true');
        final profile = CartProfile.parse(json);
        expect(profile.invertPackCurrent, isTrue);
        final b = FakeBackend(values: {...cruising(), Keys.powerKw: 2.4});
        final c = DashController(
          backend: b,
          settings: DashSettings.memory(theme: ThemeChoice.day),
          registry: AppRegistry.memory(builtInApps()),
          profile: profile,
          clock: () => kNow,
          initialApp: 'builtin.home',
        );
        await pumpDash(tester, c);
        expect(valueText(tester, 'stage.kw'), isNot(startsWith('−')));
        expect(line(tester).regen, 0);
        expect(
            profile.battery.model(invertCurrent: true).invertCurrent, isTrue);
        c.dispose();
      });
    });

    testWidgets('stale speed greys out; speed digits >= 120 px',
        (tester) async {
      final b = FakeBackend(values: cruising());
      final c = await pumpDash(tester, controllerFor(b));
      final fresh = tester.widget<Text>(find.byKey(const Key('stage.speed')));
      expect(fresh.style!.fontSize, greaterThanOrEqualTo(120));
      b.put({Keys.speedMph: 25.2}, stale: {Keys.speedMph});
      await tick(tester);
      final stale = tester.widget<Text>(find.byKey(const Key('stage.speed')));
      expect(stale.style!.color, CartPalette.day.textFaint);
      c.dispose();
    });

    testWidgets(
        'charging: the bolt and the charge readout open the Charging app',
        (tester) async {
      for (final key in ['stage.openCharging', 'stage.openCharging.glyph']) {
        final b = FakeBackend(values: equalizing());
        final c = await pumpDash(tester, controllerFor(b));
        expect(c.currentApp, isNot('builtin.charging'));
        await tester.tap(find.byKey(Key(key)));
        await tester.pump();
        expect(c.currentApp, 'builtin.charging', reason: key);
        c.dispose();
      }
    });

    testWidgets(
        'charging: the arch carries SOC and time to full; ODO stays, kW '
        'and speed step aside', (tester) async {
      final b = FakeBackend(values: equalizing());
      final c = await pumpDash(tester, controllerFor(b));
      expect(valueText(tester, 'stage.soc'), '98');
      // Equalizing: post-charge, so no countdown.
      expect(text(tester, 'stage.charge'), 'Equalizing');
      expect(find.byKey(const Key('stage.chargeGlyph')), findsOneWidget);
      expect(find.byKey(const Key('stage.speed')), findsNothing);
      expect(find.byKey(const Key('stage.kw')), findsNothing);
      expect(find.byKey(const Key('stage.odo')), findsOneWidget);
      expect(find.text('Equalizing'), findsWidgets, reason: 'tile');
      c.dispose();
    });
  });

  group('charging', () {
    testWidgets('hold-to-confirm start goes through the backend once',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerAcPresent: true,
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      await hold(tester, find.byKey(const Key('charging.start')),
          const Duration(milliseconds: 700));
      expect(b.commands, isEmpty, reason: 'released early');
      await hold(tester, find.byKey(const Key('charging.start')),
          const Duration(milliseconds: 1800));
      await tester.pump();
      expect(b.commands, hasLength(1));
      expect(b.commands.single.command, ChargerCommand.start);
      expect(find.textContaining('logged only'), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        'live: no Equalize; the notice blocks commands until accepted, a tap '
        'on the greyed button opens it, Settings can show it again',
        (tester) async {
      final settings = DashSettings.memory();
      final b = FakeBackend(
          chargerMode: SourceMode.live,
          noticeAccepted: () => settings.chargerNoticeAccepted,
          values: {...parked(), Keys.chargerAcPresent: true});
      final c = await pumpDash(tester,
          controllerFor(b, app: 'builtin.charging', settings: settings));
      expect(find.byKey(const Key('charging.equalize')), findsNothing);
      // Start and Stop only; "Equalize" stays as a stage on the track.
      expect(find.byType(HoldToConfirmButton), findsNWidgets(2));
      expect(
          find.widgetWithText(HoldToConfirmButton, 'Equalize'), findsNothing);
      expect(find.text('Equalize'), findsOneWidget, reason: 'phase track');
      expect(find.text(ChargerCommandGate.noticeReason), findsNWidgets(2));
      // Cancel: still blocked, nothing saved.
      await tester.tap(find.byKey(const Key('charging.stop')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chargerNotice')), findsOneWidget);
      expect(find.textContaining('high-current'), findsOneWidget);
      expect(find.textContaining('unplug the charger'), findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const Key('chargerNotice')),
              matching: find.textContaining('qualize')),
          findsNothing);
      await tester.tap(find.byKey(const Key('chargerNotice.cancel')));
      await tester.pumpAndSettle();
      expect(settings.chargerNoticeAccepted, isFalse);
      expect(find.text(ChargerCommandGate.noticeReason), findsNWidgets(2));
      // Accept with "Don't show this again": saved with the date.
      await tester.tap(find.byKey(const Key('charging.start')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chargerNotice.remember')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('chargerNotice.accept')));
      await tester.pumpAndSettle();
      expect(settings.chargerNoticeAcceptedAt, isNotNull);
      expect(find.text(ChargerCommandGate.noticeReason), findsNothing);
      expect(find.text('charger link not ready'), findsNWidgets(2));
      expect(b.commands, isEmpty);
      // Settings › Charger: show it again.
      c.openSettings('charger');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('settings.chargerNotice.status')),
          findsOneWidget);
      await tester.tap(find.byKey(const Key('settings.chargerNotice.reset')));
      await tester.pump();
      expect(settings.chargerNoticeAccepted, isFalse);
      expect(settings.chargerNoticeAcceptedAt, isNull);
      c.dispose();
    });

    test('notice acceptance persists in settings.v1 with its date', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      Future<DashSettings> load() =>
          DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      final s = await load();
      expect(s.chargerNoticeAccepted, isFalse);
      s.acceptChargerNotice(remember: false);
      expect(s.chargerNoticeAccepted, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect((await load()).chargerNoticeAccepted, isFalse,
          reason: 'without "Don\'t show this again": this run only');
      s.acceptChargerNotice(remember: true, at: DateTime.utc(2026, 10, 26, 9));
      await Future<void>.delayed(Duration.zero);
      final again = await load();
      expect(again.chargerNoticeAccepted, isTrue);
      expect(again.chargerNoticeAcceptedAt, DateTime.utc(2026, 10, 26, 9));
      again.resetChargerNotice();
      await Future<void>.delayed(Duration.zero);
      expect((await load()).chargerNoticeAccepted, isFalse);
    });

    testWidgets(
        'the command port reaches only the Charging pane; the hold is timed '
        'by the issuer, not the caller', (tester) async {
      final b = FakeBackend(values: {...parked(), Keys.chargerAcPresent: true});
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      final charging = tester.element(find.byType(ChargingPane));
      final port = ChargerCommandScope.of(charging)!;
      // Full screen, parked: the shell's bar, HUD and rail aren't there.
      for (final k in ['status.clock', 'hud.speed', 'rail.builtin.home']) {
        expect(find.byKey(Key(k)), findsNothing, reason: k);
      }
      // Moving, they are back, with no scope and no second claim.
      b.put({Keys.speedMph: 12.0});
      await tick(tester);
      for (final k in ['status.clock', 'hud.speed', 'rail.builtin.home']) {
        expect(
            ChargerCommandScope.of(tester.element(find.byKey(Key(k)))), isNull,
            reason: k);
      }
      expect(b.claimChargerCommands, throwsStateError);
      b.put({Keys.speedMph: 0.0});
      await tick(tester);
      // Begin + immediate release: no hold on the issuer's clock.
      await expectLater(port.release(port.beginHold(ChargerCommand.start)),
          throwsA(isA<IntentRejected>()));
      expect(b.commands, isEmpty);
      for (final id in c.registry.enabled.map((a) => a.id)) {
        if (id == kChargingAppId) continue;
        c.open(id);
        await tester.pump();
        final pane = find.byKey(ValueKey('pane.$id'));
        expect(ChargerCommandScope.of(tester.element(pane)), isNull);
        expect(
            find.descendant(
                of: pane, matching: find.byType(HoldToConfirmButton)),
            findsNothing,
            reason: '$id has no hold buttons');
      }
      c.dispose();
    });

    testWidgets('refused while moving: reason shown, nothing sent',
        (tester) async {
      // Creeping (under the moving threshold): controls shown, refused by
      // the command gate.
      final b = FakeBackend(values: {
        ...parked(),
        Keys.speedMph: 0.4,
        Keys.chargerAcPresent: true,
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(find.text('cart is moving'), findsNWidgets(2));
      await hold(tester, find.byKey(const Key('charging.start')),
          const Duration(milliseconds: 1800));
      expect(b.commands, isEmpty);
      // Reversing counts as moving too.
      b.put({Keys.speedMph: -0.4});
      await tick(tester);
      expect(find.text('cart is moving'), findsNWidgets(2));
      // Driving: the same pane, controls still shown and still refused.
      b.put({Keys.speedMph: 12.0});
      await tick(tester);
      expect(find.byKey(const Key('charging.start')), findsOneWidget);
      expect(find.text('cart is moving'), findsNWidgets(2));
      await hold(tester, find.byKey(const Key('charging.start')),
          const Duration(milliseconds: 1800));
      expect(b.commands, isEmpty);
      c.dispose();
    });

    testWidgets(
        'done: AC on, the charge outcome complete -> Charge complete; '
        "the charger's own 100 % is never shown", (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: false,
        Keys.chargerPhase: -1,
        Keys.chargerStage: 'done',
        Keys.chargerAcPresent: true,
        Keys.chargerSocPct: 100,
        Keys.packSocPct: 96,
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      // Idle and plugged in, no outcome: not "complete" on a percentage.
      expect(text(tester, 'charging.headline'), 'Plugged in');
      b.put({Keys.batteryChargeOutcome: 'complete'});
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'Charge complete');
      expect(figureText(tester, 'charging.soc'), '96 %');
      expect(screenTexts(tester).where((t) => t.contains('100')), isEmpty);
      c.dispose();
    });

    testWidgets('equalize -> bulk: headline and the SOC figure follow',
        (tester) async {
      final b = FakeBackend(values: equalizing());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(text(tester, 'charging.headline'), 'Equalizing');
      expect(figureText(tester, 'charging.soc'), '98 %');
      b.put({Keys.chargerStage: 'bulk', Keys.packSocPct: 41.0});
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'Bulk stage');
      expect(figureText(tester, 'charging.soc'), '41 %');
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe): a stale charging, bulk and AC '
        'reading is not shown as the current stage', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: true,
        Keys.chargerStage: 'bulk',
        Keys.chargerAcPresent: true,
      }, stale: {
        Keys.chargerCharging,
        Keys.chargerStage,
        Keys.chargerAcPresent
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(text(tester, 'charging.headline'),
          startsWith('No charger status since '));
      expect(find.text('Bulk stage'), findsNothing);
      expect(chargingSubtitleFor(c.bus), 'Status unknown');
      final r = ChargerReadout.of(c.bus);
      expect((r.statusKnown, r.charging, r.plugged, r.stage),
          (false, false, false, null));
      // Fresh again: the stage is back.
      b.put({
        Keys.chargerCharging: true,
        Keys.chargerStage: 'bulk',
        Keys.chargerAcPresent: true,
      });
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'Bulk stage');
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14: no charger status at all is unknown, not '
        '"AC unplugged"', (tester) async {
      final b = FakeBackend(
          values: parked()
            ..remove(Keys.chargerCharging)
            ..remove(Keys.chargerAcPresent)
            ..remove(Keys.chargerStage));
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(text(tester, 'charging.headline'), 'Charger status unknown');
      expect(chargingSubtitleFor(c.bus), 'Status unknown');
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14: known idle with a stale plug reading: '
        '"Not charging"; charging with a stale stage: "Charging"',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: false,
        Keys.chargerAcPresent: false,
      }, stale: {
        Keys.chargerAcPresent
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(text(tester, 'charging.headline'), 'Not charging');
      expect(chargingSubtitleFor(c.bus), 'Not charging');
      b
        ..put({Keys.chargerCharging: true, Keys.chargerAcPresent: true})
        ..put({Keys.chargerStage: 'bulk'}, stale: {Keys.chargerStage});
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'Charging');
      c.dispose();
    });

    String? why(WidgetTester tester, String key) =>
        tester.widget<HoldToConfirmButton>(find.byKey(Key(key))).disabledReason;

    testWidgets(
        'review 2026-12-14 round 2 (Codex probe): a stale outcome, or one '
        'from before an unplug and replug, is not "Charge complete"',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: false,
        Keys.chargerAcPresent: true,
        Keys.batteryChargeOutcome: 'complete',
      }, stale: {
        Keys.batteryChargeOutcome
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(text(tester, 'charging.headline'), 'Plugged in');
      expect(chargingSubtitleFor(c.bus), 'Plugged in');
      // Fresh: complete.
      b.put({Keys.batteryChargeOutcome: 'complete'});
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'Charge complete');
      expect(chargingSubtitleFor(c.bus), 'Charge complete');
      // Unplugged, then plugged in again: that outcome was for before.
      b.put({Keys.chargerAcPresent: false},
          at: kNow.add(const Duration(minutes: 1)));
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'AC unplugged');
      b.put({Keys.chargerAcPresent: true},
          at: kNow.add(const Duration(minutes: 2)));
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'Plugged in');
      expect(chargingSubtitleFor(c.bus), 'Plugged in');
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 round 2 (Codex probe): unplugged before the next '
        'status poll: not a stage; Stop stays available until they agree',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: true,
        Keys.chargerStage: 'bulk',
        Keys.chargerAcPresent: true,
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(text(tester, 'charging.headline'), 'Bulk stage');
      b.put({Keys.chargerAcPresent: false});
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'AC unplugged');
      expect(chargingSubtitleFor(c.bus), 'AC unplugged');
      expect(why(tester, 'charging.stop'), isNot('not charging'));
      expect(why(tester, 'charging.start'), 'not plugged in');
      // The status poll agrees.
      b.put({Keys.chargerCharging: false, Keys.chargerStage: 'idle'});
      await tick(tester);
      expect(text(tester, 'charging.headline'), 'AC unplugged');
      expect(why(tester, 'charging.stop'), 'not charging');
      c.dispose();
    });

    test('phase index', () {
      expect(phaseIndex('bulk'), 0);
      expect(phaseIndex('absorb'), 1);
      expect(phaseIndex('finish'), 2);
      expect(phaseIndex('equalize'), 3);
      expect(phaseIndex('balance'), 3);
      expect(phaseIndex('idle'), isNull);
    });
  });

  group('trip', () {
    testWidgets(
        'both trips side by side; regen in green; the basis, not the '
        'range, in the pane', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: cruising()),
              app: 'builtin.trip', trip: sampleTrip()));
      expect(text(tester, 'trip.miles.drive'), '3.4 mi');
      expect(text(tester, 'trip.miles.charge'), '9.0 mi');
      expect(text(tester, 'trip.used.charge'), '1.50 kWh');
      expect(text(tester, 'trip.regen.drive'), '83 Wh');
      expect(text(tester, 'trip.whmi.drive'), '139');
      expect(text(tester, 'trip.started.charge'), 'Oct 16');
      expect(
          tester
              .widget<Text>(find.byKey(const Key('trip.regen.drive')))
              .style!
              .color,
          CartPalette.day.charge);
      expect(text(tester, 'trip.basis'),
          contains('148 Wh/mi (recent metered driving)'));
      // Range once: on the basis line (Trips has focus, the stage is away
      // and the HUD has no range).
      final range =
          RegExp(r'^Range (\d+) mi ').firstMatch(text(tester, 'trip.basis'));
      expect(range, isNotNull);
      expect(screenTexts(tester).where((t) => t.contains('${range![1]} mi')),
          hasLength(1));
      c.dispose();
    });

    testWidgets('reset asks first; This drive restarts, Since charge stays',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.trip', trip: sampleTrip()));
      await tap(tester, 'trip.reset');
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(seconds: 1)); // the live trip pulses
      expect(text(tester, 'trip.miles.drive'), '3.4 mi');
      await tap(tester, 'trip.reset');
      await tap(tester, 'trip.reset.confirm');
      await tester.pump(const Duration(seconds: 1));
      expect(text(tester, 'trip.miles.drive'), '0.0 mi');
      expect(text(tester, 'trip.whmi.drive'), '—');
      expect(text(tester, 'trip.miles.charge'), '9.0 mi');
      expect(c.trip.meter.drive.startedAt, kNow);
      c.dispose();
    });

    testWidgets(
        'stage range: SOC x usable / Wh/mi beside the SOC; gone when the '
        'SOC is stale and while charging', (tester) async {
      final b = FakeBackend(values: cruising());
      final c = await pumpDash(tester, controllerFor(b, trip: sampleTrip()));
      // 88 % x 5280 Wh / 148 Wh/mi = 31.4 mi.
      expect(valueText(tester, 'stage.range'), '31');
      expect(tester.getCenter(find.byKey(const Key('stage.range'))).dx,
          greaterThan(tester.getCenter(find.byKey(const Key('stage.soc'))).dx));
      b.put({Keys.packSocPct: 88.0}, stale: {Keys.packSocPct});
      await tick(tester);
      expect(find.byKey(const Key('stage.range')), findsNothing);
      b.put({...equalizing()});
      await tick(tester);
      expect(find.byKey(const Key('stage.range')), findsNothing);
      c.dispose();
    });

    testWidgets(
        "the arch's top gap clears the SOC and range label, even at 100 % "
        'with two-digit miles', (tester) async {
      final b = FakeBackend(values: {...cruising(), Keys.packSocPct: 100.0});
      final c = await pumpDash(tester, controllerFor(b, trip: sampleTrip()));
      await tester.pump();
      final arch = find.byType(StageArch);
      final gap = tester.widget<StageArch>(arch).gap;
      final cx = tester.getCenter(arch).dx;
      final bolt = find.ancestor(
          of: find.byIcon(Icons.bolt_rounded),
          matching: find.byType(Container));
      final left = tester.getTopLeft(bolt.first).dx;
      final right = tester.getTopRight(find.byKey(const Key('stage.range'))).dx;
      expect(valueText(tester, 'stage.soc'), '100');
      expect(cx - gap / 2, lessThanOrEqualTo(left - 10),
          reason: 'the line stops clear of the bolt');
      expect(cx + gap / 2, greaterThanOrEqualTo(right + 10),
          reason: 'and clear of "mi"');
      c.dispose();
    });

    testWidgets('no learned Wh/mi yet: the profile default', (tester) async {
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: cruising())));
      // 88 % x 5280 Wh / 150 Wh/mi = 31.0 mi.
      expect(valueText(tester, 'stage.range'), '31');
      c.open('builtin.trip');
      await tick(tester);
      expect(text(tester, 'trip.basis'), contains('default'));
      c.dispose();
    });

    testWidgets(
        'the tracker integrates the live bus and '
        'saves to the log', (tester) async {
      final writer = LeasedLogStore(MemoryLogStore());
      var now = kNow;
      DateTime clock() => now;
      final profile = loadProfile();
      final trip = TripTracker.load(writer, tripConfigFor(profile),
          clock: clock, saveEvery: const Duration(seconds: 5));
      final b = FakeBackend(values: cruising());
      final c = DashController(
        backend: b,
        settings: DashSettings.memory(theme: ThemeChoice.day),
        registry: AppRegistry.memory(builtInApps()),
        profile: profile,
        clock: clock,
        trip: trip,
      );
      // 20 s at 25 mph and 133.6 A. The same values every time, so the bus
      // sends no batch after the first: the tracker's timer still samples.
      for (var i = 0; i < 200; i++) {
        now = now.add(const Duration(milliseconds: 100));
        b.put({
          Keys.speedMph: 25.0,
          Keys.packCurrent: 133.6,
          Keys.packVoltage: 47.9,
        });
        await tester.pump(const Duration(milliseconds: 100));
      }
      final d = trip.meter.drive;
      expect(d.miles, closeTo(25 * 20 / 3600, .01));
      expect(d.whOut, closeTo(47.9 * 133.6 * 20 / 3600, 2));
      expect(d.whIn, 0);
      await tester.runAsync(trip.save);
      final back =
          TripTracker.load(writer, tripConfigFor(profile), clock: clock);
      addTearDown(back.dispose);
      expect(back.meter.drive.whOut, closeTo(d.whOut, 1e-6));
      c.dispose();
    });
  });

  group('battery', () {
    testWidgets(
        'review 2026-12-14 (Codex probe) demo watering saves the date and excludes its count',
        (tester) async {
      final b = FakeBackend(
          values: parked(), health: sampleHealth(observedCount: 30));
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.battery'));
      expect(find.text('C'), findsOneWidget);
      expect(b.healthRequests, hasLength(1));
      await tester.tap(find.byKey(const Key('battery.logWater')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('battery.logWater.confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.settings.watering, hasLength(1));
      expect(c.settings.watering.single.at, DateTime(2026, 10, 17));
      expect(c.settings.watering.single.chargeCount, isNull);
      expect(b.healthRequests, hasLength(2));
      expect(b.healthRequests.last, hasLength(1));
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) only a current live maintenance count belongs to today',
        (tester) async {
      final b = FakeBackend(
          config: const SourceConfig(charger: SourceMode.live),
          values: parked(),
          health: sampleHealth(observedCount: 408));
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.battery'));
      Future<void> save() async {
        await tester.tap(find.byKey(const Key('battery.logWater')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('battery.logWater.confirm')));
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const Key('battery.waterDate')));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(DatePickerDialog)))
          .pop(DateTime(2026, 10, 15));
      await tester.pumpAndSettle();
      await save();
      expect(c.settings.watering.single.at, DateTime(2026, 10, 15));
      expect(c.settings.watering.single.chargeCount, isNull);
      await save();
      expect(
          c.settings.watering.where((w) => w.chargeCount == 408), hasLength(1));
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) failed health read retries and recovers without changing source',
        (tester) async {
      final backend = _FlakyHealth();
      final c = await pumpDash(
          tester, controllerFor(backend, app: 'builtin.battery'));
      expect(find.text('Battery health check failed'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('battery.grade')), findsOneWidget);
      c.dispose();
    });
    testWidgets(
        'review 2026-12-14 (Codex probe) successful empty health history reports zero charges',
        (tester) async {
      final view = BatteryHealthView(
          grade: null,
          gradeLabel: 'Not enough history yet',
          needs: const [],
          findings: const [],
          wateringLine: '',
          wateringOverdue: false,
          equalizeLine: '',
          cycles: const [],
          at: kNow,
          source: 'Test pack',
          totalCharges: 0);
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked(), health: view),
              app: 'builtin.battery'));
      expect(find.text('0 charges logged'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      c.dispose();
    });

    testWidgets('pack volts live here', (tester) async {
      final b = FakeBackend(values: parked(), health: sampleHealth());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.battery'));
      expect(text(tester, 'battery.packV'), '50.4 V');
      c.dispose();
    });

    testWidgets('no history (live charger in M0): explains instead',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.battery'));
      expect(find.byType(BatteryPane), findsOneWidget);
      expect(find.text('Battery health analysis unavailable'), findsOneWidget);
      c.dispose();
    });
  });

  group('moving (owner decision 2026-10-17: every app stays available)', () {
    /// Every visible text span under [root] (icon glyphs excluded) >= 24 px.
    void expectMinText(WidgetTester tester, Finder root, String where) {
      for (final e in find
          .descendant(of: root, matching: find.byType(RichText))
          .evaluate()) {
        final rt = e.widget as RichText;
        rt.text.visitChildren((span) {
          final style = span.style ?? rt.text.style;
          final size = style?.fontSize;
          final icon = (style?.fontFamily ?? '').contains('MaterialIcons');
          if (!icon &&
              span is TextSpan &&
              (span.text?.trim().isNotEmpty ?? false)) {
            expect(size, greaterThanOrEqualTo(24),
                reason: '$where: "${span.text}" is $size px');
          }
          return true;
        });
      }
    }

    for (final night in [false, true]) {
      testWidgets(
          'every enabled app opens its normal pane while moving, and the '
          'car stage and status bar keep text >= 24 px '
          '(${night ? 'night' : 'day'})', (tester) async {
        final b = FakeBackend(values: {
          ...cruising(lights: night),
          Keys.faultCodes: [17],
          Keys.alarmCodes: [23],
          Keys.chargerAcPresent: true,
          Keys.chargerSocPct: 88,
          Keys.chargerLink: 'released',
          Keys.ctrlLink: 'lost',
        });
        final c = await pumpDash(tester, controllerFor(b));
        expect(c.registry.enabled, isNotEmpty);
        for (final id in c.registry.enabled.map((a) => a.id)) {
          c.open(id);
          await tick(tester);
          expect(find.byKey(ValueKey('pane.$id')), findsOneWidget);
          expect(find.byKey(const Key('pane.hidden')), findsNothing,
              reason: '$id has no moving placeholder');
          expectMinText(tester, find.byType(CarStage), id);
          expectMinText(tester, find.byType(DrivingHud), id);
          // Speed is always in view, on the stage or (focus) the HUD.
          expect(
              find.byKey(
                  Key(c.registry.wantsFocus(id) ? 'hud.speed' : 'stage.speed')),
              findsOneWidget,
              reason: id);
          expectMinText(tester, find.byType(StatusBar), id);
        }
        c.openSettings('faults');
        await tick(tester);
        expect(find.byKey(const ValueKey('pane.builtin.settings')),
            findsOneWidget);
        expect(find.byKey(const Key('pane.hidden')), findsNothing);
        // The bar still shows the fault and the link that is down.
        c.goHome();
        await tick(tester);
        expect(find.byKey(const Key('status.alert')), findsOneWidget);
        expect(find.bySemanticsLabel('Controller lost'), findsOneWidget);
        c.dispose();
      });
    }

    testWidgets('reverse (negative speed) counts as moving and hides nothing',
        (tester) async {
      final b = FakeBackend(values: {...parked(), Keys.speedMph: -3.0});
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.battery'));
      expect(find.byKey(const Key('pane.hidden')), findsNothing);
      expect(
          find.byKey(const ValueKey('pane.builtin.battery')), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        'one moving rule with hysteresis: on above 1 mph, off only after '
        '1 s under 0.3 mph', (tester) async {
      final b = FakeBackend(values: parked());
      final m = BusModel(b.bus);
      // The model's subscription coalesces to the slowest key's rate cap,
      // so each step waits long enough for its batch to land.
      Future<void> speed(double mph, [int ms = 600]) async {
        b.put({Keys.speedMph: mph});
        await tester.pump(Duration(milliseconds: ms));
      }

      expect(m.moving, isFalse);
      await speed(0.8);
      expect(m.moving, isFalse, reason: 'creeping is not moving');
      await speed(1.2);
      expect(m.moving, isTrue);
      await speed(0.5);
      expect(m.moving, isTrue, reason: 'between the thresholds');
      await speed(0.2);
      expect(m.moving, isTrue, reason: 'not under 0.3 for 1 s yet');
      await speed(0.6);
      await speed(0.1);
      expect(m.moving, isTrue, reason: 'the 1 s restarts');
      await tester.pump(const Duration(milliseconds: 1200));
      expect(m.moving, isFalse);
      await speed(-1.5);
      expect(m.moving, isTrue, reason: 'reverse counts');
      m.dispose();
    });
  });

  group('settings', () {
    testWidgets(
        'faults: active first with remedies; history approx., no '
        'analog', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.faultCodes: [17],
        Keys.alarmCodes: [23]
      }, history: sampleHistory());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.settings'));
      expect(text(tester, 'settings.page.faults.value'), '1 fault · 1 alarm');
      await tap(tester, 'settings.page.faults');
      expect(find.text('Under voltage'), findsOneWidget);
      expect(find.text('Under voltage cutback'), findsOneWidget);
      expect(find.text('Fault 17 · Shutdown motor'), findsOneWidget);
      expect(
          find.textContaining('Battery resistance too high'), findsOneWidget);
      await tester.tap(find.byKey(const Key('faults.readHistory')));
      await tester.pump();
      await tester.pump();
      expect(b.historyReads, 1);
      expect(find.textContaining('approx. 74:52:39'), findsOneWidget);
      expect(find.byKey(const Key('faults.history.f0')), findsOneWidget);
      // Oldest first: f0 above f1.
      expect(
          tester.getTopLeft(find.byKey(const Key('faults.history.f0'))).dy,
          lessThan(tester
              .getTopLeft(find.byKey(const Key('faults.history.f1')))
              .dy));
      for (final unit in ['rpm', ' A ', 'V @']) {
        expect(find.textContaining(unit), findsNothing);
      }
      await tap(tester, 'pane.back');
      expect(c.settingsPage, isNull);
      c.dispose();
    });

    testWidgets('no active faults', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'faults'));
      expect(find.byKey(const Key('faults.none')), findsOneWidget);
      c.dispose();
    });

    testWidgets('colour swatch recolours the stage cart', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'display'));
      RecolorableImage art() =>
          tester.widget(find.byKey(const Key('stage.art')));
      expect(art().tint.toARGB32(), 0xFFFFFFFF);
      // Below the theme picker: scroll to it first.
      await tester.ensureVisible(find.byKey(const Key('settings.color.Blue')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('settings.color.Blue')));
      await tester.pump();
      expect(art().tint.toARGB32(), 0xFF2C5DB8);
      c.dispose();
    });

    testWidgets('release charger toggles through the backend', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(
          tester, controllerFor(b, app: 'builtin.settings', page: 'charger'));
      await tester.tap(find.byKey(const Key('settings.release')));
      await tick(tester);
      await tester.pump();
      expect(b.chargerReleased, isTrue);
      expect(find.bySemanticsLabel('Charger released'), findsOneWidget);
      c.dispose();
    });

    testWidgets('an unwired source shows why and keeps the old backend',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = DashController(
        backend: b,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        clock: () => kNow,
        initialApp: 'builtin.settings',
        initialSettingsPage: 'sources',
        backendFactory: (cfg) => throw UnsupportedError('charger live is M2'),
      );
      await pumpDash(tester, c);
      await c.applySources(const SourceConfig(charger: SourceMode.live));
      await tester.pump();
      expect(c.backend, same(b));
      expect(find.text('charger live is M2'), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) failed startup shows '
        'disconnected until retry starts a working backend', (tester) async {
      final original = FakeBackend(values: parked());
      const target = SourceConfig(scenario: SimScenario.charging);
      final rejected = _CannotStart(target);
      final working = FakeBackend(config: target, values: equalizing());
      final candidates = [rejected, working].iterator;
      final dash = DashController(
        backend: original,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        clock: () => kNow,
        initialApp: 'builtin.settings',
        initialSettingsPage: 'sources',
        backendFactory: (_) {
          candidates.moveNext();
          return candidates.current;
        },
      );
      await pumpDash(tester, dash);
      await original.setChargerReleased(true);
      await dash.applySources(target);
      await tester.pump();
      expect(original.disposed, isTrue);
      expect(rejected.disposed, isTrue);
      expect(find.text('Data sources disconnected'), findsOneWidget);
      expect(find.textContaining('driver failed to start'), findsOneWidget);
      expect(find.byKey(const Key('settings.sourceStatus')), findsNothing);
      expect(dash.settings.sources, isNull);
      await tester.tap(find.text('Retry source switch'));
      await tester.pump();
      expect(dash.backend, same(working));
      expect(working.started, isTrue);
      expect(working.chargerReleased, isTrue);
      expect(dash.settings.sources!.scenario, target.scenario);
      expect(find.text('Data sources disconnected'), findsNothing);
      dash.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) previous sources '
        'recreates the last working configuration', (tester) async {
      const failed = SourceConfig(charger: SourceMode.live);
      final first = FakeBackend(values: parked());
      final restored = FakeBackend(values: parked());
      final requested = <SourceConfig>[];
      final dash = DashController(
        backend: first,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        clock: () => kNow,
        backendFactory: (cfg) {
          requested.add(cfg);
          return cfg.charger == SourceMode.live ? _CannotStart(cfg) : restored;
        },
      );
      await pumpDash(tester, dash);
      await dash.applySources(failed);
      await tester.pump();
      await tester.tap(find.text('Use previous sources'));
      await tester.pump();
      expect(requested.map((s) => s.charger),
          [failed.charger, first.config.charger]);
      expect(dash.backend, same(restored));
      expect(restored.started, isTrue);
      expect(dash.sourceError, isNull);
      expect(dash.sourcesDisconnected, isFalse);
      dash.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) pending shutdown retains '
        'the dialog route without a disconnected flash', (tester) async {
      final first = _DelayedStop();
      final next = FakeBackend();
      final c = _sourceController(first, (_) => next);
      await pumpDash(tester, c);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(showDialog<void>(
          context: navigator.overlay!.context,
          builder: (_) => const AlertDialog(content: Text('Open diagnostic'))));
      await tester.pumpAndSettle();
      final pending = c.applySources(next.config);
      await tester.pump();
      expect(find.text('Data sources disconnected'), findsNothing);
      expect(find.text('Open diagnostic'), findsOneWidget);
      expect(next.started, isFalse);
      expect(c.messageAlerts.view, isNull);
      first.stopping.complete();
      await pending;
      await tester.pump();
      expect(tester.state<NavigatorState>(find.byType(Navigator)),
          same(navigator));
      expect(find.text('Open diagnostic'), findsOneWidget);
      c.dispose();
    });

    for (final duringCandidateCleanup in [false, true]) {
      testWidgets(
          'review 2026-12-14 (Codex probe) an uncertain '
          '${duringCandidateCleanup ? "candidate" : "old driver"} shutdown '
          'cannot authorize a new owner', (tester) async {
        final broken = _FailedStop(failStart: duringCandidateCleanup);
        final next = FakeBackend();
        var builds = 0;
        final c = _sourceController(
            duringCandidateCleanup ? FakeBackend() : broken, (_) {
          builds++;
          return duringCandidateCleanup && builds == 1 ? broken : next;
        });
        await pumpDash(tester, c);
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        await c.applySources(const SourceConfig());
        await tester.pump();
        expect(find.text('Restart Cart Dash to reconnect the data sources.'),
            findsOneWidget);
        expect(find.text('Retry source switch'), findsNothing);
        expect(
            tester.state<NavigatorState>(
                find.byType(Navigator, skipOffstage: false)),
            same(navigator));
        await c.retrySources();
        await c.usePreviousSources();
        expect(broken.stops, 1);
        expect(builds, 1);
        expect(next.started, isFalse);
        c.dispose();
      });
    }

    testWidgets(
        'review 2026-12-14 (Codex probe) a retryable shutdown must '
        'confirm hardware release before any replacement starts',
        (tester) async {
      final old = _RetryableStop();
      final tries = <FakeBackend>[];
      final c = _sourceController(old, (_) {
        final next = FakeBackend();
        tries.add(next);
        return next;
      });
      await pumpDash(tester, c);
      await c.applySources(const SourceConfig());
      await c.retrySources();
      expect(old.stops, 2);
      expect(tries.every((b) => b.disposed && !b.started), isTrue);
      await c.retrySources();
      expect(old.stops, 3);
      expect(old.disposed, isTrue);
      expect(tries.last.started, isTrue);
      expect(c.sourcesDisconnected, isFalse);
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) a failed binding stops '
        'the partly adopted backend before reconnecting', (tester) async {
      final broken = _FailedAttachment();
      final working = FakeBackend();
      var attempts = 0;
      final c = _sourceController(
          FakeBackend(), (_) => attempts++ == 0 ? broken : working);
      await pumpDash(tester, c);
      await c.applySources(broken.config);
      await tester.pump();
      expect(broken.started, isTrue);
      expect(broken.disposed, isTrue);
      expect(c.messageAlerts.view, isNull);
      expect(find.text('Data sources disconnected'), findsOneWidget);
      await c.retrySources();
      await tester.pump();
      expect(c.backend, same(working));
      expect(c.messageAlerts.view, same(working.mesh.view));
      expect(working.started, isTrue);
      expect(c.sourcesDisconnected, isFalse);
      c.dispose();
    });

    testWidgets('switching sources swaps the backend and the bus',
        (tester) async {
      final first = FakeBackend(values: parked());
      final second = FakeBackend(
          config: const SourceConfig(scenario: SimScenario.charging),
          values: equalizing());
      final c = DashController(
        backend: first,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        clock: () => kNow,
        backendFactory: (_) => second,
      );
      await pumpDash(tester, c);
      expect(find.byKey(const Key('stage.speed')), findsOneWidget);
      await c.applySources(second.config);
      await tick(tester);
      await tester.pump();
      expect(c.backend, same(second));
      expect(find.byKey(const Key('stage.chargeGlyph')), findsOneWidget);
      expect(c.settings.sources!.scenario, SimScenario.charging);
      c.dispose();
    });

    testWidgets(
        'a source switch stops the old core first and keeps the '
        'charger released', (tester) async {
      final events = <String>[];
      final first = FakeBackend(values: parked())..events = events;
      final second = FakeBackend(
          config: const SourceConfig(scenario: SimScenario.charging),
          values: equalizing())
        ..events = events;
      final c = DashController(
        backend: first,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        clock: () => kNow,
        backendFactory: (_) => second,
      );
      await pumpDash(tester, c);
      await first.setChargerReleased(true);
      events.clear();
      await c.applySources(second.config);
      await tester.pump();
      expect(events, ['dispose drive', 'start charging']);
      expect(first.disposed, isTrue);
      expect(second.chargerReleased, isTrue, reason: 'release carried over');
      expect(c.backend, same(second));
      c.dispose();
    });
  });

  group('media', () {
    testWidgets('the home tile drives the source; the pane lists phones',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      final m = c.media;
      expect(m.state.value.playing, isTrue);
      await tap(tester, 'media.tile.play');
      expect(m.state.value.playing, isFalse);
      final first = m.state.value.track!.title;
      await tap(tester, 'media.tile.next');
      expect(m.state.value.track!.title, isNot(first));
      expect(text(tester, 'media.tile.title'), m.state.value.track!.title);
      await tap(tester, 'rail.builtin.media');
      expect(find.byKey(const Key('media.phone.sim-iphone')), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
      // Paired phones only on demand.
      expect(find.text('Paired'), findsNothing);
      await tap(tester, 'media.phones.more');
      expect(find.text('Paired'), findsOneWidget);
      c.dispose();
    });

    testWidgets('progress ticks while playing', (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.media'));
      final start = text(tester, 'media.position');
      await tester.pump(const Duration(seconds: 3));
      expect(text(tester, 'media.position'), isNot(start));
      c.dispose();
    });

    testWidgets('"Add phone" opens the Add phone guide; Back returns',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.media'));
      final before = c.media.state.value.phones;
      await tap(tester, 'media.addPhone');
      expect(c.currentApp, 'builtin.settings');
      expect(c.settingsPage, 'addphone');
      // No phone Bluetooth in this controller: the short note.
      expect(find.byKey(const Key('addphone.none')), findsOneWidget);
      await tap(tester, 'pane.back');
      expect(c.currentApp, 'builtin.media');
      expect(c.media.state.value.phones, before);
      c.dispose();
    });

    testWidgets('rail volume: slider and mute', (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(find.byKey(const Key('volume.value')), findsOneWidget);
      final track = find.descendant(
          of: find.byKey(const Key('rail.volume')),
          matching: find.byType(GestureDetector));
      final r = tester.getRect(track);
      await tester.tapAt(Offset(r.center.dx, r.top + 2));
      await tester.pump();
      expect(c.media.state.value.volume, c.media.maxVolume);
      await tap(tester, 'rail.mute');
      expect(c.media.state.value.muted, isTrue);
      c.dispose();
    });

    testWidgets('now-playing glyph only while Media is off screen',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(
          find.descendant(
              of: find.byType(StatusBar),
              matching: find.byIcon(Icons.music_note_rounded)),
          findsNothing,
          reason: 'Home shows the tile');
      c.open('builtin.battery');
      await tester.pump();
      expect(
          find.descendant(
              of: find.byType(StatusBar),
              matching: find.byIcon(Icons.music_note_rounded)),
          findsOneWidget);
      await tester.tap(find.descendant(
          of: find.byType(StatusBar),
          matching: find.byIcon(Icons.music_note_rounded)));
      await tester.pump();
      expect(c.currentApp, kMediaAppId);
      expect(
          find.descendant(
              of: find.byType(StatusBar),
              matching: find.byIcon(Icons.music_note_rounded)),
          findsNothing);
      c.dispose();
    });
  });

  testWidgets('touch targets are 64 px or more', (tester) async {
    final c =
        await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
    void check(Finder f) {
      for (final e in f.evaluate()) {
        final size = tester.getSize(find.byWidget(e.widget).first);
        expect(size.width, greaterThanOrEqualTo(64), reason: '${e.widget.key}');
        expect(size.height, greaterThanOrEqualTo(64),
            reason: '${e.widget.key}');
      }
    }

    Finder keyed(String prefix) => find.byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith(prefix));
    check(keyed('rail.builtin.'));
    check(keyed('rail.mute'));
    for (final k in ['prev', 'play', 'next']) {
      check(keyed('media.tile.$k'));
    }
    for (final id in [
      'media.nowplaying',
      'map.mini',
      'charging.status',
      'battery.health',
      'trip.summary'
    ]) {
      check(find.byKey(Key('home.builtin.$id')));
    }
    c.editHome();
    await tester.pump();
    check(keyed('home.edit.'));
    check(keyed('home.add'));
    check(keyed('home.done'));
    c.doneEditingHome();
    await tester.pump();
    c.open('builtin.charging');
    await tester.pump();
    check(keyed('pane.back'));
    for (final k in ['start', 'stop', 'equalize']) {
      check(keyed('charging.$k'));
    }
    c.openSettings('display');
    await tester.pump();
    check(keyed('settings.color.'));
    check(find.descendant(
        of: find.byKey(const Key('settings.theme')),
        matching: find.byType(TextButton)));
    c.dispose();
  });

  group('theme schedule', () {
    test('auto: night 19:00-07:00 by the fixed schedule', () {
      expect(nightBySchedule(DateTime(2026, 10, 17, 14, 41)), isFalse);
      expect(nightBySchedule(DateTime(2026, 10, 17, 19)), isTrue);
      expect(nightBySchedule(DateTime(2026, 10, 17, 6, 59)), isTrue);
      expect(nightBySchedule(DateTime(2026, 10, 17, 7)), isFalse);
    });

    testWidgets('auto at 21:00 with the lights off is night', (tester) async {
      final b = FakeBackend(values: parked());
      final c = DashController(
        backend: b,
        settings: DashSettings.memory(),
        registry: AppRegistry.memory(builtInApps()),
        profile: loadProfile(),
        // parked() carries a GPS fix, so the real sun decides: name the
        // instant (21:00 EDT) rather than a wall time, which would be
        // 17:00 EDT, still daylight, on a machine set to UTC (CI).
        clock: () => DateTime.utc(2026, 10, 18, 1),
      );
      await pumpDash(tester, c);
      final ctx = tester.element(find.byType(StatusBar));
      expect(CartTheme.of(ctx).palette, CartPalette.night);
      c.dispose();
    });
  });

  test('fault names read as words', () {
    expect(faultDisplayName('UnderVoltageCutback'), 'Under voltage cutback');
    expect(faultDisplayName('GearFault'), 'Gear fault');
    expect(faultDisplayName('HPD/SRO Fault'), 'HPD/SRO Fault');
    expect(faultDisplayName('IGBTOverTemp'), 'IGBT over temp');
    expect(faultDisplayName('Overcurrent'), 'Overcurrent');
  });

  testWidgets('HeadUnitFrame: 1280x720 at ratio 1.0 on a 2x window',
      (tester) async {
    tester.view.physicalSize = const Size(2560, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    late MediaQueryData inner;
    await tester.pumpWidget(MaterialApp(
      home: HeadUnitFrame(
        child: Builder(builder: (context) {
          inner = MediaQuery.of(context);
          return const SizedBox.expand();
        }),
      ),
    ));
    expect(inner.devicePixelRatio, 1.0);
    expect(inner.size, kHeadUnitSize);
    expect(tester.getSize(find.byType(SizedBox).last), kHeadUnitSize);
  });
}

class _FlakyHealth extends FakeBackend {
  _FlakyHealth() : super(values: parked(), health: sampleHealth());
  bool failed = false;
  @override
  Future<BatteryHealthView> batteryHealth(
      {List<WateringLog> watering = const []}) async {
    if (!failed) {
      failed = true;
      throw StateError('history connection timed out');
    }
    return super.batteryHealth(watering: watering);
  }
}
