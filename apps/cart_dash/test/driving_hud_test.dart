// The driving HUD (2026-10-26): a small floating card over every focused
// app, in the info side's top corner, replacing the focus cluster column;
// apps keep their controls clear of its rect (HudInsets).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/control/control_center.dart';
import 'package:cart_dash/src/dash_controller.dart' show AppHost;
import 'package:cart_dash/src/head_unit/audio/sim_audio.dart';
import 'package:cart_dash/src/head_unit/audio/sound_sync.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/shell/rail.dart';
import 'package:cart_dash/src/shell/status_bar.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

DashSettings sided(InfoSide side, {bool night = false}) => DashSettings.memory(
    theme: night ? ThemeChoice.night : ThemeChoice.day, infoSide: side);

const focused = [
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
];

/// The HUD's reserved rect on screen.
Rect hudRect(WidgetTester tester) => tester.getRect(find.byType(DrivingHud));

/// Something a finger can act on: a tap, a long press or a drag.
bool tappable(Widget w) => switch (w) {
      final GestureDetector g => g.onTap != null ||
          g.onTapDown != null ||
          g.onTapUp != null ||
          g.onLongPress != null ||
          g.onDoubleTap != null ||
          g.onHorizontalDragStart != null ||
          g.onHorizontalDragUpdate != null ||
          g.onVerticalDragUpdate != null ||
          g.onPanStart != null ||
          g.onPanUpdate != null,
      final InkResponse i => i.onTap != null || i.onLongPress != null,
      Slider() || Switch() || Checkbox() || Radio<Object?>() => true,
      _ => false,
    };

/// Every on-screen tappable in the pane whose rect meets the HUD's. A
/// surface that holds the whole HUD (the map, a scroll view's body) is not
/// a control under it: what it shows is the app's to place.
List<String> underHud(WidgetTester tester,
    [bool Function(Widget w) what = tappable]) {
  final hud = hudRect(tester);
  final pane = tester.getRect(find.byKey(const Key('shell.pane')));
  final out = <String>[];
  for (final e in find
      .descendant(
          of: find.byKey(const Key('shell.pane')),
          matching: find.byWidgetPredicate(what))
      .evaluate()) {
    final box = e.renderObject;
    if (box is! RenderBox || !box.hasSize || !box.attached) continue;
    // Words: where the glyphs are, not the (often stretched) box.
    var local = Offset.zero & box.size;
    if (box is RenderParagraph) {
      final boxes = box.getBoxesForSelection(TextSelection(
          baseOffset: 0, extentOffset: box.text.toPlainText().length));
      if (boxes.isEmpty) continue;
      local =
          boxes.map((b) => b.toRect()).reduce((a, b) => a.expandToInclude(b));
    }
    final r = MatrixUtils.transformRect(box.getTransformTo(null), local);
    if (r.isEmpty || !r.overlaps(pane)) continue;
    if (!r.overlaps(hud)) continue;
    if (r.contains(hud.topLeft) &&
        r.contains(hud.bottomRight - const Offset(1, 1))) {
      continue;
    }
    out.add('${e.widget.runtimeType} ${e.widget.key ?? ''} at $r '
        '(${e.debugGetDiagnosticChain().take(6).map((x) => x.widget.runtimeType).join(' < ')})');
  }
  return out;
}

/// Words on screen: a figure or a label.
bool words(Widget w) => w is RichText && w.text.toPlainText().trim().isNotEmpty;

