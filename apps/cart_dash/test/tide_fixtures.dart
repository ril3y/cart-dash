import 'dart:math' as math;

import 'package:cart_dash/src/tides/tide_api.dart';
import 'package:cart_dash/src/tides/tide_model.dart';
import 'package:location_source/location_source.dart';

/// Made-up stations around the simulator's made-up loop (never a real
/// place, never the owner's home).
const kHarbor = TideStation(
    id: '9990001',
    name: 'EXAMPLE HARBOR, Test Sound',
    lat: kSimCentreLat + .03,
    lon: kSimCentreLon + .02);
const kInlet = TideStation(
    id: '9990002',
    name: 'Sample Inlet (north end)',
    lat: kSimCentreLat - .10,
    lon: kSimCentreLon + .05,
    reference: false,
    referenceId: '9990001');
const kBay = TideStation(
    id: '9990003',
    name: 'Mock Bay Bridge',
    lat: kSimCentreLat + .30,
    lon: kSimCentreLon - .25);

List<TideStation> sampleStations() => [kBay, kInlet, kHarbor];

/// A synthetic mixed tide (M2, S2, K1, O1 over a 1.2 ft mean), highs and
/// lows found every 6 minutes from [from] to [to]. Springs fall where M2
/// and S2 line up (every 14.77 days, the first at [springAt]).
List<TideExtreme> syntheticExtremes(DateTime from, DateTime to,
    {DateTime? springAt}) {
  final t0 = (springAt ?? DateTime.utc(2026, 10, 20, 6)).toUtc();
  double h(DateTime t) {
    final hrs = t.difference(t0).inSeconds / 3600;
    double c(double period, double amp, [double phase = 0]) =>
        amp * math.cos(2 * math.pi * hrs / period + phase);
    return 1.2 +
        c(12.4206, 1.0) +
        c(12.0, .35) +
        c(23.9345, .42, 1.1) +
        c(25.8193, .30, .4);
  }

  final out = <TideExtreme>[];
  const step = Duration(minutes: 6);
  var prev = h(from.subtract(step)), cur = h(from);
  for (var t = from; t.isBefore(to); t = t.add(step)) {
    final next = h(t.add(step));
    if (cur > prev && cur >= next) {
      out.add(TideExtreme(
          t.toUtc(), double.parse(cur.toStringAsFixed(3)), TideKind.high));
    } else if (cur < prev && cur <= next) {
      out.add(TideExtreme(
          t.toUtc(), double.parse(cur.toStringAsFixed(3)), TideKind.low));
    }
    prev = cur;
    cur = next;
  }
  return out;
}

/// [days] either side of [around] for [station], fetched [fetchedAt].
TideTable syntheticTable(DateTime around,
    {TideStation? station, int back = 3, int ahead = 30, DateTime? fetchedAt}) {
  final from = around.toUtc().subtract(Duration(days: back));
  final to = around.toUtc().add(Duration(days: ahead));
  return TideTable(
    station: station ?? kHarbor,
    extremes: syntheticExtremes(from, to),
    from: from,
    to: to,
    fetchedAt: fetchedAt ?? around.toUtc(),
  );
}

/// Answers from synthetic data and records what was asked.
class FakeTideApi implements TideApi {
  FakeTideApi({List<TideStation>? stations, this.fail})
      : list = stations ?? sampleStations();

  final List<TideStation> list;

  /// Thrown by every call when set.
  Object? fail;

  /// Chunks (by request order, 0-based) answered with no predictions.
  Set<int> emptyChunks = {};

  /// Each chunk answered with only its first prediction (truncated).
  bool truncate = false;
  int _hilo = 0;
  final calls = <String>[];

  @override
  Future<List<TideStation>> stations() async {
    calls.add('stations');
    // Rethrows whatever the test injects, Errors and Exceptions alike.
    // ignore: only_throw_errors
    if (fail != null) throw fail!;
    return list;
  }

  @override
  Future<List<TideExtreme>> hiLo(
      String stationId, DateTime from, DateTime to) async {
    calls.add('hilo $stationId');
    // Rethrows whatever the test injects, Errors and Exceptions alike.
    // ignore: only_throw_errors
    if (fail != null) throw fail!;
    if (emptyChunks.contains(_hilo++)) return const [];
    final all = syntheticExtremes(from, to.add(const Duration(days: 1)));
    return truncate ? all.take(1).toList() : all;
  }
}
