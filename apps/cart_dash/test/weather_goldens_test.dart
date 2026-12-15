// Weather goldens at 1280x720, ratio 1.0: the pane day and night, with
// alerts, an alert's text, the parked takeover and the moving banner, and
// the Home widget at 1x1, 2x1 and 2x2 (with data, with an alert, without
// data). Data: the recorded Key West sample (test/fixtures/weather).
import 'package:cart_dash/src/apps/weather_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:location_source/location_source.dart' show simLoop;

import 'helpers.dart';
import 'weather_helpers.dart';

Future<DashController> _pump(WidgetTester tester, WeatherService w,
    {required bool night,
    String app = kWeatherAppId,
    Map<String, Object?>? values,
    AppRegistry? registry,
    InfoSide side = InfoSide.left}) async {
  final c = controllerFor(FakeBackend(values: values ?? parked(lights: night)),
      app: app,
      weather: w,
      registry: registry,
      clock: () => kWxNow,
      settings: DashSettings.memory(
          theme: night ? ThemeChoice.auto : ThemeChoice.day,
          timeZone: 'America/New_York',
          infoSide: side));
  await pumpDash(tester, c);
  return c;
}

/// A watch the owner already saw and a rip current statement: the cards,
/// no takeover.
Future<WeatherService> _withAlerts() async {
  final w = await readyWeather(alerts: [
    wxAlert('Severe Thunderstorm Warning',
        id: 'svr',
        severity: 'Severe',
        expires: kWxNow.add(const Duration(minutes: 45))),
    wxAlert('Rip Current Statement',
        id: 'rip', ends: kWxNow.add(const Duration(hours: 10))),
  ]);
  w.acknowledge('svr');
  return w;
}

