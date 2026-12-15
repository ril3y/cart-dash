import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'weather_alerts.dart';
import 'weather_model.dart';

/// Where weather comes from. Plain HTTP, no keys; endpoints verified live
/// on 2026-10-26 (docs/specs/2026-10-26-weather-app.md, "Sources").
///
/// - [NwsProvider]: api.weather.gov, the US National Weather Service:
///   forecast, hourly, gridpoint data, the nearest station's latest
///   observation, and official alerts for the point plus the nearby marine
///   zones.
/// - [OpenMeteoProvider]: api.open-meteo.com, anywhere: forecast only.

/// Contact in the User-Agent, as api.weather.gov asks. A placeholder: the
/// owner's address never goes into the repo.
const String kWeatherContact = 'cartdash@example.invalid';

/// api.weather.gov requires a descriptive User-Agent.
const String kWeatherUserAgent = 'CartDash (head unit) $kWeatherContact';

/// The point is outside the service's area (NWS answers 404 InvalidPoint
/// off US soil and waters).
class OutsideCoverage implements Exception {
  const OutsideCoverage(this.detail);
  final String detail;
  @override
  String toString() => 'OutsideCoverage: $detail';
}

/// An HTTP answer that is not a 200.
class WeatherHttpException implements Exception {
  const WeatherHttpException(this.status, this.url, [this.problem]);
  final int status;
  final Uri url;

  /// NWS problem type (`.../problems/InvalidPoint`), when given.
  final String? problem;
  @override
  String toString() => 'HTTP $status for ${url.path}';
}

/// A forecast (and maybe alerts) source.
abstract class WeatherProvider {
  WeatherSource get source;

  /// The forecast at [at] (already rounded), with hours from [now] on.
  Future<WeatherReport> forecast(GeoPoint at, DateTime now);

  /// Alerts for [at] (in force or not; the caller filters by time), and
  /// whether every part of the check answered. Throws when nothing did,
  /// and [UnsupportedError] when [source] has none.
  Future<AlertFetch> alerts(GeoPoint at);
}

/// GETs JSON with the Cart Dash User-Agent and a timeout. `http`'s IO
/// client asks for and unpacks gzip, which keeps the hourly forecast small
/// on the phone's hotspot.
class WeatherHttp {
  WeatherHttp(this.client, {this.timeout = const Duration(seconds: 15)});
  final http.Client client;
  final Duration timeout;

  Future<Object?> getJson(Uri url,
      {String accept = 'application/geo+json'}) async {
    final res = await client.get(url, headers: {
      'User-Agent': kWeatherUserAgent,
      'Accept': accept,
    }).timeout(timeout);
    if (res.statusCode != 200) {
      String? problem;
      try {
        final j = jsonDecode(res.body);
        if (j is Map) problem = j['type'] as String?;
      } on Object {
        // Not JSON: the status says enough.
      }
      throw WeatherHttpException(res.statusCode, url, problem);
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }
}

// ---------------------------------------------------------------------------
// National Weather Service
// ---------------------------------------------------------------------------

/// What `/points/{lat},{lon}` says about a point.
class NwsPoint {
  const NwsPoint({
    required this.forecast,
    required this.forecastHourly,
    required this.gridData,
    required this.stations,
    this.forecastZone,
    this.county,
    this.place,
    this.timeZone,
  });

  final Uri forecast;
  final Uri forecastHourly;
  final Uri gridData;
  final Uri stations;

  /// Public forecast zone id ("FLZ078"): rip current, coastal flood and
  /// beach products are issued for these.
  final String? forecastZone;

  /// County zone id ("FLC087").
  final String? county;

  /// "Key West, FL".
  final String? place;
  final String? timeZone;
}

/// The NWS parsers, as plain functions over decoded JSON (the tests feed
/// them responses recorded from api.weather.gov).
abstract final class NwsParse {
  static String? _zoneId(Object? url) {
    if (url is! String || url.isEmpty) return null;
    return url.split('/').last;
  }

