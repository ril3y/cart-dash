// Controller app: power monitor maths, the settings cache, and the tabs.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/controller/controller_store.dart';
import 'package:cart_dash/src/controller/power_monitor.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

const _live = SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);

void main() {
  group('power monitor', () {
    final t0 = DateTime(2026, 10, 18, 12);

    test('resistance from the voltage drop as the current rises', () {
      final m = PowerMonitor(clock: () => t0);
      // A 50 V pack with 62 mOhm: a hill pull from 20 A to 180 A.
      for (var i = 0; i <= 40; i++) {
        final a = 20.0 + i * 4;
        m.add(PowerSample(
            t0.add(Duration(milliseconds: 200 * i)), 50 - 0.062 * a, a));
      }
      final r = m.resistance!;
      expect(r.milliohms, closeTo(62, 0.5));
      expect(r.restVolts, closeTo(50, 0.05));
      expect(m.minVolts, closeTo(50 - 0.062 * 180, 0.001));
      expect(m.maxAmps, 180);
      m.resetExtremes();
      expect(m.minVolts, isNull);
      m.dispose();
    });

    test('no estimate without a real pull', () {
      final m = PowerMonitor(clock: () => t0);
      for (var i = 0; i < 40; i++) {
        m.add(PowerSample(t0.add(Duration(milliseconds: 200 * i)),
            49.3 - (i % 2) * .01, (i % 2) * 2.0));
      }
      expect(m.resistance, isNull);
      expect(m.trace, hasLength(40));
      m.dispose();
    });

    test('the trace keeps two minutes', () {
      final m = PowerMonitor(clock: () => t0);
      for (var i = 0; i < 200; i++) {
        m.add(PowerSample(t0.add(Duration(seconds: i)), 49, 0));
      }
      expect(m.trace.first.at, t0.add(const Duration(seconds: 79)));
      m.dispose();
    });
  });

  group('store', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    testWidgets(
        'settings are read on connect, cached, and shown after a '
        'restart', (tester) async {
      final b = FakeBackend(config: _live, values: parked())
        ..settingsReadout = sampleSettings();
      final bus = BusModel(b.bus);
      final s = await tester.runAsync(() => ControllerStore.load(prefs));
      s!.attach(b, bus);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(b.settingsReads, 1);
      expect(s.settings!['BatEmptyVolts']!.text, '42.00');
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      s.dispose();

      final again = await tester.runAsync(() => ControllerStore.load(prefs));
      final off = FakeBackend(config: _live); // not connected
      again!.attach(off, BusModel(off.bus));
      expect(again.settings!.values, hasLength(10));
      expect(off.settingsReads, 0);
      again.dispose();
      bus.dispose();
    });

    testWidgets('simulated settings are never cached', (tester) async {
      final b = FakeBackend(values: parked())
        ..settingsReadout = sampleSettings();
      final bus = BusModel(b.bus);
      final s = await tester.runAsync(() => ControllerStore.load(prefs));
      s!.attach(b, bus);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(s.settings, isNotNull);
      expect(
          await tester
              .runAsync(() => prefs.getString(ControllerStore.settingsKey)),
          isNull);
      s.dispose();
      bus.dispose();
    });
  });

  group('pane', () {
    DashController? opened;
    Future<FakeBackend> open(WidgetTester tester, ControllerTab tab) async {
      final b = FakeBackend(config: _live, values: {
        ...parked(),
        Keys.ctrlKsiVoltage: 49.27,
        Keys.ctrlSupplyVoltage: 13.11,
        Keys.ctrlOperatingHours: 85.3,
      })
        ..settingsReadout = sampleSettings()
        ..liveReadout = sampleLive();
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.controller'));
      if (tab != ControllerTab.live) {
        await tester.tap(find.descendant(
            of: find.byKey(const Key('controller.tabs')),
            matching: find.text(switch (tab) {
              ControllerTab.mode => 'Mode',
              ControllerTab.test => 'Test',
              ControllerTab.changes => 'Changes',
              ControllerTab.power => 'Power',
              ControllerTab.settings => 'Settings',
              ControllerTab.faults => 'Faults',
              ControllerTab.info => 'Info',
              ControllerTab.live => 'Live',
            })));
        await settle(tester);
      }
      opened = c;
      return b;
    }

    /// Tears the pane down (stops the live poll) and lets pending reads
    /// fire before the test ends.
    Future<void> finish(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      opened?.dispose();
      await tester.pump(const Duration(seconds: 3));
    }

    testWidgets('Live: bus figures and every reading by group', (tester) async {
      final b = await open(tester, ControllerTab.live);
      await tester.pump(const Duration(milliseconds: 50));
      expect(text(tester, 'controller.live.volts'), contains('50.41 V'));
      expect(find.text('12 V supply'), findsOneWidget);
      expect(find.text('13.11 V'), findsOneWidget);
      expect(b.liveReads, greaterThan(0));
      expect(find.byKey(const Key('controller.live.group.Monitor')),
          findsOneWidget);
      expect(find.text('Battery Voltage'), findsOneWidget); // Monitor open
      await finish(tester);
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) live read failures and '
        'disconnects keep the last read time and hide cached groups',
        (tester) async {
      final b = await open(tester, ControllerTab.live);
      final group = find.byKey(const Key('controller.live.group.Monitor'));
      await tester.pump();
      expect(group, findsOneWidget);
      final last = find.textContaining('Last successful read');
      expect(last, findsOneWidget);
      final stamp = tester.widget<Text>(last).data;
      b.liveReadout = null;
      await tester.pump(ControllerStore.livePeriod);
      await tester.pump();
      expect(find.textContaining('Read failed'), findsOneWidget);
      expect(group, findsNothing);
      expect(tester.widget<Text>(last).data, stamp);
      b.liveReadout = sampleLive();
      await tester.pump(ControllerStore.livePeriod);
      await tester.pump();
      expect(group, findsOneWidget);
      expect(find.textContaining('Read failed'), findsNothing);
      b.put({Keys.ctrlLink: 'disconnected'});
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.textContaining('Controller disconnected'), findsOneWidget);
      expect(group, findsNothing);
      expect(tester.widget<Text>(last).data, stamp);
      await finish(tester);
    });

    testWidgets('Settings: battery protection first, groups, help on tap',
        (tester) async {
      await open(tester, ControllerTab.settings);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
          find.byKey(const Key('controller.settings.battery')), findsOneWidget);
      expect(find.text('Gauge empty at'), findsOneWidget);
      expect(find.text('42.00 V'), findsWidgets);
      expect(find.text('at 39.00 V'), findsOneWidget);
      expect(find.text('50 %'), findsOneWidget);
      await tester.scrollUntilVisible(
          find.byKey(const Key('controller.settings.group.Speed Control')),
          200);
      await tester.scrollUntilVisible(find.text('Battery (9)'), -200);
      await tester.tap(find.text('Battery (9)'));
      await settle(tester);
      final row = find.byKey(const Key('controller.value.BatEmptyVolts'));
      await tester.scrollUntilVisible(row, 200);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pump();
      expect(find.textContaining('The empty voltage level'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('Info: identity rows only when known', (tester) async {
      await open(tester, ControllerTab.info);
      expect(find.text('Key-on hours'), findsOneWidget);
      expect(find.text('85.30'), findsOneWidget);
      expect(find.text('Firmware'), findsNothing);
      await finish(tester);
    });

    // Mounts just the Changes tab (not through the Live tab) and drives the
    // shared store poll in real time, so a changed reading flows end to end.
    testWidgets('Changes: empty until a reading moves, then it surfaces',
        (tester) async {
      final b = FakeBackend(config: _live, values: parked())
        ..liveReadout =
            ControllerReadout(readAt: kNow, table: 'TFW-P0301', values: [
          ctrlValue('DCVoltage', 'Battery Voltage', 'Monitor', '49.30',
              unit: 'V', retained: false),
        ]);
      final c = controllerFor(b, app: 'builtin.controller');
      opened = c;
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(DashScope(
        controller: c,
        child: BusScope(
          model: c.bus,
          child: CartTheme(
            palette: CartPalette.day,
            child: const MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                  body: ControllerPane(initialTab: ControllerTab.changes)),
            ),
          ),
        ),
      ));
      // Immediate poll takes the baseline; nothing has moved yet.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.byKey(const Key('controller.changes.empty')), findsOneWidget);
      expect(b.liveReads, greaterThan(0));

      // A fresh poll where the pack voltage sags well past the epsilon.
      b.liveReadout =
          ControllerReadout(readAt: kNow, table: 'TFW-P0301', values: [
        ctrlValue('DCVoltage', 'Battery Voltage', 'Monitor', '46.00',
            unit: 'V', retained: false),
      ]);
      // Fire the shared 2 s store poll (a fake-async timer) and rebuild.
      await tester.pump(ControllerStore.livePeriod);
      await tester.pump(const Duration(milliseconds: 10));

      expect(find.byKey(const Key('controller.changes.empty')), findsNothing);
      expect(find.byKey(const Key('controller.changes.row.DCVoltage')),
          findsOneWidget);
      expect(find.byKey(const Key('controller.changes.row.DCVoltage.value')),
          findsOneWidget);
      expect(find.text('46.00 V'), findsOneWidget);
      await finish(tester);
    });
  });
}

String text(WidgetTester tester, String key) {
  final w = tester.widget(find
      .descendant(of: find.byKey(Key(key)), matching: find.byType(Text))
      .last);
  return (w as Text).data ?? '';
}
