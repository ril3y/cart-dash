import 'dart:convert';
import 'dart:math' as math;

/// Tides, the pure part: NOAA CO-OPS high/low predictions parsed and cached,
/// the height at any moment, rising or falling and how fast, the next high
/// and low, a day's curve, and spring or neap from the daily range. No
/// Flutter and no I/O here (tide_service.dart syncs, tide_store.dart keeps
/// files). See docs/specs/2026-10-26-tides-app.md.
///
/// Every instant is UTC (predictions are fetched with `time_zone=gmt`);
/// only the UI turns them into the owner's wall clock.

/// High or low water.
enum TideKind { high, low }

/// One predicted high or low.
class TideExtreme {
  const TideExtreme(this.at, this.ft, this.kind);

  /// UTC.
  final DateTime at;

  /// Feet above MLLW (can be below zero).
  final double ft;
  final TideKind kind;

  bool get high => kind == TideKind.high;

  @override
  bool operator ==(Object other) =>
      other is TideExtreme &&
      other.at == at &&
      other.ft == ft &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(at, ft, kind);

  @override
  String toString() => '${high ? 'H' : 'L'} ${at.toIso8601String()} $ft ft';
}

/// A NOAA tide prediction station: a reference station (`R`, harmonic
/// predictions) or a subordinate one (`S`, time and height offsets from a
/// reference; highs and lows only).
class TideStation {
  const TideStation({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    this.reference = true,
    this.referenceId,
    this.state,
  });

  final String id;

  /// As NOAA writes it ("BOSTON", "Deer Island (south end)").
  final String name;
  final double lat;
  final double lon;
  final bool reference;
  final String? referenceId;
  final String? state;

  /// [name] for display: NOAA's all-caps names in title case.
  String get displayName => prettyStationName(name);

  double distanceKm(double lat2, double lon2) =>
      greatCircleKm(lat, lon, lat2, lon2);

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'lat': lat,
        'lon': lon,
        if (!reference) 'sub': true,
        if (referenceId != null) 'ref': referenceId,
        if (state != null) 'state': state,
      };

  static TideStation fromJson(Map<String, Object?> j) => TideStation(
        id: j['id'] as String,
        name: j['name'] as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        reference: j['sub'] != true,
        referenceId: j['ref'] as String?,
        state: j['state'] as String?,
      );

  @override
  bool operator ==(Object other) => other is TideStation && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'TideStation($id $name)';
}

/// "BOSTON" -> "Boston", "PAGO PAGO Harbor" -> "Pago Pago Harbor"; mixed
/// case is left alone.
String prettyStationName(String name) => name.replaceAllMapped(
    RegExp(r"\b([A-Z])([A-Z'.]+)\b"), (m) => '${m[1]}${m[2]!.toLowerCase()}');

/// Haversine distance in km.
double greatCircleKm(double lat1, double lon1, double lat2, double lon2) {
  double r(double d) => d * math.pi / 180;
  final dp = r(lat2 - lat1), dl = r(lon2 - lon1);
  final a = math.pow(math.sin(dp / 2), 2) +
      math.cos(r(lat1)) * math.cos(r(lat2)) * math.pow(math.sin(dl / 2), 2);
  return 2 * 6371.0088 * math.asin(math.min(1, math.sqrt(a)));
}

/// The CO-OPS API answered with `{"error": {"message": ...}}` or something
/// that is not predictions.
class TideDataException implements Exception {
  const TideDataException(this.message);
  final String message;
  @override
  String toString() => 'TideDataException: $message';
}

