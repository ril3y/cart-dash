import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/display/idle_dim.dart';
import 'package:cart_dash/src/display/screen_brightness.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/dim_layer.dart';
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

IdleDim idleOf(WidgetTester tester) =>
    tester.state<DimLayerState>(find.byType(DimLayer)).idle;

double overlay(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(find.byKey(const Key('dim.overlay')))
    .opacity;

class FakeScreen extends ScreenBrightness {
  final calls = <String>[];
  @override
  bool get supported => true;
  @override
  Future<void> dim(double level) async => calls.add('dim $level');
  @override
  Future<void> restore() async => calls.add('restore');
}

void main() {
  group('idle timer', () {
    testWidgets('parked: dims after the delay, then the saver', (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(idleOf(tester).state, DimState.awake);
      expect(overlay(tester), 0);
      await tester.pump(const Duration(minutes: 4, seconds: 50));
      expect(idleOf(tester).state, DimState.awake);
      await tester.pump(const Duration(seconds: 15));
      expect(idleOf(tester).state, DimState.dim);
      // No backlight off Android: the overlay leaves the owner's 20 %.
      expect(overlay(tester), closeTo(.8, 1e-9));
      expect(find.byKey(const Key('dim.saver')), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(kSaverAfterDim);
      expect(idleOf(tester).state, DimState.saver);
      expect(overlay(tester), 1);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('dim.saver')), findsOneWidget);
      // Above the navigator, the saver still has a Material text baseline
      // (no yellow debug underline).
      expect(
          find.ancestor(
              of: find.byKey(const Key('dim.saver')),
              matching: find.byType(Material)),
          findsWidgets);
      expect(tester.widget<Text>(find.byKey(const Key('dim.soc'))).data, '96');
      expect(find.byKey(const Key('dim.clock')), findsOneWidget);
      expect(find.byKey(const Key('dim.chargeBar')), findsNothing);
      c.dispose();
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) saver fits the framed dash '
        'including its letterbox', (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      tester.view.physicalSize = const Size(480, 320);
      await tester.pump();
      await tester.pump(const Duration(minutes: 6));
      await tester.pump(kSaverAfterDim);
      await tester.pump(const Duration(seconds: 1));
      final saver = find.byKey(const Key('dim.saver'));
      final box = tester.renderObject<RenderBox>(saver);
      final top = box.localToGlobal(Offset.zero);
      final bottom = box.localToGlobal(box.size.bottomRight(Offset.zero));
      // 1280 x 720 fitted into 480 x 320 gives 25 px of bars on each side vertically.
      expect(top.dx, greaterThanOrEqualTo(0));
      expect(top.dy, greaterThanOrEqualTo(25));
      expect(bottom.dx, lessThanOrEqualTo(480));
      expect(bottom.dy, lessThanOrEqualTo(295));
      expect(bottom.dx - top.dx, closeTo(225, .01));
      c.dispose();
    });

    testWidgets("the owner's delay is used", (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              settings: DashSettings.memory(dimDelayMinutes: 1)));
      await tester.pump(const Duration(seconds: 61));
      expect(idleOf(tester).state, DimState.dim);
      c.dispose();
    });

    testWidgets('never dims while moving', (tester) async {
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: cruising())));
      expect(c.bus.moving, isTrue);
      await tester.pump(const Duration(minutes: 40));
      expect(idleOf(tester).state, DimState.awake);
      c.dispose();
    });

    testWidgets('a touch restarts the wait', (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      await tester.pump(const Duration(minutes: 4));
      await tester.tapAt(const Offset(300, 400));
      await tester.pump(const Duration(minutes: 4));
      expect(idleOf(tester).state, DimState.awake);
      await tester.pump(const Duration(minutes: 1, seconds: 5));
      expect(idleOf(tester).state, DimState.dim);
      c.dispose();
    });

    testWidgets('off in Settings: never dims; turning it off wakes',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      await tester.pump(const Duration(minutes: 6));
      expect(idleOf(tester).state, DimState.dim);
      c.settings.dimWhenIdle = false;
      await tester.pump();
      expect(idleOf(tester).state, DimState.awake);
      await tester.pump(const Duration(minutes: 40));
      expect(idleOf(tester).state, DimState.awake);
      c.dispose();
    });
  });

  group('wake', () {
    testWidgets('the waking touch does not press what is under it',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings'));
      final entry = find.byKey(const Key('settings.page.display'));
      expect(entry, findsOneWidget);
      await tester.pump(const Duration(minutes: 6));
      expect(idleOf(tester).state, DimState.dim);
      await tester.tap(entry, warnIfMissed: false);
      await tester.pump();
      expect(idleOf(tester).state, DimState.awake);
      expect(idleOf(tester).lastWake, 'touch');
      expect(c.settingsPage, isNull, reason: 'the tap was swallowed');
      await tester.pump(const Duration(milliseconds: 200));
      expect(overlay(tester), 0);
      // Awake, the next tap goes through.
      await tester.tap(entry);
      await tester.pump();
      expect(c.settingsPage, 'display');
      c.dispose();
    });

    testWidgets('an open dialog dims too, and its waking tap is swallowed',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'wifi', wifi: SimWifiSource()));
      await tester.tap(find.text('Garage'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wifi.details')), findsOneWidget);

      // Touches inside the dialog restart the idle wait.
      await tester.pump(const Duration(minutes: 4));
      await tester.tap(find.text('Connection details'));
      await tester.pump(const Duration(minutes: 4));
      expect(idleOf(tester).state, DimState.awake);

      await tester.pump(const Duration(minutes: 1, seconds: 5));
      expect(idleOf(tester).state, DimState.dim);
      // The shield covers the dialog: the waking tap on Close only wakes.
      await tester.tap(find.text('Close'), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(idleOf(tester).state, DimState.awake);
      expect(find.byKey(const Key('wifi.details')), findsOneWidget,
          reason: 'the tap was swallowed');
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wifi.details')), findsNothing);
      c.dispose();
    });

    for (final (why, change) in <(String, Map<String, Object?>)>[
      ('moving', {Keys.speedMph: 8.0}),
      ('gear', {Keys.gear: 'R'}),
      (
        'fault',
        {
          Keys.faultCodes: [41]
        }
      ),
      (
        'fault',
        {
          Keys.alarmCodes: [23]
        }
      ),
      ('plugged in', {Keys.chargerAcPresent: true}),
      // Creeping off below the 1 mph "moving" threshold, or a pedal press
      // while still stopped.
      ('rolling', {Keys.speedMph: 0.6}),
      ('pedal', {Keys.throttlePct: 12.0}),
    ]) {
      testWidgets('wakes on $why ($change)', (tester) async {
        final b = FakeBackend(values: {
          ...parked(),
          Keys.chargerAcPresent: false,
          Keys.chargerCharging: false,
        });
        final c = await pumpDash(tester, controllerFor(b));
        await tester.pump(const Duration(minutes: 25));
        expect(idleOf(tester).state, DimState.saver);
        b.put(change);
        await tick(tester);
        expect(idleOf(tester).state, DimState.awake);
        expect(idleOf(tester).lastWake, why);
        c.dispose();
      });
    }

    testWidgets('wakes when the key comes on (controller link connects)',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.ctrlLink: 'off',
        Keys.chargerAcPresent: false,
        Keys.chargerCharging: false,
      });
      final c = await pumpDash(tester, controllerFor(b));
      await tester.pump(const Duration(minutes: 25));
      expect(idleOf(tester).state, DimState.saver);
      b.put({Keys.ctrlLink: 'connecting'});
      await tick(tester);
      expect(idleOf(tester).state, DimState.saver);
      b.put({Keys.ctrlLink: 'connected'});
      await tick(tester);
      expect(idleOf(tester).state, DimState.awake);
      expect(idleOf(tester).lastWake, 'key on');
      c.dispose();
    });

    testWidgets('wakes when the charge ends and when unplugged',
        (tester) async {
      final b = FakeBackend(values: equalizing());
      final c = await pumpDash(tester, controllerFor(b));
      await tester.pump(const Duration(minutes: 25));
      expect(idleOf(tester).state, DimState.saver);
      // Charging: hero SOC, time to full and the charge bar, all inside
      // the screen as the block drifts.
      expect(find.byKey(const Key('dim.chargeBar')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('dim.left'))).data,
          'Equalizing');
      expect(tester.widget<Text>(find.byKey(const Key('dim.soc'))).data, '98');
      for (var i = 0; i < 6; i++) {
        for (final k in ['dim.soc', 'dim.left', 'dim.chargeBar', 'dim.clock']) {
          final r = tester.getRect(find.byKey(Key(k)));
          expect(const Rect.fromLTWH(0, 0, 1280, 720).intersect(r), r,
              reason: '$k at step $i');
        }
        await tester.pump(kShiftEvery);
      }
      expect(idleOf(tester).state, DimState.saver);
      b.put({Keys.chargerCharging: false, Keys.chargerSocPct: 100});
      await tick(tester);
      expect(idleOf(tester).lastWake, 'charge ended');
      await tester.pump(const Duration(minutes: 6));
      expect(idleOf(tester).state, DimState.dim);
      b.put({Keys.chargerAcPresent: false});
      await tick(tester);
      expect(idleOf(tester).state, DimState.awake);
      expect(idleOf(tester).lastWake, 'unplugged');
      c.dispose();
    });

    testWidgets('a known fault still active does not keep waking it',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.faultCodes: [41]
      });
      final c = await pumpDash(tester, controllerFor(b));
      b.put({
        Keys.faultCodes: [41]
      });
      await tester.pump(const Duration(minutes: 6));
      expect(idleOf(tester).state, DimState.dim);
      c.dispose();
    });
  });

  testWidgets('backlight: lowered on dim, restored on wake and stop',
      (tester) async {
    final b = FakeBackend(values: parked());
    final bus = BusModel(b.bus);
    final screen = FakeScreen();
    final settings = DashSettings.memory();
    final idle = IdleDim(settings: settings, screen: screen)
      ..attach(bus)
      ..start();
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    expect(idle.state, DimState.dim);
    expect(screen.calls, ['dim 0.2']);
    // With the backlight down the overlay dims less.
    expect(idle.overlayOpacity, kOverlayWithBacklight);
    await tester.pump(kSaverAfterDim);
    expect(idle.state, DimState.saver);
    expect(screen.calls, ['dim 0.2'], reason: 'once per dim');
    expect(idle.touch(), isTrue);
    expect(screen.calls, ['dim 0.2', 'restore']);
    expect(idle.touch(), isFalse, reason: 'awake: the touch goes through');
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    idle.stop();
    expect(screen.calls, ['dim 0.2', 'restore', 'dim 0.2', 'restore']);
    idle.dispose();
    bus.dispose();
  });

  group('pixel shift', () {
    test('stays within a few whole pixels and keeps moving', () {
      final seen = <Offset>{};
      for (var i = 0; i < 2000; i++) {
        final o = pixelShift(i);
        expect(o.dx.abs(), lessThanOrEqualTo(kPixelShiftMax));
        expect(o.dy.abs(), lessThanOrEqualTo(kPixelShiftMax));
        expect(o.dx, o.dx.roundToDouble());
        expect(o.dy, o.dy.roundToDouble());
        seen.add(o);
      }
      expect(seen.length, greaterThan(20));
      expect(pixelShift(1), isNot(pixelShift(0)));
    });

    test('the saver block stays whole on the 1280x720 screen', () {
      const screen = Size(1280, 720);
      final xs = <double>{}, ys = <double>{};
      for (var i = 0; i < 5000; i++) {
        final r = saverRect(i, screen);
        expect(r.width, closeTo(kSaverBlock.width, 1e-6));
        expect(r.height, closeTo(kSaverBlock.height, 1e-6));
        expect(r.left, greaterThanOrEqualTo(kSaverMargin - 1e-9));
        expect(r.top, greaterThanOrEqualTo(kSaverMargin - 1e-9));
        expect(r.right, lessThanOrEqualTo(screen.width - kSaverMargin + 1e-9));
        expect(
            r.bottom, lessThanOrEqualTo(screen.height - kSaverMargin + 1e-9));
        xs.add(r.left.roundToDouble());
        ys.add(r.top.roundToDouble());
      }
      // It really wanders (most of the free room), not a fixed spot.
      expect(
          xs.reduce((a, b) => a > b ? a : b) -
              xs.reduce((a, b) => a < b ? a : b),
          greaterThan(500));
      expect(
          ys.reduce((a, b) => a > b ? a : b) -
              ys.reduce((a, b) => a < b ? a : b),
          greaterThan(250));
    });

    testWidgets('the shell shifts while dimmed, not while awake',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      Offset shift() {
        final t = tester.widget<Transform>(find
            .descendant(
                of: find.byType(DimLayer), matching: find.byType(Transform))
            .first);
        return Offset(
            t.transform.getTranslation().x, t.transform.getTranslation().y);
      }

      expect(shift(), Offset.zero);
      await tester.pump(const Duration(minutes: 5, seconds: 1));
      final first = shift();
      expect(first, pixelShift(0));
      await tester.pump(kShiftEvery);
      expect(shift(), pixelShift(1));
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      expect(shift(), Offset.zero);
      c.dispose();
    });
  });

  group('settings', () {
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
    });

    test('defaults: on, 5 min, 20 %', () async {
      final s = await DashSettings.load(SharedPreferencesAsync(),
          defaultColor: const Color(0xFFFFFFFF));
      expect(s.dimWhenIdle, isTrue);
      expect(s.dimDelayMinutes, 5);
      expect(s.dimLevel, .2);
    });

    test('persist in settings.v1', () async {
      final prefs = SharedPreferencesAsync();
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      s
        ..dimWhenIdle = false
        ..dimDelayMinutes = 20
        ..dimLevel = .35;
      await Future<void>.delayed(Duration.zero);
      final again =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(again.dimWhenIdle, isFalse);
      expect(again.dimDelayMinutes, 20);
      expect(again.dimLevel, .35);
      // Out-of-range values are clamped.
      again.dimLevel = 3;
      expect(again.dimLevel, .5);
    });

    testWidgets('Settings › Display: switch, delay and level', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'display'));
      final sw = find.byKey(const Key('settings.dim'));
      await tester.scrollUntilVisible(sw, 200,
          scrollable: find.byType(Scrollable).last);
      await tester.pump();
      await tester.tap(find.text('10 min'));
      await tester.pump();
      expect(c.settings.dimDelayMinutes, 10);
      await tester.tap(find.text('35%'));
      await tester.pump();
      expect(c.settings.dimLevel, .35);
      await tester.tap(sw);
      await tester.pump();
      expect(c.settings.dimWhenIdle, isFalse);
      expect(find.byKey(const Key('settings.dimDelay')), findsNothing);
      c.dispose();
    });
  });
}
