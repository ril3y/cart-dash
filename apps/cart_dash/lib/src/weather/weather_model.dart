import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Weather data as the Weather app, its Home widgets and the status bar use
/// it, whichever service it came from (docs/specs/2026-10-26-weather-app.md).
///
/// Everything is kept in one set of units (°C, km/h, %) and converted only
/// for display ([WeatherUnits]), so switching °F/°C never needs a refetch.
/// Instants are plain UTC `DateTime`s; labels go through `displayClock`.

/// What the sky is doing, as the art draws it. Each service's own codes
/// (NWS icon names, Open-Meteo WMO codes) map onto these.
enum WeatherCondition {
  clear,
  partlyCloudy,
  cloudy,
  fog,
  drizzle,
  rain,
  storm,
  snow,
  windy;

  /// A plain label when the service gives none.
  String get label => switch (this) {
        clear => 'Clear',
        partlyCloudy => 'Partly cloudy',
        cloudy => 'Cloudy',
        fog => 'Fog',
        drizzle => 'Drizzle',
        rain => 'Rain',
        storm => 'Thunderstorms',
        snow => 'Snow',
        windy => 'Windy',
      };

  /// Precipitation of some kind (the art's rain or snow layer).
  bool get wet => this == drizzle || this == rain || this == storm;
}

/// A position as sent to a weather service: rounded to [decimals] places
/// (2 = about 1.1 km north-south, 1 km east-west at 27° N). The cart's real
/// fix never leaves the unit.
@immutable
class GeoPoint {
  const GeoPoint(this.lat, this.lon);

  /// [lat]/[lon] rounded for a request.
  factory GeoPoint.rounded(double lat, double lon, [int decimals = 2]) =>
      GeoPoint(roundCoord(lat, decimals), roundCoord(lon, decimals));

  final double lat;
  final double lon;

  /// "24.56,-81.78": the form api.weather.gov takes (it redirects anything
  /// with more than four decimals).
  String get query => '${_trim(lat)},${_trim(lon)}';

  static String _trim(double v) {
    var s = v.toStringAsFixed(4);
    while (s.contains('.') && (s.endsWith('0') || s.endsWith('.'))) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// Great-circle distance in km.
  double kmTo(GeoPoint o) {
    const r = 6371.0;
    double rad(double d) => d * math.pi / 180;
    final dLat = rad(o.lat - lat), dLon = rad(o.lon - lon);
    final a = math.pow(math.sin(dLat / 2), 2) +
        math.cos(rad(lat)) *
            math.cos(rad(o.lat)) *
            math.pow(math.sin(dLon / 2), 2);
    return 2 * r * math.asin(math.min(1, math.sqrt(a)));
  }

  Map<String, Object?> toJson() => {'lat': lat, 'lon': lon};
  static GeoPoint? fromJson(Object? j) =>
      j is Map && j['lat'] is num && j['lon'] is num
          ? GeoPoint((j['lat'] as num).toDouble(), (j['lon'] as num).toDouble())
          : null;

  @override
  bool operator ==(Object other) =>
      other is GeoPoint && other.lat == lat && other.lon == lon;

  @override
  int get hashCode => Object.hash(lat, lon);

  @override
  String toString() => query;
}

/// [v] rounded to [decimals] places (never more precise than the input).
double roundCoord(double v, [int decimals = 2]) {
  final f = math.pow(10, decimals);
  return (v * f).round() / f;
}

/// Conditions now.
@immutable
class WeatherNow {
  const WeatherNow({
    required this.at,
    required this.condition,
    required this.text,
    required this.isDay,
    this.tempC,
    this.feelsLikeC,
    this.windKmh,
    this.gustKmh,
    this.windDir,
    this.humidityPct,
    this.rainNextHourPct,
    this.observed = false,
  });

  /// When it was observed (or the forecast hour it came from).
  final DateTime at;

