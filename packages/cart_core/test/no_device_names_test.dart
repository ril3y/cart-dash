// "No device names in the math" (docs/specs/2026-10-27-pack-data-model.md):
// the session math (cart_log) and the battery analysis (the estimate, the
// pack fusion) read `battery.*`, never a device's own keys. Only the
// adapters (pack_adapters.dart) and cart_log's legacy map and charger
// extras may name them. Comments are not code: they may say "Lester".
import 'dart:io';

import 'package:test/test.dart';

/// A device key (`Keys.chargerAmps`, `Keys.packCurrent`, `'charger.volts'`)
/// or a device's name in code.
final _deviceRef = RegExp(
    r'''Keys\.(charger|pack)[A-Z]\w*|['"](charger|pack)\.\w|excar|lester''',
    caseSensitive: false);

/// [source] without `//` comments (doc comments included).
String _code(String source) => [
      for (final line in source.split('\n'))
        line.replaceFirst(RegExp(r'//.*$'), ''),
    ].join('\n');

List<String> _violations(Iterable<File> files) => [
      for (final f in files)
        for (final m in _deviceRef.allMatches(_code(f.readAsStringSync())))
          '${f.path}: ${m.group(0)}',
    ];

void main() {
  test('cart_log names no device outside its legacy map and extras', () {
    final files = Directory('../cart_log/lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) =>
            !f.path.endsWith('/legacy.dart') &&
            !f.path.endsWith('/extras.dart'))
        .toList();
    expect(files.length, greaterThan(5), reason: 'the scan found cart_log');
    expect(_violations(files), isEmpty);
  });

  test('the battery analysis (estimate, fusion) names no device', () {
    final files = [
      File('lib/src/battery_estimate.dart'),
      File('lib/src/pack_fusion.dart'),
    ];
    for (final f in files) {
      expect(f.existsSync(), isTrue, reason: f.path);
    }
    expect(_violations(files), isEmpty);
  });

  test('the check itself sees a device key', () {
    expect(_deviceRef.hasMatch('read(Keys.chargerAmps)'), isTrue);
    expect(_deviceRef.hasMatch("s['pack.current']"), isTrue);
    expect(_deviceRef.hasMatch('read(Keys.batteryCurrent)'), isFalse);
    expect(_code('x(); // the Lester'), 'x(); ');
  });
}