  static NwsPoint point(Object? json) {
    final p = (json as Map)['properties'] as Map;
    Uri u(String k) => Uri.parse(p[k] as String);
    final rel = (p['relativeLocation'] as Map?)?['properties'] as Map?;
    final city = rel?['city'] as String?, state = rel?['state'] as String?;
    return NwsPoint(
      forecast: u('forecast'),
      forecastHourly: u('forecastHourly'),
      gridData: u('forecastGridData'),
      stations: u('observationStations'),
      forecastZone: _zoneId(p['forecastZone']),
      county: _zoneId(p['county']),
      place: city == null ? null : (state == null ? city : '$city, $state'),
      timeZone: p['timeZone'] as String?,
    );
  }

  /// Condition from an NWS icon URL: `.../icons/land/night/tsra_hi,40/
  /// tsra_hi,30?size=medium` -> storm. The first code wins.
  static (WeatherCondition, bool isDay)? icon(Object? url) {
    if (url is! String) return null;
    final u = Uri.tryParse(url);
    if (u == null) return null;
    final seg = u.pathSegments;
    final i = seg.indexWhere((s) => s == 'day' || s == 'night');
    if (i < 0 || i + 1 >= seg.length) return null;
    final code = seg[i + 1].split(',').first;
    return (iconCode(code), seg[i] == 'day');
  }

  /// One NWS icon code (api.weather.gov/icons) as a condition.
  static WeatherCondition iconCode(String code) => switch (code) {
        'skc' || 'hot' || 'cold' => WeatherCondition.clear,
        'few' || 'sct' => WeatherCondition.partlyCloudy,
        'bkn' || 'ovc' => WeatherCondition.cloudy,
        'wind_skc' ||
        'wind_few' ||
        'wind_sct' ||
        'wind_bkn' ||
        'wind_ovc' =>
          WeatherCondition.windy,
        'fog' || 'haze' || 'smoke' || 'dust' => WeatherCondition.fog,
        'rain' || 'rain_showers' || 'rain_showers_hi' => WeatherCondition.rain,
        'tsra' || 'tsra_sct' || 'tsra_hi' => WeatherCondition.storm,
        'tornado' || 'hurricane' || 'tropical_storm' => WeatherCondition.storm,
        'snow' ||
        'rain_snow' ||
        'rain_sleet' ||
        'snow_sleet' ||
        'fzra' ||
        'rain_fzra' ||
        'snow_fzra' ||
        'sleet' ||
        'blizzard' =>
          WeatherCondition.snow,
        _ => WeatherCondition.cloudy,
      };

  /// The larger number in "15 mph" / "10 to 20 mph", in km/h.
  static double? windText(Object? s) {
    if (s is! String) return null;
    final n = RegExp(r'\d+(\.\d+)?')
        .allMatches(s)
        .map((m) => double.parse(m.group(0)!))
        .toList();
    if (n.isEmpty) return null;
    final v = n.reduce(math.max);
    if (s.endsWith('km/h')) return v;
    if (s.endsWith('mph')) return mphToKmh(v);
    return null;
  }

  static double? _pct(Object? q) => switch (q) {
        {'value': final num v} => v.toDouble(),
        _ => null,
      };

  /// A `{unitCode, value}` quantity in °C (wmoUnit:degC or degF).
  static double? tempC(Object? q) => switch (q) {
        {'unitCode': final String u, 'value': final num v} =>
          gridTempC(v.toDouble(), u),
        _ => null,
      };

  /// A speed quantity in km/h (wmoUnit:km_h-1 or m_s-1).
  static double? speedKmh(Object? q) => switch (q) {
        {'unitCode': final String u, 'value': final num v} =>
          gridSpeedKmh(v.toDouble(), u),
        _ => null,
      };

  static double? _periodTempC(Map<Object?, Object?> p) {
    final t = p['temperature'];
    if (t is num) {
      return switch (p['temperatureUnit']) {
        'C' => t.toDouble(),
        'F' => fToC(t.toDouble()),
        _ => null,
      };
    }
    return tempC(t);
  }

