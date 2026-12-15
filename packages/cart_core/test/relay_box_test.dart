// The relay box over a scripted FakeNode (docs/specs/relay-box-and-mesh-
// integration.md §7, "Unit tests"). Fake time throughout.
import 'dart:async';
import 'dart:math';

import 'package:bm2_client/testing.dart';
import 'package:cart_core/cart_core.dart';
import 'package:cart_core/src/relay/console_guard.dart';
import 'package:cart_core/src/relay/relay_box.dart';
import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';

final t0 = DateTime(2026, 10, 27, 9);

/// Six switched functions, all active-high, for the behaviour tests (the
/// shipped default map has only two relays and a sensed light).
final kSix = AccessoryMap([
  for (final (id, role) in const [
    ('light.low_beam', 'RELAY_1'),
    ('light.high_beam', 'RELAY_2'),
    ('light.running', 'RELAY_3'),
    ('horn', 'RELAY_4'),
    ('light.rope', 'RELAY_5'),
    ('light.overhead', 'RELAY_6'),
  ])
    AccessoryCatalog.config(id, RelayChannel(role)).copyWith(activeLow: false),
]);
const peer = '89E23971C06E3B42';

/// One relay box on a FakeNode, READY after [settle].
class Rig {
  Rig(this.fa,
      {AccessoryMap? map,
      bool bind = true,
      Set<String> lastOn = const {},
      FakeNode? node,
      bool unknownSpeedIsParked = true,
      double? speed = 0})
      : node = node ?? FakeNode() {
    now = fa.getClock(t0).now;
    store = MemoryRelayBoxStore(
        binding: bind
            ? BoxBinding(
                nodeId: this.node.nodeId, publicKey: this.node.publicKey)
            : null,
        map: map ?? kSix,
        lastOn: lastOn,
        unknownSpeedIsParked: unknownSpeedIsParked);
    box = RelayBox.create(
        mode: RelayMode.live,
        connector: MeshConnector(() => this.node),
        writer: w,
        bus: bus,
        store: store,
        messages: messages,
        clock: now);
    if (speed != null) setSpeed(speed);
    box.start();
    settle();
  }

  final FakeAsync fa;
  final FakeNode node;
  late final DateTime Function() now;
  final bus = VehicleBus();
  late final BusWriter w = bus.claimWriter();
  late final MemoryRelayBoxStore store;
  final messages = MemoryMessageStore();
  late final RelayBox box;

  AccessoryCommandPort get port => box.accessories;
  MeshMessagePort get mesh => box.mesh;

  void settle([Duration d = const Duration(seconds: 5)]) => fa.elapse(d);

  void setSpeed(double mph) => w.put(Keys.speedMph, mph,
      quality: SignalQuality.live, source: 'test', at: now());

  Object? value(String key) => bus.latest(key)?.value;
  bool? on(String id) => bus.latest(Keys.accessory(id))?.asBool;
  String? link() => bus.latest(Keys.relayLink)?.asString;

  /// Commands the box ran after [from] (an index into node.commands).
  List<String> writesSince(int from) => [
        for (final c in node.commands.skip(from))
          if (c.contains(' write ') ||
              c.contains(' pulse ') ||
              c.contains(' toggle '))
            c,
      ];

  T run<T>(Future<T> f, [Duration d = const Duration(seconds: 2)]) {
    T? out;
    Object? err;
    unawaited(f.then<void>((v) {
      out = v;
    }, onError: (Object e) {
      err = e;
    }));
    fa.elapse(d);
    // ignore: only_throw_errors -- rethrows what the future failed with.
    if (err != null) throw err!;
    return out as T;
  }

  void dispose() {
    unawaited(box.stop());
    fa.elapse(const Duration(seconds: 1));
    expect(fa.periodicTimerCount, 0, reason: 'stop cancels every poll');
    fa.flushTimers(flushPeriodicTimers: false);
  }
}

