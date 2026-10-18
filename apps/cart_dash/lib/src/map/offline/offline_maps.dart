import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import 'pmtiles.dart';

/// ZIP code -> centre, from the bundled Census table (`assets/map/us_zip.csv`).
class ZipCodes {
  ZipCodes(this._byZip);

  factory ZipCodes.parse(String csv) {
    final m = <String, LatLng>{};
    for (final line in const LineSplitter().convert(csv)) {
      if (line.isEmpty || line.startsWith('#')) continue;
      final f = line.split(',');
      if (f.length < 3) continue;
      m[f[0]] = LatLng(double.parse(f[1]), double.parse(f[2]));
    }
    return ZipCodes(m);
  }

  final Map<String, LatLng> _byZip;

  LatLng? operator [](String zip) => _byZip[zip.trim()];
  int get length => _byZip.length;
}

/// One downloaded area.
@immutable
class OfflineArea {
  const OfflineArea({
    required this.id,
    required this.zip,
    required this.center,
    required this.radiusMiles,
    required this.minZoom,
    required this.maxZoom,
    required this.tiles,
    required this.bytes,
    required this.build,
    required this.downloadedAt,
  });

  final String id;
  final String zip;
  final LatLng center;
  final double radiusMiles;
  final int minZoom, maxZoom;
  final int tiles, bytes;

  /// Protomaps build the tiles came from, e.g. `20261018.pmtiles`.
  final String build;
  final DateTime downloadedAt;

  /// The square of tiles downloaded at [zoom].
  TileRange rangeAt(int zoom) => tileRangeAround(center, radiusMiles, zoom);

  bool covers(LatLng p) {
    final r = rangeAt(maxZoom);
    final t = tileOf(p, maxZoom);
    return t.$1 >= r.minX && t.$1 <= r.maxX && t.$2 >= r.minY && t.$2 <= r.maxY;
  }

  Map<String, Object> toJson() => {
        'id': id,
        'zip': zip,
        'lat': center.latitude,
        'lon': center.longitude,
        'radiusMiles': radiusMiles,
        'minZoom': minZoom,
        'maxZoom': maxZoom,
        'tiles': tiles,
        'bytes': bytes,
        'build': build,
        'at': downloadedAt.toIso8601String(),
      };

  static OfflineArea fromJson(Map<String, Object?> j) => OfflineArea(
        id: j['id'] as String,
        zip: j['zip'] as String,
        center:
            LatLng((j['lat'] as num).toDouble(), (j['lon'] as num).toDouble()),
        radiusMiles: (j['radiusMiles'] as num).toDouble(),
        minZoom: (j['minZoom'] as num).toInt(),
        maxZoom: (j['maxZoom'] as num).toInt(),
        tiles: (j['tiles'] as num).toInt(),
        bytes: (j['bytes'] as num).toInt(),
        build: j['build'] as String,
        downloadedAt: DateTime.parse(j['at'] as String),
      );
}

@immutable
class TileRange {
  const TileRange(this.z, this.minX, this.maxX, this.minY, this.maxY);
  final int z, minX, maxX, minY, maxY;
  int get count => (maxX - minX + 1) * (maxY - minY + 1);
}

/// Slippy-map tile of [p] at [z].
(int, int) tileOf(LatLng p, int z) {
  final n = 1 << z;
  final x = ((p.longitude + 180) / 360 * n).floor().clamp(0, n - 1);
  final lat = p.latitude.clamp(-85.0511, 85.0511) * math.pi / 180;
  final y =
      ((1 - math.log(math.tan(lat) + 1 / math.cos(lat)) / math.pi) / 2 * n)
          .floor()
          .clamp(0, n - 1);
  return (x, y);
}

/// Tiles covering the square around [c] with half-side [radiusMiles].
TileRange tileRangeAround(LatLng c, double radiusMiles, int z) {
  final dLat = radiusMiles / 69.0;
  final dLon = radiusMiles / (69.0 * math.cos(c.latitude * math.pi / 180));
  final nw = tileOf(LatLng(c.latitude + dLat, c.longitude - dLon), z);
  final se = tileOf(LatLng(c.latitude - dLat, c.longitude + dLon), z);
  return TileRange(z, nw.$1, se.$1, nw.$2, se.$2);
}

/// Download progress for the Offline maps view.
@immutable
class DownloadProgress {
  const DownloadProgress(this.phase, this.done, this.total);

