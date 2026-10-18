// ignore_for_file: avoid_print, depend_on_referenced_packages
// Fetches one tile from the newest Protomaps build through PmTilesReader
// and decodes it with vector_tile (checks both against the real archive).
//
//   dart run tool/pmtiles_probe.dart [lat] [lon] [zoom]
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cart_dash/src/map/offline/pmtiles.dart';
import 'package:vector_tile/vector_tile.dart';

Future<void> main(List<String> a) async {
  final lat = a.isNotEmpty ? double.parse(a[0]) : 33.40;
  final lon = a.length > 1 ? double.parse(a[1]) : -84.60;
  final z = a.length > 2 ? int.parse(a[2]) : 14;
  final http = HttpClient();
  final builds = jsonDecode(await (await (await http.getUrl(
              Uri.parse('https://build-metadata.protomaps.dev/builds.json')))
          .close())
      .transform(utf8.decoder)
      .join()) as List;
  final key = (builds.last as Map)['key'] as String;
  final url = Uri.parse('https://build.protomaps.com/$key');
  var requests = 0;
  Future<Uint8List> read(int off, int len) async {
    requests++;
    final rq = await http.getUrl(url);
    rq.headers.set('Range', 'bytes=$off-${off + len - 1}');
    final rs = await rq.close();
    final b = BytesBuilder();
    await for (final c in rs) {
      b.add(c);
    }
    return b.takeBytes();
  }

  final r = PmTilesReader(read);
  final h = await r.header();
  print('$key: tiles ${h.tileType} compression ${h.tileCompression} '
      'zoom ${h.minZoom}-${h.maxZoom}');
  final n = 1 << z;
  final x = ((lon + 180) / 360 * n).floor();
  final latR = lat * math.pi / 180;
  final y = ((1 - math.log(math.tan(latR) + 1 / math.cos(latR)) / math.pi) /
          2 *
          n)
      .floor();
  final ref = await r.locate(z, x, y);
  print('tile $z/$x/$y at ${ref?.offset} (${ref?.length} B), '
      '$requests requests');
  final data = PmTilesReader.decompress(await r.raw(ref!), h.tileCompression);
  final tile = VectorTile.fromBytes(bytes: data);
  for (final l in tile.layers) {
    print('  ${l.name}: ${l.features.length} features');
  }
  http.close();
}
