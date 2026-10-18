import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/trip/trip_meter.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

/// Shows built-in widget [id] at [size] in a test app's pane, inside the
/// full dash (so it has the bus, the controller and the theme).
Future<DashController> pumpSpec(WidgetTester tester, String id, WidgetSize size,
    {Map<String, Object?>? values,
    TripMeter? trip,
    bool history = true,
    Set<String> stale = const {},
    bool night = false}) async {
  final spec =
      builtInApps().expand((a) => a.widgets).firstWhere((w) => w.id == id);
  final host = AppEntry(
    id: 'test.host',
    label: 'Host',
    icon: Icons.crop_square,
    pane: (context) => Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: const Key('board'),
        child: SizedBox(
          width: size == WidgetSize.wide ? 512 : 248,
          height: 180,
          child: CartTile(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: spec.builder(context, size),
          ),
        ),
      ),
    ),
  );
  final b = FakeBackend(
      values: values ?? parked(lights: night),
      stale: stale,
      health: history ? sampleHealth() : null,
      history: history ? sampleHistory() : null);
  final c = await pumpDash(
      tester,
      controllerFor(b,
          app: 'test.host',
          trip: trip,
          theme: night ? ThemeChoice.auto : ThemeChoice.day,
          registry: AppRegistry.memory([...builtInApps(), host])));
  await tester.pump(); // battery health future
  return c;
}