  /// `/gridpoints/.../forecast/hourly` periods as hours.
  static List<HourlyPoint> hourly(Object? json, {int max = 48}) {
    final periods = ((json as Map)['properties'] as Map)['periods'] as List;
    final out = <HourlyPoint>[];
    for (final p in periods.cast<Map<Object?, Object?>>()) {
      final ic = icon(p['icon']);
      out.add(HourlyPoint(
        start: DateTime.parse(p['startTime'] as String),
        condition: ic?.$1 ?? WeatherCondition.cloudy,
        isDay: p['isDaytime'] as bool? ?? ic?.$2 ?? true,
        tempC: _periodTempC(p),
        popPct: _pct(p['probabilityOfPrecipitation']),
      ));
      if (out.length >= max) break;
    }
    return out;
  }

  /// `/gridpoints/.../forecast` (12-hour periods) as days: the day period
  /// gives the high, the night after it the low; a day that starts with
  /// "Tonight" has only a low.
  static List<DailyPoint> daily(Object? json, {int max = 7}) {
    final periods = ((json as Map)['properties'] as Map)['periods'] as List;
    final days = <String, Map<String, Object?>>{};
    for (final p in periods.cast<Map<Object?, Object?>>()) {
      // The office's own calendar date, from the offset-carrying string.
      final key = (p['startTime'] as String).substring(0, 10);
      final d = days.putIfAbsent(key, () => {});
      final t = _periodTempC(p);
      final pop = _pct(p['probabilityOfPrecipitation']);
      final ic = icon(p['icon']);
      final day = p['isDaytime'] == true;
      if (day) {
        d['high'] = t;
        d['cond'] = ic?.$1;
        d['text'] = p['shortForecast'];
      } else {
        d['low'] = t;
        d['cond'] ??= ic?.$1;
        d['text'] ??= p['shortForecast'];
      }
      // Doubles throughout: max(0, 0.0) would keep the int 0, and the next
      // period's read would fail the whole forecast.
      if (pop != null) d['pop'] = math.max((d['pop'] as double?) ?? 0.0, pop);
    }
    return [
      for (final e in days.entries.take(max))
        DailyPoint(
          date: DateTime.parse(e.key),
          condition:
              e.value['cond'] as WeatherCondition? ?? WeatherCondition.cloudy,
          text: e.value['text'] as String? ?? '',
          highC: e.value['high'] as double?,
          lowC: e.value['low'] as double?,
          popPct: e.value['pop'] as double?,
        )
    ];
  }

  /// A gridpoint layer's value at [t] (`validTime` is "start/ISO
  /// duration"), converted by [convert]; null when no interval covers it.
  static double? gridAt(Object? json, String layer, DateTime t,
      {double? Function(double v, String unit)? convert}) {
    final props = (json as Map)['properties'] as Map?;
    final l = props?[layer] as Map?;
    if (l == null) return null;
    final unit = l['uom'] as String? ?? '';
    for (final v
        in (l['values'] as List? ?? const []).cast<Map<Object?, Object?>>()) {
      final vt = v['validTime'] as String?;
      final val = v['value'];
      if (vt == null || val is! num) continue;
      final slash = vt.indexOf('/');
      if (slash < 0) continue;
      final start = DateTime.parse(vt.substring(0, slash));
      final end = start.add(isoDuration(vt.substring(slash + 1)));
      if (!t.isBefore(start) && t.isBefore(end)) {
        final d = val.toDouble();
        return convert == null ? d : convert(d, unit);
      }
    }
    return null;
  }

  static double? gridTempC(double v, String unit) => switch (unit) {
        'wmoUnit:degC' => v,
        'wmoUnit:degF' => fToC(v),
        _ => null,
      };
  static double? gridSpeedKmh(double v, String unit) => switch (unit) {
        'wmoUnit:km_h-1' => v,
        'wmoUnit:m_s-1' => v * 3.6,
        _ => null,
      };

