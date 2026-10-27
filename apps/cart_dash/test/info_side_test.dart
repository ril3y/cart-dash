// The driver-info side (2026-10-26): the stage, the cluster and the gear
// and telltales on the left or the right (Settings › Display, default from
// the cart profile), and the status bar's every item going somewhere.
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/settings_app.dart';
import 'package:cart_dash/src/control/control_center.dart';
import 'package:cart_dash/src/cart_profile.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/car_stage.dart';
import 'package:cart_dash/src/shell/focus_cluster.dart';
import 'package:cart_dash/src/shell/rail.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

DashSettings sided(InfoSide side,
        {ThemeChoice theme = ThemeChoice.day,
        List<String> topBar = kTopBarDefault}) =>
    DashSettings.memory(theme: theme, infoSide: side, topBar: topBar);

Rect rect(WidgetTester tester, Finder f) => tester.getRect(f);

void main() {
  group('the setting', () {
    test(
        "the cart profile's layout.infoSide: right for this cart; unknown "
        'or missing is left', () {
      expect(loadProfile().infoSide, InfoSide.right);
      final j = jsonDecode(loadProfileJson()) as Map<String, dynamic>;
      CartProfile with_(Object? layout) =>
          CartProfile.fromJson({...j, 'layout': layout});
      expect(with_(null).infoSide, InfoSide.left);
      expect(with_({'infoSide': 'top'}).infoSide, InfoSide.left);
      expect(with_({'infoSide': 'LEFT'}).infoSide, InfoSide.left);
      expect(with_({}).infoSide, InfoSide.left);
      expect(CartProfile.fromJson({...j}..remove('layout')).infoSide,
          InfoSide.left);
    });

    test("the profile's side until the owner picks one; the pick persists",
        () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      Future<DashSettings> load(InfoSide profile) => DashSettings.load(prefs,
          defaultColor: const Color(0xFFFFFFFF), defaultInfoSide: profile);
      final s = await load(InfoSide.right);
      expect(s.infoSide, InfoSide.right, reason: 'the profile default');
      expect((await load(InfoSide.left)).infoSide, InfoSide.left,
          reason: 'nothing saved: follows the profile');
      s.infoSide = InfoSide.left;
      await Future<void>.delayed(Duration.zero);
      expect(await prefs.getString(DashSettings.key),
          contains('"infoSide":"left"'));
      expect((await load(InfoSide.right)).infoSide, InfoSide.left,
          reason: "the owner's pick wins over the profile");
      // An unreadable saved side falls back to left.
      await prefs.setString(DashSettings.key, '{"infoSide":"diagonal"}');
      expect((await load(InfoSide.right)).infoSide, InfoSide.left);
    });
  });

  group('layout', () {
    for (final side in InfoSide.values) {
      testWidgets('Home on the ${side.name}: stage, pane and rail',
          (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: cruising()),
                settings: sided(side)));
        final stage = rect(tester, find.byType(CarStage));
        final pane = rect(tester, find.byKey(const Key('shell.pane')));
        final rail = rect(tester, find.byType(Rail));
        expect(stage.width, CarStage.width);
        expect(rail.right, 1280, reason: 'the rail stays at the far right');
        expect(rail.width, Rail.width);
        switch (side) {
          case InfoSide.left:
            expect(stage.left, 0);
            expect(pane.left, stage.right);
            expect(pane.right, rail.left);
          case InfoSide.right:
            expect(pane.left, 0);
            expect(stage.left, pane.right);
            expect(stage.right, rail.left);
        }
        // The kW column on the arch's outer side, inside the stage, and
        // the number inside its column.
        final arch = rect(tester, find.byKey(const Key('stage.arch')));
        final kw = rect(tester, find.byKey(const Key('stage.kw')));
        expect(stage.contains(kw.topLeft) && stage.contains(kw.bottomRight),
            isTrue);
        switch (side) {
          case InfoSide.left:
            expect(kw.right, lessThanOrEqualTo(arch.left));
            expect(arch.left - stage.left, CarStage.powerColumn);
          case InfoSide.right:
            expect(kw.left, greaterThanOrEqualTo(arch.right));
            expect(stage.right - arch.right, CarStage.powerColumn);
        }
        // The speed, SOC and limit inside the arch.
        for (final k in ['stage.speed', 'stage.soc', 'stage.limit']) {
          final r = rect(tester, find.byKey(Key(k)));
          expect(r.left, greaterThanOrEqualTo(arch.left), reason: k);
          expect(r.right, lessThanOrEqualTo(arch.right), reason: k);
        }
        // Control Center keeps clear of the info (and, on the right, the
        // rail beside it): its region is the pane's.
        final cc = tester.widget<ControlCenterHost>(
            find.byType(ControlCenterHost));
        final region = controlCenterRegion(const Size(1280, 664),
            infoWidth: cc.infoWidth, infoOnRight: cc.infoOnRight);
        expect(region.left, pane.left);
        expect(region.right, side == InfoSide.left ? 1280 : pane.right);
        // The cart is never mirrored.
        for (final t in tester.widgetList<Transform>(find.ancestor(
            of: find.byKey(const Key('stage.art')),
            matching: find.byType(Transform)))) {
          expect(t.transform.storage[0], greaterThan(0));
        }
        // The gear (and telltales) on the info side; the wordmark over
        // the stage on the right, centred on the left.
        final gear = rect(tester, find.byKey(const Key('status.gear')));
        switch (side) {
          case InfoSide.left:
            expect(gear.center.dx, lessThan(100));
          case InfoSide.right:
            expect(gear.center.dx, greaterThan(rail.left));
        }
        c.dispose();
      });

      testWidgets('a focused app on the ${side.name}: pane, cluster, rail',
          (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: cruising()),
                app: 'builtin.trip', settings: sided(side)));
        final cluster = rect(tester, find.byType(FocusCluster));
        final pane = rect(tester, find.byKey(const Key('shell.pane')));
        final rail = rect(tester, find.byType(Rail));
        expect(cluster.width, FocusCluster.width);
        expect(rail.right, 1280);
        switch (side) {
          case InfoSide.left:
            expect(cluster.left, 0);
            expect(pane.left, cluster.right);
            expect(pane.right, rail.left);
          case InfoSide.right:
            expect(pane.left, 0);
            expect(cluster.left, pane.right);
            expect(cluster.right, rail.left);
        }
        // The hairline faces the pane.
        final border = (tester
                .widget<Container>(find.descendant(
                    of: find.byType(FocusCluster),
                    matching: find.byKey(const Key('cluster'))))
                .decoration! as BoxDecoration)
            .border! as Border;
        switch (side) {
          case InfoSide.left:
            expect(border.right.style, BorderStyle.solid);
            expect(border.left, BorderSide.none);
          case InfoSide.right:
            expect(border.left.style, BorderStyle.solid);
            expect(border.right, BorderSide.none);
        }
        c.dispose();
      });

      testWidgets(
          'the switch slides in from the ${side.name} edge; reduced motion '
          'at once', (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: parked()),
                settings: sided(side)));
        c.open('builtin.trip');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        final mid = rect(tester, find.byType(FocusCluster));
        await tick(tester);
        final end = rect(tester, find.byType(FocusCluster));
        switch (side) {
          case InfoSide.left:
            expect(mid.left, lessThan(end.left));
          case InfoSide.right:
            expect(mid.left, greaterThan(end.left));
        }
        c.goHome();
        await tick(tester);
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
        await tester.pump();
        c.open('builtin.trip');
        await tester.pump();
        expect(rect(tester, find.byType(FocusCluster)), end);
        c.dispose();
      });

      for (final night in [false, true]) {
        testWidgets(
            'every app on the ${side.name}, parked and moving, '
            '${night ? 'night' : 'day'}: no overflow; while moving the '
            'speed is on screen and >= 80 px', (tester) async {
          final b = FakeBackend(
              values: parked(lights: night), health: sampleHealth());
          final c = await pumpDash(
              tester,
              controllerFor(b,
                  settings: sided(side, theme: ThemeChoice.auto, topBar: [
                    'pack.voltage',
                    'ctrl.igbt_temp_c',
                    'ctrl.supply_voltage'
                  ])));
          for (final moving in [false, true]) {
            b.put(moving ? cruising(lights: night) : parked(lights: night));
            for (final a in c.registry.enabled) {
              c.open(a.id);
              await tick(tester);
              expect(tester.takeException(), isNull, reason: a.id);
              if (!moving) continue;
              final speed = find
                  .byKey(Key(c.focusLayout ? 'cluster.speed' : 'stage.speed'));
              final t = tester.widget<Text>(speed);
              expect(t.data, '25', reason: a.id);
              expect(t.style!.fontSize, greaterThanOrEqualTo(80), reason: a.id);
              final r = rect(tester, speed);
              expect(r.height, greaterThanOrEqualTo(80), reason: a.id);
              expect(r.left, greaterThanOrEqualTo(0), reason: a.id);
              expect(r.right, lessThanOrEqualTo(1280), reason: a.id);
            }
          }
          c.dispose();
        });
      }
    }

    testWidgets('changing the side moves the stage at once, keeping the pane',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings',
              page: 'display',
              settings: sided(InfoSide.left)));
      // Display keeps the stage, so the choice shows live.
      expect(rect(tester, find.byType(CarStage)).left, 0);
      final picker = find.byKey(const Key('settings.infoSide'));
      await tester
          .tap(find.descendant(of: picker, matching: find.text('Right')));
      await tick(tester);
      expect(c.settings.infoSide, InfoSide.right);
      expect(rect(tester, find.byType(CarStage)).right, 1280 - Rail.width);
      expect(c.settingsPage, 'display', reason: 'still on Display');
      expect(tester.widget<InfoSidePreview>(find.byType(InfoSidePreview)).side,
          InfoSide.right);
      expect(tester.takeException(), isNull);
      c.dispose();
    });
  });

  group('themes', () {
    testWidgets(
        'Display opens on the theme, both looks per theme, day and night '
        'beside it; then the side', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings', page: 'display'));
      double top(String k) => rect(tester, find.byKey(Key(k))).top;
      final theme = top('settings.themePack.classic');
      expect(theme, lessThan(top('settings.theme')));
      expect(top('settings.theme'), lessThan(top('settings.infoSide')));
      expect(top('settings.infoSide'), lessThan(top('settings.cartName')));
      // The cards and the day / night control are in view on arrival.
      expect(rect(tester, find.byKey(const Key('settings.theme'))).bottom,
          lessThan(720));
      expect(find.text(kDisplayTitle), findsOneWidget);
      c.dispose();
    });

    testWidgets('the Settings row reads theme · day/night', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: 'builtin.settings',
              settings: DashSettings.memory(theme: ThemeChoice.auto)));
      String value() => tester
          .widget<Text>(find.byKey(const Key('settings.page.display.value')))
          .data!;
      expect(value(), 'Classic · Auto');
      expect(find.text(kDisplayTitle), findsOneWidget);
      c.settings.themePack = ThemePack.island;
      c.settings.theme = ThemeChoice.night;
      await tick(tester);
      expect(value(), 'Island · Night');
      c.dispose();
    });
  });

  group('status bar', () {
    // Everything the bar can show at once: telltales, three figures, the
    // dev marker, a fault, both link icons down, a playing phone (Media's
    // glyph), Bluetooth, the battery and the clock.
    Map<String, Object?> busy() => {
          ...parked(lights: true),
          Keys.ctrlInputsVerified: ['park_brake', 'brake_pedal'],
          Keys.parkBrake: true,
          Keys.brakePedal: true,
          Keys.faultCodes: [17],
          Keys.chargerLink: 'connecting',
          Keys.ctrlLink: 'lost',
        };

    for (final side in InfoSide.values) {
      testWidgets(
          'every visible item goes somewhere, with a 48 px target '
          '(${side.name})', (tester) async {
        const start = 'builtin.apps';
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: busy()),
                app: start,
                // Two figures: with every telltale lit a third drops (whole).
                settings: sided(side, topBar: ['pack.voltage', 'trip.drive'])));
        final barBox = rect(tester, find.byType(StatusBar));
        final barEl = tester.element(find.byType(StatusBar));
        bool visible(Element e) {
          final ro = e.renderObject;
          if (ro is! RenderBox || !ro.hasSize || ro.size.isEmpty) return false;
          final r = ro.localToGlobal(Offset.zero) & ro.size;
          return barBox.contains(r.center);
        }

        final taps = find.descendant(
            of: find.byType(StatusBar),
            matching: find.byWidgetPredicate(
                (w) => w is GestureDetector && w.onTap != null));
        final tapEls = taps.evaluate().toSet();
        // The guard: every leaf (icon, text, painted glyph) on screen in
        // the bar sits inside a tap target.
        final leaves = find.descendant(
            of: find.byType(StatusBar),
            matching: find.byWidgetPredicate(
                (w) => w is Icon || w is RichText || w is CustomPaint));
        var checked = 0;
        for (final leaf in leaves.evaluate().where(visible)) {
          var tappable = false;
          leaf.visitAncestorElements((a) {
            if (tapEls.contains(a)) tappable = true;
            return !tappable && a != barEl;
          });
          expect(tappable, isTrue,
              reason: 'no destination: ${leaf.widget.toStringShort()} '
                  '${leaf.widget.key ?? ''}');
          checked++;
        }
        expect(checked, greaterThan(12), reason: 'the busy bar was walked');

        // Each target: >= 48 px, and a tap leaves the start page.
        final keys = [
          for (final e in tapEls.where(visible))
            if (e.widget.key == null)
              // StatusTap's detector: the key is on the StatusTap.
              (e.findAncestorWidgetOfExactType<StatusTap>()?.key ??
                  e.widget.key)
            else
              e.widget.key
        ];
        final where = <String, String>{};
        for (final key in keys) {
          expect(key, isNotNull);
          c.open(start);
          await tick(tester);
          final f = find.byKey(key!);
          expect(f, findsOneWidget, reason: '$key');
          final size = tester.getSize(f);
          expect(size.width, greaterThanOrEqualTo(48), reason: '$key');
          expect(size.height, greaterThanOrEqualTo(48), reason: '$key');
          await tester.tap(f);
          await tick(tester);
          final page = c.currentApp == kSettingsAppId ? c.settingsPage : null;
          final to = '${c.currentApp}'
              '${page == null ? '' : ' › $page'}'
              '${c.section == null ? '' : ' › ${c.section}'}';
          expect(to, isNot(start), reason: '$key went nowhere');
          where['${(key as ValueKey).value}'] = to;
        }
        // The destinations the owner was promised.
        expect(where, containsPair('status.gear.tap', 'builtin.controller'));
        expect(
            where, containsPair('status.park_brake.tap', 'builtin.controller'));
        expect(where, containsPair('status.brake.tap', 'builtin.controller'));
        expect(
            where, containsPair('status.headlights.tap', 'builtin.lighting'));
        // The figures that fit beside everything else lit (at least one;
        // the rest drop whole).
        expect(
            where.keys.where((k) => k.startsWith('status.stat.')), isNotEmpty);
        if (where.containsKey('status.stat.pack.voltage.tap')) {
          expect(where['status.stat.pack.voltage.tap'], 'builtin.battery');
        }
        if (where.containsKey('status.stat.trip.drive.tap')) {
          expect(where['status.stat.trip.drive.tap'], 'builtin.trip');
        }
        // Owner: "battery would go to charger".
        expect(where, containsPair('status.battery.tap', 'builtin.charging'));
        expect(
            where,
            containsPair(
                'status.charger.tap', 'builtin.charging › connection'));
        expect(where,
            containsPair('status.controller.tap', 'builtin.controller › info'));
        expect(
            where, containsPair('status.alert', 'builtin.settings › faults'));
        expect(
            where,
            containsPair(
                'status.bluetooth.tap', 'builtin.settings › bluetooth'));
        expect(
            where, containsPair('status.clock.tap', 'builtin.settings › time'));
        expect(where,
            containsPair('status.wordmark.tap', 'builtin.settings › display'));
        // The dev marker (SIM): after the figures, so it is the first to
        // drop when the bar is full.
        if (side == InfoSide.left) {
          expect(where['status.source.tap'], 'builtin.settings › sources');
        }
        expect(
            where, containsPair('status.app.builtin.media', 'builtin.media'));
        c.dispose();
      });
    }

    testWidgets(
        'a link into a section lands there, even with the app already open',
        (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(
              FakeBackend(values: {...parked(), Keys.ctrlLink: 'lost'}),
              app: 'builtin.controller'));
      SegmentedButton<Object?> tabs() =>
          tester.widget(find.byKey(const Key('controller.tabs')));
      expect(tabs().selected.single.toString(), 'ControllerTab.live');
      await tester.tap(find.byKey(const Key('status.controller.tap')));
      await tick(tester);
      expect(tabs().selected.single.toString(), 'ControllerTab.info');
      c.dispose();
    });

    testWidgets('the battery opens Charging while plugged in', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: equalizing()),
              app: 'builtin.apps'));
      await tester.tap(find.byKey(const Key('status.battery.tap')));
      await tick(tester);
      expect(c.currentApp, kChargingAppId);
      c.dispose();
    });
  });
}
