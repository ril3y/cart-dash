// M0 guarantees, checked on the source: cart_core never calls a charger
// write or a profile read, and its public library does not hand out driver
// objects that could.
import 'dart:io';

import 'package:test/test.dart';

/// ChargerClient / ChargerSession members that write to the charger or read
/// a profile (fn 36). None may be called from cart_core in M0.
const _forbiddenCalls = [
  'startCharge',
  'stopCharge',
  'resetCharger',
  'setClock',
  'setField',
  'setString',
  'setInt',
  'save',
  'command',
  'raw',
  'writeBatteryProfileRaw',
  'writeSystemProfileRaw',
  'activeBatteryProfile',
  'batteryProfile',
  'getProfile',
  'withClient',
  'rereadIds',
];

Iterable<File> _dartFiles(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));

void main() {
  test('no charger write or profile call anywhere in cart_core/lib', () {
    final call = RegExp(r'\.(' + _forbiddenCalls.join('|') + r')\s*\(');
    final hits = <String>[];
    for (final f in _dartFiles('lib')) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        if (l.trimLeft().startsWith('//')) continue;
        if (call.hasMatch(l)) hits.add('${f.path}:${i + 1}: ${l.trim()}');
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('the session is created without clock sync on connect', () {
    final src = File('lib/src/charger_source.dart').readAsStringSync();
    expect(src, contains('syncClockOnConnect: false'));
  });

  test('the public library re-exports no driver package', () {
    final lib = File('lib/cart_core.dart').readAsStringSync();
    expect(lib, isNot(contains('package:lester_')));
    expect(lib, isNot(contains('package:excar_')));
    expect(lib, contains("show CartCore, CartAssets, BridgeConnector"));
  });
}