  /// A station observation; false for a forecast or model value (only an
  /// observation is ever shown as "Observed").
  final bool observed;
  final WeatherCondition condition;

  /// The service's words ("Chance Showers And Thunderstorms").
  final String text;
  final bool isDay;
  final double? tempC;
  final double? feelsLikeC;
  final double? windKmh;
  final double? gustKmh;

  /// Compass point the wind blows from ("NE").
  final String? windDir;
  final double? humidityPct;

  /// Chance of rain in the next hour (the hourly forecast's first hour).
  final double? rainNextHourPct;

  Map<String, Object?> toJson() => {
        'at': at.toIso8601String(),
        'condition': condition.name,
        'text': text,
        'isDay': isDay,
        'tempC': tempC,
        'feelsLikeC': feelsLikeC,
        'windKmh': windKmh,
        'gustKmh': gustKmh,
        'windDir': windDir,
        'humidityPct': humidityPct,
        'rainNextHourPct': rainNextHourPct,
        'observed': observed,
      };

  static WeatherNow fromJson(Map<Object?, Object?> j) => WeatherNow(
        at: DateTime.parse(j['at'] as String),
        condition: _condition(j['condition']),
        text: j['text'] as String? ?? '',
        isDay: j['isDay'] != false,
        tempC: _num(j['tempC']),
        feelsLikeC: _num(j['feelsLikeC']),
        windKmh: _num(j['windKmh']),
        gustKmh: _num(j['gustKmh']),
        windDir: j['windDir'] as String?,
        humidityPct: _num(j['humidityPct']),
        rainNextHourPct: _num(j['rainNextHourPct']),
        // Saved before provenance was kept: not known to be an observation
        // (the forecast hour is chosen instead).
        observed: j['observed'] == true,
      );
}

/// One forecast hour.
@immutable
class HourlyPoint {
  const HourlyPoint({
    required this.start,
    required this.condition,
    required this.isDay,
    this.tempC,
    this.popPct,
  });

  final DateTime start;
  final WeatherCondition condition;
  final bool isDay;
  final double? tempC;

  /// Probability of precipitation, 0-100.
  final double? popPct;

  Map<String, Object?> toJson() => {
        'start': start.toIso8601String(),
        'condition': condition.name,
        'isDay': isDay,
        'tempC': tempC,
        'popPct': popPct,
      };

  static HourlyPoint fromJson(Map<Object?, Object?> j) => HourlyPoint(
        start: DateTime.parse(j['start'] as String),
        condition: _condition(j['condition']),
        isDay: j['isDay'] != false,
        tempC: _num(j['tempC']),
        popPct: _num(j['popPct']),
      );
}

/// One forecast day (the place's own calendar day).
@immutable
class DailyPoint {
  const DailyPoint({
    required this.date,
    required this.condition,
    required this.text,
    this.highC,
    this.lowC,
    this.popPct,
  });

  /// The local calendar day at the place (year, month, day only).
  final DateTime date;
  final WeatherCondition condition;
  final String text;

  /// Null for "tonight" when the day's high is already past.
  final double? highC;
  final double? lowC;
  final double? popPct;

  Map<String, Object?> toJson() => {
        'date': _ymd(date),
        'condition': condition.name,
        'text': text,
        'highC': highC,
        'lowC': lowC,
        'popPct': popPct,
      };

  static DailyPoint fromJson(Map<Object?, Object?> j) => DailyPoint(
        date: DateTime.parse(j['date'] as String),
        condition: _condition(j['condition']),
        text: j['text'] as String? ?? '',
        highC: _num(j['highC']),
        lowC: _num(j['lowC']),
        popPct: _num(j['popPct']),
      );
}

/// Which service a report came from.
enum WeatherSource {
  nws('National Weather Service', alerts: true),
  openMeteo('Open-Meteo', alerts: false);

  const WeatherSource(this.label, {required this.alerts});
  final String label;