/// Parses a `product=predictions&interval=hilo&time_zone=gmt&format=json`
/// response: `{"predictions": [{"t": "2026-10-26 04:50", "v": "1.575",
/// "type": "H"}, ...]}`. Oldest first. Throws [TideDataException] on an
/// error body.
List<TideExtreme> parseHiLo(String body) {
  final Object? j;
  try {
    j = jsonDecode(body);
  } on FormatException catch (e) {
    throw TideDataException('not JSON: ${e.message}');
  }
  if (j is! Map) throw const TideDataException('not an object');
  final err = j['error'];
  if (err != null) {
    throw TideDataException(
        (err is Map ? err['message'] as String? : null)?.trim() ?? '$err');
  }
  final rows = j['predictions'];
  if (rows is! List) throw const TideDataException('no predictions');
  final out = <TideExtreme>[];
  for (final r in rows) {
    if (r is! Map) continue;
    final at = parseNoaaTime(r['t'] as String?);
    final v = double.tryParse('${r['v']}');
    final type = r['type'] as String?;
    if (at == null || v == null || type == null || type.isEmpty) continue;
    // hilo answers H / L (older answers: HH, LH, HL, LL; the last letter).
    final k = type[type.length - 1] == 'H' ? TideKind.high : TideKind.low;
    out.add(TideExtreme(at, v, k));
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}

/// "2026-10-26 04:50" (GMT) -> UTC instant.
DateTime? parseNoaaTime(String? s) {
  if (s == null) return null;
  final m = RegExp(r'^(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d)$').firstMatch(s);
  if (m == null) return null;
  int g(int i) => int.parse(m[i]!);
  return DateTime.utc(g(1), g(2), g(3), g(4), g(5));
}

/// Parses the metadata API's station list
/// (`mdapi/prod/webapi/stations.json?type=tidepredictions`). Rows without a
/// usable position are skipped.
List<TideStation> parseStations(String body) {
  final Object? j;
  try {
    j = jsonDecode(body);
  } on FormatException catch (e) {
    throw TideDataException('not JSON: ${e.message}');
  }
  final rows = j is Map ? j['stations'] : null;
  if (rows is! List) throw const TideDataException('no stations');
  final out = <TideStation>[];
  for (final r in rows) {
    if (r is! Map) continue;
    final id = r['id'], name = r['name'];
    final lat = r['lat'], lon = r['lng'];
    if (id is! String || name is! String || lat is! num || lon is! num) {
      continue;
    }
    final ref = r['reference_id'];
    final state = r['state'];
    out.add(TideStation(
      id: id,
      name: name.trim(),
      lat: lat.toDouble(),
      lon: lon.toDouble(),
      reference: r['type'] != 'S',
      referenceId: ref is String && ref.isNotEmpty ? ref : null,
      state: state is String && state.isNotEmpty ? state : null,
    ));
  }
  return out;
}

/// The [n] stations nearest ([lat], [lon]), nearest first, with their
/// distance in km.
List<(TideStation, double)> nearestStations(
    List<TideStation> all, double lat, double lon,
    {int n = 20}) {
  final d = [for (final s in all) (s, s.distanceKm(lat, lon))]
    ..sort((a, b) => a.$2.compareTo(b.$2));
  return d.take(n).toList();
}

/// A switch away from the current station needs a candidate at least this
/// much nearer, so driving between two about equally near stations never
/// flips the choice (and the download) back and forth.
const double kStationSwitchKm = 3;

/// The station to use at ([lat], [lon]) when the owner has not chosen one:
/// the nearest prediction station (reference or subordinate alike; a
/// subordinate one is often the one in your own sound). [current] stays
/// unless another is [kStationSwitchKm] nearer.
TideStation? pickStation(List<TideStation> all, double lat, double lon,
    {TideStation? current}) {
  final near = nearestStations(all, lat, lon, n: 1);
  if (near.isEmpty) return current;
  final best = near.first.$1;
  if (current == null || best == current) return best;
  final dCur = current.distanceKm(lat, lon);
  return dCur - near.first.$2 >= kStationSwitchKm ? best : current;
}

/// Highs and lows for one station over a covered span: what the cache
/// holds and everything is computed from.
class TideTable {
  TideTable({
    required this.station,
    required List<TideExtreme> extremes,
    required this.from,
    required this.to,
    required this.fetchedAt,
  }) : extremes = List.unmodifiable(
            <TideExtreme>[...extremes]..sort((a, b) => a.at.compareTo(b.at)));

  final TideStation station;

  /// Oldest first.
  final List<TideExtreme> extremes;

  /// The span asked for (UTC). Heights are known between the first and the
  /// last extreme inside it.
  final DateTime from;
  final DateTime to;
  final DateTime fetchedAt;

  /// Index of the last extreme at or before [t], -1 when [t] is before the
  /// first.
  int _before(DateTime t) {
    var lo = 0, hi = extremes.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (!extremes[mid].at.isAfter(t)) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  /// The extremes around [t] (previous at or before, next after); null
  /// outside the table, or across a hole in it (more than [kMaxExtremeGap]
  /// between them: predictions are missing there, not a long tide).
  (TideExtreme, TideExtreme)? _around(DateTime t) {
    final i = _before(t);
    if (i < 0) return null;
    (TideExtreme, TideExtreme)? pair;
    if (i + 1 < extremes.length) {
      pair = (extremes[i], extremes[i + 1]);
    } else if (i > 0 && extremes[i].at == t) {
      // Exactly at the last extreme.
      pair = (extremes[i - 1], extremes[i]);
    }
    if (pair == null) return null;
    final (p, n) = pair;
    return n.at.difference(p.at) > kMaxExtremeGap ? null : pair;
  }

  /// True when the height at [t] is known.
  bool covers(DateTime t) => _around(t) != null;

  /// The predicted height at [t] in ft: between the high and low either
  /// side, a half cosine (the standard way to draw a tide from its highs
  /// and lows; within a few hundredths of a foot of NOAA's own 6-minute
  /// curve for a normal semidiurnal or mixed tide). Null outside the table.
  double? heightAt(DateTime t) {
    final a = _around(t);
    if (a == null) return null;
    final (p, n) = a;
    final f = _fraction(p, n, t);
    return p.ft + (n.ft - p.ft) * (1 - math.cos(math.pi * f)) / 2;
  }

  /// How fast the water is moving at [t], ft per hour (positive: rising).
  double? rateAt(DateTime t) {
    final a = _around(t);
    if (a == null) return null;
    final (p, n) = a;
    final hours = n.at.difference(p.at).inSeconds / 3600;
    if (hours <= 0) return 0;
    final f = _fraction(p, n, t);
    return (n.ft - p.ft) * math.pi / 2 * math.sin(math.pi * f) / hours;
  }

  static double _fraction(TideExtreme p, TideExtreme n, DateTime t) {
    final span = n.at.difference(p.at).inSeconds;
    if (span <= 0) return 0;
    return (t.difference(p.at).inSeconds / span).clamp(0.0, 1.0);
  }

  /// The first extreme after [t] (of [kind] when given).
  TideExtreme? next(DateTime t, {TideKind? kind}) {
    for (var i = _before(t) + 1; i < extremes.length; i++) {
      final e = extremes[i];
      if (kind == null || e.kind == kind) return e;
    }
    return null;
  }

  /// The last extreme at or before [t].
  TideExtreme? previous(DateTime t) {
    final i = _before(t);
    return i < 0 ? null : extremes[i];
  }

  /// Extremes with [from] <= at < [to].
  List<TideExtreme> between(DateTime from, DateTime to) {
    final out = <TideExtreme>[];
    for (var i = math.max(0, _before(from)); i < extremes.length; i++) {
      final e = extremes[i];
      if (!e.at.isBefore(to)) break;
      if (!e.at.isBefore(from)) out.add(e);
    }
    return out;
  }

  /// Heights every [step] from [from] to [to] (inclusive), skipping
  /// moments the table does not cover: a day's curve.
  List<(DateTime, double)> curve(DateTime from, DateTime to,
      {Duration step = const Duration(minutes: 10)}) {
    final out = <(DateTime, double)>[];
    for (var t = from; !t.isAfter(to); t = t.add(step)) {
      final h = heightAt(t);
      if (h != null) out.add((t, h));
    }
    return out;
  }

  /// Everything a glance needs at [t]; null when [t] is outside the table.
  TideNow? now(DateTime t) {
    final h = heightAt(t);
    if (h == null) return null;
    final nx = next(t)!;
    return TideNow(
      at: t,
      station: station,
      heightFt: h,
      rateFtPerHr: rateAt(t)!,
      rising: nx.high,
      next: nx,
      nextHigh: next(t, kind: TideKind.high),
      nextLow: next(t, kind: TideKind.low),
      previous: previous(t)!,
    );
  }

  /// The range of the tidal day (24 h 50 m) centred on [t]: its highest
  /// high minus its lowest low. Null near the table's ends.
  double? rangeAround(DateTime t) {
    final from = t.subtract(_halfTidalDay), to = t.add(_halfTidalDay);
    if (from.isBefore(extremes.first.at) || to.isAfter(extremes.last.at)) {
      return null;
    }
    final day = between(from, to);
    final highs = day.where((e) => e.high).map((e) => e.ft);
    final lows = day.where((e) => !e.high).map((e) => e.ft);
    if (highs.isEmpty || lows.isEmpty) return null;
    return highs.reduce(math.max) - lows.reduce(math.min);
  }

  static const _halfTidalDay = Duration(hours: 12, minutes: 25);

  /// Spring or neap at [t], from the daily range alone (no astronomy): where
  /// today's range sits between the smallest and largest ranges of the
  /// half lunar month around it, and whether it is growing.
  TideRangeTrend? trend(DateTime t) {
    final r = rangeAround(t);
    if (r == null) return null;
    final ranges = <double>[];
    for (var h = -_window; h <= _window; h += 12) {
      final x = rangeAround(t.add(Duration(hours: h)));
      if (x != null) ranges.add(x);
    }
    final lo = ranges.reduce(math.min), hi = ranges.reduce(math.max);
    final frac = hi - lo < 0.05 ? 0.5 : ((r - lo) / (hi - lo)).clamp(0.0, 1.0);
    final later = rangeAround(t.add(const Duration(days: 1)));
    final growing = later != null && later > r;
    final phase = frac >= 0.7
        ? RangePhase.spring
        : frac <= 0.3
            ? RangePhase.neap
            : growing
                ? RangePhase.building
                : RangePhase.easing;
    return TideRangeTrend(rangeFt: r, fraction: frac, phase: phase);
  }

  /// Half of a half synodic month either side (hours): 7.4 days.
  static const _window = 177;

  /// How much of the future the cache still holds at [t].
  Duration aheadOf(DateTime t) =>
      extremes.isEmpty ? Duration.zero : extremes.last.at.difference(t);

  /// Compact cache form.
  Map<String, Object?> toJson() => {
        'v': 1,
        'station': station.toJson(),
        'from': from.toIso8601String(),
        'to': to.toIso8601String(),
        'fetchedAt': fetchedAt.toIso8601String(),
        // [minutes since epoch, millifeet, 1 = high]
        'x': [
          for (final e in extremes)
            [
              e.at.millisecondsSinceEpoch ~/ 60000,
              (e.ft * 1000).round(),
              if (e.high) 1 else 0,
            ]
        ],
      };

  static TideTable fromJson(Map<String, Object?> j) {
    if (j['v'] != 1) throw const FormatException('unknown tide cache');
    return TideTable(
      station:
          TideStation.fromJson((j['station'] as Map).cast<String, Object?>()),
      from: DateTime.parse(j['from'] as String).toUtc(),
      to: DateTime.parse(j['to'] as String).toUtc(),
      fetchedAt: DateTime.parse(j['fetchedAt'] as String).toUtc(),
      extremes: [
        for (final r in (j['x'] as List).cast<List<Object?>>())
          TideExtreme(
              DateTime.fromMillisecondsSinceEpoch((r[0] as int) * 60000,
                  isUtc: true),
              (r[1] as int) / 1000,
              r[2] == 1 ? TideKind.high : TideKind.low),
      ],
    );
  }
}

/// Where the daily range is in the spring-neap cycle.
enum RangePhase { spring, building, easing, neap }

class TideRangeTrend {
  const TideRangeTrend(
      {required this.rangeFt, required this.fraction, required this.phase});

  /// Today's range (highest high minus lowest low), ft.
  final double rangeFt;

  /// 0 = the smallest range of the fortnight (neap), 1 = the largest
  /// (spring).
  final double fraction;
  final RangePhase phase;

  String get label => switch (phase) {
        RangePhase.spring => 'Spring tides',
        RangePhase.neap => 'Neap tides',
        RangePhase.building => 'Building to springs',
        RangePhase.easing => 'Easing to neaps',
      };
}

/// The tide at one moment: what Home widgets and other apps read.
class TideNow {
  const TideNow({
    required this.at,
    required this.station,
    required this.heightFt,
    required this.rateFtPerHr,
    required this.rising,
    required this.next,
    required this.previous,
    this.nextHigh,
    this.nextLow,
  });

  final DateTime at;
  final TideStation station;
  final double heightFt;

  /// Positive while rising.
  final double rateFtPerHr;
  final bool rising;

  /// The next high or low, whichever comes first.
  final TideExtreme next;
  final TideExtreme previous;
  final TideExtreme? nextHigh;
  final TideExtreme? nextLow;

  /// Within 20 minutes of a turn: the water is about still ("slack").
  bool get slack =>
      next.at.difference(at).inMinutes < 20 ||
      at.difference(previous.at).inMinutes < 20;

  /// Context keys, named like bus keys, for widgets and mini apps:
  /// `tide.heightFt`, `tide.rising`, `tide.rateFtPerHr`, `tide.next*`,
  /// `tide.station*`. Predictions, never a measurement.
  Map<String, Object?> toContext() => {
        'tide.heightFt': heightFt,
        'tide.rising': rising,
        'tide.rateFtPerHr': rateFtPerHr,
        'tide.nextKind': next.high ? 'high' : 'low',
        'tide.nextAt': next.at,
        'tide.nextFt': next.ft,
        'tide.nextHighAt': nextHigh?.at,
        'tide.nextHighFt': nextHigh?.ft,
        'tide.nextLowAt': nextLow?.at,
        'tide.nextLowFt': nextLow?.ft,
        'tide.stationId': station.id,
        'tide.stationName': station.displayName,
      };
}

// ---------------------------------------------------------------------------
// Sync and cache policy.

/// What is fetched: from two days back (so "now" always has a low and a
/// high around it) to [kFetchAhead] on. One hilo request may cover ten
/// years; we ask for at most [kChunk] per request to be gentle.
const Duration kFetchBack = Duration(days: 2);
const Duration kFetchAhead = Duration(days: 400);
const Duration kChunk = Duration(days: 366);

/// Refresh once less than this is left ahead ...
const Duration kRefreshWhenAheadBelow = Duration(days: 60);

/// ... or the table is this old (NOAA revises a station's predictions
/// rarely; this catches a revised datum or epoch).
const Duration kMaxTableAge = Duration(days: 180);

/// The station list is kept this long.
const Duration kMaxStationListAge = Duration(days: 365);

/// After a failed or skipped try: soon when there is nothing to show, else
/// a few hours (a refresh is never urgent: months are cached).
const Duration kRetryUrgent = Duration(minutes: 15);
const Duration kRetryRelaxed = Duration(hours: 6);

enum TideSyncReason {
  /// Nothing cached (or for another station): Tides has nothing to show.
  missing,

  /// Less than [kRefreshWhenAheadBelow] cached ahead.
  runningLow,

  /// Older than [kMaxTableAge].
  stale,
}

/// Whether the predictions should be fetched at [now] for [wantedId];
/// null when the cache is fine.
TideSyncReason? tideSyncReason(
    TideTable? table, String? wantedId, DateTime now) {
  if (wantedId == null) return null;
  if (table == null || table.station.id != wantedId || !table.covers(now)) {
    return TideSyncReason.missing;
  }
  if (table.aheadOf(now) < kRefreshWhenAheadBelow) {
    return TideSyncReason.runningLow;
  }
  if (now.difference(table.fetchedAt) > kMaxTableAge) {
    return TideSyncReason.stale;
  }
  return null;
}

/// Longest normal time from one high or low to the next. A semidiurnal
/// tide turns about every 6.2 h, a diurnal one about every 12.4 h, and a
/// mixed tide whose small pair vanishes stretches toward 18 h. Longer than
/// this, predictions are missing.
const Duration kMaxExtremeGap = Duration(hours: 20);

/// Why a freshly downloaded [t] must not replace the table in use (null:
/// it is fine): it has to cover [now], reach within a day of both ends of
/// what was asked ([t.from], [t.to]), and have no hole (more than
/// [kMaxExtremeGap] between neighbours) anywhere.
String? tideTableProblem(TideTable t, DateTime now) {
  final e = t.extremes;
  if (e.length < 2) return 'too few predictions';
  if (!t.covers(now)) return 'no predictions around now';
  const slack = Duration(days: 1);
  if (e.first.at.isAfter(t.from.add(slack)) ||
      e.last.at.isBefore(t.to.subtract(slack))) {
    return 'predictions stop short of the dates asked for';
  }
  for (var i = 1; i < e.length; i++) {
    if (e[i].at.difference(e[i - 1].at) > kMaxExtremeGap) {
      return 'predictions are missing after ${e[i - 1].at.toIso8601String()}';
    }
  }
  return null;
}

/// True when a try may go ahead at [now], given the last one.
bool tideMayTry(TideSyncReason reason, DateTime? lastTry, DateTime now) {
  if (lastTry == null) return true;
  // The clock went back past the last try: its schedule means nothing.
  if (now.isBefore(lastTry)) return true;
  final wait = reason == TideSyncReason.missing ? kRetryUrgent : kRetryRelaxed;
  return now.difference(lastTry) >= wait;
}

/// The request spans for a sync at [now]: [kFetchBack] to [kFetchAhead],
/// cut into [kChunk]s. Whole UTC days (the API takes dates).
List<(DateTime, DateTime)> tideFetchSpans(DateTime now) {
  final n = now.toUtc();
  final start = DateTime.utc(n.year, n.month, n.day).subtract(kFetchBack);
  final end = DateTime.utc(n.year, n.month, n.day).add(kFetchAhead);
  final out = <(DateTime, DateTime)>[];
  var a = start;
  while (a.isBefore(end)) {
    var b = a.add(kChunk).subtract(const Duration(days: 1));
    if (b.isAfter(end)) b = end;
    out.add((a, b));
    a = b.add(const Duration(days: 1));
  }
  return out;
}

// ---------------------------------------------------------------------------
// Sunrise and sunset, for shading night on the curve (the sunrise equation;
// a minute or two off, plenty for a shaded band).

/// Sunrise and sunset (UTC) for the local day whose noon is near
/// [localNoonUtc] at ([lat], [lon]); null in polar day or night.
(DateTime, DateTime)? sunTimes(DateTime localNoonUtc, double lat, double lon) {
  double rad(double d) => d * math.pi / 180;
  double deg(double r) => r * 180 / math.pi;
  final jd = localNoonUtc.millisecondsSinceEpoch / 86400000.0 + 2440587.5;
  final n = (jd - 2451545.0 + 0.0008 + lon / 360).roundToDouble();
  final jStar = n - lon / 360;
  final m = (357.5291 + 0.98560028 * jStar) % 360;
  final c = 1.9148 * math.sin(rad(m)) +
      0.02 * math.sin(rad(2 * m)) +
      0.0003 * math.sin(rad(3 * m));
  final lambda = (m + c + 180 + 102.9372) % 360;
  final transit = 2451545.0 +
      jStar +
      0.0053 * math.sin(rad(m)) -
      0.0069 * math.sin(rad(2 * lambda));
  final sinD = math.sin(rad(lambda)) * math.sin(rad(23.4397));
  final cosD = math.cos(math.asin(sinD));
  final cosW = (math.sin(rad(-0.833)) - math.sin(rad(lat)) * sinD) /
      (math.cos(rad(lat)) * cosD);
  if (cosW < -1 || cosW > 1) return null;
  final w = deg(math.acos(cosW));
  DateTime at(double j) =>
      DateTime.fromMillisecondsSinceEpoch(((j - 2440587.5) * 86400000).round(),
          isUtc: true);
  return (at(transit - w / 360), at(transit + w / 360));
}
