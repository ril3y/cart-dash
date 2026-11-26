import 'dart:typed_data';

import 'package:excar_driver/excar_driver.dart';
import 'package:excar_protocol/excar_protocol.dart' show cmdReadMemEx;
import 'package:excar_protocol/tuning_write.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A link that is NOT a TuningWriteLink (like every read-only link).
class ReadOnlyLink implements SerialLink {
  ReadOnlyLink(this.inner);
  final SerialLink inner;
  @override
  Future<void> write(Uint8List data) {
    assertReadOnlyFrame(data);
    return inner.write(data);
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      inner.read(timeout: timeout, maxBytes: maxBytes);
  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

void main() {
  Future<(ExcarController, SimulatedExcarLink)> rig(
      {bool readOnlyLink = false}) async {
    final sim = SimulatedExcarLink.fromSeed(await seedJson());
    final c = ExcarController(
        readOnlyLink ? ReadOnlyLink(sim) : sim, await tableStore(),
        config: fastConfig);
    await c.connect();
    return (c, sim);
  }

  int i16(SimTarget t, int addr) {
    final u = t.u16(addr);
    return u >= 0x8000 ? u - 0x10000 : u;
  }

  test('the table agrees with the fixed tuning addresses', () async {
    final (c, _) = await rig();
    expect(c.table!.name, kTuningTable);
    for (final t in kTuningTargets.values) {
      expect(c.table![t.name].addr, t.addr, reason: t.name);
    }
  });

  test('a link that cannot write: refused, nothing sent', () async {
    final (c, sim) = await rig(readOnlyLink: true);
    final before = sim.target.requests;
    await expectLater(c.writeTuning(encodeTuningWrite(throMap1, 2500)),
        throwsA(isA<ExcarWriteUnavailable>()));
    expect(sim.target.requests, before);
  });

  test('a target that does not accept writes answers INVCMD; RAM unchanged',
      () async {
    final (c, sim) = await rig();
    final r = await c.writeTuning(encodeTuningWrite(throMap1, 2500));
    expect(r.isInvCmd, isTrue);
    expect(i16(sim.target, throMap1.addr), 1000);
  });

  test('accepted: OK, applied, and readable back with the normal read',
      () async {
    final (c, sim) = await rig();
    sim.target.acceptTuningWrites = true;
    final r = await c.writeTuning(encodeTuningWrite(throMap1, 2500));
    expect(r.ok, isTrue);
    expect(sim.target.tuningWritesSeen.single.raw, 2500);
    final back = await c.readMemVerified(throMap1.addr, 2);
    expect(back[0] | back[1] << 8, 2500);
    expect(sim.target.forbiddenSeen, isEmpty);
  });

  test('a lost reply: outcome unknown (applied here), never resent', () async {
    final (c, sim) = await rig();
    sim.target
      ..acceptTuningWrites = true
      ..dropNextTuningReply = true;
    await expectLater(c.writeTuning(encodeTuningWrite(throMap, 6000)),
        throwsA(isA<ExcarWriteOutcomeUnknown>()));
    expect(sim.target.tuningWritesSeen, hasLength(1), reason: 'no resend');
    expect(i16(sim.target, throMap.addr), 6000);
    // The link recovers for the next read.
    final back = await c.readMemVerified(throMap.addr, 2);
    expect(back[0] | back[1] << 8, 6000);
  });

  test('a refusal in beforeSend: nothing is sent', () async {
    final (c, sim) = await rig();
    sim.target.acceptTuningWrites = true;
    await expectLater(
        c.writeTuning(encodeTuningWrite(throMap1, 2500),
            beforeSend: (read) async {
          await read(0x01F6, 2);
          throw StateError('park brake off');
        }),
        throwsA(isA<StateError>()));
    expect(sim.target.tuningWritesSeen, isEmpty);
  });

  test(
      'beforeSend reads and the frame go out back to back, even with other '
      'reads queued meanwhile', () async {
    final (c, sim) = await rig();
    sim.target.acceptTuningWrites = true;
    final before = sim.target.commandsSeen.length;
    final queued = <Future<Object?>>[];
    final w = c.writeTuning(encodeTuningWrite(throMap, 6000),
        beforeSend: (read) async {
      // While in the slot, other work asks for the link.
      queued.add(c.readMem(0x0208, 2, lane: TxLane.live));
      await read(0x01F6, 4);
      await read(0x021E, 2);
    });
    await w;
    await Future.wait(queued);
    final seen = sim.target.commandsSeen.sublist(before);
    final write = seen.indexOf(cmdWriteMemEx);
    // Two verified slot reads (each read twice), then the write, then the
    // queued live read.
    expect(write, 4);
    expect(seen.sublist(0, 4).every((cmd) => cmd == cmdReadMemEx), isTrue);
    expect(seen.length, 6);
  });

  test('a transport failure after the frame went out: outcome unknown',
      () async {
    final sim = SimulatedExcarLink.fromSeed(await seedJson());
    final link = _FailAfterWrite(sim);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    await c.connect();
    sim.target.acceptTuningWrites = true;
    link.failReads = true;
    await expectLater(c.writeTuning(encodeTuningWrite(throMap1, 2500)),
        throwsA(isA<ExcarWriteOutcomeUnknown>()));
    expect(sim.target.tuningWritesSeen, hasLength(1));
  });

  for (final when in ['flush', 'beforeSend reads']) {
    test(
        'the session becomes invalid during $when: the synchronous dispatch '
        'check stops the frame', () async {
      final sim = SimulatedExcarLink.fromSeed(await seedJson());
      final link = _HookLink(sim);
      final c = ExcarController(link, await tableStore(), config: fastConfig);
      await c.connect();
      sim.target.acceptTuningWrites = true;
      var valid = true;
      if (when == 'flush') {
        link.onFlush = () async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          valid = false;
        };
      }
      await expectLater(
          c.writeTuning(encodeTuningWrite(throMap, 6000),
              beforeSend: (read) async {
                await read(0x021E, 2, twice: false);
                if (when == 'beforeSend reads') valid = false;
              },
              dispatchCheck: () => valid),
          throwsA(isA<ExcarWriteNotDispatched>()));
      expect(sim.target.tuningWritesSeen, isEmpty);
    });
  }

  test('link preparation (drain, flush) happens before beforeSend', () async {
    final sim = SimulatedExcarLink.fromSeed(await seedJson());
    final link = _HookLink(sim);
    final c = ExcarController(link, await tableStore(), config: fastConfig);
    await c.connect();
    sim.target.acceptTuningWrites = true;
    final order = <String>[];
    link.onFlush = () async => order.add('flush');
    await c.writeTuning(encodeTuningWrite(throMap, 6000),
        beforeSend: (read) async => order.add('beforeSend'),
        dispatchCheck: () {
          order.add('check');
          return true;
        });
    expect(order, ['flush', 'beforeSend', 'check']);
    expect(sim.target.tuningWritesSeen, hasLength(1));
  });

  group('reply on the wire', () {
    Future<(ExcarController, SimulatedExcarLink, _WireLink)> wire(
        {bool suppressEcho = false}) async {
      final sim = SimulatedExcarLink.fromSeed(await seedJson());
      final link = _WireLink(sim);
      final c = ExcarController(link, await tableStore(),
          config: ExcarControllerConfig(
              responseTimeout: const Duration(milliseconds: 20),
              suppressEcho: suppressEcho));
      await c.connect();
      sim.target.acceptTuningWrites = true;
      return (c, sim, link);
    }

    test('the ACK in one-byte pieces: OK', () async {
      final (c, sim, link) = await wire();
      link.chunk = 1;
      final r = await c.writeTuning(encodeTuningWrite(throMap, 6000));
      expect(r.ok, isTrue);
      expect(sim.target.tuningWritesSeen, hasLength(1));
    });

    test('the request echoed before the ACK, split and coalesced: OK',
        () async {
      final (c, sim, link) = await wire(suppressEcho: true);
      link
        ..echoTuning = true
        ..chunk = 3;
      final r = await c.writeTuning(encodeTuningWrite(throMap1, 3000));
      expect(r.ok, isTrue);
      expect(sim.target.tuningWritesSeen, hasLength(1));
    });

    test('a corrupted ACK: outcome unknown (applied here), never resent',
        () async {
      final (c, sim, link) = await wire();
      link.corruptNextReply = true;
      await expectLater(c.writeTuning(encodeTuningWrite(throMap, 6000)),
          throwsA(isA<ExcarWriteOutcomeUnknown>()));
      expect(sim.target.tuningWritesSeen, hasLength(1));
    });
  });
}

/// Carries tuning writes, then fails on read (the reply path breaks after
/// the frame went out).
class _FailAfterWrite implements TuningWriteLink {
  _FailAfterWrite(this.inner);
  final SimulatedExcarLink inner;
  bool failReads = false;
  @override
  Future<void> write(Uint8List data) => inner.write(data);
  @override
  Future<void> writeTuning(TuningWriteFrame f) => inner.writeTuning(f);
  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) {
    if (failReads) throw StateError('USB gone');
    return inner.read(timeout: timeout, maxBytes: maxBytes);
  }

  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

/// A simulated link with a hook on flush.
class _HookLink implements TuningWriteLink {
  _HookLink(this.inner);
  final SimulatedExcarLink inner;
  Future<void> Function()? onFlush;
  @override
  Future<void> flush() async {
    await inner.flush();
    await onFlush?.call();
  }