  /// The service publishes official alerts for its area.
  final bool alerts;
}

/// An observation newer than this counts as "now".
const Duration kObservationMaxAge = Duration(minutes: 90);

/// An observation (or forecast hour) this far ahead of the dash's clock is
/// still believed; further ahead means the clock is behind.
const Duration kObservationAhead = Duration(minutes: 10);

/// Where the conditions shown as "now" come from.
enum CurrentKind {
  /// A station observation from the last [kObservationMaxAge].
  observed,

  /// The forecast for the hour that contains now (no recent observation).
  forecast,

  /// Neither: the report's own "now", from [WeatherNow.at]. Shown as the
  /// last report, not as current weather.
  lastKnown,
}

/// The conditions to show for a moment, and what they are.
@immutable
class CurrentWeather {
  const CurrentWeather(this.now, this.kind);
  final WeatherNow now;
  final CurrentKind kind;

  /// Current weather (observed or forecast for this hour), not a last
  /// report.
  bool get live => kind != CurrentKind.lastKnown;
}

/// A forecast as fetched: now, the next hours and the next days.
@immutable
class WeatherReport {
  const WeatherReport({
    required this.source,
    required this.fetchedAt,
    required this.at,
    required this.now,
    this.hourly = const [],
    this.daily = const [],
    this.place,
    this.timeZone,
  });

  final WeatherSource source;
  final DateTime fetchedAt;

  /// The (rounded) point it is for.
  final GeoPoint at;
  final WeatherNow now;
  final List<HourlyPoint> hourly;
  final List<DailyPoint> daily;

  /// "Key West, FL" (NWS's nearest place); null when unknown.
  final String? place;

  /// The place's IANA zone (NWS and Open-Meteo both report it).
  final String? timeZone;

  /// What to show as the weather at [t]: the observation while it is
  /// recent (and not from the future), else this hour's forecast, else the
  /// last report as such. Chosen at display time, so a report kept through
  /// failed updates moves on to the right forecast hour, and stops being
  /// shown as current when it runs out.
  CurrentWeather current(DateTime t) {
    final o = now;
    final age = t.difference(o.at);
    if (o.observed && age <= kObservationMaxAge && age >= -kObservationAhead) {
      return CurrentWeather(o, CurrentKind.observed);
    }
    for (final h in hourly) {
      final end = h.start.add(const Duration(hours: 1));
      if (!h.start.isAfter(t) && end.isAfter(t)) {
        return CurrentWeather(
            WeatherNow(
              at: h.start,
              condition: h.condition,
              text: h.condition.label,
              isDay: h.isDay,
              tempC: h.tempC,
              rainNextHourPct: h.popPct,
            ),
            CurrentKind.forecast);
      }
    }
    return CurrentWeather(o, CurrentKind.lastKnown);
  }

  /// This report as received at [at] (the service stamps receipt on its
  /// own clock, whatever clock the provider used).
  WeatherReport receivedAt(DateTime at) => WeatherReport(
        source: source,
        fetchedAt: at,
        at: this.at,
        now: now,
        hourly: hourly,
        daily: daily,
        place: place,
        timeZone: timeZone,
      );

  /// Hours from the one containing [now] on.
  List<HourlyPoint> hoursFrom(DateTime now) => [
        for (final h in hourly)
          if (h.start.add(const Duration(hours: 1)).isAfter(now)) h
      ];

  /// Days from today (by [today], the place's local date) on.
  List<DailyPoint> daysFrom(DateTime today) => [
        for (final d in daily)
          if (!d.date.isBefore(DateTime(today.year, today.month, today.day))) d
      ];

  Map<String, Object?> toJson() => {
        'source': source.name,
        // UTC with its zone ("...Z"): a saved local time with no zone is
        // read back as local, which is right for the caches written so.
        'fetchedAt': fetchedAt.toUtc().toIso8601String(),
        'at': at.toJson(),
        'now': now.toJson(),
        'hourly': [for (final h in hourly) h.toJson()],
        'daily': [for (final d in daily) d.toJson()],
        'place': place,
        'timeZone': timeZone,
      };