void main() {
  group('position and contents', () {
    for (final side in InfoSide.values) {
      testWidgets(
          'on the ${side.name}: just under the top bar in the '
          '${side.name} corner, over a full-width pane', (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: parked()),
                app: 'builtin.trip', settings: sided(side)));
        final hud = hudRect(tester);
        final pane = tester.getRect(find.byKey(const Key('shell.pane')));
        final rail = tester.getRect(find.byType(Rail));
        expect(hud.size, const Size(DrivingHud.width, DrivingHud.height));
        expect(hud.top, StatusBar.height + DrivingHud.top);
        // Inside the focused app's card, not straddling its corner.
        final card = tester.getRect(find.byKey(const Key('shell.paneCard')));
        expect(card.contains(hud.topLeft) && card.contains(hud.bottomRight),
            isTrue);
        expect(pane.left, 0, reason: 'no cluster column');
        expect(pane.right, rail.left);
        expect(pane.width, 1280 - Rail.width);
        switch (side) {
          case InfoSide.left:
            expect(hud.left, DrivingHud.margin);
          case InfoSide.right:
            expect(hud.right, rail.left - DrivingHud.margin);
        }
        // The card itself: the base height while nothing limits.
        expect(tester.getSize(find.byKey(const Key('hud'))),
            const Size(DrivingHud.width, DrivingHud.baseHeight));
        // The HUD's rect, as the pane's apps see it.
        final area = HudInsets.of(
            tester.element(find.byKey(const ValueKey('pane.builtin.trip'))));
        expect(area.active, isTrue);
        final paneBox =
            tester.getRect(find.byKey(const ValueKey('pane.builtin.trip')));
        expect(area.rect!.shift(paneBox.topLeft), hud);
        c.goHome();
        await tick(tester);
        expect(find.byType(DrivingHud), findsNothing, reason: 'Home: stage');
        c.dispose();
      });
    }

    testWidgets(
        'the speed: one fixed size and place for 0, 25 and 100 (tabular, '
        'never fitted, >= 64 px), and it fits', (tester) async {
      final b = FakeBackend(values: {...parked(), Keys.speedMph: 0.0});
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.trip'));
      final speed = find.byKey(const Key('hud.speed'));
      expect(
          find.descendant(
              of: find.byType(DrivingHud), matching: find.byType(FittedBox)),
          findsNothing);
      final rects = <String, Rect>{};
      for (final mph in [0.0, 25.0, 100.0]) {
        b.put({Keys.speedMph: mph});
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final t = tester.widget<Text>(speed);
        expect(t.data, mph.round().toString());
        expect(t.style!.fontSize, DrivingHud.speedSize);
        expect(DrivingHud.speedSize, greaterThanOrEqualTo(64));
        expect(t.style!.fontFeatures,
            contains(const FontFeature.tabularFigures()));
        rects[t.data!] = tester.getRect(speed);
        // "100" fits between the turn-signal slots.
        final painter = TextPainter(
            text: TextSpan(text: t.data, style: t.style),
            textDirection: TextDirection.ltr)
          ..layout();
        expect(painter.width, lessThanOrEqualTo(tester.getSize(speed).width));
      }
      final zero = rects['0']!;
      for (final r in [rects['25']!, rects['100']!]) {
        expect(r, zero);
      }
      expect(tester.takeException(), isNull);
      c.dispose();
    });

    testWidgets(
        'an R badge in reverse only (fresh); never a P or the SOC, '
        'which are in the top bar', (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.gear: 'F',
        Keys.ctrlInputsVerified: ['park_brake'],
        Keys.parkBrake: true,
      });
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.map'));
      final reverse = find.byKey(const Key('hud.reverse'));
      final speedAt = tester.getRect(find.byKey(const Key('hud.speed')));
      Iterable<String> texts() => find
          .descendant(of: find.byType(DrivingHud), matching: find.byType(Text))
          .evaluate()
          .map((e) => (e.widget as Text).data ?? '');
      expect(reverse, findsNothing);
      // The park brake is on, verified and fresh: the top bar has it.
      expect(find.byKey(const Key('status.park_brake')), findsOneWidget);
      expect(texts(), isNot(contains('P')));
      expect(texts().where((s) => s.contains('%')), isEmpty);
      expect(
          find.descendant(
              of: find.byType(DrivingHud),
              matching: find.byWidgetPredicate((w) =>
                  w is ValueText ||
                  w is ParkingBrakeIcon ||
                  w is BatteryGlyph)),
          findsNothing);
      b.put({Keys.gear: 'R'});
      await tick(tester);
      expect(reverse, findsOneWidget);
      expect(find.descendant(of: reverse, matching: find.text('R')),
          findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Reverse')), findsOneWidget);
      expect(tester.getRect(find.byKey(const Key('hud.speed'))), speedAt,
          reason: 'the gear slot is reserved: the speed does not move');
      b.put({Keys.gear: 'R'}, stale: {Keys.gear});
      await tick(tester);
      expect(reverse, findsNothing, reason: 'stale');
      c.dispose();
    });

    testWidgets(
        'the limit: one short line only while limiting, inside the '
        'reserved rect', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: 'builtin.trip'));
      final limit = find.byKey(const Key('hud.limit'));
      expect(limit, findsNothing);
      final speedAt = tester.getRect(find.byKey(const Key('hud.speed')));
      for (final (reason, text, warn) in [
        ('Speed cap 25 mph', 'Limit 25 mph', false),
        ('Battery sag', 'Low voltage', true),
        ('Voltage sag', 'Voltage sag', false),
        ('Thermal', 'Running hot', true),
      ]) {
        b.put({Keys.ctrlLimitReason: reason});
        await tick(tester);
        final t = tester.widget<Text>(limit);
        expect(t.data, text);
        expect(t.maxLines, 1);
        expect(t.style!.color,
            warn ? CartPalette.day.warn : CartPalette.day.textDim);
        final painter = TextPainter(
            text: TextSpan(text: t.data, style: t.style),
            textDirection: TextDirection.ltr)
          ..layout();
        expect(painter.width, lessThanOrEqualTo(tester.getSize(limit).width),
            reason: '$text fits on one line');
        expect(tester.getSize(find.byKey(const Key('hud'))).height,
            DrivingHud.height);
        expect(hudRect(tester).contains(tester.getRect(limit).center), isTrue);
        expect(tester.getRect(find.byKey(const Key('hud.speed'))), speedAt);
      }
      b.put({Keys.ctrlLimitReason: ''});
      await tick(tester);
      expect(limit, findsNothing);
      c.dispose();
    });

    testWidgets('the slots are reserved and take content', (tester) async {
      final c = controllerFor(FakeBackend(values: parked()));
      await tester.pumpWidget(BusScope(
        model: c.bus,
        child: CartTheme(
          palette: CartPalette.day,
          child: MaterialApp(
            home: Center(
              child: SizedBox(
                width: DrivingHud.width,
                height: DrivingHud.height,
                child: DrivingHud(slots: {
                  HudSlot.turnLeft: (_) => const Text('<', key: Key('tl')),
                  HudSlot.turnRight: (_) => const Text('>', key: Key('tr')),
                  HudSlot.lights: (_) => const Text('D', key: Key('li')),
                }),
              ),
            ),
          ),
        ),
      ));
      final speed = tester.getRect(find.byKey(const Key('hud.speed')));
      final unit = tester.getRect(find.byKey(const Key('hud.unit')));
      expect(tester.getRect(find.byKey(const Key('tl'))).right,
          lessThanOrEqualTo(speed.left));
      expect(tester.getRect(find.byKey(const Key('tr'))).left,
          greaterThanOrEqualTo(speed.right));
      expect(tester.getRect(find.byKey(const Key('li'))).right,
          lessThanOrEqualTo(unit.left));
      for (final s in HudSlot.values) {
        expect(find.byKey(Key('hud.slot.${s.name}')), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      c.dispose();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('it never animates; reduced motion changes nothing',
        (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      for (final reduced in [false, true]) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reduced);
        c.open('builtin.trip');
        await tester.pump();
        expect(find.byType(DrivingHud), findsOneWidget,
            reason: 'there on the first frame');
        final at = hudRect(tester);
        // Nothing between the HUD and the shell's stack fades or slides it.
        final wrappers = <Type>[];
        tester.element(find.byType(DrivingHud)).visitAncestorElements((e) {
          if (e.widget is Stack) return false;
          wrappers.add(e.widget.runtimeType);
          return true;
        });
        expect(
            wrappers,
            everyElement(isNot(anyOf(Opacity, FadeTransition, SlideTransition,
                FractionalTranslation, AnimatedOpacity))));
        await tester.pump(const Duration(milliseconds: 60));
        expect(hudRect(tester), at, reason: 'still mid-way through a switch');
        await tick(tester);
        expect(hudRect(tester), at);
        c.goHome();
        await tick(tester);
      }
      c.dispose();
    });
  });

  group('safe area', () {
    for (final side in InfoSide.values) {
      for (final night in [false, true]) {
        testWidgets(
            'every focused app and its views on the ${side.name} '
            '(${night ? 'night' : 'day'}), parked and moving: no control '
            'under the HUD, no overflow, the speed in view', (tester) async {
          final b = FakeBackend(
              values: parked(lights: night), health: sampleHealth());
          final settings = sided(side, night: night);
          final c = await pumpDash(
              tester,
              controllerFor(b,
                  settings: settings,
                  trip: sampleTrip(),
                  sessionLog: sampleTripLog(),
                  sound: SoundSync(SimHeadUnitAudio(), settings,
                      reapplyAfter: const [])));
          final problems = <String>[];
          Future<void> check(String what, {bool moving = false}) async {
            await tick(tester);
            final e = tester.takeException();
            if (e != null) problems.add('$what: $e');
            if (!c.focusLayout) return;
            // A full-screen app (Charging) has no HUD while stopped.
            if (c.fullScreenApp && !moving) {
              expect(find.byType(DrivingHud), findsNothing, reason: what);
              return;
            }
            expect(find.byType(DrivingHud), findsOneWidget, reason: what);
            for (final u in underHud(tester)) {
              problems.add('$what: $u');
            }
            // Nothing important under it either: no words.
            for (final u in underHud(tester, words)) {
              problems.add('$what (text): $u');
            }
            if (moving) {
              final speed = find.byKey(const Key('hud.speed'));
              expect(tester.widget<Text>(speed).data, '25', reason: what);
              final r = tester.getRect(speed);
              expect(r.height, greaterThanOrEqualTo(64), reason: what);
              // Nothing is hit before the HUD at the speed.
              final hit = HitTestResult();
              WidgetsBinding.instance
                  .hitTestInView(hit, r.center, tester.view.viewId);
              final first = hit.path.first.target;
              expect(
                  find
                      .descendant(
                          of: find.byType(DrivingHud),
                          matching: find.byWidgetPredicate((w) => true))
                      .evaluate()
                      .any((e) => identical(e.renderObject, first)),
                  isTrue,
                  reason: '$what: the HUD is on top ($first)');
            }
          }

          Future<void> tapIf(String key) async {
            final f = find.byKey(Key(key));
            if (f.evaluate().isEmpty) return;
            await tester.tap(f.first, warnIfMissed: false);
          }

          for (final moving in [false, true]) {
            b.put(moving ? cruising(lights: night) : parked(lights: night));
            final m = moving ? 'moving' : 'parked';
            for (final id in focused) {
              c.open(id);
              await check('$id $m', moving: moving);
            }
            c.open('builtin.trip');
            await tester.pump();
            for (final v in ['history', 'trends', 'now']) {
              await tapIf('trips.view.$v');
              await check('trips $v $m', moving: moving);
            }
            // A trip's detail, from History.
            c.open('builtin.trip', section: 'history');
            await tester.pump();
            await tapIf('trips.view.history');
            await tester.pump();
            await tapIf('trips.history.0');
            await check('trip detail $m', moving: moving);
            // The controller's tools, the offline maps, the tide stations.
            for (final tool in [
              'controller.changes.mapping',
              'controller.changes.recorder'
            ]) {
              c.open('builtin.controller', section: 'changes');
              await tester.pump();
              await tapIf(tool);
              await check('$tool $m', moving: moving);
            }
            c.open('builtin.map', section: 'offline');
            await tester.pump();
            await tapIf('map.offline');
            await check('map offline $m', moving: moving);
            c.open('builtin.tides', section: 'stations');
            await tester.pump();
            await tapIf('tides.station');
            await check('tides stations $m', moving: moving);
            c.open('builtin.charging');
            await tester.pump();
            await tapIf('charging.view.history');
            await check('charging history $m', moving: moving);
            c.open('builtin.charging', section: 'connection');
            await check('charging connection $m', moving: moving);
            for (final s in [
              'live',
              'changes',
              'power',
              'settings',
              'faults',
              'info'
            ]) {
              c.open('builtin.controller', section: s);
              await check('controller $s $m', moving: moving);
            }
            c.open('builtin.weather');
            await tester.pump();
            await tapIf('weather.settings');
            await check('weather settings $m', moving: moving);
            for (final page in [
              'faults',
              'bluetooth',
              'addphone',
              'chargerlink',
              'topbar',
              'time',
              'home',
              'media',
              'charger',
              'trips',
              'sources',
              'about',
              null,
            ]) {
              c.openSettings(page);
              await check('settings ${page ?? 'root'} $m', moving: moving);
            }
          }
          expect(problems, isEmpty, reason: problems.join('\n'));
          c.dispose();
        });
      }
    }
  });

  group('Control Center', () {
    for (final side in InfoSide.values) {
      testWidgets('over the HUD, across the screen (${side.name})',
          (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: cruising()),
                app: 'builtin.map', settings: sided(side)));
        // Pull the bar down.
        await tester.dragFrom(const Offset(640, 20), const Offset(0, 500));
        await tick(tester);
        final panel = tester.getRect(find.byKey(const Key('control.panel')));
        expect(panel.overlaps(hudRect(tester)), isTrue);
        expect(panel.width, 1280 - 2 * kPanelMargin);
        c.dispose();
      });
    }
  });

  test('power bar: draw fills right, regen left, as shares of the limits', () {
    expect(HudPowerBar.share(5, 10, 5), .5);
    expect(HudPowerBar.share(20, 10, 5), 1, reason: 'clamped');
    expect(HudPowerBar.share(-2.5, 10, 5), -.5);
    expect(HudPowerBar.share(-9, 10, 5), -1, reason: 'clamped');
    expect(HudPowerBar.share(0, 10, 5), 0);
    expect(HudPowerBar.share(3, 0, 5), 0, reason: 'no scale, no bar');
  });

  // The owner's rule (2026-12-15): a list that starts at the top of the
  // body runs under the HUD at full width, not in a strip beside it all
  // the way down.
  group('a list from the top runs under the HUD, full width', () {
    for (final side in InfoSide.values) {
      testWidgets('Charging › History (${side.name})', (tester) async {
        final c = await pumpDash(
            tester,
            controllerFor(FakeBackend(values: cruising()),
                app: 'builtin.charging',
                sessionLog: sampleChargeLog(),
                settings: sided(side)));
        await tester.tap(find.byKey(const Key('charging.view.history')));
        await tester.pump();
        await tester.pump();
        final hud = hudRect(tester);
        final list = tester.getRect(find.byKey(const Key('charging.history')));
        // The app's content bounds: what the pane gives the app.
        final content = tester.getRect(find.byType(AppHost));
        expect(list.top, greaterThanOrEqualTo(hud.bottom), reason: 'under it');
        expect(list.left, moreOrLessEquals(content.left),
            reason: 'full width: $list in $content');
        expect(list.right, moreOrLessEquals(content.right),
            reason: 'full width: $list in $content');
        c.dispose();
      });
    }
  });
}
