import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/format.dart';
import 'package:cart_dash/src/head_unit_frame.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/screens/battery_screen.dart';
import 'package:cart_dash/src/screens/charging_screen.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/car_card.dart';
import 'package:cart_dash/src/shell/shell_scaffold.dart';
import 'package:cart_dash/src/shell/status_strip.dart';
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
/// let eased values (SmoothNumber, ~130 ms) settle on the new targets.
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

void main() {
  group('status strip', () {
    testWidgets('lights icon only while body.lights is on', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.lights')), findsNothing);
      b.put({Keys.bodyLights: true});
      await tick(tester);
      expect(find.byKey(const Key('status.lights')), findsOneWidget);
      expect(find.text('2:41 PM'), findsOneWidget);
      expect(find.text('SIM'), findsOneWidget);
      c.dispose();
    });

    test('source badge', () {
      expect(sourceBadge(const SourceConfig()).label, 'SIM');
      final mixed = sourceBadge(const SourceConfig(excar: SourceMode.bridge));
      expect(mixed.label, 'LIVE · SIM');
      expect(mixed.live, isFalse);
      expect(
          sourceBadge(const SourceConfig(
                  excar: SourceMode.live, charger: SourceMode.live))
              .live,
          isTrue);
      expect(
          sourceBadge(const SourceConfig(
                  excar: SourceMode.replay, charger: SourceMode.replay))
              .label,
          'REPLAY');
    });

    testWidgets('charger and controller link states', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerLink: 'released',
        Keys.ctrlLink: 'off',
      });
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.text('Charger released'), findsOneWidget);
      expect(find.text('Key off'), findsWidgets);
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

    testWidgets('the settings lights toggle drives the night theme',
        (tester) async {
      final b = FakeBackend(values: parked());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.settings'));
      await tester.tap(find.byKey(const Key('settings.lights')));
      await tick(tester);
      await tester.pump();
      expect(b.simLights, isTrue);
      expect(shellPalette(tester).isNight, isTrue);
      c.dispose();
    });
  });

  group('dock and registry', () {
    testWidgets('dock order and navigation', (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      final xs = [
        for (final id in [
          'drive',
          'charging',
          'battery',
          'faults',
          'apps',
          'settings'
        ])
          tester.getCenter(find.byKey(Key('dock.builtin.$id'))).dx
      ];
      expect([...xs]..sort(), xs);
      await tester.tap(find.byKey(const Key('dock.builtin.charging')));
      await tester.pump();
      expect(find.byType(ChargingScreen), findsOneWidget);
      expect(c.currentApp, 'builtin.charging');
      c.dispose();
    });

    testWidgets('disable and reorder from the Apps screen', (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.apps'));
      await tester.tap(find.byKey(const Key('apps.builtin.battery.enabled')));
      await tester.pump();
      expect(find.byKey(const Key('dock.builtin.battery')), findsNothing);
      await tester.tap(find.byKey(const Key('apps.builtin.faults.up')));
      await tester.pump();
      expect(c.registry.all.map((a) => a.id).take(3).toList(),
          ['builtin.drive', 'builtin.charging', 'builtin.faults']);
      // Locked apps have no switch.
      expect(
          find.byKey(const Key('apps.builtin.settings.enabled')), findsNothing);
      c.dispose();
    });

    test('registry and settings persist (shared_preferences)', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final r = await AppRegistry.load(prefs, builtInApps());
      r.setEnabled('builtin.battery', false);
      r.move('builtin.settings', -5);
      r.setEnabled('builtin.settings', false); // locked: ignored
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      s.theme = ThemeChoice.night;
      s.cartColor = const Color(0xFFC6262E);
      s.sources = const SourceConfig(scenario: SimScenario.charging);
      s.logWatering(WateringLog(DateTime(2026, 10, 1), chargeCount: 20));
      await Future<void>.delayed(Duration.zero);

      final r2 = await AppRegistry.load(prefs, builtInApps());
      expect(r2.isEnabled('builtin.battery'), isFalse);
      expect(r2.isEnabled('builtin.settings'), isTrue);
      expect(r2.all.first.id, 'builtin.settings', reason: 'moved to the top');
      expect(r2.all[1].id, 'builtin.drive');
      final s2 =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s2.theme, ThemeChoice.night);
      expect(s2.cartColor.toARGB32(), 0xFFC6262E);
      expect(s2.sources!.scenario, SimScenario.charging);
      expect(s2.watering.single.chargeCount, 20);
    });
  });

  group('drive', () {
    testWidgets('limit chip, temperature chip only when warm, stale speed',
        (tester) async {
      final b = FakeBackend(values: cruising());
      final c = await pumpDash(tester, controllerFor(b));
      // On the Drive pane and in the status strip (spec 6.3).
      expect(find.text('Speed cap 25'), findsNWidgets(2));
      expect(
          find.descendant(
              of: find.byKey(const Key('status.limit')),
              matching: find.text('Speed cap 25')),
          findsOneWidget);
      expect(find.byKey(const Key('drive.temp')), findsNothing);
      b.put({Keys.ctrlIgbtTempC: 66});
      await tick(tester);
      expect(find.text('Controller 66°C'), findsOneWidget);
      b.put({Keys.ctrlMotorTempC: 120});
      await tick(tester);
      expect(find.text('Motor 120°C'), findsOneWidget);
      b.put({Keys.ctrlLimitReason: null});
      await tick(tester);
      expect(find.text('Speed cap 25'), findsNothing);

      final fresh = tester.widget<Text>(find.byKey(const Key('drive.speed')));
      b.put({Keys.speedMph: 25.2}, stale: {Keys.speedMph});
      await tick(tester);
      final stale = tester.widget<Text>(find.byKey(const Key('drive.speed')));
      expect(stale.style!.color, isNot(fresh.style!.color));
      expect(stale.style!.color, CartPalette.day.textFaint);
      c.dispose();
    });

    testWidgets('speed and kW ease between bus updates; gear does not',
        (tester) async {
      final b = FakeBackend(values: {...cruising(), Keys.speedMph: 10.0});
      final c = await pumpDash(tester, controllerFor(b));
      String speed(String k) => tester.widget<Text>(find.byKey(Key(k))).data!;
      expect(speed('drive.speed'), '10');
      b.put({Keys.speedMph: 14.0, Keys.powerKw: 8.0, Keys.gear: 'R'});
      // The batch lands; the digits then count 11, 12, 13 instead of
      // jumping, and the gear switches at once.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 16));
      expect(speed('car.gear'), 'R', reason: 'discrete: no easing');
      expect(int.parse(speed('drive.speed')), lessThan(14));
      final seen = <String>{};
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        seen.add(speed('drive.speed'));
        expect(speed('car.speed'), speed('drive.speed'));
      }
      expect(seen, containsAll(['11', '12', '13', '14']));
      await tick(tester);
      expect(speed('drive.speed'), '14');
      expect(speed('drive.kw'), '8.0 kW');
      c.dispose();
    });

    testWidgets('regen shows a negative kW in green', (tester) async {
      final b = FakeBackend(values: {...cruising(), Keys.powerKw: -2.4});
      final c = await pumpDash(tester, controllerFor(b));
      final kw = tester.widget<Text>(find.byKey(const Key('drive.kw')));
      expect(kw.data, '−2.4 kW');
      expect(kw.style!.color, CartPalette.day.charge);
      c.dispose();
    });

    testWidgets('Drive keeps text at 24 px or more', (tester) async {
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: cruising())));
      final pane = find.byKey(const ValueKey('pane.builtin.drive'));
      for (final e in find
          .descendant(of: pane, matching: find.byType(RichText))
          .evaluate()) {
        final rt = e.widget as RichText;
        rt.text.visitChildren((span) {
          final size = span.style?.fontSize ?? rt.text.style?.fontSize;
          if (span is TextSpan && (span.text?.trim().isNotEmpty ?? false)) {
            expect(size, greaterThanOrEqualTo(24),
                reason: '"${span.text}" is $size px');
          }
          return true;
        });
      }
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
        'the command port reaches only the Charging screen; the hold '
        'is timed by the issuer, not the caller', (tester) async {
      final b = FakeBackend(values: {...parked(), Keys.chargerAcPresent: true});
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      final charging = tester.element(find.byType(ChargingScreen));
      final port = ChargerCommandScope.of(charging)!;
      // Other panes (and everything else) have no scope and no second claim.
      final strip = tester.element(find.byKey(const Key('status.clock')));
      expect(ChargerCommandScope.of(strip), isNull);
      expect(b.claimChargerCommands, throwsStateError);
      // Begin + immediate release: no hold on the issuer's clock.
      await expectLater(port.release(port.beginHold(ChargerCommand.start)),
          throwsA(isA<IntentRejected>()));
      expect(b.commands, isEmpty);
      c.open('builtin.drive');
      await tester.pump();
      final drive = tester.element(find.byKey(const Key('drive.speed')));
      expect(ChargerCommandScope.of(drive), isNull);
      c.dispose();
    });

    testWidgets('refused while moving: reason shown, nothing sent',
        (tester) async {
      // Creeping (under the 2 mph glance threshold): controls shown, refused.
      final b = FakeBackend(values: {
        ...parked(),
        Keys.speedMph: 0.4,
        Keys.chargerAcPresent: true,
      });
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      expect(find.text('cart is moving'), findsNWidgets(3));
      await hold(tester, find.byKey(const Key('charging.start')),
          const Duration(milliseconds: 1800));
      expect(b.commands, isEmpty);
      // Reversing counts as moving too.
      b.put({Keys.speedMph: -0.4});
      await tick(tester);
      expect(find.text('cart is moving'), findsNWidgets(3));
      // Driving: a glance view only, no hold buttons at all.
      b.put({Keys.speedMph: 12.0});
      await tick(tester);
      expect(find.byKey(const Key('charging.glance')), findsOneWidget);
      expect(find.byKey(const Key('charging.start')), findsNothing);
      expect(find.byKey(const Key('charging.pack')), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        'done phase: AC on, charger 100 %, pack 96 % -> Charge complete',
        (tester) async {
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
      expect(find.text('Charge complete'), findsOneWidget);
      // The card and the Charging pane show the same number.
      expect(
          find.byWidgetPredicate((w) =>
              w is ValueText &&
              w.key == const Key('car.soc') &&
              w.value == '100'),
          findsOneWidget);
      expect(
          find.byWidgetPredicate((w) =>
              w is ValueText &&
              w.key == const Key('charging.soc') &&
              w.value == '100'),
          findsOneWidget);
      c.dispose();
    });

    testWidgets('equalize pulses the pack slab; bulk does not', (tester) async {
      final b = FakeBackend(values: equalizing());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.charging'));
      PackSlab slab() => tester.widget(find.byKey(const Key('charging.pack')));
      expect(slab().pulse, isTrue);
      expect(slab().soc, 98);
      expect(find.text('Equalizing'), findsOneWidget);
      b.put({Keys.chargerStage: 'bulk', Keys.chargerSocPct: 41});
      await tick(tester);
      expect(slab().pulse, isFalse);
      expect(slab().soc, 41);
      expect(find.text('Charging'), findsWidgets);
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

  group('battery', () {
    testWidgets('log watering: date row, confirm, saved, health re-read',
        (tester) async {
      final b = FakeBackend(values: parked(), health: sampleHealth());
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
      expect(c.settings.watering.single.chargeCount, 30);
      expect(b.healthRequests, hasLength(2));
      expect(b.healthRequests.last, hasLength(1));
      c.dispose();
    });

    testWidgets('no history (live charger in M0): explains instead',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.battery'));
      expect(find.byType(BatteryScreen), findsOneWidget);
      expect(
          find.text('Battery health needs the charge history'), findsOneWidget);
      c.dispose();
    });
  });

  group('moving (spec 7.1)', () {
    /// Every visible text span under [of] (icon glyphs excluded) >= 24 px.
    void expectMinText(WidgetTester tester, Finder of, String where) {
      for (final e in find
          .descendant(of: of, matching: find.byType(RichText))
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
          'every pane shown while moving, the status strip and the car card '
          'keep text >= 24 px (${night ? 'night' : 'day'})', (tester) async {
        final b = FakeBackend(values: {
          ...cruising(lights: night),
          Keys.faultCodes: [17],
          Keys.alarmCodes: [23],
          Keys.chargerAcPresent: true,
          Keys.chargerSocPct: 88,
        });
        final c = await pumpDash(tester, controllerFor(b));
        final shown = [
          for (final a in c.registry.enabled)
            if (a.showWhileMoving) a.id
        ];
        expect(shown, ['builtin.drive', 'builtin.charging']);
        for (final id in c.registry.enabled.map((a) => a.id)) {
          c.open(id);
          await tick(tester);
          final pane = find.byKey(ValueKey('pane.$id'));
          expect(pane, findsOneWidget);
          if (!shown.contains(id)) {
            expect(find.byKey(const Key('pane.hidden')), findsOneWidget,
                reason: '$id must be hidden while moving');
          }
          expectMinText(tester, pane, id);
          expectMinText(tester, find.byType(StatusStrip), 'status strip');
          expectMinText(tester, find.byType(CarCard), 'car card');
          expectMinText(tester, find.byType(Dock), 'dock');
        }
        // The strip shows the limit chip and both the fault and the alarm.
        expect(find.byKey(const Key('status.limit')), findsOneWidget);
        expect(find.byKey(const Key('status.faults')), findsOneWidget);
        expect(find.byKey(const Key('status.alarms')), findsOneWidget);
        c.dispose();
      });
    }

    testWidgets('reverse (negative speed) hides apps like forward does',
        (tester) async {
      final b = FakeBackend(values: {...parked(), Keys.speedMph: -3.0});
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.faults'));
      expect(find.byKey(const Key('pane.hidden')), findsOneWidget);
      expect(find.text('Driving'), findsOneWidget, reason: 'car card state');
      b.put({Keys.speedMph: 0.0});
      await tick(tester);
      expect(find.byKey(const Key('pane.hidden')), findsNothing);
      c.dispose();
    });

    testWidgets('card speed digits are >= 120 px; power bar and pack V shown',
        (tester) async {
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: cruising())));
      final speed = tester.widget<Text>(find.byKey(const Key('car.speed')));
      expect(speed.style!.fontSize, greaterThanOrEqualTo(120));
      expect(speed.data, '25');
      expect(find.byKey(const Key('car.power')), findsOneWidget);
      expect(
          find.byWidgetPredicate((w) =>
              w is ValueText &&
              w.key == const Key('car.packV') &&
              w.value == '47.9'),
          findsOneWidget);
      c.dispose();
    });
  });

  group('status strip', () {
    testWidgets('one fault and one alarm: both counts shown', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.faultCodes: [17],
        Keys.alarmCodes: [23],
      });
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.text('1 fault'), findsOneWidget);
      expect(find.text('1 alarm'), findsOneWidget);
      b.put({Keys.faultCodes: <int>[]});
      await tick(tester);
      expect(find.text('1 fault'), findsNothing);
      expect(find.text('1 alarm'), findsOneWidget);
      c.dispose();
    });

    testWidgets('parked: link labels; moving: icons only', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.text('Controller'), findsOneWidget);
      b.put(cruising());
      await tick(tester);
      expect(find.text('Controller'), findsNothing);
      expect(find.byKey(const Key('status.controller')), findsOneWidget);
      c.dispose();
    });
  });

  group('faults', () {
    testWidgets('active faults with remedies; history approx., no analog',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.faultCodes: [17],
        Keys.alarmCodes: [23]
      }, history: sampleHistory());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.faults'));
      expect(find.text('Under voltage'), findsOneWidget);
      expect(find.text('Under voltage cutback'), findsOneWidget);
      expect(
          find.textContaining('Battery resistance too high'), findsOneWidget);
      expect(find.text('1 fault'), findsOneWidget);
      await tester.tap(find.byKey(const Key('faults.readHistory')));
      await tester.pump();
      await tester.pump();
      expect(b.historyReads, 1);
      expect(find.textContaining('approx. 74:52:39'), findsOneWidget);
      expect(find.byKey(const Key('faults.history.f0')), findsOneWidget);
      expect(find.byKey(const Key('faults.history.a2')), findsOneWidget);
      // Oldest first: f0 above f1.
      expect(
          tester.getTopLeft(find.byKey(const Key('faults.history.f0'))).dy,
          lessThan(tester
              .getTopLeft(find.byKey(const Key('faults.history.f1')))
              .dy));
      for (final unit in ['rpm', ' A ', 'V @']) {
        expect(find.textContaining(unit), findsNothing);
      }
      c.dispose();
    });

    testWidgets('no active faults', (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), app: 'builtin.faults'));
      expect(find.byKey(const Key('faults.none')), findsOneWidget);
      c.dispose();
    });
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
        clock: () => DateTime(2026, 10, 17, 21),
      );
      await pumpDash(tester, c);
      final ctx = tester.element(find.byType(StatusStrip));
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

  group('settings', () {
    testWidgets('colour swatch recolours the hero', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings'));
      RecolorableImage hero() =>
          tester.widget(find.byKey(const Key('car.hero')));
      expect(hero().tint.toARGB32(), 0xFFFFFFFF);
      await tester.tap(find.byKey(const Key('settings.color.Blue')));
      await tester.pump();
      expect(hero().tint.toARGB32(), 0xFF2C5DB8);
      c.dispose();
    });

    testWidgets('release charger toggles through the backend', (tester) async {
      final b = FakeBackend(values: parked());
      final c =
          await pumpDash(tester, controllerFor(b, app: 'builtin.settings'));
      await tester.tap(find.byKey(const Key('settings.release')));
      await tick(tester);
      await tester.pump();
      expect(b.chargerReleased, isTrue);
      expect(find.text('Charger released'), findsOneWidget);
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
        backendFactory: (cfg) => throw UnsupportedError('charger live is M2'),
      );
      await pumpDash(tester, c);
      await c.applySources(const SourceConfig(charger: SourceMode.live));
      await tester.pump();
      expect(c.backend, same(b));
      expect(find.text('charger live is M2'), findsOneWidget);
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
      expect(find.byKey(const Key('car.state')), findsOneWidget);
      expect(find.text('Parked'), findsOneWidget);
      await c.applySources(second.config);
      await tick(tester);
      await tester.pump();
      expect(c.backend, same(second));
      expect(find.text('Charging'), findsWidgets);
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
