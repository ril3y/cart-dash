import 'dart:convert';
import 'dart:io';

import 'package:cart_dash/src/weather/weather_alerts.dart';
import 'package:cart_dash/src/weather/weather_model.dart';
import 'package:cart_dash/src/weather/weather_providers.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:location_source/location_source.dart' show simLoop;

/// Weather test data. The NWS and Open-Meteo samples in
/// test/fixtures/weather were recorded on 2026-10-26 for public example
/// places only (Key West, FL for NWS; Nassau, Bahamas for Open-Meteo,
/// outside NWS coverage). Never the owner's position.

/// Half an hour into the first hour of the recorded hourly forecast.
final kWxNow = DateTime.utc(2026, 10, 26, 23, 30);

/// Key West (public): the recorded NWS point.
const kKeyWest = GeoPoint(24.555, -81.78);

/// Nassau (public): outside NWS coverage.
const kNassau = GeoPoint(25.06, -77.35);

Object? wxFixture(String name) =>
    jsonDecode(File('test/fixtures/weather/$name').readAsStringSync());

/// The recorded Key West report, built as NwsProvider builds it.
WeatherReport sampleWeather(
    {DateTime? now, DateTime? fetchedAt, bool station = true}) {
  final t = now ?? kWxNow;
  return composeNws(
    at: GeoPoint.rounded(kKeyWest.lat, kKeyWest.lon),
    point: NwsParse.point(wxFixture('nws_points_keywest.json')),
    now: t,
    fetchedAt: fetchedAt ?? t,
    hours: NwsParse.hourly(wxFixture('nws_hourly_keywest.json')),
    days: NwsParse.daily(wxFixture('nws_forecast_keywest.json')),
    grid: wxFixture('nws_grid_keywest.json'),
    observation: station
        ? NwsParse.observation(wxFixture('nws_observation_keyw.json'))
        : null,
  );
}

/// A synthetic alert (CAP fields as NWS sends them).
WeatherAlert wxAlert(
  String event, {
  String id = 'urn:test:1',
  String severity = 'Moderate',
  String urgency = 'Expected',
  String certainty = 'Likely',
  String messageType = 'Alert',
  DateTime? ends,
  DateTime? expires,
  List<String> references = const [],
  bool marine = false,
  String? vtec,
  bool noEnd = false,
}) =>
    WeatherAlert(
      id: id,
      event: event,
      headline: '$event issued October 26 at 7:12PM EDT by NWS Key West FL',
      area: 'Monroe Lower Keys',
      severity: severity,
      urgency: urgency,
      certainty: certainty,
      messageType: messageType,
      effective: kWxNow.subtract(const Duration(minutes: 18)),
      expires:
          noEnd ? null : expires ?? kWxNow.add(const Duration(minutes: 45)),
      ends: ends,
      description: 'At 7:10 PM EDT, a severe thunderstorm was located over '
          'Key West, moving northeast at 20 mph.\n\nHAZARD...60 mph wind '
          'gusts.\n\nIMPACT...Expect damage to roofs, siding, and trees.',
      instruction: 'For your protection move to an interior room on the '
          'lowest floor of a building.',
      sender: 'NWS Key West FL',
      references: references,
      vtecAction: vtec,
      marine: marine,
    );

/// A provider that answers from memory and counts calls.
class FakeWeatherProvider implements WeatherProvider {
  FakeWeatherProvider({
    this.source = WeatherSource.nws,
    WeatherReport? report,
    this.alertList = const [],
    this.outside = false,
  }) : report = report ?? sampleWeather();

  @override
  final WeatherSource source;
  WeatherReport report;
  List<WeatherAlert> alertList;
  bool outside;

  /// Throw this on the next calls (an outage).
  Object? fail;

  /// Thrown by forecasts only (alerts still answer).
  Object? failForecastOnly;

  /// Alert checks answer only in part ([AlertFetch.complete] false).
  bool partial = false;

  /// Added to the fetch time it reports (a provider on a skewed clock).
  Duration clockSkew = Duration.zero;

  /// Runs before an alert check answers (the cart moving meanwhile).
  void Function()? beforeAlertsAnswer;
  int forecasts = 0;
  int alertCalls = 0;
  final points = <GeoPoint>[];

  @override
  Future<WeatherReport> forecast(GeoPoint at, DateTime now) async {
    forecasts++;
    points.add(at);
    if (outside) throw const OutsideCoverage('test');
    // Rethrows whatever the test injects, Errors and Exceptions alike.
    // ignore: only_throw_errors
    if (fail != null) throw fail!;
    // ignore: only_throw_errors
    if (failForecastOnly != null) throw failForecastOnly!;
    return WeatherReport(
      source: source,
      fetchedAt: now.add(clockSkew),
      at: at,
      now: report.now,
      hourly: report.hourly,
      daily: report.daily,
      place: report.place,
      timeZone: report.timeZone,
    );
  }

  @override
  Future<AlertFetch> alerts(GeoPoint at) async {
    alertCalls++;
    if (outside) throw const OutsideCoverage('test');
    // Rethrows whatever the test injects, Errors and Exceptions alike.
    // ignore: only_throw_errors
    if (fail != null) throw fail!;
    if (!source.alerts) throw UnsupportedError('no alerts');
    beforeAlertsAnswer?.call();
    return AlertFetch(alertList, complete: !partial);
  }
}

/// A service on [clock] with [primary] (and [fallback]), always online
/// unless [online] says otherwise; polled by hand.
WeatherService fakeWeather({
  required DateTime Function() clock,
  WeatherProvider? primary,
  WeatherProvider? fallback,
  WeatherStore? store,
  Future<bool> Function()? online,
}) =>
    WeatherService(
      primary: primary,
      fallback: fallback,
      store: store ?? MemoryWeatherStore(),
      online: online ?? () async => true,
      clock: clock,
      autoPoll: false,
    );

/// A ready service with [alerts] fetched at [kWxNow], for the test bus's
/// simulated GPS position (alerts follow where the cart is; the forecast
/// is still the Key West fixture).
Future<WeatherService> readyWeather(
    {List<WeatherAlert> alerts = const [],
    DateTime Function()? clock,
    WeatherSource source = WeatherSource.nws}) async {
  final w = fakeWeather(
      clock: clock ?? () => kWxNow,
      primary: FakeWeatherProvider(source: source, alertList: alerts));
  final (lat, lon) = simLoop()[4];
  w.setFix(lat, lon);
  await w.tick();
  return w;
}

AlertLevel levelOf(String event,
        {String severity = 'Moderate',
        String urgency = 'Expected',
        String certainty = 'Likely',
        bool marine = false}) =>
    wxAlert(event,
            severity: severity,
            urgency: urgency,
            certainty: certainty,
            marine: marine)
        .level;
