// Guarantees checked on the source: cart_core's only charger writes are
// Start and Stop, in one place (`ChargerBusSource.send`, called only by
// `ChargerCommandGate` after a confirmed intent); it never reads a profile;
// its public library does not hand out driver objects; every relay-box
// console write goes through ConsoleGuard; and the app's DashBackend has no
// command method, only claim-once ports (relay-box-and-mesh-integration.md
// §4.3).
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

/// The one history read path (read-only): one more `withClient`, in the
/// marked region of [_commandFile], calling only these client reads.
const _readPath = ['withClient'];
const _historyReads = {'getStatusInt', 'historyRecord'};
const _readStart = '// ---- history read path';
const _readEnd = '// ---- end of the history read path';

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
    expect(allowed..sort(), [..._commandPath, ..._readPath]..sort());
    final src = File(_commandFile).readAsStringSync();
    expect(src, isNot(contains('equalize()')),
        reason: 'Equalize is not a dash command');
  });

  test('the history read path is read-only: only the cycle count and records',
      () {
    final src = File(_commandFile).readAsStringSync();
    final start = src.indexOf(_readStart), end = src.indexOf(_readEnd);
    expect(start, greaterThan(0));
    expect(end, greaterThan(start));
    expect(src.indexOf(_readStart, start + 1), -1, reason: 'one region');
    final region = src.substring(start, end);
    expect(RegExp(r'\.withClient\s*\(').allMatches(region), hasLength(1));
    expect(region, contains('lowPriority: true'));
    // Every call on the client inside the region is a known read.
    final calls = {
      for (final m in RegExp(r'\bc\.(\w+)\s*\(').allMatches(region)) m[1]!
    };
    expect(calls, _historyReads);
    expect(region, contains('StatusField.totalChargeCycles'));
    // Status reads: the cycle count and the minutes since the last charge.
    expect({
      for (final m in RegExp(r'StatusField\.(\w+)').allMatches(region)) m[1]!
    }, {
      'totalChargeCycles',
      'lastChargeCycleEndedTime'
    });
    // And outside it, the only withClient is the command path's.
    final outside = src.substring(0, start) + src.substring(end);
    expect(RegExp(r'\.withClient\s*\(').allMatches(outside), hasLength(1));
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

  group('relay box', () {
    String rel(File f) => f.path.replaceAll('\\', '/');

    test('every console write in cart_core goes through ConsoleGuard', () {
      // The runner, the raw transport and the NodeSession itself are only
      // touched in mesh_node_session.dart, and there the runner only ever
      // gets a GuardedLine's text.
      final session = RegExp(r'\brunner\.run\(|\.runJson\(|\btransport\.write\('
          r'|\bNodeSession\(');
      const sessionFile = 'lib/src/relay/mesh_node_session.dart';
      final hits = <String>[];
      for (final f in _dartFiles('lib')) {
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final l = lines[i];
          if (l.trimLeft().startsWith('//')) continue;
          if (!session.hasMatch(l)) continue;
          final ok = rel(f).endsWith(sessionFile) &&
              (l.contains('runner.run(g.line') || l.contains('NodeSession('));
          if (!ok) hits.add('${f.path}:${i + 1}: ${l.trim()}');
        }
      }
      expect(hits, isEmpty, reason: hits.join('\n'));
      final src = File(sessionFile).readAsStringSync();
      expect(src, contains('Future<CommandResult> run(GuardedLine g'));
      expect(src, contains('openPreamble: ConsoleGuard.lineKill()'));
      expect(src, contains('profile: ProvisionProfile.cartDash'));
    });

    test('only ConsoleGuard mints a GuardedLine', () {
      final mint = RegExp(r'GuardedLine\._\(');
      final hits = [
        for (final f in _dartFiles('lib'))
          if (!rel(f).endsWith('lib/src/relay/console_guard.dart') &&
              mint.hasMatch(f.readAsStringSync()))
            f.path,
      ];
      expect(hits, isEmpty);
    });

    test('no relay code spells a toggle or a never-sent command', () {
      final forbidden = RegExp('[\'"](control gpio toggle|reboot|ota|'
          r'json save|wifi|ble mode|ble pin|ble bonds|netkey)\b');
      for (final f in _dartFiles('lib/src/relay')) {
        if (rel(f).endsWith('console_guard.dart')) continue;
        expect(forbidden.hasMatch(f.readAsStringSync()), isFalse,
            reason: f.path);
      }
    });

    test("the app's DashBackend has no command method, only claim-once ports",
        () {
      final src =
          File('../../apps/cart_dash/lib/src/backend.dart').readAsStringSync();
      final start = src.indexOf('abstract class DashBackend {');
      expect(start, isNonNegative);
      final body = src.substring(start, src.indexOf('\n}\n', start));
      for (final claim in [
        'ChargerCommandPort claimChargerCommands();',
        'AccessoryCommandPort claimAccessoryCommands();',
        'MeshMessagePort claimMeshMessages();',
        'BoxAdminPort claimBoxAdmin();',
      ]) {
        expect(body, contains(claim));
      }
      // No generic command method and no accessory, mesh or console verb
      // on the backend itself.
      expect(
          body,
          isNot(matches(RegExp(
              r'\b(sendCommand|command|setAccessory|writeRelay|runConsole|'
              r'sendMessage|console)\s*\('))));
      // Each claim throws on a second call (CoreBackend).
      final core = src.substring(src.indexOf('class CoreBackend'));
      for (final flag in [
        'charger commands already claimed',
        'accessory commands already claimed',
        'mesh messages already claimed',
        'box admin already claimed',
      ]) {
        expect(core, contains(flag));
      }
    });
  });
}
