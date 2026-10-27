// The focus layout (2026-10-26): an app that wants focus opens full width,
// the car stage giving way to the driving HUD over the pane.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/shell/car_stage.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/shell/rail.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// Bus batches land, eased numbers and the layout switch settle.
Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

String hudText(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

String valueOf(WidgetTester tester, String key) =>
    tester.widget<ValueText>(find.byKey(Key(key))).value ?? '—';

const focused = {
  'builtin.media',
  'builtin.map',
  'builtin.charging',
  'builtin.battery',
  'builtin.trip',
  'builtin.controller',
  'builtin.settings',
  'builtin.tides',
  'builtin.weather',
  'builtin.sound',
  'builtin.messages',
};

void main() {
  test('the data-rich apps declare focus; Home, Lighting and Apps do not', () {
    final r = AppRegistry.memory(builtInApps());
    for (final a in r.all) {
      expect(r.wantsFocus(a.id), focused.contains(a.id), reason: a.id);
    }
  });

  test('the owner flips focus per app; only the difference persists', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    final r = await AppRegistry.load(prefs, builtInApps());
    r.setFocus('builtin.trip', false);
    r.setFocus('builtin.lighting', true);
    r.setFocus('builtin.home', true); // Home never focuses: ignored
    await Future<void>.delayed(Duration.zero);
    expect(await prefs.getString(AppRegistry.key), contains('"focus":false'));
    final r2 = await AppRegistry.load(prefs, builtInApps());
    expect(r2.wantsFocus('builtin.trip'), isFalse);
    expect(r2.wantsFocus('builtin.lighting'), isTrue);
    expect(r2.wantsFocus('builtin.home'), isFalse);
    expect(r2.wantsFocus('builtin.charging'), isTrue, reason: 'default');
    // Back to the default: nothing stored for it.
    r2.setFocus('builtin.trip', true);
    await Future<void>.delayed(Duration.zero);
    final raw = await prefs.getString(AppRegistry.key);
    expect(RegExp('"focus"').allMatches(raw!), hasLength(1),
        reason: 'only Lighting differs');
  });

  testWidgets(
      'focus on: the HUD, no stage, the pane ~1136 px wide (Charging: full '
      'screen, ~1232 px, no bars); '
      'focus off: the stage and the ~608 px pane', (tester) async {
    final c =
        await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
    for (final a in c.registry.enabled) {
      c.open(a.id);
      await tick(tester);
      final on = focused.contains(a.id);
      // Charging is full screen while stopped: no HUD, stage or bars.
      final full = c.fullScreenApp;
      expect(
          find.byType(DrivingHud), on && !full ? findsOneWidget : findsNothing,
          reason: a.id);
      expect(find.byType(CarStage), on ? findsNothing : findsOneWidget,
          reason: a.id);
      expect(find.byType(StatusBar), full ? findsNothing : findsOneWidget,
          reason: a.id);
      expect(find.byType(Rail), full ? findsNothing : findsOneWidget,
          reason: a.id);
      final w = tester.getSize(find.byKey(ValueKey('pane.${a.id}'))).width;
      expect(
          w,
          full
              ? inInclusiveRange(1220, 1240)
              : on
                  ? inInclusiveRange(1100, 1140)
                  : inInclusiveRange(590, 630),
          reason: a.id);
    }
    // Home is never focused, and the stage comes back.
    c.goHome();
    await tick(tester);
    expect(find.byType(CarStage), findsOneWidget);
    expect(find.byType(DrivingHud), findsNothing);
    c.dispose();
  });

  testWidgets('Apps > Edit flips an app to beside the cart and back',
      (tester) async {
    final c = await pumpDash(tester,
        controllerFor(FakeBackend(values: parked()), app: 'builtin.apps'));
    await tester.tap(find.byKey(const Key('apps.edit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('apps.builtin.trip.focus')));
    await tester.pump();
    expect(c.registry.wantsFocus('builtin.trip'), isFalse);
    c.open('builtin.trip');
    await tick(tester);
    expect(find.byType(CarStage), findsOneWidget);
    expect(find.byType(DrivingHud), findsNothing);
    c.dispose();
  });

  testWidgets('Settings > Display keeps the stage (its swatches recolour it)',
      (tester) async {
    final c = await pumpDash(
        tester,
        controllerFor(FakeBackend(values: parked()),
            app: 'builtin.settings', page: 'display'));
    expect(find.byType(CarStage), findsOneWidget);
    c.openSettings();
    await tick(tester);
    expect(find.byType(DrivingHud), findsOneWidget);
    c.dispose();
  });

  testWidgets(
      'the HUD: speed and MPH, no SOC or range (the battery is in the '
      'top bar); gear and the red parking brake in the status bar, in both '
      'layouts', (tester) async {
    final b = FakeBackend(values: {
      ...parked(),
      Keys.ctrlInputsVerified: ['park_brake'],
      Keys.parkBrake: true,
    });
    final c = await pumpDash(
        tester, controllerFor(b, app: 'builtin.trip', trip: sampleTrip()));
    expect(hudText(tester, 'hud.speed'), '0');
    for (final k in ['hud.soc', 'hud.range', 'hud.charging']) {
      expect(find.byKey(Key(k)), findsNothing, reason: k);
    }
    expect(
        find.descendant(
            of: find.byType(DrivingHud),
            matching: find.byWidgetPredicate(
                (w) => w is ValueText && (w.unit == '%' || w.unit == 'mi'))),
        findsNothing,
        reason: 'no SOC or range in the HUD');
    // The SOC beside the status-bar battery instead, while focused only.
    expect(valueOf(tester, 'status.soc'), '96');
    for (final app in ['builtin.trip', kHomeAppId]) {
      c.open(app);
      await tick(tester);
      expect(
          tester
              .widget<Text>(find.descendant(
                  of: find.byKey(const Key('status.gear')),
                  matching: find.byType(Text)))
              .data,
          'N',
          reason: app);
      final brake = tester
          .widget<ParkingBrakeIcon>(find.byKey(const Key('status.park_brake')));
      expect(brake.color, CartPalette.day.fault, reason: app);
      expect(tester.getSize(find.byKey(const Key('status.gear'))).height,
          greaterThanOrEqualTo(44),
          reason: 'large and glanceable');
    }
    // Off, or not verified: no telltale.
    b.put({Keys.parkBrake: false});
    await tick(tester);
    expect(find.byKey(const Key('status.park_brake')), findsNothing);
    c.dispose();
  });

  testWidgets(
      'charging, focused: the SOC beside the status-bar battery (the '
      "charger's, with its bolt); on Home only the arch has it",
      (tester) async {
    final b = FakeBackend(values: equalizing());
    final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
    expect(find.byKey(const Key('hud.soc')), findsNothing);
    expect(valueOf(tester, 'status.soc'), '98');
    expect(
        tester
            .widget<BatteryGlyph>(find.byKey(const Key('status.battery')))
            .charging,
        isTrue);
    c.goHome();
    await tick(tester);
    expect(find.byKey(const Key('status.soc')), findsNothing);
    expect(valueOf(tester, 'stage.soc'), '98');
    c.dispose();
  });

  // The HUD's speed size, R badge and limit: driving_hud_test.dart.

  for (final night in [false, true]) {
    testWidgets(
        'moving: speed big in the HUD on every focused app, the limit '
        'under it, all text >= 24 px (${night ? 'night' : 'day'})',
        (tester) async {
      final b = FakeBackend(values: cruising(lights: night));
      final c = await pumpDash(tester, controllerFor(b));
      for (final id in focused) {
        c.open(id);
        await tick(tester);
        final speed = tester.widget<Text>(find.byKey(const Key('hud.speed')));
        expect(speed.data, '25', reason: id);
        expect(speed.style!.fontSize, greaterThanOrEqualTo(64), reason: id);
        // Visible: not scaled down, and on screen.
        final r = tester.getRect(find.byKey(const Key('hud.speed')));
        expect(r.height, greaterThanOrEqualTo(64), reason: id);
        expect(const Rect.fromLTWH(0, 0, 1280, 720).contains(r.center), isTrue,
            reason: id);
        // One short line; the number and its unit stay together.
        expect(hudText(tester, 'hud.limit'), 'Limit 25\u00A0mph');
        for (final e in find
            .descendant(
                of: find.byType(DrivingHud), matching: find.byType(RichText))
            .evaluate()) {
          final rt = e.widget as RichText;
          rt.text.visitChildren((span) {
            final size = span.style?.fontSize ?? rt.text.style?.fontSize;
            if (span is TextSpan && (span.text?.trim().isNotEmpty ?? false)) {
              expect(size, greaterThanOrEqualTo(24),
                  reason: '$id: "${span.text}"');
            }
            return true;
          });
        }
      }
      c.dispose();
    });
  }

  testWidgets(
      'back to Home the stage eases in; reduced motion switches at once '
      '(the HUD itself never animates: driving_hud_test.dart)', (tester) async {
    final c = await pumpDash(tester,
        controllerFor(FakeBackend(values: parked()), app: 'builtin.trip'));
    double stageOpacity() => tester
        .widget<Opacity>(find
            .ancestor(of: find.byType(CarStage), matching: find.byType(Opacity))
            .first)
        .opacity;
    c.goHome();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(stageOpacity(), inExclusiveRange(0, 1));
    await tick(tester);
    expect(stageOpacity(), 1);
    c.open('builtin.trip');
    await tick(tester);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    c.goHome();
    await tester.pump();
    expect(stageOpacity(), 1);
    c.dispose();
  });

  // No overflow anywhere at the new width, on every focused app and its
  // sub views, parked and charging, day and night.
  for (final night in [false, true]) {
    testWidgets('no overflow at full width (${night ? 'night' : 'day'})',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: equalizing(lights: night)),
              trip: sampleTrip(), sessionLog: sampleTripLog()));
      Future<void> check(String what) async {
        await tick(tester);
        expect(tester.takeException(), isNull, reason: what);
      }

      for (final id in focused) {
        c.open(id);
        await check(id);
      }
      c.open('builtin.trip');
      await tester.pump();
      for (final v in ['history', 'trends', 'now']) {
        await tester.tap(find.byKey(Key('trips.view.$v')));
        await check('trips $v');
      }
      c.open(kChargingAppId);
      await tester.pump();
      await tester.tap(find.byKey(const Key('charging.view.history')));
      await check('charging history');
      for (final page in ['faults', 'time', 'home', 'charger', 'trips']) {
        c.openSettings(page);
        await check('settings $page');
      }
      c.dispose();
    });
  }
}