void main() {
  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('weather pane ($mode)', (tester) async {
      final c = await _pump(tester, await readyWeather(), night: night);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/weather_$mode.png'));
      c.dispose();
    });
  }

  testWidgets('weather pane with alerts (day)', (tester) async {
    final c = await _pump(tester, await _withAlerts(), night: false);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/weather_alerts_day.png'));
    c.dispose();
  });

  testWidgets('weather alert text (night)', (tester) async {
    final c = await _pump(tester, await _withAlerts(), night: true);
    await tester.tap(find.byKey(const Key('weather.alert.svr')));
    await tester.pump();
    await tester.pump(); // HudAvoid measures after the first frame.
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/weather_alert_detail_night.png'));
    c.dispose();
  });

  testWidgets('weather takeover, parked (day)', (tester) async {
    final w = await readyWeather(alerts: [
      wxAlert('Tornado Warning',
          id: 't', expires: kWxNow.add(const Duration(minutes: 45)))
    ]);
    final c = await _pump(tester, w, night: false, app: kHomeAppId);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/weather_takeover_day.png'));
    c.dispose();
  });

  testWidgets('weather banner, moving (night)', (tester) async {
    final w = await readyWeather(alerts: [
      wxAlert('Tornado Warning',
          id: 't', expires: kWxNow.add(const Duration(minutes: 45)))
    ]);
    final c = await _pump(tester, w,
        night: true, app: kHomeAppId, values: cruising(lights: true));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/weather_banner_night.png'));
    c.dispose();
  });

  // The widget at [spans] (Home's cell sizes), on one board.
  Future<void> board(WidgetTester tester, WeatherService w, String name,
      {required bool night, required List<GridSpan> spans}) async {
    final spec = builtInApps()
        .expand((a) => a.widgets)
        .firstWhere((x) => x.id == 'builtin.weather.now');
    Widget cell(
            BuildContext context, GridSpan span, double width, double height) =>
        SizedBox(
          width: width,
          height: height,
          child: CartTile(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: spec.builder(context, span),
          ),
        );
    final host = AppEntry(
      id: 'test.board',
      label: 'Board',
      icon: Icons.crop_square,
      pane: (context) => Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: const Key('board'),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, s) in spans.indexed) ...[
                  if (i > 0) const SizedBox(height: 16),
                  cell(context, s, s.cols == 1 ? 248 : 512,
                      s.rows == 1 ? 180 : 376),
                ],
              ]),
        ),
      ),
    );
    for (final a in w.active) {
      w.acknowledge(a.id);
    }
    final c = await _pump(tester, w,
        night: night,
        app: 'test.board',
        registry: AppRegistry.memory([...builtInApps(), host]));
    await expectLater(
        find.byKey(const Key('board')), matchesGoldenFile('goldens/$name.png'));
    c.dispose();
  }

  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('weather widget ($mode)', (tester) async {
      await board(tester, await readyWeather(), 'widget_weather_live_$mode',
          night: night, spans: const [GridSpan.small, GridSpan.wide]);
    });
    testWidgets('weather widget 2x2 ($mode)', (tester) async {
      await board(tester, await readyWeather(), 'widget_weather_large_$mode',
          night: night, spans: const [GridSpan.large]);
    });
  }

  testWidgets('weather widget with an alert (day)', (tester) async {
    await board(
        tester,
        await readyWeather(alerts: [
          wxAlert('Tornado Warning',
              id: 't', expires: kWxNow.add(const Duration(minutes: 45)))
        ]),
        'widget_weather_alert_day',
        night: false,
        spans: const [GridSpan.small, GridSpan.large]);
  });

  testWidgets('weather widget without data (day)', (tester) async {
    await board(
        tester,
        fakeWeather(clock: () => kWxNow, primary: FakeWeatherProvider()),
        'widget_weather_missing_day',
        night: false,
        spans: const [GridSpan.small, GridSpan.wide]);
  });

  // Nothing hides behind the speed box: the HUD shows over the pane here
  // (in focus), on either side.
  group('clear of the HUD', () {
    for (final side in InfoSide.values) {
      testWidgets("an alert's text (${side.name})", (tester) async {
        final c =
            await _pump(tester, await _withAlerts(), night: true, side: side);
        await tester.tap(find.byKey(const Key('weather.alert.svr')));
        await tester.pump();
        await tester.pump(); // HudAvoid measures after the first frame.
        expect(find.byType(DrivingHud), findsOneWidget);
        expect(find.byKey(const Key('weather.alert.event')), findsOneWidget);
        expect(behindHud(tester, find.byKey(const Key('weather.alertDetail'))),
            isEmpty);
        c.dispose();
      });

      testWidgets('alerts without a forecast (${side.name})', (tester) async {
        final provider = FakeWeatherProvider(alertList: [
          for (final (i, e) in const [
            'Severe Thunderstorm Warning',
            'Flood Warning',
            'Wind Advisory',
            'Rip Current Statement',
          ].indexed)
            wxAlert(e,
                id: 'a$i', expires: kWxNow.add(const Duration(hours: 2))),
        ])
          ..failForecastOnly = Exception('forecast down');
        final w = fakeWeather(clock: () => kWxNow, primary: provider);
        final (lat, lon) = simLoop()[4];
        w.setFix(lat, lon);
        await w.tick();
        for (final a in provider.alertList) {
          w.acknowledge(a.id);
        }
        expect(w.report, isNull);
        final c = await _pump(tester, w, night: false, side: side);
        await tester.pump();
        final body = find.byKey(const Key('weather.noReport'));
        expect(body, findsOneWidget);
        // The first warning shows, clear of the HUD.
        expect(find.byKey(const Key('weather.alert.a0')), findsOneWidget);
        expect(behindHud(tester, body), isEmpty);
        // Under the HUD at full width, not a strip beside it.
        final hud = tester.getRect(find.byType(DrivingHud));
        final first = tester.getRect(find.byKey(const Key('weather.alert.a0')));
        final content = tester.getRect(find.byType(AppHost));
        expect(first.top, greaterThanOrEqualTo(hud.bottom));
        expect(first.left, lessThan(hud.right));
        expect(first.right, greaterThan(hud.left));
        expect(tester.getRect(body).width, moreOrLessEquals(content.width));
        // The last can be scrolled to.
        await tester.scrollUntilVisible(
            find.byKey(const Key('weather.alert.a3')), 120,
            scrollable:
                find.descendant(of: body, matching: find.byType(Scrollable)));
        expect(find.byKey(const Key('weather.alert.a3')).hitTestable(),
            findsOneWidget);
        c.dispose();
      });
    }
  });
}