void main() {
  test('built-in widgets: unique ids, defaults supported, Lighting has none',
      () {
    final apps = builtInApps();
    final all = apps.expand((a) => a.widgets).toList();
    expect(all.map((w) => w.id).toSet().length, all.length);
    for (final w in all) {
      expect(w.sizes, contains(w.defaultSize), reason: w.id);
    }
    expect(apps.firstWhere((a) => a.id == 'builtin.lighting').widgets, isEmpty);
    expect(defaultHomeLayout().map((p) => p.widgetId), [
      'builtin.media.nowplaying',
      'builtin.map.mini',
      'builtin.charging.status',
      'builtin.battery.health',
      'builtin.trip.summary',
    ]);
  });

  group('battery', () {
    testWidgets('small: grade and charges, no pack figures', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.battery.health', WidgetSize.small);
      expect(text(tester, 'widget.battery.grade'), 'C');
      expect(text(tester, 'widget.battery.label'), 'Needs attention');
      expect(text(tester, 'widget.battery.charges'),
          '${sampleHealth().totalCharges} charges');
      expect(find.byKey(const Key('widget.battery.pack')), findsNothing);
      c.dispose();
    });

    testWidgets('wide: pack volts and amps, watering', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.battery.health', WidgetSize.wide);
      expect(text(tester, 'widget.battery.pack'), '50.4 V · 0.0 A');
      expect(text(tester, 'widget.battery.water'), sampleHealth().wateringLine);
      c.dispose();
    });

    testWidgets('no history: dashes, not numbers', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.battery.health', WidgetSize.small,
          history: false);
      expect(text(tester, 'widget.battery.grade'), '—');
      expect(text(tester, 'widget.battery.label'), 'No charge history');
      expect(find.byKey(const Key('widget.battery.charges')), findsNothing);
      c.dispose();
    });
  });

  group('charging', () {
    testWidgets('unplugged: state and when the last charge ended',
        (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.charging.status', WidgetSize.small,
          trip: sampleTrip());
      expect(text(tester, 'widget.charging.state'), 'Not plugged in');
      expect(text(tester, 'widget.charging.last'), 'Last charge Oct 16');
      c.dispose();
    });

    testWidgets('unplugged with no trip history: no date line', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.charging.status', WidgetSize.small);
      expect(find.byKey(const Key('widget.charging.last')), findsNothing);
      c.dispose();
    });

    testWidgets('fresh meter (no charge seen): no date line', (tester) async {
      final fresh = TripMeter(sampleTrip().config, startedAt: kNow);
      final c = await pumpSpec(
          tester, 'builtin.charging.status', WidgetSize.small,
          trip: fresh);
      expect(find.byKey(const Key('widget.charging.last')), findsNothing);
      c.dispose();
    });

    testWidgets('charging, wide: stage, amps, volts, Ah, temp', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.charging.status', WidgetSize.wide,
          values: equalizing());
      expect(text(tester, 'widget.charging.state'), 'Equalize stage');
      expect(text(tester, 'widget.charging.amps'), '2.8 A');
      expect(text(tester, 'widget.charging.volts'), '62.4 V');
      expect(text(tester, 'widget.charging.ah'), '141.6 Ah this charge');
      expect(text(tester, 'widget.charging.temp'), '— °C battery');
      // Time to full is on the arch, never here.
      expect(find.textContaining('Full in'), findsOneWidget);
      c.dispose();
    });
  });

  group('trip', () {
    testWidgets('small: miles and Wh/mi', (tester) async {
      final c = await pumpSpec(tester, 'builtin.trip.summary', WidgetSize.small,
          trip: sampleTrip());
      expect(text(tester, 'widget.trip.miles'), '3.4 mi');
      expect(text(tester, 'widget.trip.whmi'), '139 Wh/mi');
      expect(find.byKey(const Key('widget.trip.bar')), findsNothing);
      c.dispose();
    });

    testWidgets('wide: regen share and the bar', (tester) async {
      final c = await pumpSpec(tester, 'builtin.trip.summary', WidgetSize.wide,
          trip: sampleTrip());
      expect(text(tester, 'widget.trip.regen'), 'Regen 15 %');
      expect(find.byKey(const Key('widget.trip.bar')), findsOneWidget);
      c.dispose();
    });

    testWidgets('wide, regen unknown: an empty track, no draw fill',
        (tester) async {
      final c = await pumpSpec(tester, 'builtin.trip.summary', WidgetSize.wide);
      expect(text(tester, 'widget.trip.regen'), 'Regen —');
      expect(find.byKey(const Key('widget.trip.bar.empty')), findsOneWidget);
      final fills = find.descendant(
          of: find.byKey(const Key('widget.trip.bar')),
          matching: find.byWidgetPredicate(
              (w) => w is ColoredBox && w.color == CartPalette.day.text));
      expect(fills, findsNothing);
      c.dispose();
    });

    testWidgets('a new drive: dashes', (tester) async {
      final c = await pumpSpec(tester, 'builtin.trip.summary', WidgetSize.wide);
      expect(text(tester, 'widget.trip.miles'), '0.0 mi');
      expect(text(tester, 'widget.trip.whmi'), '— Wh/mi');
      expect(text(tester, 'widget.trip.regen'), 'Regen —');
      c.dispose();
    });
  });

  group('media', () {
    testWidgets('small: title and play/pause only', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.media.nowplaying', WidgetSize.small);
      expect(text(tester, 'media.small.title'), 'Back Nine Sunset');
      expect(find.byKey(const Key('media.small.play')), findsOneWidget);
      expect(find.byKey(const Key('media.small.prev')), findsNothing);
      expect(find.byKey(const Key('media.small.next')), findsNothing);
      final playing = c.media.state.value.playing;
      await tester.tap(find.byKey(const Key('media.small.play')));
      await tester.pump();
      expect(c.media.state.value.playing, !playing);
      c.dispose();
    });

    testWidgets('wide: the now-playing card', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.media.nowplaying', WidgetSize.wide);
      expect(find.byKey(const Key('media.tile.title')), findsOneWidget);
      c.dispose();
    });
  });

  group('map', () {
    testWidgets('live mini map with a fix', (tester) async {
      final c = await pumpSpec(tester, 'builtin.map.mini', WidgetSize.small);
      expect(find.byKey(const Key('map.tile.view')), findsOneWidget);
      expect(text(tester, 'map.tile.label'), 'Map');
      c.dispose();
    });

    testWidgets('no fix says so', (tester) async {
      final c = await pumpSpec(tester, 'builtin.map.mini', WidgetSize.small,
          values: {...parked(), ...gpsAt(4, fix: false)});
      expect(text(tester, 'map.tile.label'), 'Map · No GPS');
      c.dispose();
    });
  });

  group('stale values are dimmed', () {
    Color? colorOf(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(Key(key))).style!.color;

    testWidgets('battery pack line', (tester) async {
      var c = await pumpSpec(tester, 'builtin.battery.health', WidgetSize.wide);
      expect(colorOf(tester, 'widget.battery.pack'),
          isNot(CartPalette.day.textFaint));
      c.dispose();
      c = await pumpSpec(tester, 'builtin.battery.health', WidgetSize.wide,
          stale: {Keys.packVoltage});
      expect(colorOf(tester, 'widget.battery.pack'), CartPalette.day.textFaint);
      c.dispose();
    });

    testWidgets('charging amps line', (tester) async {
      var c = await pumpSpec(tester, 'builtin.charging.status', WidgetSize.wide,
          values: equalizing());
      expect(colorOf(tester, 'widget.charging.amps'),
          isNot(CartPalette.day.textFaint));
      c.dispose();
      c = await pumpSpec(tester, 'builtin.charging.status', WidgetSize.wide,
          values: equalizing(), stale: {Keys.chargerAmps});
      expect(
          colorOf(tester, 'widget.charging.amps'), CartPalette.day.textFaint);
      expect(colorOf(tester, 'widget.charging.volts'),
          isNot(CartPalette.day.textFaint));
      c.dispose();
    });
  });

  group('edit mode', () {
    Future<DashController> home(WidgetTester tester,
            {List<AppEntry> extra = const []}) =>
        pumpDash(
            tester,
            controllerFor(FakeBackend(values: parked()),
                registry: AppRegistry.memory([...builtInApps(), ...extra])));

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    List<String> placed(DashController c) =>
        [for (final w in c.homeLayout.visible) w.spec.id];

    testWidgets('long-press enters edit mode; taps no longer open apps',
        (tester) async {
      final c = await home(tester);
      await tester
          .longPress(find.byKey(const Key('home.builtin.trip.summary')));
      await tester.pump();
      expect(c.editingHome, isTrue);
      expect(find.byKey(const Key('home.done')), findsOneWidget);
      expect(find.byKey(const Key('home.add')), findsOneWidget);
      await tester.tap(find.byKey(const Key('home.builtin.trip.summary')));
      await tester.pump();
      expect(c.currentApp, 'builtin.home');
      await tap(tester, 'home.done');
      expect(c.editingHome, isFalse);
      expect(find.byKey(const Key('home.add')), findsNothing);
      c.dispose();
    });

    testWidgets('remove and resize', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      await tap(tester, 'home.edit.remove.builtin.battery.health');
      expect(placed(c), isNot(contains('builtin.battery.health')));
      await tap(tester, 'home.edit.size.builtin.trip.summary');
      expect(c.homeLayout.visible.last.size, WidgetSize.wide);
      expect(find.byKey(const Key('widget.trip.bar')), findsOneWidget);
      c.dispose();
    });

    testWidgets('drag to reorder (press and hold, then move)', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      final from =
          tester.getCenter(find.byKey(const Key('home.builtin.trip.summary')));
      final to =
          tester.getCenter(find.byKey(const Key('home.builtin.map.mini')));
      final g = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveTo(to);
      await tester.pump();
      await g.up();
      await tester.pump();
      expect(placed(c).indexOf('builtin.trip.summary'), 1);
      c.dispose();
    });

    testWidgets('Add widget: the picker lists what is not on Home',
        (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      c.homeLayout.remove('builtin.battery.health');
      await tester.pump();
      await tap(tester, 'home.add');
      expect(find.byKey(const Key('picker.builtin.battery.health')),
          findsOneWidget);
      expect(
          find.byKey(const Key('picker.builtin.trip.summary')), findsNothing);
      await tap(tester, 'picker.builtin.battery.health');
      expect(placed(c).last, 'builtin.battery.health');
      // Back on Home, still editing.
      expect(find.byKey(const Key('home.done')), findsOneWidget);
      c.dispose();
    });

    testWidgets("a new app's widget is marked New, once", (tester) async {
      final extra = AppEntry(
        id: 'test.garage',
        label: 'Garage',
        icon: Icons.garage_outlined,
        pane: (_) => const SizedBox(),
        widgets: [
          WidgetSpec(
              id: 'test.garage.door',
              title: 'Door',
              builder: (_, __) => const Text('Closed')),
        ],
      );
      final registry = AppRegistry.memory([...builtInApps(), extra]);
      // Home was set up before Garage existed: only the built-ins are seen.
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              registry: registry,
              homeLayout:
                  HomeLayout.memory(registry, defaultHomeLayout(), seen: {
                for (final a in builtInApps())
                  for (final w in a.widgets) w.id
              })));
      c.editHome();
      await tester.pump();
      await tap(tester, 'home.add');
      expect(
          find.byKey(const Key('picker.test.garage.door.new')), findsOneWidget);
      expect(find.byKey(const Key('picker.test.garage.door')), findsOneWidget);
      await tap(tester, 'pane.back');
      await tap(tester, 'home.add');
      expect(
          find.byKey(const Key('picker.test.garage.door.new')), findsNothing);
      c.dispose();
    });

    testWidgets('picker with nothing left says so', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      for (final w in c.homeLayout.available) {
        c.homeLayout.add(w.spec.id);
      }
      await tester.pump();
      await tap(tester, 'home.add');
      expect(find.byKey(const Key('picker.empty')), findsOneWidget);
      c.dispose();
    });

    testWidgets('an empty Home shows Add widget (not editing)', (tester) async {
      final c = await home(tester);
      for (final w in [...c.homeLayout.visible]) {
        c.homeLayout.remove(w.spec.id);
      }
      await tester.pump();
      expect(c.editingHome, isFalse);
      expect(find.byKey(const Key('home.add')), findsOneWidget);
      c.dispose();
    });

    testWidgets('removing the last page clamps the page and the dots',
        (tester) async {
      final more = [
        for (var i = 0; i < 4; i++)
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
      final c = await home(tester, extra: more);
      for (var i = 0; i < 4; i++) {
        c.homeLayout.add('test.extra$i.w');
      }
      c.editHome();
      await tester.pump();
      expect(find.byType(PageDots), findsOneWidget);
      await tester.fling(find.byType(PageView), const Offset(-400, 0), 2000);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      for (var i = 0; i < 4; i++) {
        c.homeLayout.remove('test.extra$i.w');
      }
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('home.builtin.media.nowplaying')),
          findsOneWidget);
      c.dispose();
    });

    List<AppEntry> extras() => [
          for (var i = 0; i < 4; i++)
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

    testWidgets(
        'a widget added from the picker is shown: Home jumps to its page',
        (tester) async {
      final c = await home(tester, extra: extras());
      c.editHome();
      await tester.pump();
      expect(find.byType(PageDots), findsNothing); // the default fills page 1
      await tap(tester, 'home.add');
      await tap(tester, 'picker.test.extra0.w');
      final dots = tester.widget<PageDots>(find.byType(PageDots));
      expect(dots.count, 2);
      expect(dots.index, 1);
      expect(find.byKey(const Key('home.test.extra0.w')), findsOneWidget);
      c.dispose();
    });

    testWidgets('backing out of the picker shows page 1', (tester) async {
      final c = await home(tester, extra: extras());
      c.homeLayout.add('test.extra0.w');
      c.editHome();
      await tester.pump();
      await tester.fling(find.byType(PageView), const Offset(-400, 0), 2000);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tap(tester, 'home.add');
      await tap(tester, 'pane.back');
      expect(tester.widget<PageDots>(find.byType(PageDots)).index, 0);
      c.dispose();
    });

    testWidgets('Home on the rail while editing ends edit mode',
        (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      await tap(tester, 'rail.builtin.home');
      expect(c.editingHome, isFalse);
      expect(find.byKey(const Key('home.done')), findsNothing);
      c.dispose();
    });

    testWidgets('Home on the rail while the picker is open closes it',
        (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      await tap(tester, 'home.add');
      const offered = Key('picker.builtin.controller.power');
      expect(find.byKey(offered), findsOneWidget);
      await tap(tester, 'rail.builtin.home');
      expect(c.editingHome, isFalse);
      expect(find.byKey(offered), findsNothing);
      expect(find.byKey(const Key('home.done')), findsNothing);
      expect(
          find.byKey(const Key('home.builtin.trip.summary')), findsOneWidget);
      c.dispose();
    });

    testWidgets('removing every widget, then re-adding: page index stays 0',
        (tester) async {
      final c = await home(tester, extra: extras());
      c.editHome();
      await tester.pump();
      for (final w in [...c.homeLayout.visible]) {
        c.homeLayout.remove(w.spec.id);
      }
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('home.done')), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        c.homeLayout.add('test.extra$i.w');
      }
      for (final w in [...c.homeLayout.available]) {
        c.homeLayout.add(w.spec.id);
      }
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(tester.widget<PageDots>(find.byType(PageDots)).index, 0);
      c.dispose();
    });

    testWidgets('the page index resets after the picker closes',
        (tester) async {
      final c = await home(tester, extra: extras());
      for (var i = 0; i < 4; i++) {
        c.homeLayout.add('test.extra$i.w');
      }
      c.editHome();
      await tester.pump();
      await tester.fling(find.byType(PageView), const Offset(-400, 0), 2000);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(tester.widget<PageDots>(find.byType(PageDots)).index, 1);
      c.homeLayout.remove('builtin.battery.health');
      await tester.pump();
      await tap(tester, 'home.add');
      await tap(tester, 'pane.back');
      expect(tester.widget<PageDots>(find.byType(PageDots)).index, 0);
      c.dispose();
    });

    testWidgets('editing keeps working while moving', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      c.editHome();
      await tester.pump();
      b.put(cruising());
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.editingHome, isTrue);
      await tap(tester, 'home.edit.remove.builtin.map.mini');
      expect(placed(c), isNot(contains('builtin.map.mini')));
      c.dispose();
    });

    testWidgets('leaving Home ends edit mode', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      await tap(tester, 'rail.builtin.media');
      expect(c.editingHome, isFalse);
      await tap(tester, 'rail.builtin.home');
      expect(find.byKey(const Key('home.done')), findsNothing);
      c.dispose();
    });

    testWidgets('Settings row says "1 widget" for one', (tester) async {
      final c = await home(tester);
      for (final w in [...c.homeLayout.visible].skip(1)) {
        c.homeLayout.remove(w.spec.id);
      }
      c.openSettings();
      await tester.pump();
      expect(find.text('1 widget'), findsOneWidget);
      c.dispose();
    });

    testWidgets('Settings › Home › Edit widgets opens Home in edit mode',
        (tester) async {
      final c = await home(tester);
      c.openSettings();
      await tester.pump();
      expect(find.byKey(const Key('settings.page.home')), findsOneWidget);
      await tap(tester, 'settings.page.home');
      await tap(tester, 'settings.home.edit');
      expect(c.currentApp, 'builtin.home');
      expect(c.editingHome, isTrue);
      c.dispose();
    });
  });
}
