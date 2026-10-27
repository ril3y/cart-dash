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
      expect(w, on ? inInclusiveRange(920, 1000) : inInclusiveRange(590, 630),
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
      'the cluster: speed and MPH, no SOC or range (the battery is in the '
      'top bar); gear and the red parking brake in the status bar, in both '
      'layouts', (tester) async {
    final b = FakeBackend(values: {
      ...parked(),
      Keys.ctrlInputsVerified: ['park_brake'],
      Keys.parkBrake: true,
    });
    final c = await pumpDash(
        tester, controllerFor(b, app: 'builtin.trip', trip: sampleTrip()));
    expect(clusterText(tester, 'cluster.speed'), '0');
    for (final k in ['cluster.soc', 'cluster.range', 'cluster.charging']) {
      expect(find.byKey(Key(k)), findsNothing, reason: k);
    }
    expect(
        find.descendant(
            of: find.byType(FocusCluster),
            matching: find.byWidgetPredicate(
                (w) => w is ValueText && (w.unit == '%' || w.unit == 'mi'))),
        findsNothing,
        reason: 'no SOC or range in the cluster');
    // The SOC beside the status-bar battery instead, while focused only.
    expect(clusterValue(tester, 'status.soc'), '96');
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
    expect(find.byKey(const Key('cluster.soc')), findsNothing);
    expect(clusterValue(tester, 'status.soc'), '98');
    expect(
        tester
            .widget<BatteryGlyph>(find.byKey(const Key('status.battery')))
            .charging,
        isTrue);
    c.goHome();
    await tick(tester);
    expect(find.byKey(const Key('status.soc')), findsNothing);
    expect(clusterValue(tester, 'stage.soc'), '98');
    c.dispose();
  });

  testWidgets(
      'the cluster speed: one fixed size and place for 0, 25 and 100 '
      '(tabular, never fitted)', (tester) async {
    final b = FakeBackend(values: {...parked(), Keys.speedMph: 0.0});
    final c = await pumpDash(tester, controllerFor(b, app: 'builtin.trip'));
    final speed = find.byKey(const Key('cluster.speed'));
    expect(
        find.descendant(
            of: find.byType(FocusCluster), matching: find.byType(FittedBox)),
        findsNothing);
    final rects = <String, Rect>{};
    for (final mph in [0.0, 25.0, 100.0]) {
      b.put({Keys.speedMph: mph});
      // Let the eased number land.
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final t = tester.widget<Text>(speed);
      expect(t.data, mph.round().toString());
      expect(t.style!.fontSize, FocusCluster.speedSize);
      expect(
          t.style!.fontFeatures, contains(const FontFeature.tabularFigures()));
      rects[t.data!] = tester.getRect(speed);
    }
    final zero = rects['0']!, moving = rects['25']!, hundred = rects['100']!;
    for (final r in [moving, hundred]) {
      expect(r.top, zero.top);
      expect(r.height, zero.height);
      expect(r.center.dx, closeTo(zero.center.dx, .5));
    }
    // "100" still fits inside the column.
    final cluster = tester.getRect(find.byType(FocusCluster));
    final painter = TextPainter(
        text: TextSpan(text: '100', style: tester.widget<Text>(speed).style),
        textDirection: TextDirection.ltr)
      ..layout();
    expect(painter.width, lessThan(cluster.width - 24));
    expect(FocusCluster.width, inInclusiveRange(200, 205),
        reason: 'about 15 % wider than 176');
    c.dispose();
  });

  testWidgets('the cluster: a clear R in reverse, a red P on the park brake',
      (tester) async {
    final b = FakeBackend(values: {...parked(), Keys.gear: 'F'});
    final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
    final reverse = find.byKey(const Key('cluster.reverse'));
    final park = find.byKey(const Key('cluster.park'));
    final speedAt = tester.getRect(find.byKey(const Key('cluster.speed')));
    expect(reverse, findsNothing);
    expect(park, findsNothing);
    b.put({Keys.gear: 'R'});
    await tick(tester);
    expect(reverse, findsOneWidget);
    expect(
        find.descendant(of: reverse, matching: find.text('R')), findsOneWidget);
    expect(find.bySemanticsLabel('Reverse'), findsOneWidget);
    expect(tester.getRect(find.byKey(const Key('cluster.speed'))), speedAt,
        reason: 'the state slot is reserved: the speed does not move');
    b.put({Keys.gear: 'R'}, stale: {Keys.gear});
    await tick(tester);
    expect(reverse, findsNothing, reason: 'stale');
    // The park brake: only verified, on and fresh (as the telltale).
    b.put({Keys.gear: 'N', Keys.parkBrake: true});
    await tick(tester);
    expect(park, findsNothing, reason: 'not verified');
    b.put({
      Keys.ctrlInputsVerified: ['park_brake']
    });
    await tick(tester);
    expect(park, findsOneWidget);
    final p = tester
        .widget<Text>(find.descendant(of: park, matching: find.text('P')));
    expect(p.style!.color, CartPalette.day.fault);
    // Reverse wins.
    b.put({Keys.gear: 'R'});
    await tick(tester);
    expect(reverse, findsOneWidget);
    expect(park, findsNothing);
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
        expect(speed.style!.fontSize, greaterThanOrEqualTo(80), reason: id);
        // Visible: not scaled down, and on screen.
        final r = tester.getRect(find.byKey(const Key('cluster.speed')));
        expect(r.height, greaterThanOrEqualTo(80), reason: id);
        expect(const Rect.fromLTWH(0, 0, 1280, 720).contains(r.center), isTrue,
            reason: id);
        // "Limited to / 25 mph": the number and its unit stay together.
        expect(clusterText(tester, 'cluster.limit'), 'Limited to 25\u00A0mph');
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
