// The focus layout (2026-10-26): an app that wants focus opens full width,
// the car stage giving way to the compact cluster.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/shell/car_stage.dart';
import 'package:cart_dash/src/shell/focus_cluster.dart';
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

String clusterText(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

String clusterValue(WidgetTester tester, String key) =>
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
      'focus on: the cluster, no stage, the pane ~1000 px wide; '
      'focus off: the stage and the ~608 px pane', (tester) async {
    final c =
        await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
    for (final a in c.registry.enabled) {
      c.open(a.id);
      await tick(tester);
      final on = focused.contains(a.id);
      expect(find.byType(FocusCluster), on ? findsOneWidget : findsNothing,
          reason: a.id);
      expect(find.byType(CarStage), on ? findsNothing : findsOneWidget,
          reason: a.id);
      final w = tester.getSize(find.byKey(ValueKey('pane.${a.id}'))).width;
      expect(w, on ? inInclusiveRange(940, 1000) : inInclusiveRange(590, 630),
          reason: a.id);
    }
    // Home is never focused, and the stage comes back.
    c.goHome();
    await tick(tester);
    expect(find.byType(CarStage), findsOneWidget);
    expect(find.byType(FocusCluster), findsNothing);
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
    expect(find.byType(FocusCluster), findsNothing);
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
    expect(find.byType(FocusCluster), findsOneWidget);
    c.dispose();
  });

  testWidgets(
      'the cluster: speed, SOC, range; gear and the red parking brake in '
      'the status bar, in both layouts', (tester) async {
    final b = FakeBackend(values: {
      ...parked(),
      Keys.ctrlInputsVerified: ['park_brake'],
      Keys.parkBrake: true,
    });
    final c = await pumpDash(
        tester, controllerFor(b, app: 'builtin.trip', trip: sampleTrip()));
    expect(clusterText(tester, 'cluster.speed'), '0');
    expect(clusterValue(tester, 'cluster.soc'), '96');
    expect(find.byKey(const Key('cluster.range')), findsOneWidget);
    expect(find.byKey(const Key('cluster.charging')), findsNothing);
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
      'charging: the bolt and a green SOC (blue post-charge); no range while '
      'plugged in', (tester) async {
    final b = FakeBackend(values: equalizing());
    final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
    expect(find.byKey(const Key('cluster.charging')), findsOneWidget);
    expect(clusterValue(tester, 'cluster.soc'), '98');
    Color? socColor() =>
        tester.widget<ValueText>(find.byKey(const Key('cluster.soc'))).color;
    // Post-charge (equalize) is blue, as on the stage.
    expect(socColor(), CartPalette.day.accent);
    expect(find.byKey(const Key('cluster.range')), findsNothing);
    b.put({Keys.chargerStage: 'bulk'});
    await tick(tester);
    expect(socColor(), CartPalette.day.charge);
    c.dispose();
  });

  for (final night in [false, true]) {
    testWidgets(
        'moving: speed big in the cluster on every focused app, the limit '
        'under it, all text >= 24 px (${night ? 'night' : 'day'})',
        (tester) async {
      final b = FakeBackend(values: cruising(lights: night));
      final c = await pumpDash(tester, controllerFor(b));
      for (final id in focused) {
        c.open(id);
        await tick(tester);
        final speed =
            tester.widget<Text>(find.byKey(const Key('cluster.speed')));
        expect(speed.data, '25', reason: id);
        expect(speed.style!.fontSize, greaterThanOrEqualTo(100), reason: id);
        // Visible: not scaled down, and on screen.
        expect(tester.getSize(find.byKey(const Key('cluster.speed'))).height,
            greaterThan(90),
            reason: id);
        expect(clusterText(tester, 'cluster.limit'), 'Limited to 25 mph');
        for (final e in find
            .descendant(
                of: find.byType(FocusCluster), matching: find.byType(RichText))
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

  testWidgets('the layout switch eases in; reduced motion switches at once',
      (tester) async {
    final c =
        await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
    double clusterOpacity() => tester
        .widget<Opacity>(find
            .ancestor(
                of: find.byType(FocusCluster), matching: find.byType(Opacity))
            .first)
        .opacity;
    c.open('builtin.trip');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(clusterOpacity(), inExclusiveRange(0, 1));
    await tick(tester);
    expect(clusterOpacity(), 1);
    c.goHome();
    await tick(tester);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    c.open('builtin.trip');
    await tester.pump();
    expect(clusterOpacity(), 1);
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
