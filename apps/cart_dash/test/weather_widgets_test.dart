// Weather on screen: the pane's states, alert details and units, the
// banner/takeover rule with the real bus, the status-bar slot, and the
// Home widget at every span without overflow.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/weather_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/control/notice_route.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/weather/weather_model.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:location_source/location_source.dart' show simLoop;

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

    testWidgets(
        'review 2026-12-14 (sun in a storm): a cached clear observation, then '
        "a failed update hours later: this hour's forecast is shown, the "
        'failure is said, and a report past its forecast is a last report',
        (tester) async {
      var t = kWxNow;
      final p = FakeWeatherProvider();
      final w = fakeWeather(clock: () => t, primary: p);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.current!.kind, CurrentKind.observed);
      // Three hours on, every update failing.
      t = t.add(const Duration(hours: 3));
      p.fail = Exception('HTTP 503');
      await w.tick();
      final hour = w.report!.hourly.firstWhere((h) =>
          !h.start.isAfter(t) &&
          h.start.add(const Duration(hours: 1)).isAfter(t));
      expect(w.current!.kind, CurrentKind.forecast);
      expect(w.current!.now.condition, hour.condition);
      final c = await _dash(tester, w);
      expect(_text(tester, 'weather.status'),
          'Key West, FL · updated 3 h ago · update failed');
      expect(_text(tester, 'weather.kind'), 'Forecast for this hour');
      expect(_text(tester, 'weather.condition'), hour.condition.label);
      expect(find.byKey(const Key('weather.art')), findsOneWidget);

      // Ten days on: past the whole forecast. No live art, said as such.
      t = kWxNow.add(const Duration(days: 10));
      expect(w.current!.kind, CurrentKind.lastKnown);
      await w.tick(); // fails again; the pane redraws
      await tester.pump();
      expect(find.byKey(const Key('weather.art')), findsNothing);
      expect(find.byKey(const Key('weather.art.none')), findsOneWidget);
      expect(_text(tester, 'weather.kind'), startsWith('Last report '));
      c.dispose();
    });

    test(
        'review 2026-12-14 (Codex probe): a provider on a skewed clock: '
        'receipt is stamped on the service clock, and survives a reload',
        () async {
      final p = FakeWeatherProvider()..clockSkew = const Duration(days: -7);
      final store = MemoryWeatherStore();
      final w = fakeWeather(clock: () => kWxNow, primary: p, store: store);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.report!.fetchedAt, kWxNow);
      expect(w.stale, isFalse);
      final again = fakeWeather(clock: () => kWxNow, store: store);
      await again.load();
      expect(again.report!.fetchedAt.isAtSameMomentAs(kWxNow), isTrue);
      w.dispose();
      again.dispose();
    });

    testWidgets(
        'review 2026-12-14: alerts show even when the forecast never came',
        (tester) async {
      final (lat, lon) = simLoop()[4];
      final p = FakeWeatherProvider(alertList: [
        wxAlert('Tornado Warning',
            id: 't', ends: kWxNow.add(const Duration(hours: 1)))
      ])
        ..fail = null;
      final w = fakeWeather(clock: () => kWxNow, primary: p)..setFix(lat, lon);
      // The forecast fails; alerts answer.
      p.failForecastOnly = Exception('HTTP 503');
      await w.tick();
      expect(w.report, isNull);
      final c = await _dash(tester, w);
      expect(find.byKey(const Key('weather.alert.t')), findsOneWidget);
      c.dispose();
    });

    testWidgets('the Home widget follows the same choice', (tester) async {
      var t = kWxNow;
      final w = fakeWeather(clock: () => t, primary: FakeWeatherProvider());
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      t = t.add(const Duration(days: 10));
      final spec = builtInApps()
          .expand((a) => a.widgets)
          .firstWhere((x) => x.id == 'builtin.weather.now');
      final host = AppEntry(
        id: 'test.board',
        label: 'Board',
        icon: Icons.crop_square,
        pane: (context) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
              width: 248,
              height: 180,
              child: spec.builder(context, GridSpan.small)),
        ),
      );
      final c = await _dash(tester, w,
          app: 'test.board',
          registry: AppRegistry.memory([...builtInApps(), host]));
      expect(find.byKey(const Key('weather.widget.art.none')), findsOneWidget);
      expect(
          tester
              .widget<Text>(find.byKey(const Key('weather.widget.condition')))
              .data,
          startsWith('Last report '));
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

  group('review 2026-12-14: alerts follow the cart', () {
    WeatherService svc(FakeWeatherProvider p) =>
        fakeWeather(clock: () => kWxNow, primary: p);

    test('moved far away: not in force here, nor announced; said apart',
        () async {
      final p = FakeWeatherProvider(alertList: [
        wxAlert('Tornado Warning',
            id: 't', ends: kWxNow.add(const Duration(hours: 1)))
      ]);
      final w = svc(p)..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.active.map((a) => a.id), ['t']);
      w.setFix(kNassau.lat, kNassau.lon);
      expect(w.alertsElsewhere, isTrue);
      expect(w.active, isEmpty);
      expect(w.activeElsewhere.map((a) => a.id), ['t']);
      w.dispose();
    });

    test('an answer that arrives after the cart moved on is dropped', () async {
      final p = FakeWeatherProvider(alertList: [wxAlert('Tornado Warning')]);
      final w = svc(p)..setFix(kKeyWest.lat, kKeyWest.lon);
      p.beforeAlertsAnswer = () => w.setFix(kNassau.lat, kNassau.lon);
      await w.tick();
      expect(w.active, isEmpty);
      expect(w.activeElsewhere, isEmpty, reason: 'never kept');
      w.dispose();
    });

    test(
        'a partial check publishes what it found at once and keeps the '
        'unexpired ones it may have missed; retried', () async {
      final old = wxAlert('Coastal Flood Advisory',
          id: 'flood', ends: kWxNow.add(const Duration(hours: 6)));
      final p = FakeWeatherProvider(alertList: [old]);
      var t = kWxNow;
      final w = fakeWeather(clock: () => t, primary: p)
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      // Next check: only part answers, with a new warning.
      t = t.add(const Duration(minutes: 20));
      p
        ..partial = true
        ..alertList = [
          wxAlert('Tornado Warning',
              id: 'new', ends: t.add(const Duration(hours: 1)))
        ];
      await w.tick();
      expect(w.active.map((a) => a.id).toSet(), {'new', 'flood'});
      expect(w.alertsIncomplete, isTrue);
      expect(w.alertsTrack.failures, 1);
      w.dispose();
    });
  });

  group('review 2026-12-14 round 2: kept-over alerts', () {
    test(
        '(Codex probe) partial answers on three ~7.8 km moves: the old '
        'warning stays where it was confirmed, not with the cart', () async {
      final p = FakeWeatherProvider(alertList: [
        wxAlert('Tornado Warning',
            id: 't', ends: kWxNow.add(const Duration(hours: 3)))
      ]);
      final w = fakeWeather(clock: () => kWxNow, primary: p)
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      p
        ..partial = true
        ..alertList = [];
      for (var i = 1; i <= 3; i++) {
        w.setFix(kKeyWest.lat + 0.07 * i, kKeyWest.lon);
        w.alertsTrack.reset();
        await w.tick();
        expect(w.active.map((a) => a.id), i == 1 ? ['t'] : isEmpty,
            reason: 'step $i: ${(7.8 * i).round()} km from where confirmed');
      }
      expect(w.allAlerts, isEmpty,
          reason: 'not kept by a check over 10 km from where confirmed');
      w.dispose();
    });

    test('(Codex probe) a partial answer cancelling a held warning ends it',
        () async {
      final p = FakeWeatherProvider(alertList: [
        wxAlert('Tornado Warning',
            id: 't', ends: kWxNow.add(const Duration(hours: 3)))
      ]);
      final w = fakeWeather(clock: () => kWxNow, primary: p)
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      p
        ..partial = true
        ..alertList = [
          wxAlert('Tornado Warning',
              id: 'c', messageType: 'Cancel', references: ['t'])
        ];
      w.alertsTrack.reset();
      await w.tick();
      expect(w.active, isEmpty);
      w.dispose();
    });

    test(
        '(Codex probe) a no-end warning from a first partial answer is '
        'shown (its own confirmation time), for an hour', () async {
      var t = kWxNow;
      final p = FakeWeatherProvider(
          alertList: [wxAlert('Tornado Warning', id: 't', noEnd: true)])
        ..partial = true;
      final w = fakeWeather(clock: () => t, primary: p)
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.active.map((a) => a.id), ['t']);
      t = t.add(const Duration(minutes: 61));
      expect(w.active, isEmpty);
      w.dispose();
    });

    test(
        '(Codex probe) the clock set back three days: a no-end warning '
        'confirmed "in the future" is not recent', () async {
      var t = kWxNow;
      final p = FakeWeatherProvider(
          alertList: [wxAlert('Tornado Warning', id: 't', noEnd: true)]);
      final w = fakeWeather(clock: () => t, primary: p)
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.active.map((a) => a.id), ['t']);
      t = t.subtract(const Duration(days: 3));
      expect(w.active, isEmpty);
      w.dispose();
    });

    test(
        '(Codex follow-up) the clock set back: the last check is stale, '
        'its age unknown', () async {
      var t = kWxNow;
      final w = fakeWeather(
          clock: () => t, primary: FakeWeatherProvider(alertList: const []))
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect((w.alertsStale, w.alertsCheckAgeUnknown), (false, false));
      t = t.subtract(const Duration(days: 3));
      expect((w.alertsStale, w.alertsCheckAgeUnknown), (true, true));
      w.dispose();
    });

    test(
        '(Codex probe) incomplete coverage and per-alert evidence survive '
        'a restart', () async {
      final store = MemoryWeatherStore();
      final p = FakeWeatherProvider(alertList: [
        wxAlert('Tornado Warning',
            id: 't', ends: kWxNow.add(const Duration(hours: 3)))
      ]);
      final w = fakeWeather(clock: () => kWxNow, primary: p, store: store)
        ..setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      p
        ..partial = true
        ..alertList = [];
      w.setFix(kKeyWest.lat + 0.07, kKeyWest.lon);
      w.alertsTrack.reset();
      await w.tick();
      expect(w.alertsIncomplete, isTrue);
      final again = fakeWeather(clock: () => kWxNow, store: store);
      await again.load();
      expect(again.alertsIncomplete, isTrue);
      // Kept at Key West, not where the partial answer was asked.
      again.setFix(kKeyWest.lat + 0.14, kKeyWest.lon);
      expect(again.active, isEmpty);
      expect(again.activeElsewhere.map((a) => a.id), ['t']);
      w.dispose();
      again.dispose();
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
    testWidgets(
        'Weather turned off: no takeover, banner, glance alert or notice for '
        'a warning or an advisory, and nothing opens; back on, the warning '
        'takes over', (tester) async {
      final w = await readyWeather(alerts: [
        wxAlert('Tornado Warning', id: 't'),
        wxAlert('Wind Advisory', id: 'a'),
      ]);
      final c = await _dash(tester, w, app: kHomeAppId);
      expect(find.byKey(const Key('weather.takeover')), findsOneWidget);
      c.registry.setEnabled(kWeatherAppId, false);
      await tester.pump();
      expect(find.byKey(const Key('weather.takeover')), findsNothing);
      expect(find.byKey(const Key('weather.banner')), findsNothing);
      expect(
          c.notices.shown.where((n) => n.route?.startsWith('weather') ?? false),
          isEmpty);
      expect(c.notices.notices.where((n) => n.kind == 'weather'), isNotEmpty,
          reason: 'kept, only hidden');
      expect(NoticeRoute.open(c, NoticeRoute.weather('t')), isFalse);
      expect(c.currentApp, kHomeAppId);
      expect(w.pending?.id, 't', reason: 'still unseen, not acknowledged');
      c.registry.setEnabled(kWeatherAppId, true);
      await tester.pump();
      expect(find.byKey(const Key('weather.takeover')), findsOneWidget);
      c.dispose();
    });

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
