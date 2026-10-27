// Offline maps: the PMTiles reader, tile maths, and a full download from a
// small PMTiles archive served on localhost with real range requests.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cart_dash/src/map/offline/offline_layer.dart';
import 'package:cart_dash/src/map/offline/offline_maps.dart';
import 'package:cart_dash/src/map/offline/pmtiles.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'helpers.dart';

/// PMTiles v3 varint.
List<int> _varint(int v) {
  final out = <int>[];
  while (v >= 0x80) {
    out.add((v & 0x7f) | 0x80);
    v >>= 7;
  }
  out.add(v);
  return out;
}

/// A one-directory PMTiles archive (gzip directory and tiles) holding
/// [tiles] (z/x/y -> body).
Uint8List buildArchive(Map<(int, int, int), List<int>> tiles) {
  final byId = <int, List<int>>{
    for (final e in tiles.entries)
      zxyToTileId(e.key.$1, e.key.$2, e.key.$3): gzip.encode(e.value),
  };
  final ids = byId.keys.toList()..sort();
  final data = BytesBuilder();
  final offs = <int>[], lens = <int>[];
  for (final id in ids) {
    offs.add(data.length);
    lens.add(byId[id]!.length);
    data.add(byId[id]!);
  }
  final dir = <int>[
    ..._varint(ids.length),
    for (var i = 0; i < ids.length; i++)
      ..._varint(ids[i] - (i == 0 ? 0 : ids[i - 1])),
    for (final _ in ids) ..._varint(1),
    for (final l in lens) ..._varint(l),
    for (final o in offs) ..._varint(o + 1),
  ];
  final root = gzip.encode(dir);
  const headerLen = 127;
  final rootOff = headerLen, dataOff = rootOff + root.length;
  final h = ByteData(headerLen);
  final magic = utf8.encode('PMTiles');
  for (var i = 0; i < 7; i++) {
    h.setUint8(i, magic[i]);
  }
  h.setUint8(7, 3);
  h.setUint64(8, rootOff, Endian.little);
  h.setUint64(16, root.length, Endian.little);
  h.setUint64(56, dataOff, Endian.little);
  h.setUint64(64, data.length, Endian.little);
  h.setUint8(97, 2); // internal: gzip
  h.setUint8(98, 2); // tiles: gzip
  h.setUint8(99, 1); // mvt
  h.setUint8(100, 0);
  h.setUint8(101, 15);
  return Uint8List.fromList(
      [...h.buffer.asUint8List(), ...root, ...data.takeBytes()]);
}

/// Serves `builds.json` and `/t.pmtiles` with Range support.
Future<HttpServer> serve(Uint8List archive, {List<String>? log}) async {
  final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  s.listen((rq) async {
    log?.add('${rq.uri.path} ${rq.headers.value('range') ?? ''}');
    if (rq.uri.path == '/builds.json') {
      rq.response.write(jsonEncode([
        {'key': 't.pmtiles'}
      ]));
    } else {
      final m = RegExp(r'bytes=(\d+)-(\d+)')
          .firstMatch(rq.headers.value('range') ?? '');
      final a = int.parse(m!.group(1)!), b = int.parse(m.group(2)!);
      final end = b + 1 > archive.length ? archive.length : b + 1;
      rq.response.statusCode = 206;
      rq.response.add(archive.sublist(a, end));
    }
    await rq.response.close();
  });
  return s;
}

