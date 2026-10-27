import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'tide_model.dart';

/// The station list with when it was fetched.
class StationList {
  const StationList(this.stations, this.fetchedAt);
  final List<TideStation> stations;
  final DateTime fetchedAt;

  TideStation? byId(String id) {
    for (final s in stations) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// Small owner choices kept with the cache: the chosen station (null =
/// nearest) and the last fix, rounded to about a kilometre so a cold start
/// without GPS still knows roughly where the cart is. On the unit only.
class TidePrefs {
  const TidePrefs({this.stationId, this.lastLat, this.lastLon});
  final String? stationId;
  final double? lastLat;
  final double? lastLon;

  Map<String, Object?> toJson() => {
        if (stationId != null) 'station': stationId,
        if (lastLat != null) 'lat': lastLat,
        if (lastLon != null) 'lon': lastLon,
      };

  static TidePrefs fromJson(Map<String, Object?> j) => TidePrefs(
        stationId: j['station'] as String?,
        lastLat: (j['lat'] as num?)?.toDouble(),
        lastLon: (j['lon'] as num?)?.toDouble(),
      );
}

/// Keeps the predictions, the station list and [TidePrefs].
abstract class TideStore {
  Future<TideTable?> readTable();
  Future<void> writeTable(TideTable t);
  Future<StationList?> readStations();
  Future<void> writeStations(StationList s);
  Future<TidePrefs> readPrefs();
  Future<void> writePrefs(TidePrefs p);
}

/// In memory (tests, and when there is no app support directory).
class MemoryTideStore implements TideStore {
  MemoryTideStore({this.table, this.stations, this.prefs = const TidePrefs()});
  TideTable? table;
  StationList? stations;
  TidePrefs prefs;
  int tableWrites = 0;

  @override
  Future<TideTable?> readTable() async => table;
  @override
  Future<void> writeTable(TideTable t) async {
    tableWrites++;
    table = t;
  }

  @override
  Future<StationList?> readStations() async => stations;
  @override
  Future<void> writeStations(StationList s) async => stations = s;
  @override
  Future<TidePrefs> readPrefs() async => prefs;
  @override
  Future<void> writePrefs(TidePrefs p) async => prefs = p;
}

/// Files under the app support directory (`tides/`): `table.json` (a year
/// of highs and lows, about 40 KB), `stations.json` (the trimmed list,
/// about 300 KB) and `prefs.json`. Written to a temp file and renamed, so a
/// power cut mid-write never leaves half a cache.
class DiskTideStore implements TideStore {
  DiskTideStore(this.dir);

  /// Resolved lazily (path_provider is async).
  final Future<Directory> dir;

  Future<File> _f(String name) async => File('${(await dir).path}/$name');

  Future<Object?> _read(String name) async {
    try {
      final f = await _f(name);
      if (!await f.exists()) return null;
      return jsonDecode(await f.readAsString());
    } on Object catch (e) {
      debugPrint('tides: unreadable $name ($e)');
      return null;
    }
  }

  Future<void> _write(String name, Object json) async {
    try {
      final f = await _f(name);
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(json), flush: true);
      await tmp.rename(f.path);
    } on Object catch (e) {
      debugPrint('tides: cannot write $name ($e)');
    }
  }

  @override
  Future<TideTable?> readTable() async {
    final j = await _read('table.json');
    if (j is! Map) return null;
    try {
      return TideTable.fromJson(j.cast<String, Object?>());
    } on Object catch (e) {
      debugPrint('tides: bad table cache ($e)');
      return null;
    }
  }

  @override
  Future<void> writeTable(TideTable t) => _write('table.json', t.toJson());

  @override
  Future<StationList?> readStations() async {
    final j = await _read('stations.json');
    if (j is! Map) return null;
    try {
      return StationList([
        for (final s in j['stations'] as List)
          TideStation.fromJson((s as Map).cast<String, Object?>())
      ], DateTime.parse(j['fetchedAt'] as String).toUtc());
    } on Object catch (e) {
      debugPrint('tides: bad station cache ($e)');
      return null;
    }
  }

  @override
  Future<void> writeStations(StationList s) => _write('stations.json', {
        'fetchedAt': s.fetchedAt.toIso8601String(),
        'stations': [for (final x in s.stations) x.toJson()],
      });

  @override
  Future<TidePrefs> readPrefs() async {
    final j = await _read('prefs.json');
    return j is Map
        ? TidePrefs.fromJson(j.cast<String, Object?>())
        : const TidePrefs();
  }

  @override
  Future<void> writePrefs(TidePrefs p) => _write('prefs.json', p.toJson());
}