  static WeatherReport fromJson(Map<Object?, Object?> j) => WeatherReport(
        source: WeatherSource.values.asNameMap()[j['source']] ??
            WeatherSource.openMeteo,
        fetchedAt: DateTime.parse(j['fetchedAt'] as String),
        at: GeoPoint.fromJson(j['at']) ?? const GeoPoint(0, 0),
        now: WeatherNow.fromJson(j['now'] as Map),
        hourly: [
          for (final h in (j['hourly'] as List? ?? const []))
            HourlyPoint.fromJson(h as Map)
        ],
        daily: [
          for (final d in (j['daily'] as List? ?? const []))
            DailyPoint.fromJson(d as Map)
        ],
        place: j['place'] as String?,
        timeZone: j['timeZone'] as String?,
      );
}

/// °F or °C.
enum TempUnit {
  f('°F'),
  c('°C');

  const TempUnit(this.symbol);
  final String symbol;
}

/// mph or km/h.
enum WindUnit {
  mph('mph'),
  kmh('km/h');

  const WindUnit(this.symbol);
  final String symbol;
}

/// Display units (Weather › Settings). °F and mph by default: the owner is
/// in the US.
@immutable
class WeatherUnits {
  const WeatherUnits({this.temp = TempUnit.f, this.wind = WindUnit.mph});
  final TempUnit temp;
  final WindUnit wind;

  double temperature(double c) => temp == TempUnit.f ? c * 9 / 5 + 32 : c;
  double speed(double kmh) => wind == WindUnit.mph ? kmh / 1.609344 : kmh;

  /// "78°" (whole degrees; the unit is in the settings, not on every
  /// figure); "—" when unknown.
  String deg(double? c) => c == null ? '—' : '${temperature(c).round()}°';

  /// "14 mph"; "—" when unknown.
  String windText(double? kmh) =>
      kmh == null ? '—' : '${speed(kmh).round()} ${wind.symbol}';

  WeatherUnits copyWith({TempUnit? temp, WindUnit? wind}) =>
      WeatherUnits(temp: temp ?? this.temp, wind: wind ?? this.wind);

  Map<String, Object?> toJson() => {'temp': temp.name, 'wind': wind.name};
  static WeatherUnits fromJson(Object? j) => j is Map
      ? WeatherUnits(
          temp: TempUnit.values.asNameMap()[j['temp']] ?? TempUnit.f,
          wind: WindUnit.values.asNameMap()[j['wind']] ?? WindUnit.mph)
      : const WeatherUnits();

  @override
  bool operator ==(Object other) =>
      other is WeatherUnits && other.temp == temp && other.wind == wind;

  @override
  int get hashCode => Object.hash(temp, wind);
}

double fToC(double f) => (f - 32) * 5 / 9;
double mphToKmh(double mph) => mph * 1.609344;

String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

double? _num(Object? v) => v is num ? v.toDouble() : null;

WeatherCondition _condition(Object? name) =>
    WeatherCondition.values.asNameMap()[name] ?? WeatherCondition.cloudy;

/// "Observed 7:35 PM", "Forecast for this hour", "Last report Dec 13":
/// what [c] is, in words ([dateText] formats a past instant for the
/// display, e.g. `shortDateText`).
String currentKindText(
        CurrentWeather c, String Function(DateTime at) dateText) =>
    switch (c.kind) {
      CurrentKind.observed => 'Observed ${dateText(c.now.at)}',
      CurrentKind.forecast => 'Forecast for this hour',
      CurrentKind.lastKnown => 'Last report ${dateText(c.now.at)}',
    };

/// "updated 4 min ago", "updated 2 h ago", "updated just now".
String agoText(DateTime then, DateTime now) {
  final d = now.difference(then);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 48) return '${d.inHours} h ago';
  return '${d.inDays} days ago';
}
