import 'dart:async';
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

  void armIt({String? token, DateTime? at, int? gen}) =>
      File('${dir.path}/probe_test.arm').writeAsStringSync(jsonEncode({
        'token': token ?? io.token,
        'generation': gen ?? modes.operationGeneration,
        'at': ms(at ?? now),
      }));

  void send(String op,
          {String id = 'c1',
          String? token,
          DateTime? at,
          int? gen,
          String? raw}) =>
      File('${dir.path}/probe_cmd.json').writeAsStringSync(raw ??
          jsonEncode({
            'id': id,
            'op': op,
            'token': token ?? io.token,
            'generation': gen ?? modes.operationGeneration,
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
    expect(s['generation'], modes.operationGeneration);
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
    final outcomes = log()
        .where((l) => l['outcome'] != 'evidence')
        .map((l) => '${l['id']} ${l['outcome']}')
        .toList();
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

  test(
      'a command arriving while one runs is consumed and refused at once, '
      'never run afterwards; its id stays reserved', () async {
    final held = HeldReadIo();
    modes = DriveModeService(held, MemoryTuningBaselineStore(durable: true),
        probeTest: true);
    await modes.refresh();
    final f = make();
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('probe');
    held.hold();
    final first = f.poll();
    await Future<void>.delayed(Duration.zero);
    armIt();
    send('restore', id: 'r1');
    await f.poll(); // while the probe runs
    expect(gone(), isTrue, reason: 'consumed, not left pending');
    held.release();
    await first;
    await f.poll();
    await f.poll();
    expect(held.writes, ['ThroMap'], reason: 'only the probe');
    expect(
        log().where((l) => l['id'] == 'r1').map((l) => l['outcome']).toList(),
        ['refused']);
    // r1 can't be resubmitted later, even armed.
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('restore', id: 'r1');
    await f.poll();
    expect(held.writes, ['ThroMap']);
    expect(log().last['detail'], 'duplicate id');
  });

  test('a refused id is reserved: fixing the cause needs a new id', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    send('probe', id: 'same'); // not armed
    await f.poll();
    expect(log().last['detail'], 'not armed');
    armIt();
    send('probe', id: 'same');
    await f.poll();
    expect(io.writes, isEmpty);
    expect(log().last['detail'], 'duplicate id');
  });

  test(
      'a busy service (a refresh in progress) is a refusal, never logged as '
      'completed', () async {
    final held = HeldReadIo();
    modes = DriveModeService(held, MemoryTuningBaselineStore(durable: true),
        probeTest: true);
    await modes.refresh();
    final f = make();
    now = now.add(const Duration(seconds: 1));
    held.hold();
    final refresh = modes.refresh();
    await Future<void>.delayed(Duration.zero);
    armIt();
    send('probe');
    await f.poll();
    held.release();
    await refresh;
    expect(held.writes, isEmpty);
    expect(log().last['outcome'], 'refused');
    expect('${log().last['detail']}', contains('busy'));
    expect(log().any((l) => l['outcome'] == 'completed'), isFalse);
  });

  test(
      'evidence: every step of probe and restore, with the session and full '
      'vectors', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('probe');
    await f.poll();
    final ev = [
      for (final l in log())
        if (l['outcome'] == 'evidence') l['data']! as Map
    ];
    expect(ev.map((e) => e['step']), ['start', 'frame', 'readback', 'final']);
    final start = ev.first;
    expect(start['session'], 'golden-1');
    expect((start['vector']! as Map)['ThroMap'], 3500);
    expect(start['retain'], 0);
    expect((start['identity']! as Map)['table'], 'TFW-P0301');
    expect(ev[1]['param'], 'ThroMap');
    expect(ev[1]['value'], 3600);
    expect(ev[1]['result'], 'ok');
    expect((ev[2]['vector']! as Map)['ThroMap'], 3600);
    expect((ev.last['vector']! as Map)['ThroMap'], 3600);
    final done = log().lastWhere((l) => l['outcome'] == 'completed');
    expect(done['session'], 'golden-1');
    expect((done['data']! as Map)['framesSent'], 1);
    expect((done['data']! as Map)['framesUnknown'], 0);
    expect(ev.every((e) => e['t'] is String && e['monoUs'] is int), isTrue);
  });

  test('an unwritable evidence log: nothing runs', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    Directory('${dir.path}/probe_test.log').createSync(); // can't append
    armIt();
    send('probe');
    await f.poll();
    expect(io.writes, isEmpty);
  });

  test(
      'a valid command with a malformed arming: refused, and its id stays '
      'reserved', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    send('probe', id: 'ma');
    File('${dir.path}/probe_test.arm').writeAsStringSync('{bad');
    await f.poll();
    expect(log().last['detail'], 'malformed arming');
    expect(log().last['id'], 'ma');
    armIt();
    send('probe', id: 'ma');
    await f.poll();
    expect(io.writes, isEmpty);
    expect(log().last['detail'], 'duplicate id');
  });

  test(
      'a whole refresh between two polls: a command made during it is '
      'refused, never run', () async {
    final held = HeldReadIo();
    modes = DriveModeService(held, MemoryTuningBaselineStore(durable: true),
        probeTest: true);
    await modes.refresh();
    final f = make();
    await f.poll(); // publishes the generation
    now = now.add(const Duration(seconds: 1));
    held.hold();
    final refresh = modes.refresh();
    await Future<void>.delayed(Duration.zero);
    // The operator uses the published generation (from before the
    // refresh) while it runs.
    final published =
        jsonDecode(File('${dir.path}/probe_test.session').readAsStringSync())
            as Map;
    armIt(gen: published['generation'] as int);
    send('probe', gen: published['generation'] as int);
    held.release();
    await refresh;
    expect(modes.busy, isFalse);
    await f.poll();
    expect(held.writes, isEmpty);
    expect(log().last['detail'], 'another operation ran since it was made');
  });

  test('the generation is checked again by the service as it starts', () async {
    final r = await modes.probeCommand(io.token,
        toProbe: true, generation: modes.operationGeneration - 1);
    expect(r.started, isFalse);
    expect(r.reason, contains('another operation'));
    expect(io.writes, isEmpty);
  });

  test('a firmware-refused (INVCMD) probe frame still counts as sent',
      () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    io.result = TuningWriteResult.refused;
    armIt();
    send('probe');
    await f.poll();
    final done = log().lastWhere((l) => l['outcome'] == 'completed');
    expect((done['data']! as Map)['framesSent'], 1);
  });

  test('offset-on then offset-off: the pedal offset 0 -> 400 -> 0', () async {
    final f = make();
    now = now.add(const Duration(seconds: 1));
    armIt();
    send('offset-on', id: 'o1');
    await f.poll();
    expect(io.calibration.offset, 400);
    expect(io.vector, kOwnerControllerProfile.reference);
    expect(log().last['detail'], contains('pedal offset 4 %'));
    armIt();
    send('offset-off', id: 'o2');
    await f.poll();
    expect(io.calibration.offset, 0);
    expect(io.writes, ['ThroOffset', 'ThroOffset']);
  });
}

/// GoldenTuningIo whose reads can be held, to keep an operation running.
class HeldReadIo extends GoldenTuningIo {
  Completer<void>? _gate;
  void hold() => _gate = Completer<void>();
  void release() {
    _gate?.complete();
    _gate = null;
  }

  @override
  Future<TuningSnapshot> read(TuningSession s) async {
    final g = _gate;
    if (g != null) await g.future;
    return super.read(s);
  }
}