void main() {
  test('Hilbert tile ids match the PMTiles spec', () {
    expect(zxyToTileId(0, 0, 0), 0);
    expect(zxyToTileId(1, 0, 0), 1);
    expect(zxyToTileId(1, 0, 1), 2);
    expect(zxyToTileId(1, 1, 1), 3);
    expect(zxyToTileId(1, 1, 0), 4);
    expect(zxyToTileId(2, 0, 0), 5);
    // z3 starts after 1 + 4 + 16 = 21 tiles.
    expect(zxyToTileId(3, 0, 0), 21);
  });

  test('directory parsing and lookup (runs, leaves)', () {
    final dir = parseDirectory(Uint8List.fromList([
      ..._varint(3),
      ..._varint(10), ..._varint(5), ..._varint(10), // ids 10, 15, 25
      ..._varint(2), ..._varint(1), ..._varint(0), // 25 is a leaf
      ..._varint(100), ..._varint(50), ..._varint(80),
      ..._varint(1), ..._varint(0), ..._varint(1001),
    ]));
    expect(dir.map((e) => e.tileId), [10, 15, 25]);
    expect(dir[1].offset, 100, reason: '0 = right after the previous');
    expect(dir[2].offset, 1000);
    expect(findEntry(dir, 11)!.tileId, 10, reason: 'inside the run of 2');
    expect(findEntry(dir, 12), isNull);
    expect(findEntry(dir, 9), isNull);
    expect(findEntry(dir, 99)!.runLength, 0, reason: 'leaf');
  });

  test('tile ranges around a point', () {
    const c = LatLng(34.06, -84.29);
    final r = tileRangeAround(c, 10, 15);
    expect(r.count, greaterThan(1000));
    expect(tileRangeAround(c, 10, 0).count, 1);
    final total = OfflineMaps.tileCount(c, 10);
    expect(total, inInclusiveRange(1500, 3000));
    expect(OfflineMaps.tileCount(c, 5), lessThan(total));
  });

  test('ZIP table', () {
    final z =
        ZipCodes.parse('# h\n30004,34.1234,-84.2900\n00601,18.18,-66.75\n');
    expect(z.length, 2);
    expect(z['30004'], const LatLng(34.1234, -84.29));
    expect(z['99999'], isNull);
  });

  test('download an area, read its tiles, delete it', () async {
    const c = LatLng(34.06, -84.29);
    // Tiles inside the area at z14/15 and one far away.
    final (x15, y15) = tileOf(c, 15);
    final (x14, y14) = tileOf(c, 14);
    final archive = buildArchive({
      (15, x15, y15): utf8.encode('tile-15'),
      (14, x14, y14): utf8.encode('tile-14'),
      (0, 0, 0): utf8.encode('world'),
      (15, 0, 0): utf8.encode('far away'),
    });
    final log = <String>[];
    final server = await serve(archive, log: log);
    final dir = await Directory.systemTemp.createTemp('offline_maps');
    addTearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });
    final base = 'http://127.0.0.1:${server.port}';
    // flutter_test answers every HttpClient request with 400; this test
    // talks to its own localhost server.
    final m = await HttpOverrides.runWithHttpOverrides(
        () => OfflineMaps.load(dir,
            buildsUrl: '$base/builds.json', buildBase: '$base/'),
        _RealHttp());
    final area = await m.download('30022', c, radiusMiles: 2);
    expect(m.error, isNull);
    expect(area!.tiles, 3, reason: 'z0, z14, z15; not the far tile');
    expect(area.build, 't.pmtiles');
    expect(utf8.decode((await m.tile(15, x15, y15))!), 'tile-15');
    expect(utf8.decode((await m.tile(0, 0, 0))!), 'world');
    expect(await m.tile(15, 0, 0), isNull);
    expect(area.covers(c), isTrue);
    expect(area.covers(const LatLng(40, -100)), isFalse);
    // The three tiles sit together: one data request.
    expect(log.where((l) => l.startsWith('/t.pmtiles')).length, 2,
        reason: 'header+root, then the tiles in one range');

    // Reloads from disk.
    final again = await OfflineMaps.load(dir);
    expect(again.areas.single.zip, '30022');
    expect(utf8.decode((await again.tile(14, x14, y14))!), 'tile-14');
    await again.remove(again.areas.single);
    expect(again.areas, isEmpty);
    expect(await again.tile(14, x14, y14), isNull);
    m.dispose();
    again.dispose();
  });

  test('a failed download says why and leaves nothing behind', () async {
    final dir = await Directory.systemTemp.createTemp('offline_maps');
    addTearDown(() => dir.delete(recursive: true));
    final m = await OfflineMaps.load(dir,
        buildsUrl: 'http://127.0.0.1:9/builds.json',
        buildBase: 'http://127.0.0.1:9/');
    final a = await m.download('30022', const LatLng(34, -84), radiusMiles: 1);
    expect(a, isNull);
    expect(m.error, startsWith('Download failed'));
    expect(m.areas, isEmpty);
    expect(m.downloading, isFalse);
    m.dispose();
  });

  test('the map style parses for day and night', () {
    expect(offlineMapTheme(night: false).layers, isNotEmpty);
    expect(offlineMapTheme(night: true).layers.length,
        offlineMapTheme(night: false).layers.length);
  });

  testWidgets('Map > Offline maps: ZIP, estimate, unknown ZIP, Wi-Fi gate',
      (tester) async {
    final maps = OfflineMaps.none()
      ..zips = ZipCodes.parse('30269,33.3982,-84.5713\n');
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.map', offlineMaps: maps);
    await pumpDash(tester, c);
    await tester.tap(find.byKey(const Key('map.offline')));
    await settle(tester);
    await tester.pump();
    final download = find.byKey(const Key('offline.download'));
    expect(tester.widget<FilledButton>(download).onPressed, isNull);
    await tester.enterText(find.byKey(const Key('offline.zip')), '30269');
    await tester.pump();
    expect(find.byKey(const Key('offline.estimate')), findsOneWidget);
    expect(tester.widget<FilledButton>(download).onPressed, isNotNull);
    await tester.enterText(find.byKey(const Key('offline.zip')), '99999');
    await tester.pump();
    expect(find.byKey(const Key('offline.unknownZip')), findsOneWidget);
    expect(tester.widget<FilledButton>(download).onPressed, isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}

class _RealHttp extends HttpOverrides {}
