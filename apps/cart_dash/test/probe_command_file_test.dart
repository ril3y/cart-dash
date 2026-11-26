import 'dart:convert';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/controller/probe_command_file.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

// The parked-test probe's one-shot operator command (design section 13 and
// Codex's probe review): a command runs once, now, or never.
void main() {
  late Directory dir;
  late GoldenTuningIo io;
  late DriveModeService modes;
  late DateTime now;
  late Duration mono;
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('probe_cmd');
    io = GoldenTuningIo();
    modes = DriveModeService(io, MemoryTuningBaselineStore(durable: true),
        probeTest: true);
    await modes.refresh();
    now = DateTime(2026, 11, 26, 15);
    mono = Duration.zero;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ProbeCommandFile make({void Function(File)? delete}) =>
      ProbeCommandFile(dir.path, () => modes,
          clock: () => now, monotonic: () => mono, delete: delete);

  int ms(DateTime t) => t.millisecondsSinceEpoch;

  void armIt({String? token, DateTime? at}) =>
      File('${dir.path}/probe_test.arm').writeAsStringSync(
          jsonEncode({'token': token ?? io.token, 'at': ms(at ?? now)}));

  void send(String op,
          {String id = 'c1', String? token, DateTime? at, String? raw}) =>
      File('${dir.path}/probe_cmd.json').writeAsStringSync(raw ??
          jsonEncode({
            'id': id,
            'op': op,
            'token': token ?? io.token,
            'at': ms(at ?? now),
          }));

  List<Map<String, Object?>> log() => [
        for (final l in File('${dir.path}/probe_test.log').readAsLinesSync())
          jsonDecode(l) as Map<String, Object?>
      ];

  bool gone() =>
      !File('${dir.path}/probe_cmd.json').existsSync() &&
      !File('${dir.path}/probe_test.arm').existsSync();

  test('leftover arming and command at startup are discarded, never run',
      () async {
    armIt();
    send('probe');
    final f = make();
    expect(gone(), isTrue);
    await f.poll();
    expect(io.writes, isEmpty);
    expect(log().map((l) => l['outcome']), ['discarded', 'discarded']);
  });

  test('publishes the current connection token', () async {
    final f = make();
    await f.poll();
    final s =
        jsonDecode(File('${dir.path}/probe_test.session').readAsStringSync())
            as Map;
    expect(s['token'], 'golden-1');
  });

  test(
      'armed probe runs once; a restore needs fresh arming; both consumed '
      'before running', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('probe');
    await f.poll();
    expect(gone(), isTrue);
    expect(io.writes, ['ThroMap']);
    expect(io.vector, kProbeVector);
    send('restore', id: 'c2');
    await f.poll();
    expect(io.writes, ['ThroMap'], reason: 'not armed: the arming was used');
    expect(log().last['detail'], 'not armed');
    armIt();
    send('restore', id: 'c3');
    await f.poll();
    expect(io.writes, ['ThroMap', 'ThroMap']);
    expect(io.vector, kOwnerControllerProfile.reference);
    final outcomes = log().map((l) => '${l['id']} ${l['outcome']}').toList();
    expect(outcomes, [
      'c1 accepted',
      'c1 completed',
      'c2 refused',
      'c3 accepted',
      'c3 completed',
    ]);
  });

  for (final (name, setup, why) in [
    (
      'a delayed command after a reconnect (old token)',
      (DateTime n) {
        armIt();
        send('probe');
        io.token = 'golden-2';
      },
      'another connection',
    ),
    (
      'a future timestamp',
      (DateTime n) {
        armIt();
        send('probe', at: n.add(const Duration(seconds: 5)));
      },
      'future',
    ),
    (
      'an expired command',
      (DateTime n) {
        armIt(at: n.subtract(const Duration(seconds: 50)));
        send('probe', at: n.subtract(const Duration(seconds: 40)));
      },
      'expired',
    ),
    (
      'made before the app started',
      (DateTime n) {
        armIt(at: n.subtract(const Duration(minutes: 5)));
        send('probe', at: n.subtract(const Duration(minutes: 5)));
      },
      'before this app started',
    ),
    (
      'malformed',
      (DateTime n) {
        armIt();
        send('probe', raw: '{nope');
      },
      'malformed',
    ),
    (
      'an unknown op',
      (DateTime n) {
        armIt();
        send('sport');
      },
      'unknown op',
    ),
  ]) {
    test('refused, never run: $name', () async {
      final f = make();
      now = now.add(const Duration(seconds: 60));
      setup(now);
      await f.poll();
      expect(gone(), isTrue);
      expect(io.writes, isEmpty);
      expect(log().last['outcome'], 'refused');
      expect('${log().last['detail']}', contains(why));
      // And nothing happens later when it would have been eligible.
      io.token = 'golden-1';
      await f.poll();
      expect(io.writes, isEmpty);
    });
  }

  test('a duplicate id is refused', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('probe', id: 'same');
    await f.poll();
    armIt();
    send('restore', id: 'same');
    await f.poll();
    expect(io.writes, ['ThroMap']);
    expect(log().last['detail'], 'duplicate id');
  });

  test(
      'the files cannot be deleted: nothing runs, and the fault blocks every '
      'later command', () async {
    var fail = true;
    final f = make(delete: (file) {
      if (fail) throw const FileSystemException('read-only');
      file.deleteSync();
    });
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('probe');
    await f.poll();
    expect(io.writes, isEmpty);
    expect(log().last['outcome'], 'fault');
    fail = false;
    armIt();
    send('probe', id: 'c2');
    await f.poll();
    expect(io.writes, isEmpty);
    expect('${log().last['detail']}', contains('blocked by a fault'));
  });

  test('a refused probe (not neutral) is not retried when neutral returns',
      () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    io.forward = true;
    armIt();
    send('probe');
    await f.poll();
    expect(io.writes, isEmpty);
    expect('${log().last['detail']}', contains('not neutral'));
    io.forward = false;
    await f.poll();
    await f.poll();
    expect(io.writes, isEmpty);
  });
}
