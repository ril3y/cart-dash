// Saves a small real offline area (0.3 mi around ZIP 30269's centre) as the
// golden-test fixture test/fixtures/offline_maps (network):
//   flutter test tool/offline_fixture.dart
import 'dart:io';

import 'package:cart_dash/src/map/offline/offline_maps.dart';
import 'package:flutter_test/flutter_test.dart';

class _RealHttp extends HttpOverrides {}

void main() {
  test('save fixture', () async {
    final zips =
        ZipCodes.parse(File('assets/map/us_zip.csv').readAsStringSync());
    final dir = Directory('test/fixtures/offline_maps');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    final m = await HttpOverrides.runWithHttpOverrides(
        () => OfflineMaps.load(dir), _RealHttp());
    final a = await m.download('30269', zips['30269']!, radiusMiles: 0.3);
    expect(a, isNotNull, reason: m.error);
    // ignore: avoid_print
    print('${a!.tiles} tiles, ${a.bytes} B');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
