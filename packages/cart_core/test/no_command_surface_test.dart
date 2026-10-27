// Guarantees checked on the source: cart_core's only charger writes are
// Start and Stop, in one place (`ChargerBusSource.send`, called only by
// `ChargerCommandGate` after a confirmed intent); it never reads a profile;
// and its public library does not hand out driver objects.
import 'dart:io';

import 'package:test/test.dart';

import 'api_surface.dart';

/// ChargerClient / ChargerSession members that write to the charger or read
/// a profile (fn 36). None may be called from cart_core, except
/// [_commandPath].
const _forbiddenCalls = [
  'startCharge',
  'stopCharge',
  'equalize',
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

/// The one command path: these calls, each exactly once, in this file.
const _commandFile = 'lib/src/charger_source.dart';
const _commandPath = ['withClient', 'startCharge', 'stopCharge'];

void main() {
  test(
      'the only charger writes are Start and Stop, once each, in '
      'ChargerBusSource.send', () {
    final call = RegExp(r'\.(' + _forbiddenCalls.join('|') + r')\s*\(');
    final hits = <String>[];
    final allowed = <String>[];
    for (final f in _dartFiles('lib')) {
      final lines = f.readAsLinesSync();
      final inCommandFile = f.path.replaceAll('\\', '/').endsWith(_commandFile);
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        if (l.trimLeft().startsWith('//')) continue;
        for (final m in call.allMatches(l)) {
          if (inCommandFile && _commandPath.contains(m[1])) {
            allowed.add(m[1]!);
          } else {
            hits.add('${f.path}:${i + 1}: ${l.trim()}');
          }
        }
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
    expect(allowed..sort(), [..._commandPath]..sort());
    final src = File(_commandFile).readAsStringSync();
    expect(src, isNot(contains('equalize()')),
        reason: 'Equalize is not a dash command');
  });

  test('the session is created without clock sync on connect', () {
    final src = File('lib/src/charger_source.dart').readAsStringSync();
    expect(src, contains('syncClockOnConnect: false'));
  });

  test('the public library re-exports no driver package', () {
    final lib = File('lib/cart_core.dart').readAsStringSync();
    expect(lib, isNot(contains('package:lester_')));
    expect(lib, isNot(contains('package:excar_')));
    // Whitespace-insensitive: dart format may wrap the show list.
    expect(lib.replaceAll(RegExp(r'\s+'), ' '),
        contains('show CartCore, CartAssets, BridgeConnector'));
  });

  // Dart lets callers use members of an inferred type without importing its
  // library, so "no driver export" is not enough: no public member of either
  // public library may hand out a driver type (spec 5.4 #3, no initiative
  // over drivers).
  group('no public member hands out a driver object', () {
    for (final lib in ['lib/cart_core.dart', 'lib/io.dart']) {
      test(lib, () async {
        final leaks = await driverLeaks(lib);
        expect(leaks, isEmpty, reason: leaks.join('\n'));
      }, timeout: const Timeout(Duration(minutes: 2)));
    }

    test(
        'the walker catches planted leaks (getter, callback, typedef, '
        'return type, supertype) and allows inputs', () async {
      final leaks = await driverLeaks('test/fixtures/leaky_api.dart');
      bool has(String prefix) => leaks.any((l) => l.startsWith(prefix));
      expect(has('Leaky.link:'), isTrue, reason: leaks.join('\n'));
      expect(has('Leaky.callback(f)(controller):'), isTrue,
          reason: leaks.join('\n'));
      expect(has('Opener:'), isTrue);
      expect(has('links:'), isTrue);
      expect(has('SubLink extends:'), isTrue);
      expect(has('Wrapper.inner:'), isTrue, reason: 'reached via wrapper()');
      expect(leaks.where((l) => l.contains('takes')), isEmpty);
      expect(leaks.where((l) => l.contains('Leaky.new')), isEmpty);
      expect(leaks.where((l) => l.contains('_private')), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