  /// `finding`, `downloading`, `saving`.
  final String phase;
  final int done, total;
  double? get fraction => total <= 0 ? null : done / total;
}

/// Offline maps: Protomaps vector tiles for chosen ZIP codes, kept in
/// app support (`offline_maps/<id>/z/x/y.mvt.gz`, plus `areas.json`).
///
/// Tiles come from the public Protomaps daily build
/// (https://build.protomaps.com, OpenStreetMap data, ODbL), read with HTTP
/// range requests: only the tiles inside the area are fetched, batched
/// into a few large requests.
class OfflineMaps extends ChangeNotifier {
  OfflineMaps(this.root,
      {HttpClient? http,
      DateTime Function()? clock,
      this.buildsUrl = defaultBuildsUrl,
      this.buildBase = defaultBuildBase})
      : _http = http ?? HttpClient(),
        _now = clock ?? DateTime.now;

  /// In-memory only (tests, goldens): no areas, nothing on disk.
  factory OfflineMaps.none() => OfflineMaps(null);

  static const defaultBuildsUrl =
      'https://build-metadata.protomaps.dev/builds.json';
  static const defaultBuildBase = 'https://build.protomaps.com/';

  /// Build list and archive base (tests serve their own).
  final String buildsUrl;
  final String buildBase;
  static const defaultRadiusMiles = 10.0;
  static const minZoom = 0;
  static const maxZoom = 15; // the build's deepest zoom

  /// Ranges closer than this are fetched as one request.
  static const mergeGap = 64 * 1024;
  static const maxRequest = 4 * 1024 * 1024;

  final Directory? root;
  final HttpClient _http;
  final DateTime Function() _now;
  List<OfflineArea> _areas = [];

  /// ZIP code table, loaded on first use by the Offline maps view.
  ZipCodes? zips;
  DownloadProgress? _progress;
  String? _error;
  bool _cancel = false;
  bool _disposed = false;

  List<OfflineArea> get areas => List.unmodifiable(_areas);
  DownloadProgress? get progress => _progress;
  bool get downloading => _progress != null;
  String? get error => _error;

  static Future<OfflineMaps> load(Directory root,
      {String buildsUrl = defaultBuildsUrl,
      String buildBase = defaultBuildBase}) async {
    final m = OfflineMaps(root, buildsUrl: buildsUrl, buildBase: buildBase);
    try {
      final f = File('${root.path}/areas.json');
      if (await f.exists()) {
        m._areas = [
          for (final a in jsonDecode(await f.readAsString()) as List)
            OfflineArea.fromJson((a as Map).cast())
        ];
      }
    } on Object catch (e) {
      debugPrint('offline maps: ignoring unreadable areas.json: $e');
    }
    return m;
  }

  /// Number of tiles an area of [radiusMiles] around [c] needs.
  static int tileCount(LatLng c, double radiusMiles) {
    var n = 0;
    for (var z = minZoom; z <= maxZoom; z++) {
      n += tileRangeAround(c, radiusMiles, z).count;
    }
    return n;
  }

  /// The newest build's file name.
  Future<String> latestBuild() async {
    final rq = await _http.getUrl(Uri.parse(buildsUrl));
    final rs = await rq.close();
    if (rs.statusCode != 200) {
      throw HttpException('build list: HTTP ${rs.statusCode}');
    }
    final list = jsonDecode(await rs.transform(utf8.decoder).join()) as List;
    return (list.last as Map)['key'] as String;
  }

  Future<Uint8List> _range(Uri url, int offset, int length) async {
    final rq = await _http.getUrl(url);
    rq.headers.set('Range', 'bytes=$offset-${offset + length - 1}');
    final rs = await rq.close();
    if (rs.statusCode != 206 && rs.statusCode != 200) {
      throw HttpException('HTTP ${rs.statusCode}', uri: url);
    }
    final b = BytesBuilder(copy: false);
    await for (final c in rs) {
      if (_cancel) throw const _Cancelled();
      b.add(c);
    }
    // Shorter only at the end of the archive (the 16 KiB header read of a
    // small archive); callers check the lengths they need.
    final out = b.takeBytes();
    return out.length <= length ? out : Uint8List.sublistView(out, 0, length);
  }

