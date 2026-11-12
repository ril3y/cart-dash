import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'tide_model.dart';

/// Where tide data comes from. NOAA CO-OPS in the app; a fake in tests.
abstract class TideApi {
  /// Every tide prediction station (reference and subordinate).
  Future<List<TideStation>> stations();

  /// Highs and lows at [stationId] for the UTC days [from] to [to]
  /// (inclusive).
  Future<List<TideExtreme>> hiLo(String stationId, DateTime from, DateTime to);
}

/// NOAA CO-OPS (free, no key), verified 2026-10-26:
///
/// - Stations: `https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/
///   stations.json?type=tidepredictions` (about 3,500 rows, 2 MB; the
///   metadata API ignores lat/lon/radius, so we fetch the list and pick
///   the nearest on the unit).
/// - Predictions: `https://api.tidesandcurrents.noaa.gov/api/prod/
///   datagetter?station=ID&product=predictions&datum=MLLW&units=english&
///   time_zone=gmt&interval=hilo&begin_date=yyyyMMdd&end_date=yyyyMMdd&
///   format=json&application=cart_dash`. hilo covers up to 10 years per
///   request and works for subordinate stations too (6-minute and hourly
///   values only exist for reference stations, so the curve is drawn from
///   the highs and lows for every station alike).
class NoaaTideApi implements TideApi {
  NoaaTideApi({http.Client? client, this.timeout = const Duration(seconds: 45)})
      : _client = client;

  /// Made on the first request (none in tests that never go online).
  late final http.Client client = _client ?? http.Client();
  final http.Client? _client;
  final Duration timeout;

  static const host = 'api.tidesandcurrents.noaa.gov';

  static Uri stationsUri() => Uri.https(
      host, '/mdapi/prod/webapi/stations.json', {'type': 'tidepredictions'});

  static Uri hiLoUri(String stationId, DateTime from, DateTime to) =>
      Uri.https(host, '/api/prod/datagetter', {
        'station': stationId,
        'product': 'predictions',
        'datum': 'MLLW',
        'units': 'english',
        'time_zone': 'gmt',
        'interval': 'hilo',
        'begin_date': _day(from),
        'end_date': _day(to),
        'format': 'json',
        'application': 'cart_dash',
      });

  static String _day(DateTime d) {
    final u = d.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${u.year}${two(u.month)}${two(u.day)}';
  }

  Future<String> _get(Uri uri) async {
    final res = await client.get(uri).timeout(timeout);
    if (res.statusCode != 200) {
      throw HttpException('NOAA ${res.statusCode}', uri: uri);
    }
    return res.body;
  }

  @override
  Future<List<TideStation>> stations() async =>
      parseStations(await _get(stationsUri()));

  @override
  Future<List<TideExtreme>> hiLo(
          String stationId, DateTime from, DateTime to) async =>
      parseHiLo(await _get(hiLoUri(stationId, from, to)));
}