  /// "PT3H", "P1DT6H", "PT30M" as a Duration (years and months are not
  /// used by NWS validTimes).
  static Duration isoDuration(String s) {
    final m = RegExp(r'^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$')
        .firstMatch(s);
    if (m == null) return Duration.zero;
    int g(int i) => int.tryParse(m.group(i) ?? '') ?? 0;
    return Duration(days: g(1), hours: g(2), minutes: g(3), seconds: g(4));
  }

  /// `/stations/{id}/observations/latest`.
  static ({
    DateTime at,
    String text,
    WeatherCondition? condition,
    bool? isDay,
    double? tempC,
    double? feelsLikeC,
    double? windKmh,
    double? gustKmh,
    double? humidityPct,
  }) observation(Object? json) {
    final p = (json as Map)['properties'] as Map;
    final ic = icon(p['icon']);
    return (
      at: DateTime.parse(p['timestamp'] as String),
      text: (p['textDescription'] as String? ?? '').trim(),
      condition: ic?.$1,
      isDay: ic?.$2,
      tempC: tempC(p['temperature']),
      feelsLikeC: tempC(p['heatIndex']) ?? tempC(p['windChill']),
      windKmh: speedKmh(p['windSpeed']),
      gustKmh: speedKmh(p['windGust']),
      humidityPct: _pct(p['relativeHumidity']),
    );
  }

  /// `/alerts/active` features, with each alert's UGC zone codes.
  static List<(WeatherAlert, List<String>)> alerts(Object? json) {
    final out = <(WeatherAlert, List<String>)>[];
    for (final f in ((json as Map)['features'] as List? ?? const [])
        .cast<Map<Object?, Object?>>()) {
      final p = f['properties'] as Map;
      DateTime? t(String k) => DateTime.tryParse(p[k] as String? ?? '');
      final params = p['parameters'] as Map? ?? const {};
      final vtec = (params['VTEC'] as List?)?.firstOrNull as String?;
      final ugc = [
        for (final z in ((p['geocode'] as Map?)?['UGC'] as List? ?? const []))
          '$z'
      ];
      final nwsHeadline =
          (params['NWSheadline'] as List?)?.firstOrNull as String?;
      out.add((
        WeatherAlert(
          id: p['id'] as String,
          event: p['event'] as String? ?? 'Weather alert',
          headline: (p['headline'] as String?) ?? nwsHeadline ?? '',
          area: p['areaDesc'] as String? ?? '',
          severity: p['severity'] as String? ?? 'Unknown',
          urgency: p['urgency'] as String? ?? 'Unknown',
          certainty: p['certainty'] as String? ?? 'Unknown',
          status: p['status'] as String? ?? 'Actual',
          messageType: p['messageType'] as String? ?? 'Alert',
          sent: t('sent'),
          effective: t('effective'),
          onset: t('onset'),
          expires: t('expires'),
          ends: t('ends'),
          description: (p['description'] as String? ?? '').trim(),
          instruction: (p['instruction'] as String? ?? '').trim(),
          sender: p['senderName'] as String? ?? 'National Weather Service',
          references: [
            for (final r in (p['references'] as List? ?? const []))
              if (r is Map && r['identifier'] is String)
                r['identifier'] as String
          ],
          vtecAction: vtecAction(vtec),
        ),
        ugc,
      ));
    }
    return out;
  }

  /// "/O.CON.KKEY.CF.Y.0004.000000T0000Z-261027T0900Z/" -> "CON".
  static String? vtecAction(String? vtec) {
    if (vtec == null) return null;
    final parts = vtec.replaceAll('/', '').split('.');
    return parts.length > 1 ? parts[1] : null;
  }

