// ignore_for_file: depend_on_referenced_packages
// Real download from the Protomaps build (network). Not part of the suite:
//   flutter test tool/offline_live_check.dart
import 'dart:io';

import 'package:cart_dash/src/map/offline/offline_maps.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_tile/vector_tile.dart';

class _RealHttp extends HttpOverrides {}

void main() {
  test('download 10 mi around ZIP 30269', () async {
    final zips =
        ZipCodes.parse(File('assets/map/us_zip.csv').readAsStringSync());
    final c = zips['30269']!;
    final dir = await Directory.systemTemp.createTemp('offline_live');
    final m = await HttpOverrides.runWithHttpOverrides(
        () => OfflineMaps.load(dir), _RealHttp());
    final sw = Stopwatch()..start();
    var last = '';
    m.addListener(() {
      final p = m.progress;
      if (p != null && p.phase != last) {
        last = p.phase;
        // ignore: avoid_print
        print('${sw.elapsed.inSeconds}s ${p.phase} ${p.total}');
      }
    });
    final a = await m.download('30269', c, radiusMiles: 10);
    // ignore: avoid_print
    print('done in ${sw.elapsed.inSeconds}s: ${a?.tiles} tiles, '
        '${((a?.bytes ?? 0) / 1e6).toStringAsFixed(1)} MB, error ${m.error}');
    final (x, y) = tileOf(c, 15);
    final t = VectorTile.fromBytes(bytes: (await m.tile(15, x, y))!);
    // ignore: avoid_print
    print('z15 tile: ${[
      for (final l in t.layers) '${l.name}:${l.features.length}'
    ]}');
    expect(a, isNotNull);
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
