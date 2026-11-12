// Weather on screen: the pane's states, alert details and units, the
// banner/takeover rule with the real bus, the status-bar slot, and the
// Home widget at every span without overflow.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/weather_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/weather/weather_model.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'weather_helpers.dart';

DashSettings _eastern({ThemeChoice theme = ThemeChoice.day}) =>
    DashSettings.memory(theme: theme, timeZone: 'America/New_York');

Future<DashController> _dash(WidgetTester tester, WeatherService w,
    {Map<String, Object?>? values,
    String app = kWeatherAppId,
    AppRegistry? registry}) async {
  final c = controllerFor(FakeBackend(values: values ?? parked()),
      app: app,
      weather: w,
      registry: registry,
      clock: () => kWxNow,
      settings: _eastern());
  await pumpDash(tester, c);
  return c;
}

String _text(WidgetTester tester, String key) {
  final w = tester.widget(find.byKey(Key(key)));
  return switch (w) {
    Text(:final data?) => data,
    _ => throw StateError('$key is ${w.runtimeType}'),
  };
}

void main() {
  group('pane states', () {
    testWidgets('no service: says so', (tester) async {
      final c = await _dash(tester, WeatherService.none());
      expect(
          find.byKey(const Key('weather.empty.unavailable')), findsOneWidget);
      c.dispose();
    });

    testWidgets('no GPS fix yet: waiting for GPS', (tester) async {
      final w =
          fakeWeather(clock: () => kWxNow, primary: FakeWeatherProvider());
      final c = await _dash(tester, w, values: {
        ...parked(),
        ...gpsAt(0, fix: false),
      });
      expect(find.byKey(const Key('weather.empty.noFix')), findsOneWidget);
      expect(find.text('Waiting for GPS'), findsOneWidget);
      c.dispose();
    });

    testWidgets('the bus fix is used (rounded)', (tester) async {
      final w =
          fakeWeather(clock: () => kWxNow, primary: FakeWeatherProvider());
      final c = await _dash(tester, w);
      expect(w.fix, isNotNull);
      expect(w.fixLive, isTrue);
      expect(w.state, WeatherState.loading);
      c.dispose();
    });

    testWidgets('offline with no cache', (tester) async {
      final w = fakeWeather(
          clock: () => kWxNow,
          primary: FakeWeatherProvider(),
          online: () async => false);
      final c = await _dash(tester, w);
      await w.tick();
      await tester.pump();
      expect(find.byKey(const Key('weather.empty.offline')), findsOneWidget);
      c.dispose();
    });

    testWidgets('ready: now, 24 hours, 7 days, source', (tester) async {
      final w = await readyWeather();
      final c = await _dash(tester, w);
      expect(_text(tester, 'weather.temp'), '81°');
      expect(_text(tester, 'weather.condition'), 'Clear');
      expect(_text(tester, 'weather.feels'), 'Feels like 84°');
      expect(_text(tester, 'weather.gust'), '24 mph');
      expect(_text(tester, 'weather.rain'), '35%');
      expect(find.byKey(const Key('weather.hourly')), findsOneWidget);
      expect(
          _text(tester, 'weather.status'), 'Key West, FL · updated just now');
      await tester.scrollUntilVisible(
          find.byKey(const Key('weather.source')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const Key('weather.day.6')), findsOneWidget);
      expect(
          _text(tester, 'weather.source'), 'Source: National Weather Service');
      expect(find.byKey(const Key('weather.noAlerts')), findsNothing);
      c.dispose();
    });

    testWidgets('cached, offline and old: marked stale', (tester) async {
      var t = kWxNow;
      var online = true;
      final w = fakeWeather(
          clock: () => t,
          primary: FakeWeatherProvider(),
          online: () async => online);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      t = t.add(const Duration(hours: 3));
      online = false;
      await w.tick();
      final c = await _dash(tester, w);
      expect(_text(tester, 'weather.status'),
          'Key West, FL · updated 3 h ago · offline');
      expect(find.byKey(const Key('weather.alertsStale')), findsOneWidget);
      c.dispose();
    });

    testWidgets('outside NWS: Open-Meteo, alerts not available here',
        (tester) async {
      final w = fakeWeather(
          clock: () => kWxNow,
          primary: FakeWeatherProvider(outside: true),
          fallback: FakeWeatherProvider(source: WeatherSource.openMeteo));
      w.setFix(kNassau.lat, kNassau.lon);
      await w.tick();
      final c = await _dash(tester, w);
      expect(find.byKey(const Key('weather.noAlerts')), findsOneWidget);
      await tester.scrollUntilVisible(
          find.byKey(const Key('weather.source')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(_text(tester, 'weather.source'), 'Source: Open-Meteo');
      c.dispose();
    });

    testWidgets('units: °C and km/h from Weather settings', (tester) async {
      final w = await readyWeather();
      final c = await _dash(tester, w);
      await tester.tap(find.byKey(const Key('weather.settings')));
      await tester.pump();
      await tester.tap(find.text('°C'));
      await tester.tap(find.text('km/h'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('pane.back')));
      await tester.pump();
      expect(_text(tester, 'weather.temp'), '27°');
      expect(_text(tester, 'weather.gust'), '39 km/h');
      expect(w.units, const WeatherUnits(temp: TempUnit.c, wind: WindUnit.kmh));
      c.dispose();
    });
  });

  group('alerts in the pane', () {
    testWidgets('a card per alert; its details', (tester) async {
      final w = await readyWeather(alerts: [
        wxAlert('Rip Current Statement',
            id: 'r', ends: kWxNow.add(const Duration(hours: 10))),
      ]);
      final c = await _dash(tester, w);
      expect(find.byKey(const Key('weather.alert.r')), findsOneWidget);
      expect(find.text('Until Tue 5:30 AM'), findsOneWidget);
      await tester.tap(find.byKey(const Key('weather.alert.r')));
      await tester.pump();
      expect(find.byKey(const Key('weather.alertDetail')), findsOneWidget);
      expect(find.byKey(const Key('weather.alert.headline')), findsOneWidget);
      expect(_text(tester, 'weather.alert.area'), 'Monroe Lower Keys');
      expect(
          find.byKey(const Key('weather.alert.description')), findsOneWidget);
      await tester.scrollUntilVisible(
          find.byKey(const Key('weather.alert.source')), 200,
          scrollable: find.byType(Scrollable).first);
      expect(
          find.byKey(const Key('weather.alert.instruction')), findsOneWidget);
      expect(_text(tester, 'weather.alert.source'),
          'Source: National Weather Service · NWS Key West FL');
      c.dispose();
    });
  });

  group('banner and takeover (driving safety)', () {
    testWidgets('parked: a dismissable takeover of the pane', (tester) async {
      final w =
          await readyWeather(alerts: [wxAlert('Tornado Warning', id: 't')]);
      final c = await _dash(tester, w, app: kHomeAppId);
      expect(find.byKey(const Key('weather.takeover')), findsOneWidget);
      expect(find.byKey(const Key('weather.banner')), findsNothing);
      await tester.tap(find.byKey(const Key('weather.takeover.dismiss')));
      await tester.pump();
      expect(find.byKey(const Key('weather.takeover')), findsNothing);
      // Still in the status bar, and in the app.
      expect(find.byKey(const Key('status.weather')), findsOneWidget);
      expect(w.pending, isNull);
      c.dispose();
    });

    testWidgets('moving: a banner, never the takeover; >= 24 px text',
        (tester) async {
      final w =
          await readyWeather(alerts: [wxAlert('Tornado Warning', id: 't')]);
      final c = await _dash(tester, w, app: kHomeAppId, values: cruising());
      expect(c.bus.moving, isTrue);
      expect(find.byKey(const Key('weather.takeover')), findsNothing);
      expect(find.byKey(const Key('weather.banner')), findsOneWidget);
      for (final e in find
          .descendant(
              of: find.byKey(const Key('weather.banner')),
              matching: find.byType(RichText))
          .evaluate()) {
        final style = (e.widget as RichText).text.style;
        if ((style?.fontFamily ?? '').contains('MaterialIcons')) continue;
        expect(style?.fontSize, greaterThanOrEqualTo(24));
      }
      // The pane under it still works: Home's widgets stay tappable.
      expect(find.byKey(const Key('home.builtin.map.mini')).hitTestable(),
          findsOneWidget);
      // Tap: Weather opens on the alert, and it is no longer pending.
      await tester.tap(find.byKey(const Key('weather.banner.open')));
      await tester.pump();
      expect(c.currentApp, kWeatherAppId);
      expect(find.byKey(const Key('weather.alertDetail')), findsOneWidget);
      expect(find.byKey(const Key('weather.banner')), findsNothing);
      c.dispose();
    });

    testWidgets('a takeover becomes the banner when the cart moves off',
        (tester) async {
      final w =
          await readyWeather(alerts: [wxAlert('Tornado Warning', id: 't')]);
      final b = FakeBackend(values: parked());
      final c = controllerFor(b,
          weather: w, clock: () => kWxNow, settings: _eastern());
      await pumpDash(tester, c);
      expect(find.byKey(const Key('weather.takeover')), findsOneWidget);
      b.put({Keys.speedMph: 12.0});
      await tester.pump(const Duration(milliseconds: 600));
      expect(c.bus.moving, isTrue);
      expect(find.byKey(const Key('weather.takeover')), findsNothing);
      expect(find.byKey(const Key('weather.banner')), findsOneWidget);
      await tester.tap(find.byKey(const Key('weather.banner.dismiss')));
      await tester.pump();
      expect(find.byKey(const Key('weather.banner')), findsNothing);
      c.dispose();
    });

    testWidgets('an advisory: the status icon only', (tester) async {
      final w = await readyWeather(alerts: [wxAlert('Tornado Watch', id: 'w')]);
      final c = await _dash(tester, w, app: kHomeAppId);
      expect(find.byKey(const Key('weather.takeover')), findsNothing);
      expect(find.byKey(const Key('weather.banner')), findsNothing);
      expect(find.byKey(const Key('status.weather.advisory')), findsOneWidget);
      await tester.tap(find.byKey(const Key('status.weather')));
      await tester.pump();
      expect(c.currentApp, kWeatherAppId);
      // On Weather itself the icon steps aside.
      expect(find.byKey(const Key('status.weather')), findsNothing);
      c.dispose();
    });

    testWidgets('a fault keeps the slot; the weather icon goes quiet',
        (tester) async {
      final w = await readyWeather(alerts: [wxAlert('Tornado Watch', id: 'w')]);
      final c = await _dash(tester, w, app: kHomeAppId, values: {
        ...parked(),
        Keys.faultCodes: [17]
      });
      expect(find.byKey(const Key('status.alert')), findsOneWidget);
      expect(find.byKey(const Key('status.weather.muted')), findsOneWidget);
      final icon =
          tester.widget<Icon>(find.byKey(const Key('status.weather.muted')));
      expect(icon.color, CartPalette.day.textDim);
      c.dispose();
    });
  });

  group('Home widget spans', () {
    // Cell sizes as Home draws them (2x3 grid in the 512 px pane), from
    // short (edit mode) to tall.
    final sizes = {
      GridSpan.small: [const Size(248, 160), const Size(248, 190)],
      GridSpan.wide: [const Size(512, 160), const Size(512, 190)],
      GridSpan.large: [const Size(512, 330), const Size(512, 390)],
    };

    for (final state in ['ready', 'alert', 'missing']) {
      testWidgets('every span fits ($state)', (tester) async {
        // A fresh service per board (the controller disposes it).
        Future<WeatherService> make() async => switch (state) {
              'ready' => await readyWeather(),
              'alert' => await readyWeather(
                  alerts: [wxAlert('Severe Thunderstorm Warning', id: 's')]),
              _ => fakeWeather(
                  clock: () => kWxNow, primary: FakeWeatherProvider()),
            };
        final spec = builtInApps()
            .expand((a) => a.widgets)
            .firstWhere((x) => x.id == 'builtin.weather.now');
        expect(spec.spans, sizes.keys.toList());
        for (final e in sizes.entries) {
          for (final size in e.value) {
            final host = AppEntry(
              id: 'test.board',
              label: 'Board',
              icon: Icons.crop_square,
              pane: (context) => Align(
                alignment: Alignment.topLeft,
                child: SizedBox.fromSize(
                  size: size,
                  child: CartTile(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                    child: spec.builder(context, e.key),
                  ),
                ),
              ),
            );
            final w = await make();
            // The takeover would sit over the board: acknowledge it.
            for (final a in w.active) {
              w.acknowledge(a.id);
            }
            final c = await _dash(tester, w,
                app: 'test.board',
                registry: AppRegistry.memory([...builtInApps(), host]));
            expect(tester.takeException(), isNull,
                reason: '${e.key} at $size ($state)');
            if (state == 'alert') {
              expect(find.byKey(const Key('weather.widget.alert')),
                  findsOneWidget);
            }
            if (state == 'ready' && e.key != GridSpan.small) {
              expect(find.byKey(const Key('weather.widget.curve')),
                  findsOneWidget);
            }
            c.dispose();
          }
        }
      });
    }
  });
}