  /// `/zones?type=marine&point=` ids.
  static List<String> zoneIds(Object? json) => [
        for (final f in ((json as Map)['features'] as List? ?? const [])
            .cast<Map<Object?, Object?>>())
          if ((f['properties'] as Map?)?['id'] case final String id) id
      ];
}

/// api.weather.gov. Per refresh: `/points` once per rounded point (cached
/// for [pointTtl]), then the forecast, hourly forecast, gridpoint data and
/// the nearest station's latest observation. Alerts: `/alerts/active?point=`
/// plus `?zone=` for the point's land forecast zone and the marine zones
/// within about 9 km (a land point is in no marine zone, and small craft,
/// gale and special marine warnings are issued only for those).
class NwsProvider implements WeatherProvider {
  NwsProvider(http.Client client,
      {this.base = 'https://api.weather.gov',
      this.pointTtl = const Duration(hours: 12),
      DateTime Function()? clock})
      : _http = WeatherHttp(client),
        _clock = clock ?? DateTime.now;

  final String base;
  final Duration pointTtl;
  final WeatherHttp _http;
  final DateTime Function() _clock;

  @override
  WeatherSource get source => WeatherSource.nws;

  final Map<GeoPoint, (NwsPoint, DateTime)> _points = {};
  final Map<GeoPoint, List<String>> _marine = {};
  final Map<Uri, String> _station = {};

  /// How far the marine probe looks (degrees, about 9 km).
  static const double marineProbeDeg = 0.08;

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri.parse('$base$path').replace(queryParameters: q);

  Future<NwsPoint> point(GeoPoint at) async {
    final hit = _points[at];
    final now = _clock();
    if (hit != null && now.difference(hit.$2) < pointTtl) return hit.$1;
    try {
      final p = NwsParse.point(await _http.getJson(_u('/points/${at.query}')));
      _points[at] = (p, now);
      return p;
    } on WeatherHttpException catch (e) {
      if (e.status == 404 || (e.problem ?? '').endsWith('InvalidPoint')) {
        throw OutsideCoverage('NWS has no forecast for ${at.query}');
      }
      rethrow;
    }
  }

  @override
  Future<WeatherReport> forecast(GeoPoint at, DateTime now) async {
    final p = await point(at);
    final required = Future.wait([
      _http.getJson(p.forecast),
      _http.getJson(p.forecastHourly),
    ], eagerError: true);
    // Optional extras: a failure here still leaves a forecast.
    final grid = _optional(_http.getJson(p.gridData));
    final obs = _optional(_latestObservation(p)
        .then((json) => json == null ? null : NwsParse.observation(json)));
    final responses = await required;
    final hours = NwsParse.hourly(responses[1]);
    final days = NwsParse.daily(responses[0]);
    final g = await grid;
    final o = await obs;
    return composeNws(
        at: at,
        point: p,
        now: now,
        fetchedAt: _clock(),
        hours: hours,
        days: days,
        grid: g,
        observation: o);
  }

  Future<Object?> _latestObservation(NwsPoint p) async {
    var id = _station[p.stations];
    if (id == null) {
      final list = await _http
          .getJson(p.stations.replace(queryParameters: {'limit': '1'}));
      final f = ((list as Map)['features'] as List?)?.firstOrNull as Map?;
      id = (f?['properties'] as Map?)?['stationIdentifier'] as String?;
      if (id == null) return null;
      _station[p.stations] = id;
    }
    return _http.getJson(_u('/stations/$id/observations/latest'));
  }

  static Future<T?> _optional<T>(Future<T> f) async {
    try {
      return await f;
    } on Object {
      return null;
    }
  }

  /// Marine zones within [marineProbeDeg] of [at]: the point itself and
  /// four probes N, S, E and W, once per point.
  Future<List<String>> marineZones(GeoPoint at) async {
    final hit = _marine[at];
    if (hit != null) return hit;
    final ids = <String>{};
    const d = marineProbeDeg;
    for (final (dl, dn) in [
      (0.0, 0.0),
      (d, 0.0),
      (-d, 0.0),
      (0.0, d),
      (0.0, -d)
    ]) {
      final probe = GeoPoint.rounded(at.lat + dl, at.lon + dn);
      final j = await _http
          .getJson(_u('/zones', {'type': 'marine', 'point': probe.query}));
      ids.addAll(NwsParse.zoneIds(j));
    }
    return _marine[at] = ids.toList()..sort();
  }