  /// Downloads the area around [zip]'s centre [center].
  Future<OfflineArea?> download(String zip, LatLng center,
      {double radiusMiles = defaultRadiusMiles}) async {
    final dir = root;
    if (dir == null || downloading) return null;
    _cancel = false;
    _error = null;
    _set(const DownloadProgress('finding', 0, 0));
    final id = '${zip}_${radiusMiles.round()}mi';
    final areaDir = Directory('${dir.path}/$id');
    try {
      final build = await latestBuild();
      final url = Uri.parse('$buildBase$build');
      final reader = PmTilesReader((o, l) => _range(url, o, l));
      final header = await reader.header();

      // Where every tile is.
      final ranges = [
        for (var z = minZoom; z <= maxZoom; z++)
          tileRangeAround(center, radiusMiles, z)
      ];
      final total = ranges.fold(0, (n, r) => n + r.count);
      final refs = <PmTileRef>[];
      var found = 0;
      for (final r in ranges) {
        for (var x = r.minX; x <= r.maxX; x++) {
          for (var y = r.minY; y <= r.maxY; y++) {
            if (_cancel) throw const _Cancelled();
            final ref = await reader.locate(r.z, x, y);
            if (ref != null) refs.add(ref);
            _set(DownloadProgress('finding', ++found, total));
          }
        }
      }

      // Fetch in a few big ranges (tiles of one area sit close together).
      refs.sort((a, b) => a.offset.compareTo(b.offset));
      final bytesTotal = refs.fold(0, (n, r) => n + r.length);
      var bytesDone = 0;
      if (await areaDir.exists()) await areaDir.delete(recursive: true);
      var i = 0;
      while (i < refs.length) {
        var j = i + 1;
        final start = refs[i].offset;
        var end = refs[i].offset + refs[i].length;
        while (j < refs.length &&
            refs[j].offset - end <= mergeGap &&
            refs[j].offset + refs[j].length - start <= maxRequest) {
          end = math.max(end, refs[j].offset + refs[j].length);
          j++;
        }
        final data = await _range(url, start, end - start);
        for (var k = i; k < j; k++) {
          final t = refs[k];
          final f = File('${areaDir.path}/${t.z}/${t.x}/${t.y}.mvt'
              '${header.tileCompression == 2 ? '.gz' : ''}');
          await f.parent.create(recursive: true);
          await f.writeAsBytes(Uint8List.sublistView(
              data, t.offset - start, t.offset - start + t.length));
          bytesDone += t.length;
        }
        _set(DownloadProgress('downloading', bytesDone, bytesTotal));
        i = j;
      }

      final area = OfflineArea(
        id: id,
        zip: zip,
        center: center,
        radiusMiles: radiusMiles,
        minZoom: minZoom,
        maxZoom: maxZoom,
        tiles: refs.length,
        bytes: bytesTotal,
        build: build,
        downloadedAt: _now(),
      );
      _areas = [
        for (final a in _areas)
          if (a.id != id) a,
        area
      ];
      await _saveIndex();
      return area;
    } on _Cancelled {
      if (await areaDir.exists()) await areaDir.delete(recursive: true);
      return null;
    } on Object catch (e) {
      _error = 'Download failed: ${e is HttpException ? e.message : e}';
      if (await areaDir.exists()) await areaDir.delete(recursive: true);
      return null;
    } finally {
      _progress = null;
      _notify();
    }
  }

  void cancel() => _cancel = true;

  Future<void> remove(OfflineArea a) async {
    final dir = root;
    if (dir == null) return;
    final d = Directory('${dir.path}/${a.id}');
    if (await d.exists()) await d.delete(recursive: true);
    _areas = [
      for (final x in _areas)
        if (x.id != a.id) x
    ];
    await _saveIndex();
    _notify();
  }

  Future<void> _saveIndex() async {
    final dir = root;
    if (dir == null) return;
    await dir.create(recursive: true);
    await File('${dir.path}/areas.json')
        .writeAsString(jsonEncode([for (final a in _areas) a.toJson()]));
  }

  /// Decompressed vector tile z/x/y from any downloaded area, or null.
  Future<Uint8List?> tile(int z, int x, int y) async {
    final dir = root;
    if (dir == null) return null;
    for (final a in _areas.reversed) {
      for (final (ext, gz) in const [('.mvt.gz', true), ('.mvt', false)]) {
        final f = File('${dir.path}/${a.id}/$z/$x/$y$ext');
        if (await f.exists()) {
          final b = await f.readAsBytes();
          return gz ? Uint8List.fromList(gzip.decode(b)) : b;
        }
      }
    }
    return null;
  }

  void _set(DownloadProgress p) {
    _progress = p;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancel = true;
    _http.close(force: true);
    super.dispose();
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