  @override
  Future<void> write(Uint8List data) => inner.write(data);
  @override
  Future<void> writeTuning(TuningWriteFrame f) => inner.writeTuning(f);
  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      inner.read(timeout: timeout, maxBytes: maxBytes);
  @override
  Future<void> close() => inner.close();
}

/// A simulated link that re-shapes what comes back: replies in pieces of
/// [chunk] bytes, the tuning request echoed first, or the next reply's
/// checksum spoiled.
class _WireLink implements TuningWriteLink {
  _WireLink(this.inner);
  final SimulatedExcarLink inner;
  int chunk = 512;
  bool echoTuning = false;
  bool corruptNextReply = false;
  final _rx = <int>[];
  bool _tuning = false;

  @override
  Future<void> write(Uint8List data) => inner.write(data);

  @override
  Future<void> writeTuning(TuningWriteFrame f) async {
    _tuning = true;
    if (echoTuning) _rx.addAll(f.bytes);
    await inner.writeTuning(f);
  }

  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    if (_rx.isNotEmpty) return _take();
    final got = await inner.read(timeout: timeout, maxBytes: maxBytes);
    if (got.isNotEmpty) {
      final b = [...got];
      if (corruptNextReply && _tuning) {
        b[b.length - 1] ^= 0x01; // the checksum
        corruptNextReply = false;
      }
      _rx.addAll(b);
      _tuning = false;
    }
    return _take();
  }

  Uint8List _take() {
    if (_rx.isEmpty) return Uint8List(0);
    final n = chunk < _rx.length ? chunk : _rx.length;
    final out = Uint8List.fromList(_rx.sublist(0, n));
    _rx.removeRange(0, n);
    return out;
  }

  @override
  Future<void> flush() async {
    _rx.clear();
    await inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}