  /// The point query, the zone lookups and the zone query each may fail
  /// alone: what did answer is returned (a warning found is never held
  /// back for another part's error), marked incomplete.
  @override
  Future<AlertFetch> alerts(GeoPoint at) async {
    Object? firstError;
    List<(WeatherAlert, List<String>)>? byPoint;
    try {
      byPoint = NwsParse.alerts(
          await _http.getJson(_u('/alerts/active', {'point': at.query})));
    } on OutsideCoverage {
      rethrow;
    } on Object catch (e) {
      firstError = e;
    }
    var complete = byPoint != null;
    String? forecastZone;
    try {
      forecastZone = (await point(at)).forecastZone;
    } on OutsideCoverage {
      rethrow;
    } on Object catch (e) {
      firstError ??= e;
      complete = false;
    }
    var marine = const <String>[];
    try {
      marine = await marineZones(at);
    } on Object catch (e) {
      firstError ??= e;
      complete = false;
    }
    final zones = [if (forecastZone != null) forecastZone, ...marine];
    List<(WeatherAlert, List<String>)>? byZone;
    if (zones.isEmpty) {
      byZone = const [];
    } else {
      try {
        byZone = NwsParse.alerts(await _http
            .getJson(_u('/alerts/active', {'zone': zones.join(',')})));
      } on Object catch (e) {
        firstError ??= e;
        complete = false;
      }
    }
    if (byPoint == null && (byZone == null || zones.isEmpty)) {
      // Nothing answered (a zone list with no zones is no answer).
      // ignore: only_throw_errors
      throw firstError ?? StateError('no alert source answered');
    }
    return AlertFetch(
        mergeNwsAlerts(byPoint ?? const [], byZone ?? const [],
            marineZones: marine.toSet()),
        complete: complete);
  }
}

/// The point's alerts plus the zone query's, once each. An alert that came
/// only from the zone query and names only marine zones is marked
/// [WeatherAlert.marine] (for the waters nearby, not the cart's spot).
List<WeatherAlert> mergeNwsAlerts(List<(WeatherAlert, List<String>)> byPoint,
    List<(WeatherAlert, List<String>)> byZone,
    {required Set<String> marineZones}) {
  final out = <String, WeatherAlert>{};
  for (final (a, _) in byPoint) {
    out[a.id] = a;
  }
  for (final (a, ugc) in byZone) {
    if (out.containsKey(a.id)) continue;
    final marineOnly = ugc.isNotEmpty &&
        ugc.every((z) => marineZones.contains(z) || _isMarineUgc(z));
    out[a.id] = marineOnly ? a.asMarine() : a;
  }
  return out.values.toList();
}

/// Marine UGC zones: AM, AN, GM, LC, LE, LH, LM, LO, LS, PH, PK, PM, PS,
/// PZ, SL plus "Z" (land zones are state codes: FLZ, FLC).
bool _isMarineUgc(String z) =>
    z.length == 6 &&
    z[2] == 'Z' &&
    const {
      'AM',
      'AN',
      'GM',
      'LC',
      'LE',
      'LH',
      'LM',
      'LO',
      'LS',
      'PH',
      'PK',
      'PM',
      'PS',
      'PZ',
      'SL'
    }.contains(z.substring(0, 2));

/// Builds "now" from the latest observation when it is recent (under two
/// hours), filling what it lacks from the gridpoint data and the hourly
/// forecast's current hour.
WeatherReport composeNws({
  required GeoPoint at,
  required NwsPoint point,
  required DateTime now,
  required DateTime fetchedAt,
  required List<HourlyPoint> hours,
  required List<DailyPoint> days,
  Object? grid,
  ({
    DateTime at,
    String text,
    WeatherCondition? condition,
    bool? isDay,
    double? tempC,
    double? feelsLikeC,
    double? windKmh,
    double? gustKmh,
    double? humidityPct,
  })? observation,
}) {
  final upcoming = [
    for (final h in hours)
      if (h.start.add(const Duration(hours: 1)).isAfter(now)) h
  ];
  final h0 = upcoming.firstOrNull ?? hours.firstOrNull;
  // A recent observation, never one from the future (a clock behind).
  final o = observation != null &&
          now.difference(observation.at) < const Duration(hours: 2) &&
          !observation.at.isAfter(now.add(kObservationAhead))
      ? observation
      : null;
  double? g(String layer, double? Function(double, String) c) =>
      grid == null ? null : NwsParse.gridAt(grid, layer, now, convert: c);
  final temp = o?.tempC ?? h0?.tempC ?? g('temperature', NwsParse.gridTempC);
  final text = (o?.text.isNotEmpty ?? false)
      ? o!.text
      : (h0?.condition.label ?? WeatherCondition.cloudy.label);
  return WeatherReport(
    source: WeatherSource.nws,
    fetchedAt: fetchedAt,
    at: at,
    place: point.place,
    timeZone: point.timeZone,
    now: WeatherNow(
      at: o?.at ?? h0?.start ?? now,
      condition: o?.condition ?? h0?.condition ?? WeatherCondition.cloudy,
      text: text,
      isDay: h0?.isDay ?? o?.isDay ?? true,
      tempC: temp,
      feelsLikeC:
          o?.feelsLikeC ?? g('apparentTemperature', NwsParse.gridTempC) ?? temp,
      windKmh: o?.windKmh ?? g('windSpeed', NwsParse.gridSpeedKmh),
      gustKmh: o?.gustKmh ?? g('windGust', NwsParse.gridSpeedKmh),
      humidityPct: o?.humidityPct ?? g('relativeHumidity', (v, _) => v),
      rainNextHourPct: h0?.popPct,
      // From the station only when there is a recent observation; else
      // the forecast hour (or grid), which is not an observation.
      observed: o != null,
    ),
    hourly: upcoming.isEmpty ? hours : upcoming,
    daily: days,
  );
}

// ---------------------------------------------------------------------------
// Open-Meteo
// ---------------------------------------------------------------------------

/// api.open-meteo.com `/v1/forecast`: current conditions, hourly
/// temperature and precipitation probability, seven days. Metric units
/// (converted for display), `timezone=auto`, unix times. No alerts.
class OpenMeteoProvider implements WeatherProvider {
  OpenMeteoProvider(http.Client client,
      {this.base = 'https://api.open-meteo.com', DateTime Function()? clock})
      : _http = WeatherHttp(client),
        _clock = clock ?? DateTime.now;