void main() {
  group('ConsoleGuard', () {
    final guard = ConsoleGuard(() => kSix);

    test('builds only allowlisted lines; never toggles', () {
      expect(guard.gpioWrite('light.high_beam', level: true).line,
          'control gpio write RELAY_2 1');
      expect(guard.gpioPulse('horn').line, 'control gpio pulse RELAY_4 1 1500');
      expect(() => guard.gpioPulse('light.high_beam'),
          throwsA(isA<ConsoleRefused>()),
          reason: 'never pulse a latching channel');
      expect(() => guard.gpioWrite('garage.door', level: true),
          throwsA(isA<ConsoleRefused>()),
          reason: 'not mapped');
      for (final p in GuardPort.values) {
        for (final bad in [
          'control gpio toggle RELAY_1',
          'reboot',
          'ble mode off',
          'ble pin 123456',
          'ble bonds clear',
          'json save',
          'wifi tcp start',
          'ota',
          'settings',
        ]) {
          expect(() => guard.admit(p, bad), throwsA(isA<ConsoleRefused>()),
              reason: '$bad on ${p.name}');
        }
      }
      expect(() => guard.admit(GuardPort.accessory, 'send hi'),
          throwsA(isA<ConsoleRefused>()),
          reason: 'per-port: messages only');
      expect(guard.authAdd('A' * 64, 2).line, 'control auth add ${'A' * 64} 2');
      expect(() => guard.authAdd('A' * 64, 0), throwsA(isA<ConsoleRefused>()),
          reason: 'the mask is always explicit');
    });

    test('sanitizer fuzz: one CR per guarded write, at the end', () {
      final rnd = Random(42);
      for (var i = 0; i < 2000; i++) {
        final text = String.fromCharCodes([
          for (var j = 0; j < rnd.nextInt(200); j++)
            switch (rnd.nextInt(6)) {
              0 => 0x0D,
              1 => 0x0A,
              2 => rnd.nextInt(32),
              3 => 0x7F + rnd.nextInt(0x300),
              _ => 0x20 + rnd.nextInt(95),
            }
        ]);
        final s = sanitizeMessage(text);
        expect(s.text.length, lessThanOrEqualTo(kMaxMessageBytes));
        expect(s.text.codeUnits.every((c) => c >= 0x20 && c <= 0x7E), isTrue);
        if (s.text.trim().isEmpty) continue;
        for (final g in [guard.send(text), guard.dmSend(peer, text)]) {
          final wire = '${g.line}\r';
          expect('\r'.allMatches(wire), hasLength(1));
          expect(wire.endsWith('\r'), isTrue);
          expect(wire.contains('\n'), isFalse);
          expect(wire.length - 1, lessThan(ConsoleGuard.lineKillLength));
        }
      }
      final s = sanitizeMessage('hi\rcontrol gpio write RELAY_1 1');
      expect(s.text, 'hicontrol gpio write RELAY_1 1');
      expect(s.droppedNonAscii, isTrue);
      expect(sanitizeMessage('it’s “ok”').text, 'it\'s "ok"');
    });
  });

  group('binding and READY checks', () {
    test('bound box: READY, every channel read, nothing written', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        expect(r.link(), 'ready');
        expect(r.value(Keys.relayTransport), 'usb');
        for (final a in kSix.accessories) {
          expect(r.on(a.id), isFalse, reason: a.id);
          expect(r.node.commands, contains('control gpio read ${a.role}'));
        }
        expect(r.writesSince(0), isEmpty);
        expect(r.node.commands.take(6), [
          'json on',
          'log info',
          'identity',
          'status',
          'ble',
          'control gpio list',
        ]);
        r.dispose();
      });
    });

    test('no box bound: the first clean USB box is bound on its own', () {
      fakeAsync((fa) {
        final r = Rig(fa, bind: false);
        expect(r.link(), 'ready');
        expect(r.store.binding?.nodeId, r.node.nodeId);
        expect(r.store.binding?.automatic, isTrue);
        expect(r.box.status.binding?.automatic, isTrue);
        expect(r.writesSince(0), isEmpty, reason: 'binding writes nothing');
        r.dispose();
      });
    });

    test('a box that declares no relays is not bound on its own', () {
      fakeAsync((fa) {
        final r = Rig(fa, bind: false, node: FakeNode(roles: const {}));
        expect(r.link(), 'unbound');
        expect(r.store.binding, isNull);
        expect(
            r.port.unavailableReason('light.high_beam'), contains('not bound'));
        r.dispose();
      });
    });

    test('Forget (a tap): unbound, and not bound again on its own', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.run(r.box.forget());
        expect(r.store.binding, isNull);
        expect(r.link(), 'unbound');
        unawaited(r.box.reprovision());
        r.settle();
        expect(r.link(), 'unbound', reason: 'the forgotten box stays unbound');
        final b = r.run(r.box.bind());
        expect((b.nodeId, b.automatic), (r.node.nodeId, false));
        expect(r.link(), 'ready');
        r.dispose();
      });
    });

    test('a different box is read-only', () {
      fakeAsync((fa) {
        final r = Rig(fa, bind: false);
        r.store.binding = BoxBinding(nodeId: 'A' * 16, publicKey: 'B' * 64);
        unawaited(r.box.reprovision());
        r.settle();
        expect(r.link(), 'wrong_box');
        final from = r.node.commands.length;
        final res = r.run(r.port.set('light.high_beam', on: true));
        expect(res.outcome, AccessoryOutcome.refused);
        expect(res.message, contains("Not this cart's"));
        expect(r.node.commands.skip(from), isEmpty, reason: 'no drain either');
        // "Use this box": a tap.
        final bound = r.run(r.box.bind());
        expect(bound.nodeId, r.node.nodeId);
        expect(r.link(), 'ready');
        r.dispose();
      });
    });

    test('a role the box does not declare: misconfigured, that tile only', () {
      fakeAsync((fa) {
        final node =
            FakeNode(roles: Map.of(FakeNode.relayPins)..remove('RELAY_6'));
        final r = Rig(fa, node: node);
        expect(r.link(), 'misconfigured');
        expect(r.box.status.missingRoles, {'RELAY_6'});
        expect(r.port.unavailableReason('light.overhead'),
            'RELAY_6 is not on this box');
        expect(r.run(r.port.set('light.high_beam', on: true)).ok, isTrue);
        r.dispose();
      });
    });

    test('BLE open without a PIN raises the alarm', () {
      fakeAsync((fa) {
        final r = Rig(fa, node: FakeNode(ble: FakeBle.open));
        expect(r.box.status.bleOpen, isTrue);
        r.dispose();
      });
      fakeAsync((fa) {
        final r = Rig(fa, node: FakeNode(ble: FakeBle.off));
        expect(r.box.status.ble, BlePosture.off);
        r.dispose();
      });
    });

    test('an unknown controller on the box is flagged', () {
      fakeAsync((fa) {
        final node = FakeNode()
          ..controllers.add(FakeController('1122334455667788', 'AABBCCDD', 2));
        final r = Rig(fa, node: node);
        expect(r.box.status.unknownControllers.single.id, '1122334455667788');
        final hold = r.box.beginDisable('1122334455667788');
        fa.elapse(const Duration(seconds: 2));
        r.run(r.box.disableController(hold));
        expect(node.controllers.single.enabled, isFalse);
        expect(
            node.commands, contains('control auth disable 1122334455667788'));
        r.dispose();
      });
    });
  });

  group('latching accessories', () {
    test('a tap writes the absolute level, then reads it back', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final from = r.node.commands.length;
        final res = r.run(r.port.set('light.high_beam', on: true));
        expect(res.ok, isTrue);
        expect(r.node.commands.skip(from).take(2), [
          'control gpio write RELAY_2 1',
          'control gpio read RELAY_2',
        ]);
        expect(r.on('light.high_beam'), isTrue);
        expect(r.value(Keys.accessorySource('light.high_beam')), 'self');
        expect(r.node.commands.any((c) => c.contains('toggle')), isFalse);
        r.dispose();
      });
    });

    test("no readback within 1 s: Didn't switch, not retried", () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.replyDelay = const Duration(milliseconds: 800);
        final from = r.node.commands.length;
        AccessoryResult? res;
        unawaited(r.port.set('light.high_beam', on: true).then((v) => res = v));
        fa.elapse(const Duration(milliseconds: 1100));
        expect(res?.outcome, AccessoryOutcome.notConfirmed);
        fa.elapse(const Duration(seconds: 3));
        expect(r.writesSince(from), hasLength(1));
        r.dispose();
      });
    });

    test('a remote change is adopted, never re-asserted', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final from = r.node.commands.length;
        r.node.remoteWrite('RELAY_3', 1);
        fa.elapse(const Duration(seconds: 6));
        expect(r.on('light.running'), isTrue);
        expect(r.value(Keys.accessorySource('light.running')), 'remote');
        expect(r.port.chip('light.running'), 'Changed remotely');
        fa.elapse(const Duration(seconds: 5));
        expect(r.port.chip('light.running'), isNull, reason: '4 s chip');
        expect(r.writesSince(from), isEmpty);
        r.dispose();
      });
    });

    test('rate limit: at most 4 writes a second per channel', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        for (var i = 0; i < 4; i++) {
          unawaited(r.port.set('light.rope', on: i.isEven));
        }
        expect(r.port.blockedReason('light.rope', on: true), 'Too fast');
        fa.elapse(const Duration(seconds: 2));
        expect(r.port.blockedReason('light.rope', on: true), isNull);
        r.dispose();
      });
    });

    test('box restart mid-command: Stale, not replayed', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.restartAfter = RegExp('control gpio write RELAY_2 1');
        final from = r.node.commands.length;
        final res = r.run(r.port.set('light.high_beam', on: true));
        expect(res.outcome, AccessoryOutcome.interrupted);
        expect(r.link(), 'offline');
        expect(
            r.bus.latest(Keys.accessory('light.high_beam'))?.isStale, isTrue);
        r.settle(const Duration(seconds: 10));
        expect(r.link(), 'ready');
        expect(r.on('light.high_beam'), isFalse, reason: 'boot parking');
        expect(r.writesSince(from), hasLength(1), reason: 'never replayed');
        r.dispose();
      });
    });
  });

  group('restore', () {
    AccessoryMap withRestore(RestorePolicy p) =>
        kSix.replace(kSix['light.high_beam']!.copyWith(restore: p));

    test(
        'never (the default): nothing written after a restart; Restore offered',
        () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.run(r.port.set('light.high_beam', on: true));
        final from = r.node.commands.length;
        r.node.restart();
        r.settle(const Duration(seconds: 10));
        expect(r.link(), 'ready');
        expect(r.writesSince(from), isEmpty);
        expect(r.port.restorable, ['light.high_beam']);
        expect(r.run(r.port.restore()), ['High beams']);
        expect(r.on('light.high_beam'), isTrue);
        expect(r.port.restorable, isEmpty);
        r.dispose();
      });
    });

    test('nothing written at key-on with restore never', () {
      fakeAsync((fa) {
        final r = Rig(fa, lastOn: {'light.high_beam', 'light.low_beam'});
        expect(r.writesSince(0), isEmpty);
        expect(r.port.restorable,
            unorderedEquals(['light.high_beam', 'light.low_beam']));
        r.dispose();
      });
    });

    test('after box restart: within 30 s restores, after 30 s does not', () {
      fakeAsync((fa) {
        final r = Rig(fa, map: withRestore(RestorePolicy.afterBoxRestart));
        final toasts = <String>[];
        r.port.toasts.listen(toasts.add);
        r.run(r.port.set('light.high_beam', on: true));
        r.node.restart();
        r.settle(const Duration(seconds: 10));
        expect(r.on('light.high_beam'), isTrue);
        expect(toasts, ['Restored: High beams']);

        r.node.restart(after: const Duration(seconds: 40));
        r.settle(const Duration(seconds: 50));
        expect(r.link(), 'ready');
        expect(r.on('light.high_beam'), isFalse);
        expect(r.port.restorable, ['light.high_beam']);
        r.dispose();
      });
    });

    test('after box restart and key-on: restores at key-on', () {
      fakeAsync((fa) {
        final r = Rig(fa,
            map: withRestore(RestorePolicy.afterBoxRestartAndKeyOn),
            lastOn: {'light.high_beam'});
        expect(r.on('light.high_beam'), isTrue);
        expect(r.writesSince(0), ['control gpio write RELAY_2 1']);
        r.dispose();
      });
    });

    test('a momentary channel is never restored', () {
      fakeAsync((fa) {
        final map = kSix.replace(kSix['horn']!
            .copyWith(restore: RestorePolicy.afterBoxRestartAndKeyOn));
        final r = Rig(fa, map: map, lastOn: {'horn'});
        expect(r.writesSince(0), isEmpty);
        expect(r.port.restorable, isEmpty);
        r.dispose();
      });
    });
  });

  group('a box that stops answering (port still open)', () {
    test('right as it comes back: the link is re-opened, then reads resume',
        () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final watch = r.port.watch();
        r.node.restart();
        fa.elapse(const Duration(milliseconds: 100));
        // Deaf the moment the link reads READY: the re-read never answers.
        final sub = r.box.statusChanges.listen((st) {
          if (st.link == 'ready') r.node.deaf = true;
        });
        r.settle(const Duration(seconds: 30));
        expect(r.link(), isNot('ready'), reason: 'not READY with no answers');
        expect(r.port.blockedReason('light.running', on: true),
            'Relay box offline');
        expect(r.box.session!.stalls, 1);
        unawaited(sub.cancel());
        r.node.deaf = false;
        r.settle(const Duration(seconds: 60));
        expect(r.link(), 'ready');
        final s = r.bus.latest(Keys.accessory('light.running'));
        expect(s!.isFresh, isTrue, reason: 'read again');
        final from = r.node.commands.length;
        r.settle(const Duration(seconds: 6));
        expect(r.node.commands.skip(from).where((c) => c.contains('gpio read')),
            isNotEmpty,
            reason: 'polling again');
        watch.cancel();
        r.dispose();
      });
    });

    test('a transport that can reset its USB port is asked to, once', () {
      fakeAsync((fa) {
        final node = _ResettableNode();
        final r = Rig(fa, node: node);
        r.node.deaf = true;
        r.run(r.port.set('light.high_beam', on: true),
            const Duration(seconds: 30));
        expect(node.whys, hasLength(1));
        expect(node.whys.single, startsWith('no answer to'));
        expect(r.box.status.stalls, 1);
        expect(r.box.status.usbResets, 1);
        r.node.deaf = false;
        r.settle(const Duration(seconds: 60));
        expect(r.link(), 'ready');
        r.dispose();
      });
    });

    test(
        'silent from the open (the line setup taken, no prompt): '
        'reset requested, then READY once it answers', () {
      fakeAsync((fa) {
        final node = _ResettableNode();
        final r = Rig(fa, node: node);
        r.node.deaf = true;
        r.node.restart(reenumerate: false);
        r.settle(const Duration(seconds: 25));
        expect(r.link(), isNot('ready'));
        expect(node.whys, ['no prompt 20 s after opening']);
        r.node.deaf = false;
        r.settle(const Duration(seconds: 60));
        expect(r.link(), 'ready');
        r.dispose();
      });
    });

    test(
        'when it stops answering, the console just before goes to the '
        'diagnostics log: the last lines both ways and the raw last bytes', () {
      final diag = <String>[];
      // Without the wall time each line starts with.
      RelayDiag.sink = (l) => diag.add(l.substring(l.indexOf(' ') + 1));
      addTearDown(() => RelayDiag.sink = null);
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.deaf = true;
        r.run(r.port.set('light.high_beam', on: true),
            const Duration(seconds: 30));
        final head = diag.indexWhere((l) => l.startsWith('console before'));
        expect(
            head, greaterThan(diag.indexWhere((l) => l.startsWith('stall'))));
        expect(diag[head], startsWith('console before stall #1 (last byte '));
        final dump = diag.skip(head + 1).takeWhile((l) => l.startsWith('  '));
        expect(
            dump.where((l) => l.contains(' > control gpio write')), isNotEmpty,
            reason: 'the command it never answered');
        expect(dump.where((l) => l.contains(' < ')), isNotEmpty,
            reason: 'what it said before');
        expect(dump.last, startsWith('  raw last '));
        // The silent knocks that follow do not repeat the dump.
        r.settle(const Duration(seconds: 90));
        expect(diag.where((l) => l.startsWith('console before')), hasLength(1));
        r.node.deaf = false;
        r.dispose();
      });
    });

    test('mid-session: no command waits forever', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.deaf = true;
        final res = r.run(r.port.set('light.high_beam', on: true),
            const Duration(seconds: 30));
        expect(res.ok, isFalse);
        expect(r.link(), isNot('ready'));
        r.node.deaf = false;
        r.settle(const Duration(seconds: 60));
        expect(r.link(), 'ready');
        expect(r.run(r.port.set('light.high_beam', on: true)).ok, isTrue);
        r.dispose();
      });
    });
  });

  test('one box boot counts as one restart, not one per banner line', () {
    fakeAsync((fa) {
      final r = Rig(fa);
      expect(r.box.status.reboots, 0);
      r.node.restart(reenumerate: false);
      r.settle(const Duration(seconds: 10));
      expect(r.box.status.reboots, 1);
      r.dispose();
    });
  });

  group('momentary (horn)', () {
    test('press pulses capped at maxOn; release writes 0 and cancels it', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final from = r.node.commands.length;
        expect(r.run(r.port.press('horn'), Duration.zero).ok, isTrue);
        expect(r.node.levels['RELAY_4'], 1);
        expect(r.node.armedPulses, ['RELAY_4']);
        r.run(r.port.release('horn'));
        expect(r.node.levels['RELAY_4'], 0);
        expect(r.node.armedPulses, isEmpty);
        expect(r.writesSince(from), [
          'control gpio pulse RELAY_4 1 1500',
          'control gpio write RELAY_4 0',
        ]);
        r.dispose();
      });
    });

    test('a dead head unit cannot hold it: the box timer ends it', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.run(r.port.press('horn'), Duration.zero);
        fa.elapse(const Duration(milliseconds: 1600));
        expect(r.node.levels['RELAY_4'], 0);
        r.dispose();
      });
    });

    test('PIN_BUSY: write 0 then pulse again, never write 1', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.remotePulse('RELAY_4', 5000); // a timer already armed
        r.node.levels['RELAY_4'] = 0; // ... and the pin reads 0
        final from = r.node.commands.length;
        expect(r.run(r.port.press('horn'), Duration.zero).ok, isTrue);
        final w = r.writesSince(from);
        expect(w, [
          'control gpio pulse RELAY_4 1 1500',
          'control gpio write RELAY_4 0',
          'control gpio pulse RELAY_4 1 1500',
        ]);
        expect(w, isNot(contains('control gpio write RELAY_4 1')));
        r.dispose();
      });
    });

    test('pulse only from 0: a channel left on is written 0 first', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.remoteWrite('RELAY_4', 1);
        fa.elapse(const Duration(milliseconds: 5100)); // one poll sees it
        final from = r.node.commands.length;
        r.run(r.port.press('horn'), Duration.zero);
        expect(r.writesSince(from).first, 'control gpio write RELAY_4 0');
        r.run(r.port.release('horn'));
        r.dispose();
      });
    });

    test('watchdog: a remote holding it on past maxOn is turned off', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final toasts = <String>[];
        r.port.toasts.listen(toasts.add);
        r.node.remoteWrite('RELAY_4', 1);
        fa.elapse(const Duration(seconds: 11));
        expect(r.node.levels['RELAY_4'], 0);
        expect(toasts, ['Horn turned off: held on remotely']);
        r.dispose();
      });
    });

    test('guarded: never from the Home widget', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final res =
            r.run(r.port.press('horn', from: AccessorySurface.homeWidget));
        expect(res.outcome, AccessoryOutcome.refused);
        expect(r.node.levels['RELAY_4'], 0);
        r.dispose();
      });
    });
  });

  group('driving lockout (lockWhileMoving headlights)', () {
    test('turning off while moving needs a hold; on is one tap', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        expect(r.run(r.port.set('light.low_beam', on: true)).ok, isTrue);
        r.setSpeed(10);
        fa.elapse(const Duration(seconds: 3));
        r.setSpeed(10);
        expect(r.port.needsHold('light.low_beam', on: false), isTrue);
        final tap = r.run(r.port.set('light.low_beam', on: false));
        expect(tap.outcome, AccessoryOutcome.refused);
        expect(r.on('light.low_beam'), isTrue);
        final short = r.port.beginHold('light.low_beam', on: false);
        expect(
            r.run(r.port.releaseHold(short)).outcome, AccessoryOutcome.refused);
        final hold = r.port.beginHold('light.low_beam', on: false);
        fa.elapse(const Duration(seconds: 1));
        r.setSpeed(10);
        expect(r.run(r.port.releaseHold(hold)).ok, isTrue);
        expect(r.on('light.low_beam'), isFalse);
        r.dispose();
      });
    });

    test('no speed source counts as moving (unless the owner overrides)', () {
      fakeAsync((fa) {
        final r = Rig(fa, speed: null, unknownSpeedIsParked: false);
        expect(r.box.motion.moving, isTrue);
        expect(r.port.needsHold('light.low_beam', on: false), isTrue);
        expect(r.port.allLightsOffNeedsHold, isTrue);
        r.store.unknownSpeedIsParked = true;
        expect(r.box.motion.moving, isFalse);
        r.dispose();
      });
    });

    test('a remote off while moving is undone once, then only warned', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.run(r.port.set('light.low_beam', on: true));
        void keepMoving() {
          for (var i = 0; i < 12; i++) {
            r.setSpeed(12);
            fa.elapse(const Duration(milliseconds: 500));
          }
        }

        keepMoving();
        r.node.remoteWrite('RELAY_1', 0);
        keepMoving();
        expect(r.node.levels['RELAY_1'], 1);
        expect(r.port.chip('light.low_beam'),
            'Kept on while driving (remote off)');
        r.node.remoteWrite('RELAY_1', 0);
        keepMoving();
        expect(r.node.levels['RELAY_1'], 0);
        expect(
            r.port.chip('light.low_beam'), 'Turned off remotely while driving');
        r.dispose();
      });
    });

    test('All lights off: a tap when parked, lights only, nothing locked', () {
      fakeAsync((fa) {
        // A fan on CH6 instead of the overhead LEDs.
        final r = Rig(fa,
            map: AccessoryMap([
              for (final a in kSix.accessories)
                if (a.id != 'light.overhead') a,
              AccessoryCatalog.config('aux.fan', const RelayChannel('RELAY_6')),
            ]));
        r.run(r.port.set('light.high_beam', on: true));
        r.run(r.port.set('light.rope', on: true));
        r.run(r.port.set('aux.fan', on: true));
        expect(r.port.allLightsOffBlocked, isNull);
        expect(r.port.allLightsOffNeedsHold, isFalse);
        final res = r.run(r.port.allLightsOff());
        expect((res.ok, res.message), (true, 'Lights off'));
        expect(r.on('light.high_beam'), isFalse);
        expect(r.on('light.rope'), isFalse);
        expect(r.on('aux.fan'), isTrue, reason: 'lights only');
        // Nothing stays locked.
        expect(r.run(r.port.set('light.rope', on: true)).ok, isTrue);
        r.dispose();
      });
    });

    test('All lights off while moving: a hold, not a tap', () {
      fakeAsync((fa) {
        final r = Rig(fa, speed: null, unknownSpeedIsParked: false);
        r.run(r.port.set('light.low_beam', on: true));
        expect(r.port.allLightsOffNeedsHold, isTrue);
        final tap = r.run(r.port.allLightsOff());
        expect(tap.outcome, AccessoryOutcome.refused);
        expect(r.on('light.low_beam'), isTrue);
        final short = r.port.beginHold(kAllLightsOff, on: false);
        expect(
            r.run(r.port.releaseHold(short)).outcome, AccessoryOutcome.refused);
        final hold = r.port.beginHold(kAllLightsOff, on: false);
        fa.elapse(const Duration(seconds: 1));
        expect(r.run(r.port.releaseHold(hold)).ok, isTrue);
        expect(r.on('light.low_beam'), isFalse);
        r.dispose();
      });
    });

    test('the dash switch hint when ILL still reads the headlights on', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.run(r.port.set('light.low_beam', on: true));
        r.w.put(Keys.bodyLights, true,
            quality: SignalQuality.live, source: 'platform.ill', at: r.now());
        final res = r.run(r.port.allLightsOff());
        expect(res.message, kDashSwitchHint);
        r.dispose();
      });
    });

    test('All lights off needs the box', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.detach();
        fa.elapse(const Duration(milliseconds: 10));
        expect(r.port.allLightsOffBlocked, 'Relay box offline');
        expect(r.run(r.port.allLightsOff()).outcome, AccessoryOutcome.refused);
        r.dispose();
      });
    });
  });

  group('the default map (owner, 2026-10-27)', () {
    test('running lights inverted (NC, fail-on): the lamp state everywhere',
        () {
      fakeAsync((fa) {
        final r = Rig(fa, map: AccessoryMap.defaults);
        // Boot parks every pin low: through NC the running lights are on.
        expect(r.on('light.running'), isTrue);
        expect(r.writesSince(0), isEmpty, reason: 'nothing written at READY');
        final from = r.node.commands.length;
        expect(r.run(r.port.set('light.running', on: false)).ok, isTrue);
        expect(r.node.commands.skip(from).first, 'control gpio write RELAY_1 1',
            reason: 'off = the coil energised');
        expect(r.on('light.running'), isFalse);
        expect(r.run(r.port.set('light.running', on: true)).ok, isTrue);
        expect(r.node.levels['RELAY_1'], 0);
        // All lights off works on the lamp state too.
        final res = r.run(r.port.allLightsOff());
        expect(res.ok, isTrue);
        expect(r.node.levels['RELAY_1'], 1);
        expect(r.on('light.running'), isFalse);
        // A box restart drops the coil: the lamps come back on by
        // themselves, and that reads as on (nothing to restore).
        r.node.restart();
        r.settle(const Duration(seconds: 10));
        expect(r.on('light.running'), isTrue);
        expect(r.port.restorable, isEmpty);
        r.dispose();
      });
    });

    test('a sensed light (an old saved map) is never a tile or switched', () {
      fakeAsync((fa) {
        final r = Rig(fa,
            map: AccessoryMap([
              ...AccessoryMap.defaults.accessories,
              AccessoryCatalog.config(
                  'light.low_beam', const SensedInput('ill')),
            ]));
        expect(r.port.accessories.map((a) => a.id),
            ['light.running', 'light.rope']);
        expect(r.box.status.missingRoles, isEmpty);
        final res = r.run(r.port.set('light.low_beam', on: true));
        expect(res.outcome, AccessoryOutcome.refused);
        expect(r.port.unavailableReason('light.low_beam'), 'Not supported yet');
        expect(r.node.commands.where((c) => c.contains('write')), isEmpty);
        r.dispose();
      });
    });
  });

  group('console yield', () {
    test('a phone on BLE: commands stop, output drains, resume re-reads', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.bleClient(connected: true);
        fa.elapse(const Duration(milliseconds: 10));
        expect(r.link(), 'yielded');
        final res = r.run(r.port.set('light.high_beam', on: true));
        expect(res.message, 'Another device has the relay box');
        expect(r.mesh.sendBlockedReason, 'Another device has the relay box');
        r.node.remoteWrite('RELAY_2', 1); // the phone switched it
        final from = r.node.commands.length;
        fa.elapse(const Duration(seconds: 12));
        expect(r.node.commands.skip(from), isEmpty, reason: 'no polls');
        r.node.bleClient(connected: false);
        fa.elapse(const Duration(seconds: 1));
        expect(r.link(), 'ready');
        expect(r.on('light.high_beam'), isTrue, reason: 're-read and adopted');
        r.dispose();
      });
    });
  });

  group('messages (messages spec §8)', () {
    final dm = dmConversation(peer);
    List<MeshMessage> inbound(Rig r) => [
          for (final m in r.messages.rows)
            if (m.dir == MessageDir.inbound) m
        ];
    SendState? state(Rig r, int id) => r.messages.message(id)?.state;

    test('drain on READY and on each arrival; cursor moves to highWater', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final events = <MeshInbound>[];
        r.mesh.inbound.listen(events.add);
        r.node.receive(peer, 'Ride at 5?', dm: true);
        fa.elapse(const Duration(seconds: 1));
        expect(inbound(r).single.body, 'Ride at 5?');
        expect(inbound(r).single.conv, dm);
        expect(inbound(r).single.atApprox, isFalse, reason: 'a live drain');
        expect(r.messages.sync(r.node.nodeId)?.cursor, 1);
        expect((events.single.conv, events.single.dm), (dm, true));
        expect(r.value(Keys.meshUnread), 1);
        expect(r.value(Keys.meshUnreadBroadcast), 0);
        expect(r.value(Keys.meshLastSender), '89E23971');
        r.node.receive(peer, 'Gate code 1234');
        fa.elapse(const Duration(seconds: 1));
        expect(inbound(r), hasLength(2));
        expect(r.value(Keys.meshUnreadBroadcast), 1);
        expect(r.value(Keys.meshLastSender), '89E23971',
            reason: 'broadcasts never set the last sender');
        expect(r.node.commands, contains('inbox since 1'));
        expect(r.mesh.link, 'ready');
        r.dispose();
      });
    });

    test(
        'box restart: new epoch from 0, queued DMs Not sent, re-drain '
        'dedup', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.receive(peer, 'one');
        r.node.receive(peer, 'two');
        fa.elapse(const Duration(seconds: 1));
        r.node.keyExchangeWith.add('AAAABBBBCCCCDDDD');
        final q = r.run(r.mesh.send(dmConversation('AAAABBBBCCCCDDDD'), 'hi'));
        expect(state(r, q), SendState.queued);
        r.node.restart();
        r.settle(const Duration(seconds: 10));
        // The box (FakeNode) does not keep its inbox over a restart; one
        // new record arrives, numbered 1 again.
        r.node.receive(peer, 'three');
        fa.elapse(const Duration(seconds: 1));
        expect(inbound(r).map((m) => m.body), ['one', 'two', 'three']);
        expect(inbound(r).last.epoch, 1);
        expect(r.messages.sync(r.node.nodeId)?.cursor, 1);
        expect(state(r, q), SendState.notSent);
        expect(r.messages.message(q)?.hint, 'relay box restarted');
        r.dispose();
      });
    });

    test('a detach alone keeps the epoch and the cursor', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.receive(peer, 'one');
        fa.elapse(const Duration(seconds: 1));
        r.node.detach();
        fa.elapse(const Duration(milliseconds: 100));
        r.node.attach();
        r.settle(const Duration(seconds: 10));
        expect(r.messages.sync(r.node.nodeId)?.epoch, 0);
        expect(inbound(r), hasLength(1), reason: 'not stored twice');
        r.dispose();
      });
    });

    test('gap: records the box evicted while yielded get a marker', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.bleClient(connected: true);
        fa.elapse(const Duration(milliseconds: 10));
        for (var i = 0; i < 35; i++) {
          r.node.receive(peer, 'm$i');
        }
        r.node.bleClient(connected: false);
        fa.elapse(const Duration(seconds: 2));
        final gap = r.messages.rows.where((m) => m.dir == MessageDir.gap);
        expect(gap.single.body, startsWith('Up to 3 messages'));
        expect(gap.single.conv, kEveryone);
        expect(inbound(r), hasLength(32));
        expect(inbound(r).every((m) => m.atApprox), isTrue,
            reason: 'a catch-up drain estimates times');
        r.dispose();
      });
    });

    test('send: sanitized; Sending, Sent; receipts upgrade only', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        final id = r.run(r.mesh.send(dm, 'On my way\r\nreboot'));
        expect(r.node.commands, contains('dm send $peer On my wayreboot'));
        expect(state(r, id), SendState.sent);
        final seq = r.messages.message(id)!.seq!;
        r.node.receipt(peer, seq, read: true);
        fa.elapse(const Duration(milliseconds: 10));
        expect(state(r, id), SendState.read);
        r.node.receipt(peer, seq);
        fa.elapse(const Duration(milliseconds: 10));
        expect(state(r, id), SendState.read, reason: 'never demoted');
        final b = r.run(r.mesh.send(kEveryone, 'hello all'));
        expect(r.node.commands, contains('send hello all'));
        expect(state(r, b), SendState.sent);
        expect(r.messages.message(b)!.seq, isNull,
            reason: 'broadcasts end at Sent');
        r.dispose();
      });
    });

    test('a receipt that beats its ack is held and applied', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.replyDelay = const Duration(milliseconds: 300);
        int? id;
        unawaited(r.mesh.send(dm, 'quick').then((v) => id = v));
        fa.elapse(const Duration(milliseconds: 10));
        // seq 1001 is what FakeNode will give this send.
        r.node.receipt(peer, 1001);
        fa.elapse(const Duration(seconds: 1));
        expect(state(r, id!), SendState.delivered);
        r.dispose();
      });
    });

    test('seq 0 is never tracked; queued flips FIFO; a drop is Not sent', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.untrackedSends = true;
        final u = r.run(r.mesh.send(dm, 'untracked'));
        expect(r.messages.message(u)!.seq, isNull);
        r.node.untrackedSends = false;
        const p2 = 'AAAABBBBCCCCDDDD';
        r.node.keyExchangeWith.addAll([peer, p2]);
        final a = r.run(r.mesh.send(dm, 'first'));
        final b = r.run(r.mesh.send(dmConversation(p2), 'second'));
        expect(
            (state(r, a), state(r, b)), (SendState.queued, SendState.queued));
        r.node.flushPending();
        fa.elapse(const Duration(milliseconds: 10));
        expect((state(r, a), state(r, b)), (SendState.sent, SendState.queued));
        r.node.flushPending(dropped: true);
        fa.elapse(const Duration(milliseconds: 10));
        expect(state(r, b), SendState.notSent);
        r.dispose();
      });
    });

    test('offline: Send is refused and nothing is queued for later', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.detach();
        fa.elapse(const Duration(milliseconds: 10));
        expect(r.mesh.sendBlockedReason, 'Relay box offline, not sent');
        expect(r.mesh.link, 'offline');
        expect(() => r.run(r.mesh.send(kEveryone, 'hi')),
            throwsA(isA<MeshSendBlocked>()));
        expect(r.messages.outbound(), isEmpty);
        r.node.attach();
        r.settle(const Duration(seconds: 10));
        expect(r.node.commands.where((c) => c.startsWith('send')), isEmpty);
        r.dispose();
      });
    });

    test('a drop mid-send: Unknown, never Not sent; resend needs the hold', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.detachAfterBytes = 12;
        final id =
            r.run(r.mesh.send(kEveryone, 'a long message to the garage'));
        expect(state(r, id), SendState.unknown);
        r.node.attach();
        r.settle(const Duration(seconds: 10));
        expect(r.link(), 'ready');
        expect(r.node.commands.where((c) => c.startsWith('send')), isEmpty,
            reason: 'the torn line never runs');
        expect(() => r.run(r.mesh.resend(id)), throwsA(isA<MeshSendBlocked>()));
        final again = r.run(r.mesh.resend(id, confirmed: true));
        expect(state(r, again), SendState.sent);
        r.dispose();
      });
    });

    test('read: per record, current epoch only, never the bare mark-all', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.receive(peer, 'a', dm: true);
        r.node.receive(peer, 'b', dm: true);
        fa.elapse(const Duration(seconds: 1));
        expect(r.value(Keys.meshUnread), 2);
        r.run(r.mesh.markRead(dm, r.now()));
        expect(r.node.commands, containsAll(['inbox read 1', 'inbox read 2']));
        expect(r.node.commands, isNot(contains('inbox read')));
        expect(r.value(Keys.meshUnread), 0);
        r.run(r.mesh.markRead(dm, r.now()));
        expect(r.node.commands.where((c) => c == 'inbox read 1'), hasLength(1));
        r.dispose();
      });
    });

    test('heard: one row read, its record alone, others stay unread', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.receive(peer, 'a', dm: true);
        r.node.receive(peer, 'b', dm: true);
        r.node.receive(peer, 'c', dm: true);
        fa.elapse(const Duration(seconds: 1));
        final rows = inbound(r);
        expect(
            r.messages.unreadForHear(dm).map((m) => m.body), ['a', 'b', 'c']);
        // Heard the middle one only (a tie or a skip before it).
        r.run(r.mesh.markHeard(rows[1].id));
        expect(r.node.commands.where((c) => c.startsWith('inbox read')),
            ['inbox read 2']);
        expect(r.value(Keys.meshUnread), 2);
        expect(r.messages.unreadForHear(dm).map((m) => m.body), ['a', 'c']);
        expect(r.messages.isUnread(rows[1]), isFalse);
        // Again: nothing new.
        r.run(r.mesh.markHeard(rows[1].id));
        expect(r.node.commands.where((c) => c == 'inbox read 2'), hasLength(1));
        // The whole-thread read still covers the rest.
        r.run(r.mesh.markRead(dm, r.now()));
        expect(r.value(Keys.meshUnread), 0);
        expect(r.messages.unreadForHear(dm), isEmpty);
        r.dispose();
      });
    });

    test('heard: unknown broadcasters skipped, named ones kept in order', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        const stranger = '1122334455667788';
        r.run(r.mesh.setPetname(peer, 'Maria'));
        r.node.receive(stranger, 'who am i');
        r.node.receive(peer, 'first');
        r.node.receive(peer, 'second');
        fa.elapse(const Duration(seconds: 1));
        expect(r.messages.unreadForHear(kEveryone).map((m) => m.body),
            ['first', 'second']);
        expect(r.messages.unreadForHear(kEveryone, limit: 1).map((m) => m.body),
            ['first']);
        expect(r.value(Keys.meshUnreadBroadcast), 3);
        r.dispose();
      });
    });

    test('petnames: stored, mirrored with fav; imported from the box', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.run(r.mesh.setPetname(peer, 'Maria', starred: true));
        expect(r.messages.petname(peer)?.name, 'Maria');
        expect(r.node.favourites[peer], 'Maria');
        r.node.receive(peer, 'hi', dm: true);
        fa.elapse(const Duration(seconds: 1));
        expect(r.value(Keys.meshLastSender), 'Maria');
        r.run(r.mesh.setPetname(peer, null));
        expect(r.node.favourites, isEmpty);
        r.node.favourites['1122334455667788'] = 'Garage';
        expect(r.run(r.mesh.importPetnames()), 1);
        expect(r.messages.petname('1122334455667788')?.name, 'Garage');
        r.dispose();
      });
    });

    test('receipt policy: read from the box, written only on request', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        expect(r.run(r.mesh.receiptPolicy()).read, isFalse);
        expect(r.node.commands, contains('dm receipts'));
        expect(r.run(r.mesh.setReadReceipts(true)).read, isTrue);
        expect(r.node.commands, contains('dm receipts read on'));
        r.dispose();
      });
    });

    test('the bus gets counts and a name, never a body', () {
      fakeAsync((fa) {
        final r = Rig(fa);
        r.node.receive(peer, 'secret plans', dm: true);
        fa.elapse(const Duration(seconds: 1));
        for (final k in Keys.matching('mesh.*')) {
          expect('${r.value(k)}', isNot(contains('secret')), reason: k);
        }
        for (final k in Keys.matching('accessory.*')) {
          expect('${r.value(k)}', isNot(contains('secret')), reason: k);
        }
        r.dispose();
      });
    });
  });

  group('sim mesh seam', () {
    test('only the sim box has one; it drives the scripted box', () {
      fakeAsync((fa) {
        final now = fa.getClock(t0).now;
        final live = Rig(fa);
        expect(live.box.simMesh, isNull);
        live.dispose();
        final bus = VehicleBus();
        final messages = MemoryMessageStore();
        final box = RelayBox.create(
            mode: RelayMode.sim,
            writer: bus.claimWriter(),
            bus: bus,
            store: MemoryRelayBoxStore(),
            messages: messages,
            clock: now)
          ..start();
        fa.elapse(const Duration(seconds: 5));
        final sim = box.simMesh!;
        sim.receive(peer, 'from the sim', dm: true);
        fa.elapse(const Duration(seconds: 2));
        expect(
            messages.thread(dmConversation(peer)).single.body, 'from the sim');
        sim.queueFor(peer);
        late int id;
        unawaited(
            box.mesh.send(dmConversation(peer), 'queued').then((v) => id = v));
        fa.elapse(const Duration(seconds: 2));
        expect(messages.message(id)?.state, SendState.queued);
        sim.flushPending();
        fa.elapse(const Duration(seconds: 2));
        expect(messages.message(id)?.state, SendState.sent);
        unawaited(box.stop());
        fa.elapse(const Duration(seconds: 2));
      });
    });
  });
}

/// The simulated box behind a transport that can reset its USB port.
class _ResettableNode extends FakeNode implements UsbResettable {
  final whys = <String>[];
  @override
  void resetBeforeNextOpen(String why) => whys.add(why);
  @override
  int get usbResets => whys.length;
}
