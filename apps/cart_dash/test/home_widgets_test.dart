import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/trip/trip_meter.dart';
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
}