  final String base;
  final WeatherHttp _http;
  final DateTime Function() _clock;

  @override
  WeatherSource get source => WeatherSource.openMeteo;

  static Uri url(String base, GeoPoint at) =>
      Uri.parse('$base/v1/forecast').replace(queryParameters: {
        'latitude': '${at.lat}',
        'longitude': '${at.lon}',
        'current': 'temperature_2m,relative_humidity_2m,apparent_temperature,'
            'is_day,weather_code,wind_speed_10m,wind_gusts_10m',
        'hourly':
            'temperature_2m,precipitation_probability,weather_code,is_day',
        'daily': 'temperature_2m_max,temperature_2m_min,'
            'precipitation_probability_max,weather_code',
        'timezone': 'auto',
        'forecast_days': '7',
        'timeformat': 'unixtime',
      });

  @override
  Future<WeatherReport> forecast(GeoPoint at, DateTime now) async =>
      parseOpenMeteo(
          await _http.getJson(url(base, at), accept: 'application/json'),
          at: at,
          now: now,
          fetchedAt: _clock());

  @override
  Future<AlertFetch> alerts(GeoPoint at) =>
      throw UnsupportedError('Open-Meteo has no alerts');
}

/// WMO weather interpretation codes (Open-Meteo's `weather_code`).
WeatherCondition? wmoCondition(Object? code) => switch (code) {
      0 || 1 => WeatherCondition.clear,
      2 => WeatherCondition.partlyCloudy,
      3 => WeatherCondition.cloudy,
      45 || 48 => WeatherCondition.fog,
      51 || 53 || 55 || 56 || 57 => WeatherCondition.drizzle,
      61 || 63 || 65 || 66 || 67 || 80 || 81 || 82 => WeatherCondition.rain,
      71 || 73 || 75 || 77 || 85 || 86 => WeatherCondition.snow,
      95 || 96 || 97 || 99 => WeatherCondition.storm,
      _ => null,
    };

/// Open-Meteo's answer as a report.
WeatherReport parseOpenMeteo(Object? json,
    {required GeoPoint at,
    required DateTime now,
    required DateTime fetchedAt}) {
  final j = json as Map;
  final offset = (j['utc_offset_seconds'] as num? ?? 0).toInt();
  DateTime unix(Object? t) =>
      DateTime.fromMillisecondsSinceEpoch((t as num).toInt() * 1000,
          isUtc: true);
  double? n(Object? v) => v is num ? v.toDouble() : null;
  List<Object?> col(Map<Object?, Object?>? m, String k) =>
      (m?[k] as List?) ?? const [];

  final h = j['hourly'] as Map?;
  final hTimes = col(h, 'time');
  final hours = <HourlyPoint>[];
  for (var i = 0; i < hTimes.length; i++) {
    final condition = wmoCondition(col(h, 'weather_code').elementAtOrNull(i));
    final day = col(h, 'is_day').elementAtOrNull(i);
    if (hTimes[i] is! num || condition == null || (day != 0 && day != 1)) {
      continue;
    }
    final start = unix(hTimes[i]);
    if (!start.add(const Duration(hours: 1)).isAfter(now)) continue;
    hours.add(HourlyPoint(
      start: start,
      condition: condition,
      isDay: day == 1,
      tempC: n(col(h, 'temperature_2m').elementAtOrNull(i)),
      popPct: n(col(h, 'precipitation_probability').elementAtOrNull(i)),
    ));
    if (hours.length >= 48) break;
  }

  final d = j['daily'] as Map?;
  final dTimes = col(d, 'time');
  final days = <DailyPoint>[];
  for (var i = 0; i < dTimes.length; i++) {
    final condition = wmoCondition(col(d, 'weather_code').elementAtOrNull(i));
    if (dTimes[i] is! num || condition == null) continue;
    final local = unix(dTimes[i]).add(Duration(seconds: offset));
    days.add(DailyPoint(
      date: DateTime(local.year, local.month, local.day),
      condition: condition,
      text: condition.label,
      highC: n(col(d, 'temperature_2m_max').elementAtOrNull(i)),
      lowC: n(col(d, 'temperature_2m_min').elementAtOrNull(i)),
      popPct: n(col(d, 'precipitation_probability_max').elementAtOrNull(i)),
    ));
  }

  final c = j['current'] as Map? ?? const {};
  final currentCondition = wmoCondition(c['weather_code']);
  final hasCurrent = c['time'] is num &&
      currentCondition != null &&
      (c['is_day'] == 0 || c['is_day'] == 1);
  if (!hasCurrent && hours.isEmpty) {
    throw const FormatException('No usable current or hourly weather');
  }
  final cond = hasCurrent ? currentCondition : hours.first.condition;
  return WeatherReport(
    source: WeatherSource.openMeteo,
    fetchedAt: fetchedAt,
    at: at,
    timeZone: j['timezone'] as String?,
    now: WeatherNow(
      at: hasCurrent ? unix(c['time']) : hours.first.start,
      condition: cond,
      text: cond.label,
      isDay: hasCurrent ? c['is_day'] != 0 : hours.first.isDay,
      tempC: hasCurrent ? n(c['temperature_2m']) : hours.first.tempC,
      feelsLikeC: hasCurrent ? n(c['apparent_temperature']) : null,
      windKmh: hasCurrent ? n(c['wind_speed_10m']) : null,
      gustKmh: hasCurrent ? n(c['wind_gusts_10m']) : null,
      humidityPct: hasCurrent ? n(c['relative_humidity_2m']) : null,
      rainNextHourPct: hours.firstOrNull?.popPct,
    ),
    hourly: hours,
    daily: days,
  );
}
