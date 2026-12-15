// The owner's pinned top-bar figures, the brake telltale and the speed
// placeholder.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/format.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_dash/src/shell/top_bar_stats.dart';
import 'package:cart_dash/src/time/clock_check.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// Bus batches reach widgets on the next fake-async turn.
Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder stat(String id) => find.byKey(Key('status.stat.$id'));

String statText(WidgetTester tester, String id) =>
    tester.widget<Text>(stat(id)).textSpan!.toPlainText();

/// The colour of the number in a pinned figure.
Color? statInk(WidgetTester tester, String id) {
  final spans = (tester.widget<Text>(stat(id)).textSpan! as TextSpan).children!;
  return (spans[spans.length - 2] as TextSpan).style!.color;
}

/// True when the figure is laid out inside the visible status bar (a figure
/// that does not fit wraps below it and is clipped away).
bool inBar(WidgetTester tester, String id) {
  final bar = tester.getRect(find.byType(StatusBar));
  final r = tester.getRect(stat(id));
  return r.top >= bar.top && r.bottom <= bar.bottom && r.right <= bar.right;
}

void main() {
  group('top bar figures', () {
    testWidgets(
        'review 2026-12-14 (Codex probe) sky and countdown share checked time',
        (tester) async {
      final trusted = kNow.add(const Duration(days: 3, hours: 5));
      final check = ClockCheck(null, systemNow: () => trusted);
      final b = FakeBackend(values: {
        ...parked(),
        Keys.gpsFix: true,
        Keys.gpsLat: 24.55,
        Keys.gpsLon: -81.78
      });
      final settings = DashSettings.memory()..topBar = ['sun.next'];
      final c = await pumpDash(
          tester, controllerFor(b, clockCheck: check, settings: settings));
      await tick(tester);
      expect(c.sky.now(), trusted);
      final sky = c.sky.sky!;
      final event = sky.sunUp ? sky.nextSunset! : sky.nextSunrise!;
      expect(
          find.descendant(
              of: stat('sun.next'),
              matching: find
                  .text(durationText(event.difference(trusted).inMinutes)!)),
          findsOneWidget);
      c.dispose();
    });
    testWidgets('pack voltage by default; faint while stale or unknown',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(c.settings.topBar, ['pack.voltage']);
      expect(statText(tester, 'pack.voltage'), '50.4 V');
      expect(statInk(tester, 'pack.voltage'), CartPalette.day.text);
      expect(tester.getSize(stat('pack.voltage')).height, lessThan(56));
      b.put({Keys.packVoltage: 50.41}, stale: {Keys.packVoltage});
      await tick(tester);
      expect(statInk(tester, 'pack.voltage'), CartPalette.day.textFaint);
      b.put({Keys.packVoltage: null});
      await tick(tester);
      expect(statText(tester, 'pack.voltage'), '— V');
      expect(statInk(tester, 'pack.voltage'), CartPalette.day.textFaint);
      c.dispose();
    });

    testWidgets("the owner's choice, in order; stage facts are not offered",
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.ctrlSupplyVoltage: 13.11,
      });
      final c = await pumpDash(
          tester,
          controllerFor(b,
              settings: DashSettings.memory(theme: ThemeChoice.day, topBar: [
                'ctrl.motor_temp_c',
                'ctrl.igbt_temp_c',
                'ctrl.supply_voltage'
              ])));
      expect(statText(tester, 'ctrl.motor_temp_c'), 'MOT 30°C');
      expect(statText(tester, 'ctrl.igbt_temp_c'), 'MCU 35°C');
      expect(statText(tester, 'ctrl.supply_voltage'), '12V 13.1 V');
      expect(stat('pack.voltage'), findsNothing);
      final x = [
        for (final id in c.settings.topBar) tester.getRect(stat(id)).left
      ];
      expect(x, orderedEquals([...x]..sort()), reason: 'left to right');
      // The speed is never offered (it is always on screen, large).
      expect(c.registry.topBarStat(Keys.speedMph), isNull);
      c.dispose();
    });

    testWidgets(
        'a figure steps aside while its pane or a widget showing it is open',
        (tester) async {
      final b = FakeBackend(values: parked(), health: sampleHealth());
      final settings = DashSettings.memory(
          theme: ThemeChoice.day, topBar: ['pack.voltage', 'trip.drive']);
      final c = await pumpDash(tester, controllerFor(b, settings: settings));
      // Default Home: the small Trip widget shows this drive's miles.
      expect(stat('pack.voltage'), findsOneWidget);
      expect(stat('trip.drive'), findsNothing);
      c.open('builtin.battery');
      await tick(tester);
      expect(stat('pack.voltage'), findsNothing, reason: 'Battery pane');
      expect(stat('trip.drive'), findsOneWidget);
      c.open('builtin.trip');
      await tick(tester);
      expect(stat('pack.voltage'), findsOneWidget);
      expect(stat('trip.drive'), findsNothing, reason: 'Trip pane');
      c.dispose();

      // Home with the wide battery widget (it shows volts and amps).
      final registry = AppRegistry.memory(builtInApps());
      final c2 = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked(), health: sampleHealth()),
              settings: DashSettings.memory(theme: ThemeChoice.day),
              registry: registry,
              homeLayout: HomeLayout.memory(registry, const [
                Placement('builtin.battery.health', span: GridSpan.wide)
              ])));
      expect(stat('pack.voltage'), findsNothing);
      c2.dispose();
    });

    testWidgets(
        'the widest three, a long cart name and the dev marker fit: no '
        'overflow, 24 px text; what does not fit drops whole', (tester) async {
      final settings = DashSettings.memory(
          theme: ThemeChoice.day,
          topBar: ['ctrl.motor_temp_c', 'ctrl.supply_voltage', 'trip.drive']);
      final b = FakeBackend(values: {
        ...parked(),
        Keys.ctrlMotorTempC: 104,
        Keys.ctrlSupplyVoltage: 13.11,
      });
      // Lighting: a pane that shows none of these figures.
      final c = await pumpDash(tester,
          controllerFor(b, settings: settings, app: 'builtin.lighting'));
      for (final id in settings.topBar) {
        expect(inBar(tester, id), isTrue,
            reason: '$id fits beside the profile wordmark');
        final rt = tester.widget<RichText>(
            find.descendant(of: stat(id), matching: find.byType(RichText)));
        rt.text.visitChildren((s) {
          expect(s.style!.fontSize, greaterThanOrEqualTo(24));
          return true;
        });
      }
      settings.cartName = 'The Long Green Machine 2';
      await tick(tester);
      expect(tester.takeException(), isNull);
      expect(inBar(tester, 'ctrl.motor_temp_c'), isTrue,
          reason: 'the first figure always fits');
      final shown = [for (final id in settings.topBar) inBar(tester, id)];
      // Dropped figures go from the end, whole: the long name leaves room
      // for two.
      expect(shown, [true, true, false]);
      c.dispose();
    });

    test('settings: capped at 3, no duplicates, persisted', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s.topBar, kTopBarDefault);
      s.topBar = [
        'ctrl.igbt_temp_c',
        'ctrl.igbt_temp_c',
        'pack.current',
        'gone.figure',
        'trip.drive',
      ];
      expect(s.topBar, ['ctrl.igbt_temp_c', 'pack.current', 'gone.figure']);
      await Future<void>.delayed(Duration.zero);
      final s2 =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s2.topBar, ['ctrl.igbt_temp_c', 'pack.current', 'gone.figure']);
      s2.topBar = [];
      await Future<void>.delayed(Duration.zero);
      final s3 =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s3.topBar, isEmpty, reason: 'nothing pinned stays nothing');
    });

    testWidgets(
        'Settings › Display › Top bar: pin, unpin, reorder, at most three',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(
          tester, controllerFor(b, app: 'builtin.settings', page: 'display'));
      // Below the theme, day / night and side rows.
      await tester.ensureVisible(find.byKey(const Key('settings.topbar.open')));
      await tick(tester);
      expect(find.text('Pack voltage'), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings.topbar.open')));
      await tick(tester);
      expect(c.settingsPage, 'topbar');
      Future<void> show(String key) async {
        await tester.ensureVisible(find.byKey(Key(key)));
        await tick(tester);
      }

      Future<void> toggle(String id) async {
        await show('settings.topbar.$id.switch');
        await tester.tap(find.byKey(Key('settings.topbar.$id.switch')));
        await tick(tester);
      }

      await toggle('ctrl.igbt_temp_c');
      await toggle('pack.current');
      expect(c.settings.topBar,
          ['pack.voltage', 'ctrl.igbt_temp_c', 'pack.current']);
      // Full: the rest cannot be switched on.
      await show('settings.topbar.trip.drive.switch');
      expect(
          tester
              .widget<Switch>(
                  find.byKey(const Key('settings.topbar.trip.drive.switch')))
              .onChanged,
          isNull);
      await show('settings.topbar.pack.current.up');
      await tester
          .tap(find.byKey(const Key('settings.topbar.pack.current.up')));
      await tick(tester);
      expect(c.settings.topBar,
          ['pack.voltage', 'pack.current', 'ctrl.igbt_temp_c']);
      await toggle('pack.voltage');
      expect(c.settings.topBar, ['pack.current', 'ctrl.igbt_temp_c']);
      // Back goes to Display.
      await tester.tap(find.byKey(const Key('pane.back')));
      await tick(tester);
      expect(c.settingsPage, 'display');
      c.dispose();
    });
  });

  group('figure registry', () {
    // The ids saved before apps registered their figures (2026-10-26).
    const legacy = [
      'pack.voltage',
      'pack.current',
      'ctrl.igbt_temp_c',
      'ctrl.motor_temp_c',
      'ctrl.supply_voltage',
      'ctrl.ksi_voltage',
      'trip.drive',
    ];

    test(
        'every saved id from before the registry still resolves, to the '
        'app that shows it', () {
      final r = AppRegistry.memory(builtInApps());
      for (final id in legacy) {
        final o = r.topBarStat(id);
        expect(o, isNotNull, reason: id);
        expect(
            o!.app.id,
            switch (id.split('.').first) {
              'pack' => 'builtin.battery',
              'ctrl' => 'builtin.controller',
              _ => 'builtin.trip',
            },
            reason: id);
      }
      // Ids are unique across apps.
      final ids = [for (final o in r.topBarStats) o.stat.id];
      expect(ids.toSet(), hasLength(ids.length));
      // What the owner asked for is offered.
      for (final id in [
        'pack.soc',
        'drive.power_kw',
        'ctrl.limit',
        'trip.range',
        'charger.status',
        'weather.now',
        'weather.alert',
        'tide.now',
        'tide.next',
        'sun.next',
        'moon.phase',
      ]) {
        expect(r.topBarStat(id), isNotNull, reason: id);
      }
      // An app switched off takes its figures with it (the saved id stays).
      r.setEnabled('builtin.tides', false);
      expect(r.topBarStat('tide.now'), isNull);
    });

    testWidgets('a saved selection from the old build loads and shows',
        (tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      await prefs.setString(DashSettings.key,
          '{"theme":"day","topBar":["ctrl.motor_temp_c","trip.drive"]}');
      final settings =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(settings.topBar, ['ctrl.motor_temp_c', 'trip.drive']);
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.apps', settings: settings));
      expect(statText(tester, 'ctrl.motor_temp_c'), 'MOT 30°C');
      expect(stat('trip.drive'), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        "the stage's facts step aside while the stage shows them; full width "
        'they fill in (and the SOC replaces the number by the glyph)',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: cruising()),
              trip: sampleTrip(),
              settings: DashSettings.memory(
                  theme: ThemeChoice.day,
                  topBar: ['pack.soc', 'drive.power_kw', 'trip.range'])));
      for (final id in ['pack.soc', 'drive.power_kw', 'trip.range']) {
        expect(stat(id), findsNothing, reason: '$id: on the stage');
      }
      c.open('builtin.map');
      await tick(tester);
      expect(statText(tester, 'pack.soc'), '88 %');
      expect(statText(tester, 'drive.power_kw'), '6.4 kW');
      expect(stat('trip.range'), findsOneWidget);
      expect(find.byKey(const Key('status.soc')), findsNothing,
          reason: 'once: the pinned figure');
      c.dispose();
    });

    testWidgets(
        'compact figures: the limit while limiting, charging while plugged '
        'in, the moon; nothing to show leaves no gap', (tester) async {
      final b = FakeBackend(values: cruising());
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: 'builtin.battery',
              settings: DashSettings.memory(
                  theme: ThemeChoice.day,
                  topBar: ['ctrl.limit', 'charger.status', 'moon.phase'])));
      expect(
          find.descendant(
              of: stat('ctrl.limit'), matching: find.text('25 mph')),
          findsOneWidget);
      expect(stat('charger.status'), findsNothing, reason: 'not plugged in');
      expect(find.byKey(const Key('status.stat.charger.status.tap')),
          findsNothing);
      expect(
          find.descendant(
              of: stat('moon.phase'), matching: find.byType(MoonGlyph)),
          findsOneWidget);
      b.put({...equalizing()});
      await tick(tester);
      expect(stat('ctrl.limit'), findsNothing, reason: 'nothing limits');
      expect(
          find.descendant(
              of: stat('charger.status'), matching: find.text('Equalize')),
          findsOneWidget);
      // A tap opens the figure's app.
      await tester.tap(find.byKey(const Key('status.stat.charger.status.tap')));
      await tick(tester);
      expect(c.currentApp, 'builtin.charging');
      c.dispose();
    });

    testWidgets('the picker lists every offered figure, grouped by app',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'topbar'));
      for (final (:app, :stat) in c.registry.topBarStats) {
        final row = find.byKey(Key('settings.topbar.${stat.id}'));
        await tester.scrollUntilVisible(row, 200,
            scrollable: find.byType(Scrollable).first);
        expect(row, findsOneWidget, reason: stat.id);
        if (!c.settings.topBar.contains(stat.id)) {
          expect(
              find.byKey(Key('settings.topbar.app.${app.id}')), findsOneWidget,
              reason: app.id);
        }
      }
      c.dispose();
    });
  });

  group('brake telltales', () {
    testWidgets('parking brake: only while on, fresh and verified',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      final park = find.byKey(const Key('status.park_brake'));
      expect(park, findsNothing, reason: 'unknown');
      b.put({Keys.parkBrake: true});
      await tick(tester);
      expect(park, findsNothing, reason: 'not verified by the input map');
      b.put({
        Keys.ctrlInputsVerified: ['park_brake']
      });
      await tick(tester);
      expect(park, findsOneWidget);
      expect(find.bySemanticsLabel('Parking brake'), findsOneWidget);
      expect(find.byKey(const Key('status.brake')), findsNothing);
      b.put({Keys.parkBrake: true}, stale: {Keys.parkBrake});
      await tick(tester);
      expect(park, findsNothing, reason: 'stale');
      b.put({Keys.parkBrake: false});
      await tick(tester);
      expect(park, findsNothing);
      b.put({Keys.parkBrake: null});
      await tick(tester);
      expect(park, findsNothing, reason: 'cleared');
      c.dispose();
    });

    testWidgets('brake pedal: only where the map has verified it',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.ctrlInputsVerified: ['park_brake'],
        Keys.brakePedal: true,
      });
      final c = await pumpDash(tester, controllerFor(b));
      final pedal = find.byKey(const Key('status.brake'));
      expect(pedal, findsNothing, reason: 'vendor logic only');
      b.put({
        Keys.ctrlInputsVerified: ['park_brake', 'brake_pedal']
      });
      await tick(tester);
      expect(pedal, findsOneWidget);
      expect(find.bySemanticsLabel('Brake on'), findsOneWidget);
      c.dispose();
    });
  });

  testWidgets('no speed yet: a faint 0, not a dash', (tester) async {
    final b = FakeBackend(values: {...parked(), Keys.speedMph: null});
    final c = await pumpDash(tester, controllerFor(b));
    final t = tester.widget<Text>(find.byKey(const Key('stage.speed')));
    expect(t.data, '0');
    expect(t.style!.color, CartPalette.day.textFaint);
    b.put({Keys.speedMph: 12.0});
    await tick(tester);
    await tester.pump(const Duration(seconds: 1));
    final live = tester.widget<Text>(find.byKey(const Key('stage.speed')));
    expect(live.data, '12');
    expect(live.style!.color, CartPalette.day.text);
    c.dispose();
  });
}
