// Weather logic: provider parsing (recorded NWS and Open-Meteo samples),
// alert levels, announce-once and expiry, the never-modal-while-moving
// rule, the status slot, polling and back-off, caching and staleness.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/weather/weather_alerts.dart';
import 'package:cart_dash/src/weather/weather_model.dart';
import 'package:cart_dash/src/weather/weather_providers.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'weather_helpers.dart';

void main() {
  group('NWS parsing (recorded Key West responses)', () {
    test('points: grid URLs, zones, place and zone', () {
      final p = NwsParse.point(wxFixture('nws_points_keywest.json'));
      expect(p.forecast.path, '/gridpoints/KEY/62,48/forecast');
      expect(p.forecastHourly.path, '/gridpoints/KEY/62,48/forecast/hourly');
      expect(p.gridData.path, '/gridpoints/KEY/62,48');
      expect(p.forecastZone, 'FLZ078');
      expect(p.county, 'FLC087');
      expect(p.place, 'Key West, FL');
      expect(p.timeZone, 'America/New_York');
    });

    test('icon codes', () {
      expect(
          NwsParse.icon('https://api.weather.gov/icons/land/night/tsra_hi,40/'
              'tsra_hi,30?size=medium'),
          (WeatherCondition.storm, false));
      expect(NwsParse.icon('https://api.weather.gov/icons/land/day/sct'),
          (WeatherCondition.partlyCloudy, true));
      expect(NwsParse.iconCode('rain_showers'), WeatherCondition.rain);
      expect(NwsParse.iconCode('wind_bkn'), WeatherCondition.windy);
      expect(NwsParse.iconCode('hurricane'), WeatherCondition.storm);
      expect(NwsParse.icon(null), isNull);
    });

    test('hourly: °F to °C, rain chance, day/night', () {
      final h = NwsParse.hourly(wxFixture('nws_hourly_keywest.json'));
      expect(h, hasLength(48));
      expect(h.first.start, DateTime.utc(2026, 10, 26, 23));
      expect(h.first.tempC, closeTo(fToC(78), 1e-9));
      expect(h.first.popPct, 35);
      expect(h.first.isDay, isFalse);
      expect(h.first.condition, WeatherCondition.storm);
    });

    test('daily: tonight has a low only, then high/low pairs', () {
      final d = NwsParse.daily(wxFixture('nws_forecast_keywest.json'));
      expect(d, hasLength(7));
      expect(d[0].date, DateTime(2026, 10, 26));
      expect(d[0].highC, isNull);
      expect(d[0].lowC, closeTo(fToC(73), 1e-9));
      expect(d[1].date, DateTime(2026, 10, 27));
      expect(d[1].highC, closeTo(fToC(82), 1e-9));
      expect(d[1].lowC, closeTo(fToC(74), 1e-9));
      expect(d[1].popPct, 32);
      expect(d[1].text, isNotEmpty);
    });

    test(
        'daily: a 0 % (or missing) rain chance before a rainy period '
        'does not fail the forecast (2026-12-14: sun shown in a storm)', () {
      Map<String, Object?> period(String start, bool day, Object? pop) => {
            'startTime': start,
            'isDaytime': day,
            'temperature': 60,
            'temperatureUnit': 'F',
            'probabilityOfPrecipitation': {
              'unitCode': 'wmoUnit:percent',
              'value': pop
            },
            'shortForecast': day ? 'Sunny' : 'Thunderstorms',
            'icon': day
                ? 'https://api.weather.gov/icons/land/day/few?size=medium'
                : 'https://api.weather.gov/icons/land/night/tsra,80?size=medium',
          };
      for (final first in [null, 0]) {
        final d = NwsParse.daily({
          'properties': {
            'periods': [
              period('2026-12-14T06:00:00-05:00', true, first),
              period('2026-12-14T18:00:00-05:00', false, 80),
            ]
          }
        });
        expect(d.single.popPct, 80, reason: 'first period pop $first');
      }
    });

    test(
        'review 2026-12-14: "now" is chosen for the moment shown, never '
        'from the future', () {
      final r = sampleWeather();
      expect(r.current(kWxNow).kind, CurrentKind.observed);
      // Later, no new report: this hour's forecast.
      final later = kWxNow.add(const Duration(hours: 5));
      final c = r.current(later);
      expect(c.kind, CurrentKind.forecast);
      expect(c.now.at.isAfter(later), isFalse);
      expect(c.now.at.add(const Duration(hours: 1)).isAfter(later), isTrue);
      // Past the forecast: the last report, as such.
      expect(r.current(kWxNow.add(const Duration(days: 10))).kind,
          CurrentKind.lastKnown);
      // A clock three days behind: the observation is "from the future".
      expect(r.current(kWxNow.subtract(const Duration(days: 3))).kind,
          CurrentKind.lastKnown);
      // The provider too: built on a clock 3 days behind, it does not take
      // the station observation (from its future) as now.
      final behind = kWxNow.subtract(const Duration(days: 3));
      final obs = sampleWeather().now;
      final b = sampleWeather(now: behind);
      expect(b.now.at, isNot(obs.at));
      expect(b.current(behind).kind, CurrentKind.lastKnown);
    });

    test(
        'review 2026-12-14 (Codex probe): with no station, the forecast is '
        'never "Observed", and the next hour takes over (also after a '
        'reload); a legacy save is not an observation', () {
      final r = sampleWeather(station: false);
      expect(r.now.observed, isFalse);
      final h0 = r.hourly.firstWhere((h) =>
          !h.start.isAfter(kWxNow) &&
          h.start.add(const Duration(hours: 1)).isAfter(kWxNow));
      final next = h0.start.add(const Duration(hours: 1, minutes: 10));
      for (final rep in [
        r,
        WeatherReport.fromJson(
            jsonDecode(jsonEncode(r.toJson())) as Map<String, Object?>),
      ]) {
        final c = rep.current(next);
        expect(c.kind, CurrentKind.forecast);
        expect(c.now.at, h0.start.add(const Duration(hours: 1)));
      }
      // A station observation is, and stays so after a reload.
      final o = sampleWeather();
      expect(o.now.observed, isTrue);
      expect(
          WeatherReport.fromJson(
                  jsonDecode(jsonEncode(o.toJson())) as Map<String, Object?>)
              .current(kWxNow)
              .kind,
          CurrentKind.observed);
      // Saved before provenance: not treated as observed.
      final legacy = o.toJson();
      (legacy['now']! as Map).remove('observed');
      expect(WeatherReport.fromJson(legacy).current(kWxNow).kind,
          CurrentKind.forecast);
    });

    test('a saved fetch time is UTC, and an old zone-less one still loads', () {
      final r = sampleWeather();
      final j = r.toJson();
      expect(j['fetchedAt'], endsWith('Z'));
      expect(WeatherReport.fromJson(j).fetchedAt, r.fetchedAt);
      j['fetchedAt'] = '2026-12-05T22:37:48.790466';
      expect(WeatherReport.fromJson(j).fetchedAt,
          DateTime(2026, 12, 5, 22, 37, 48, 790, 466));
    });

    test('polling: a clock that went back makes the next try due', () {
      final p = PollTrack()..ok(kWxNow);
      expect(
          p.due(kWxNow.add(const Duration(minutes: 1)),
              const Duration(minutes: 30)),
          isFalse);
      expect(
          p.due(kWxNow.subtract(const Duration(days: 3)),
              const Duration(minutes: 30)),
          isTrue);
    });

    test('gridpoint layers by valid time (ISO durations)', () {
      final g = wxFixture('nws_grid_keywest.json');
      expect(NwsParse.isoDuration('PT3H'), const Duration(hours: 3));
      expect(NwsParse.isoDuration('P1DT6H'), const Duration(hours: 30));
      expect(NwsParse.isoDuration('PT30M'), const Duration(minutes: 30));
      // 2026-10-26T16:00Z/PT3H covers 17:00Z.
      expect(
          NwsParse.gridAt(
              g, 'apparentTemperature', DateTime.utc(2026, 10, 26, 17),
              convert: NwsParse.gridTempC),
          closeTo(29.44, .01));
      expect(
          NwsParse.gridAt(g, 'windGust', DateTime.utc(2026, 10, 26, 17),
              convert: NwsParse.gridSpeedKmh),
          closeTo(37.04, .01));
      expect(NwsParse.gridAt(g, 'nope', kWxNow), isNull);
      expect(NwsParse.gridAt(g, 'windGust', DateTime.utc(2020)), isNull);
    });

    test('observation: metric quantities, heat index as feels-like', () {
      final o = NwsParse.observation(wxFixture('nws_observation_keyw.json'));
      expect(o.at, DateTime.utc(2026, 10, 26, 23, 20));
      expect(o.text, 'Clear');
      expect(o.condition, WeatherCondition.clear);
      expect(o.tempC, 27);
      expect(o.windKmh, closeTo(25.92, .001));
      expect(o.gustKmh, closeTo(38.88, .001));
      expect(o.feelsLikeC, closeTo(28.83, .01));
    });

    test('now: the fresh observation, gaps from the hourly forecast', () {
      final r = sampleWeather();
      expect(r.source, WeatherSource.nws);
      expect(r.place, 'Key West, FL');
      expect(r.now.tempC, 27);
      expect(r.now.condition, WeatherCondition.clear);
      expect(r.now.isDay, isFalse);
      expect(r.now.feelsLikeC, closeTo(28.83, .01));
      expect(r.now.rainNextHourPct, 35);
      expect(r.now.windDir, isNull);
      expect(r.hourly.first.start, DateTime.utc(2026, 10, 26, 23));
    });

    test('an old observation is ignored: the hourly forecast speaks', () {
      final r = sampleWeather(now: kWxNow.add(const Duration(hours: 3)));
      // 02:30Z: the 02:00Z hour.
      expect(r.now.at, DateTime.utc(2026, 10, 27, 2));
      expect(r.now.condition, isNot(WeatherCondition.clear));
    });

    test('alerts: CAP fields, VTEC action, references', () {
      final a = NwsParse.alerts(wxFixture('nws_alerts_keywest_zone.json'));
      expect(a, hasLength(2));
      final (gale, galeUgc) = a.firstWhere((x) => x.$1.event == 'Gale Warning');
      expect(galeUgc, contains('GMZ035'));
      expect(gale.vtecAction, 'CON');
      expect(gale.references, hasLength(1));
      expect(gale.sender, 'NWS Key West FL');
      final (flood, floodUgc) =
          a.firstWhere((x) => x.$1.event == 'Coastal Flood Advisory');
      expect(floodUgc, ['FLZ077', 'FLZ078']);
      expect(flood.expires, DateTime.utc(2026, 10, 26, 21));
      expect(flood.ends, DateTime.utc(2026, 10, 27, 9));
      expect(flood.instruction, startsWith('If travel is required'));
      // NWS keeps it active past `expires` while `ends` is ahead.
      expect(flood.activeAt(kWxNow), isTrue);
      expect(flood.activeAt(DateTime.utc(2026, 10, 27, 9, 1)), isFalse);
    });

    test('merge: zone-only marine alerts are marked marine', () {
      final byZone = NwsParse.alerts(wxFixture('nws_alerts_keywest_zone.json'));
      final merged = mergeNwsAlerts(const [], byZone, marineZones: {'GMZ035'});
      final gale = merged.firstWhere((a) => a.event == 'Gale Warning');
      final flood =
          merged.firstWhere((a) => a.event == 'Coastal Flood Advisory');
      expect(gale.marine, isTrue);
      expect(flood.marine, isFalse);
      // Also found by the point query: not marine.
      final both = mergeNwsAlerts(byZone, byZone, marineZones: {'GMZ035'});
      expect(both.where((a) => a.marine), isEmpty);
      expect(both, hasLength(2));
    });
  });

  group('NwsProvider over HTTP (recorded responses)', () {
    late List<http.Request> requests;
    MockClient client(
        {bool outside = false,
        bool badObservation = false,
        bool fastDailyFailure = false,
        bool failPointAlerts = false,
        bool failZoneAlerts = false,
        bool failZones = false}) {
      requests = [];
      return MockClient((req) async {
        requests.add(req);
        final path = req.url.path;
        final isPointAlerts = path == '/alerts/active' &&
            req.url.queryParameters.containsKey('point');
        final isZoneAlerts = path == '/alerts/active' &&
            req.url.queryParameters.containsKey('zone');
        if ((failPointAlerts && isPointAlerts) ||
            (failZoneAlerts && isZoneAlerts) ||
            (failZones && path == '/zones')) {
          return http.Response('busy', 503);
        }
        String? f;
        if (path.startsWith('/points/')) {
          if (outside) {
            return http.Response(
                jsonEncode({
                  'type': 'https://api.weather.gov/problems/InvalidPoint',
                  'status': 404
                }),
                404);
          }
          f = 'nws_points_keywest.json';
        } else if (path.endsWith('/forecast/hourly')) {
          if (fastDailyFailure) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
          f = 'nws_hourly_keywest.json';
        } else if (path.endsWith('/forecast')) {
          if (fastDailyFailure) return http.Response('busy', 503);
          f = 'nws_forecast_keywest.json';
        } else if (path.endsWith('/stations')) {
          f = 'nws_stations_keywest.json';
        } else if (path.contains('/observations/latest')) {
          if (badObservation) return http.Response('{"properties":{}}', 200);
          f = 'nws_observation_keyw.json';
        } else if (path.startsWith('/gridpoints/')) {
          f = 'nws_grid_keywest.json';
        } else if (path == '/zones') {
          final pt = req.url.queryParameters['point']!;
          // North of Key West is the Gulf zone; the rest land.
          f = pt.startsWith('24.64')
              ? 'nws_zones_marine_keywest.json'
              : 'nws_zones_marine_empty.json';
        } else if (path == '/alerts/active') {
          if (req.url.queryParameters.containsKey('point')) {
            return http.Response(
                jsonEncode(
                    {'type': 'FeatureCollection', 'features': <Object?>[]}),
                200);
          }
          f = 'nws_alerts_keywest_zone.json';
        }
        if (f == null) return http.Response('not found', 404);
        return http.Response.bytes(
            File('test/fixtures/weather/$f').readAsBytesSync(), 200,
            headers: {'content-type': 'application/geo+json'});
      });
    }

    test(
        'review 2026-12-14: alerts: one part failing returns what the '
        'others found, marked incomplete; all failing throws', () async {
      const at = GeoPoint(24.56, -81.78);
      final zoneFails =
          await NwsProvider(client(failZoneAlerts: true), clock: () => kWxNow)
              .alerts(at);
      expect(zoneFails.complete, isFalse);
      final pointFails =
          await NwsProvider(client(failPointAlerts: true), clock: () => kWxNow)
              .alerts(at);
      expect(pointFails.complete, isFalse);
      expect(pointFails.alerts, hasLength(2), reason: 'the zone query found');
      final marineFails =
          await NwsProvider(client(failZones: true), clock: () => kWxNow)
              .alerts(at);
      expect(marineFails.complete, isFalse);
      expect(marineFails.alerts.map((a) => a.event),
          contains('Coastal Flood Advisory'));
      await expectLater(
          NwsProvider(client(failPointAlerts: true, failZoneAlerts: true),
              clock: () => kWxNow).alerts(at),
          throwsA(anything));
    });

    test(
        'review 2026-12-14 (Codex probe) parallel daily failure is handled immediately',
        () async {
      await expectLater(
          NwsProvider(client(fastDailyFailure: true))
              .forecast(kKeyWest, kWxNow),
          throwsA(isA<WeatherHttpException>()));
    });
    test(
        'review 2026-12-14 (Codex probe) malformed station leaves forecast available',
        () async {
      final report = await NwsProvider(client(badObservation: true))
          .forecast(kKeyWest, kWxNow);
      expect(report.hourly, isNotEmpty);
      expect(report.now.observed, isFalse);
    });
    test('forecast: User-Agent, rounded point, one report', () async {
      final nws = NwsProvider(client(), clock: () => kWxNow);
      final at = GeoPoint.rounded(24.55512, -81.78034);
      final r = await nws.forecast(at, kWxNow);
      expect(r.place, 'Key West, FL');
      expect(r.now.tempC, 27);
      expect(r.daily, hasLength(7));
      for (final q in requests) {
        expect(q.headers['User-Agent'], kWeatherUserAgent);
        expect(q.headers['User-Agent'], startsWith('CartDash (head unit)'));
      }
      expect(requests.first.url.path, '/points/24.56,-81.78');
      expect(requests.any((q) => q.url.path.contains('KEYW')), isTrue);
      // The point is looked up once, then reused.
      await nws.forecast(at, kWxNow);
      expect(requests.where((q) => q.url.path.startsWith('/points/')),
          hasLength(1));
    });

    test('alerts: point query plus land zone and nearby marine zones',
        () async {
      final nws = NwsProvider(client(), clock: () => kWxNow);
      final r = await nws.alerts(const GeoPoint(24.56, -81.78));
      expect(r.complete, isTrue);
      final a = r.alerts;
      expect(
          requests.where((q) =>
              q.url.queryParameters['point'] != null &&
              q.url.path == '/alerts/active'),
          hasLength(1));
      final zoneQ = requests.lastWhere((q) =>
          q.url.path == '/alerts/active' &&
          q.url.queryParameters['zone'] != null);
      expect(zoneQ.url.queryParameters['zone'], 'FLZ078,GMZ035');
      expect(a, hasLength(2));
      expect(a.firstWhere((x) => x.event == 'Gale Warning').marine, isTrue);
      expect(a.firstWhere((x) => x.event == 'Gale Warning').level,
          AlertLevel.advisory);
      expect(a.firstWhere((x) => x.event == 'Coastal Flood Advisory').level,
          AlertLevel.advisory);
      // The marine probe runs once per point.
      final probes = requests.where((q) => q.url.path == '/zones').length;
      await nws.alerts(const GeoPoint(24.56, -81.78));
      expect(requests.where((q) => q.url.path == '/zones').length, probes);
    });

    test('outside NWS coverage: OutsideCoverage', () async {
      final nws = NwsProvider(client(outside: true), clock: () => kWxNow);
      expect(nws.forecast(kNassau, kWxNow), throwsA(isA<OutsideCoverage>()));
    });
  });

  group('Open-Meteo parsing (recorded Nassau response)', () {
    test('current, hours from now, local days', () {
      final r = parseOpenMeteo(wxFixture('open_meteo_nassau.json'),
          at: kNassau, now: kWxNow, fetchedAt: kWxNow);
      expect(r.source, WeatherSource.openMeteo);
      expect(r.source.alerts, isFalse);
      expect(r.timeZone, 'America/Nassau');
      expect(r.now.tempC, 23.6);
      expect(r.now.feelsLikeC, 24.5);
      expect(r.now.gustKmh, 61.6);
      expect(r.now.condition, WeatherCondition.rain);
      expect(r.now.isDay, isFalse);
      expect(r.hourly.first.start, DateTime.utc(2026, 10, 26, 23));
      expect(r.now.rainNextHourPct, r.hourly.first.popPct);
      expect(r.daily, hasLength(7));
      expect(r.daily.first.date, DateTime(2026, 10, 26));
      expect(r.daily.first.highC, 27.8);
    });

    test('review 2026-12-14 (Codex probe) empty fallback cannot replace cache',
        () {
      expect(
          () => parseOpenMeteo({}, at: kNassau, now: kWxNow, fetchedAt: kWxNow),
          throwsFormatException);
    });
    test('review 2026-12-14 (Codex probe) unknown NWS units stay unavailable',
        () {
      final q = {'unitCode': 'wmoUnit:m', 'value': 42};
      expect(NwsParse.tempC(q), isNull);
      expect(NwsParse.speedKmh(q), isNull);
      expect(NwsParse.gridTempC(42, 'wmoUnit:m'), isNull);
      expect(NwsParse.gridSpeedKmh(42, 'wmoUnit:m'), isNull);
      expect(NwsParse.windText('10 knots'), isNull);
    });
    test('WMO codes', () {
      expect(wmoCondition(0), WeatherCondition.clear);
      expect(wmoCondition(2), WeatherCondition.partlyCloudy);
      expect(wmoCondition(45), WeatherCondition.fog);
      expect(wmoCondition(53), WeatherCondition.drizzle);
      expect(wmoCondition(81), WeatherCondition.rain);
      expect(wmoCondition(95), WeatherCondition.storm);
      expect(wmoCondition(75), WeatherCondition.snow);
      expect(wmoCondition(null), isNull);
      expect(wmoCondition(999), isNull);
    });

    test('request: metric, unix time, rounded point, no key', () {
      final u = OpenMeteoProvider.url(
          'https://api.open-meteo.com', GeoPoint.rounded(25.0612, -77.3456));
      expect(u.path, '/v1/forecast');
      expect(u.queryParameters['latitude'], '25.06');
      expect(u.queryParameters['longitude'], '-77.35');
      expect(u.queryParameters['timeformat'], 'unixtime');
      expect(u.queryParameters['timezone'], 'auto');
      expect(u.queryParameters.keys, isNot(contains('apikey')));
    });
  });

  group('privacy: coordinates are rounded before they leave', () {
    test('2 decimals sent, 3 kept', () {
      expect(GeoPoint.rounded(26.123456, -82.987654).query, '26.12,-82.99');
      expect(
          GeoPoint.rounded(26.123456, -82.987654, 3).query, '26.123,-82.988');
      expect(const GeoPoint(24.5, -81.0).query, '24.5,-81');
    });

    test('the service sends the 2-decimal point', () async {
      final p = FakeWeatherProvider();
      final w = fakeWeather(clock: () => kWxNow, primary: p);
      w.setFix(24.556123, -81.780456);
      expect(w.fix, const GeoPoint(24.556, -81.78));
      await w.tick();
      expect(p.points.single, const GeoPoint(24.56, -81.78));
    });
  });

  group('alert levels', () {
    test('warnings', () {
      for (final e in [
        'Tornado Warning',
        'Severe Thunderstorm Warning',
        'Hurricane Warning',
        'Storm Surge Warning',
        'Tropical Storm Warning',
        'Flash Flood Warning',
        'Extreme Wind Warning',
        'Coastal Flood Warning',
        'Tornado Emergency',
      ]) {
        expect(levelOf(e), AlertLevel.warning, reason: e);
      }
    });

    test('watches and advisories: the status icon', () {
      for (final e in [
        'Tornado Watch',
        'Hurricane Watch',
        'Storm Surge Watch',
        'Coastal Flood Advisory',
        'Wind Advisory',
        'Heat Advisory',
        'Rip Current Statement',
        'Beach Hazards Statement',
        'Small Craft Advisory',
      ]) {
        expect(levelOf(e), AlertLevel.advisory, reason: e);
      }
    });

    test('statements and minor: in the app only', () {
      expect(levelOf('Special Weather Statement'), AlertLevel.minor);
      expect(levelOf('Air Quality Alert'), AlertLevel.minor);
    });

    test('CAP raises and lowers', () {
      // Extreme anything is a warning; Severe+Immediate too.
      expect(levelOf('Special Weather Statement', severity: 'Extreme'),
          AlertLevel.warning);
      expect(
          levelOf('Special Weather Statement',
              severity: 'Severe', urgency: 'Immediate', certainty: 'Observed'),
          AlertLevel.warning);
      // Past, or unlikely: down.
      expect(levelOf('Tornado Warning', urgency: 'Past'), AlertLevel.minor);
      expect(levelOf('Tornado Warning', certainty: 'Unlikely'),
          AlertLevel.advisory);
    });

    test('water products never take over: capped at advisory', () {
      expect(levelOf('Gale Warning'), AlertLevel.advisory);
      expect(levelOf('Special Marine Warning', severity: 'Severe'),
          AlertLevel.advisory);
      expect(levelOf('Hurricane Force Wind Warning'), AlertLevel.advisory);
      // A land warning found only through a marine zone: capped too.
      expect(levelOf('Tornado Warning', marine: true), AlertLevel.advisory);
    });

    test('not actual, or cancelled: none', () {
      expect(
          const WeatherAlert(
                  id: 'x',
                  event: 'Tornado Warning',
                  headline: '',
                  area: '',
                  status: 'Test')
              .level,
          AlertLevel.none);
      expect(wxAlert('Tornado Warning', messageType: 'Cancel').level,
          AlertLevel.none);
    });
  });

  group('expiry', () {
    test('ends wins over expires; cancelled and VTEC CAN/EXP never active', () {
      final late = wxAlert('Coastal Flood Advisory',
          expires: kWxNow.subtract(const Duration(hours: 1)),
          ends: kWxNow.add(const Duration(hours: 5)));
      expect(late.activeAt(kWxNow), isTrue);
      final over = wxAlert('Tornado Warning',
          expires: kWxNow.subtract(const Duration(minutes: 1)));
      expect(over.activeAt(kWxNow), isFalse);
      expect(wxAlert('Tornado Warning', vtec: 'CAN').activeAt(kWxNow), isFalse);
      expect(wxAlert('Tornado Warning', vtec: 'EXP').activeAt(kWxNow), isFalse);
    });

    test('activeAlerts sorts warnings first, soonest end first', () {
      final a = activeAlerts([
        wxAlert('Rip Current Statement',
            id: 'r', ends: kWxNow.add(const Duration(hours: 1))),
        wxAlert('Tornado Warning',
            id: 't2', expires: kWxNow.add(const Duration(minutes: 40))),
        wxAlert('Tornado Warning',
            id: 't1', expires: kWxNow.add(const Duration(minutes: 20))),
        wxAlert('Tornado Warning',
            id: 'old', expires: kWxNow.subtract(const Duration(minutes: 1))),
      ], kWxNow);
      expect([for (final x in a) x.id], ['t1', 't2', 'r']);
      expect(topLevel(a), AlertLevel.warning);
      expect(topLevel(const []), AlertLevel.none);
    });

    test('a cached alert past its end is gone, offline or not', () async {
      var t = kWxNow;
      final store = MemoryWeatherStore();
      final w = fakeWeather(
          clock: () => t,
          store: store,
          primary: FakeWeatherProvider(alertList: [
            wxAlert('Tornado Warning',
                expires: kWxNow.add(const Duration(minutes: 30)))
          ]));
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.active, hasLength(1));
      await pumpEventQueue();
      // A new run, offline, 31 minutes later: the cache has it, but it is
      // over.
      t = kWxNow.add(const Duration(minutes: 31));
      final again = fakeWeather(
          clock: () => t,
          store: store,
          online: () async => false,
          primary: FakeWeatherProvider());
      await again.load();
      expect(again.allAlerts, hasLength(1));
      expect(again.active, isEmpty);
      expect(again.level, AlertLevel.none);
      expect(again.pending, isNull);
    });
  });

  group('announce once', () {
    final t0 = kWxNow;
    final warn = wxAlert('Tornado Warning', id: 'a1');

    test('a warning is announced the first time only', () {
      final tr = AlertTracker();
      expect(tr.update([warn], t0), [warn]);
      expect(tr.isPending('a1'), isTrue);
      expect(tr.update([warn], t0.add(const Duration(minutes: 5))), isEmpty);
      tr.acknowledge('a1');
      expect(tr.update([warn], t0.add(const Duration(minutes: 10))), isEmpty);
      expect(tr.isPending('a1'), isFalse);
    });

    test('an update at the same level is not re-announced', () {
      final tr = AlertTracker()..update([warn], t0);
      tr.acknowledge('a1');
      final upd = wxAlert('Tornado Warning',
          id: 'a2', messageType: 'Update', references: ['a1']);
      expect(tr.update([upd], t0.add(const Duration(minutes: 5))), isEmpty);
      expect(tr.isPending('a2'), isFalse);
    });

    test('an update of a still-pending one stays pending', () {
      final tr = AlertTracker()..update([warn], t0);
      final upd = wxAlert('Tornado Warning', id: 'a2', references: ['a1']);
      expect(tr.update([upd], t0), isEmpty);
      expect(tr.isPending('a2'), isTrue);
      expect(tr.isPending('a1'), isFalse);
    });

    test('an upgrade (watch to warning) is announced again', () {
      final tr = AlertTracker();
      final watch = wxAlert('Hurricane Watch',
          id: 'h1', severity: 'Severe', urgency: 'Future');
      expect(watch.level, AlertLevel.advisory);
      expect(tr.update([watch], t0), isEmpty);
      final up = wxAlert('Hurricane Warning', id: 'h2', references: ['h1']);
      expect(tr.update([up], t0), [up]);
    });

    test('advisories are never announced', () {
      final tr = AlertTracker();
      expect(
          tr.update([wxAlert('Rip Current Statement', id: 'r')], t0), isEmpty);
    });

    test('cleared when it expires or is cancelled', () {
      final tr = AlertTracker()..update([warn], t0);
      expect(tr.isPending('a1'), isTrue);
      tr.update(const [], t0.add(const Duration(minutes: 50)));
      expect(tr.isPending('a1'), isFalse);
    });

    test('survives a restart (no second announcement)', () {
      final tr = AlertTracker()..update([warn], t0);
      tr.acknowledge('a1');
      final again = AlertTracker()
        ..loadJson(jsonDecode(jsonEncode(tr.toJson())));
      expect(again.update([warn], t0), isEmpty);
    });

    test('old ids are forgotten after three days', () {
      final tr = AlertTracker()..update([warn], t0);
      tr.update(const [], t0.add(const Duration(days: 4)));
      expect(tr.update([warn], t0.add(const Duration(days: 4))), [warn]);
    });
  });

  group('driving safety: never a modal while moving', () {
    test('a pending warning is a banner moving, a takeover parked', () {
      expect(alertSurface(moving: true, pending: AlertLevel.warning),
          AlertSurface.banner);
      expect(alertSurface(moving: false, pending: AlertLevel.warning),
          AlertSurface.takeover);
    });

    test('moving never gives a takeover, whatever the level', () {
      for (final l in [null, ...AlertLevel.values]) {
        expect(alertSurface(moving: true, pending: l),
            isNot(AlertSurface.takeover));
      }
    });

    test('below warning: nothing over the pane', () {
      for (final l in [
        null,
        AlertLevel.none,
        AlertLevel.minor,
        AlertLevel.advisory
      ]) {
        expect(alertSurface(moving: false, pending: l), AlertSurface.none);
      }
    });
  });

  group('status slot', () {
    test('faults as before; weather is its own item', () {
      var s = statusAlerts(faults: 0, alarms: 0, weather: AlertLevel.none);
      expect(s.isEmpty, isTrue);
      s = statusAlerts(faults: 2, alarms: 1, weather: AlertLevel.none);
      expect(s.fault, FaultTone.fault);
      expect(s.weather, isNull);
      s = statusAlerts(faults: 0, alarms: 1, weather: AlertLevel.none);
      expect(s.fault, FaultTone.alarm);
    });

    test('weather alone takes its own colour', () {
      expect(
          statusAlerts(faults: 0, alarms: 0, weather: AlertLevel.warning)
              .weather,
          WeatherTone.warning);
      expect(
          statusAlerts(faults: 0, alarms: 0, weather: AlertLevel.advisory)
              .weather,
          WeatherTone.advisory);
      expect(
          statusAlerts(faults: 0, alarms: 0, weather: AlertLevel.minor).weather,
          isNull);
    });

    test('a fault wins the colour: the weather icon goes quiet', () {
      final s = statusAlerts(faults: 1, alarms: 0, weather: AlertLevel.warning);
      expect(s.fault, FaultTone.fault);
      expect(s.weather, WeatherTone.muted);
      expect(
          statusAlerts(faults: 0, alarms: 2, weather: AlertLevel.advisory)
              .weather,
          WeatherTone.muted);
    });
  });

  group('polling and back-off', () {
    test('backoff: 1, 2, 4... minutes, capped at the interval', () {
      expect(retryBackoff(0, kAlertsEvery), kAlertsEvery);
      expect(retryBackoff(1, kAlertsEvery), const Duration(minutes: 1));
      expect(retryBackoff(2, kAlertsEvery), const Duration(minutes: 2));
      expect(retryBackoff(3, kAlertsEvery), const Duration(minutes: 4));
      expect(retryBackoff(4, kAlertsEvery), kAlertsEvery);
      expect(retryBackoff(9, kForecastEvery), kForecastEvery);
    });

    test('PollTrack: due first, then every interval', () {
      final p = PollTrack();
      expect(p.due(kWxNow, kAlertsEvery), isTrue);
      p.ok(kWxNow);
      expect(
          p.due(kWxNow.add(const Duration(minutes: 4)), kAlertsEvery), isFalse);
      expect(p.due(kWxNow.add(kAlertsEvery), kAlertsEvery), isTrue);
      p.failed(kWxNow);
      expect(p.due(kWxNow.add(const Duration(seconds: 59)), kAlertsEvery),
          isFalse);
      expect(
          p.due(kWxNow.add(const Duration(minutes: 1)), kAlertsEvery), isTrue);
    });

    test('alerts every 5 min, forecast every 30', () async {
      var t = kWxNow;
      final p = FakeWeatherProvider();
      final w = fakeWeather(clock: () => t, primary: p);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect((p.forecasts, p.alertCalls), (1, 1));
      t = t.add(const Duration(minutes: 2));
      await w.tick();
      expect((p.forecasts, p.alertCalls), (1, 1));
      t = t.add(const Duration(minutes: 3));
      await w.tick();
      expect((p.forecasts, p.alertCalls), (1, 2));
      t = kWxNow.add(const Duration(minutes: 30));
      await w.tick();
      expect((p.forecasts, p.alertCalls), (2, 3));
    });

    test('errors back off; the cached report stays', () async {
      var t = kWxNow;
      final p = FakeWeatherProvider();
      final w = fakeWeather(clock: () => t, primary: p);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      final first = w.report;
      p.fail = const SocketException('down');
      t = t.add(kForecastEvery);
      await w.tick();
      expect(w.report, same(first));
      expect(w.error, isNotNull);
      expect(w.alertsTrack.failures, 1);
      final calls = p.alertCalls;
      t = t.add(const Duration(seconds: 30));
      await w.tick();
      expect(p.alertCalls, calls, reason: 'still backing off');
      t = t.add(const Duration(seconds: 31));
      await w.tick();
      expect(p.alertCalls, calls + 1);
      p.fail = null;
      t = t.add(const Duration(minutes: 2));
      await w.tick();
      expect(w.alertsTrack.failures, 0);
    });

    test('offline: no request, no failure counted', () async {
      var online = false;
      final p = FakeWeatherProvider();
      final w = fakeWeather(
          clock: () => kWxNow, primary: p, online: () async => online);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(p.forecasts, 0);
      expect(w.offline, isTrue);
      expect(w.state, WeatherState.offline);
      expect(w.forecastTrack.failures, 0);
      online = true;
      await w.tick();
      expect(p.forecasts, 1);
      expect(w.state, WeatherState.ready);
    });

    test('a new place 3 km+ away refetches at once', () async {
      var t = kWxNow;
      final p = FakeWeatherProvider();
      final w = fakeWeather(clock: () => t, primary: p);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      t = t.add(const Duration(minutes: 1));
      w.setFix(kKeyWest.lat + .01, kKeyWest.lon);
      await w.tick();
      expect(p.forecasts, 1, reason: '1 km: same forecast');
      w.setFix(kKeyWest.lat + .1, kKeyWest.lon);
      await w.tick();
      expect(p.forecasts, 2);
      // Alerts follow any move over 1 km.
      expect(p.alertCalls, 3);
    });

    test('outside NWS: Open-Meteo, and alerts not available', () async {
      final nws = FakeWeatherProvider(outside: true);
      final om = FakeWeatherProvider(source: WeatherSource.openMeteo);
      final w = fakeWeather(clock: () => kWxNow, primary: nws, fallback: om);
      w.setFix(kNassau.lat, kNassau.lon);
      await w.tick();
      expect(w.report!.source, WeatherSource.openMeteo);
      expect(w.alertsSupported, isFalse);
      expect(nws.alertCalls, 0);
      // Next time straight to Open-Meteo.
      await w.tick();
      expect(nws.forecasts, 1);
    });
  });

  group('cache and staleness', () {
    test(
        'review 2026-12-14 (Codex probe) delayed cache write preserves newest snapshot',
        () async {
      final store = _DelayedFirstWrite();
      final w = fakeWeather(clock: () => kWxNow, store: store);
      w.setFix(24.5, -81.8);
      w.units = const WeatherUnits(temp: TempUnit.c);
      await pumpEventQueue();
      store.release.complete();
      await pumpEventQueue();
      w.dispose();
      final restored = fakeWeather(clock: () => kWxNow, store: store);
      await restored.load();
      expect(restored.units.temp, TempUnit.c);
      restored.dispose();
    });
    test('round trip: report, alerts, units, last fix', () async {
      final store = MemoryWeatherStore();
      final w = fakeWeather(
          clock: () => kWxNow,
          store: store,
          primary: FakeWeatherProvider(
              alertList: [wxAlert('Tornado Warning', id: 'a1')]));
      w.setFix(24.555123, -81.780456);
      w.units = const WeatherUnits(temp: TempUnit.c, wind: WindUnit.kmh);
      await w.tick();
      await pumpEventQueue();
      final again = fakeWeather(clock: () => kWxNow, store: store);
      await again.load();
      expect(again.fix, const GeoPoint(24.555, -81.78));
      expect(again.fixLive, isFalse);
      expect(again.units.temp, TempUnit.c);
      expect(again.report!.place, 'Key West, FL');
      expect(again.report!.hourly, hasLength(w.report!.hourly.length));
      expect(again.active.single.id, 'a1');
      expect(again.pending?.id, 'a1');
      // Only the rounded fix is stored.
      expect(jsonEncode(store.data), isNot(contains('24.555123')));
    });

    test('stale after 2 h, alerts stale after 15 min', () async {
      var t = kWxNow;
      final w = fakeWeather(clock: () => t, primary: FakeWeatherProvider());
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      await w.tick();
      expect(w.stale, isFalse);
      expect(w.alertsStale, isFalse);
      t = t.add(const Duration(minutes: 16));
      expect(w.alertsStale, isTrue);
      t = kWxNow.add(const Duration(hours: 2, minutes: 1));
      expect(w.stale, isTrue);
      expect(agoText(kWxNow, t), '2 h ago');
      expect(
          agoText(kWxNow, kWxNow.add(const Duration(minutes: 4))), '4 min ago');
    });

    test('states: no fix, loading, ready; none without a service', () async {
      expect(WeatherService.none().state, WeatherState.unavailable);
      final w =
          fakeWeather(clock: () => kWxNow, primary: FakeWeatherProvider());
      expect(w.state, WeatherState.noFix);
      w.setFix(kKeyWest.lat, kKeyWest.lon);
      expect(w.state, WeatherState.loading);
      await w.tick();
      expect(w.state, WeatherState.ready);
    });

    test('context keys for the theme', () async {
      final w = await readyWeather(alerts: [wxAlert('Tornado Watch')]);
      final c = w.context;
      expect(c['weather.tempF'], closeTo(80.6, .01));
      expect(c['weather.condition'], 'clear');
      expect(c['weather.precipChancePct'], 35);
      expect(c['weather.gustMph'], closeTo(24.16, .01));
      expect(c['weather.alertLevel'], 'advisory');
      expect(c['weather.updatedAt'], kWxNow.toIso8601String());
      expect(c['weather.stale'], isFalse);
    });
  });

  test('units: °F/mph by default, switchable', () {
    const u = WeatherUnits();
    expect(u.deg(27), '81°');
    expect(u.windText(38.88), '24 mph');
    final m = u.copyWith(temp: TempUnit.c, wind: WindUnit.kmh);
    expect(m.deg(27), '27°');
    expect(m.windText(38.88), '39 km/h');
    expect(u.deg(null), '—');
  });
}

class _DelayedFirstWrite extends MemoryWeatherStore {
  final release = Completer<void>();
  bool first = true;
  @override
  Future<void> write(Map<String, Object?> data) async {
    if (first) {
      first = false;
      await release.future;
    }
    await super.write(data);
  }
}
