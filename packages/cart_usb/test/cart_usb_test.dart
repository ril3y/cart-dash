import 'dart:async';

import 'package:cart_usb/cart_usb.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _ch = MethodChannel('test/usb');

/// The native side as a script: [answer] decides each call's reply (a
/// future that never completes = a hung platform call).
class FakeNative {
  FakeNative() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, (c) {
      calls.add(c);
      return answer(c);
    });
  }

  final calls = <MethodCall>[];
  Future<Object?> Function(MethodCall c) answer =
      (c) async => c.method == 'open' ? 7 : null;

  List<String> get methods => [for (final c in calls) c.method];
}

CartUsb usb({UsbTimeouts? t}) => CartUsb(
    channel: _ch,
    events: const EventChannel('test/usb/events'),
    timeouts: t ??
        const UsbTimeouts(
            control: Duration(milliseconds: 100),
            write: Duration(milliseconds: 100),
            slack: Duration(milliseconds: 100),
            close: Duration(milliseconds: 200)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a write the platform never answers: UsbTimeout, port closed', () async {
    final n = FakeNative();
    final u = usb();
    final p = (await u.open(1, UsbPortKind.cdc))!;
    var ended = false;
    p.input.listen((_) {}, onDone: () => ended = true);
    n.answer = (c) =>
        c.method == 'write' ? Completer<Object?>().future : Future.value();
    final sw = Stopwatch()..start();
    await expectLater(
        p.write(Uint8List.fromList([1, 2, 3])), throwsA(isA<UsbTimeout>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
    await pumpEventQueue();
    expect(ended, isTrue);
    expect(p.isOpen, isFalse);
    expect(n.methods, ['open', 'write', 'close']);
    expect((n.calls[1].arguments as Map)['timeoutMs'], 100,
        reason: 'the native side gets a finite bound too');
    // Every later call fails at once, without a platform call.
    await expectLater(p.write(Uint8List(1)), throwsA(isA<UsbIoError>()));
    expect(n.methods.length, 3);
  });

  test('a failed control transfer closes the port', () async {
    final n = FakeNative();
    final p = (await usb().open(1, UsbPortKind.cdc))!;
    n.answer = (c) async => c.method == 'lines'
        ? throw PlatformException(code: 'timeout', message: 'control')
        : null;
    await expectLater(p.setLines(dtr: true),
        throwsA(isA<UsbIoError>().having((e) => e.code, 'code', 'timeout')));
    expect(p.isOpen, isFalse);
    expect(n.methods.last, 'close');
  });

  test('a close the platform never answers: bounded, and reported', () async {
    final n = FakeNative();
    final p = (await usb().open(1, UsbPortKind.cdc))!;
    n.answer = (c) => Completer<Object?>().future;
    final sw = Stopwatch()..start();
    // Review 2026-12-14: not known to be released, so the owner hears it.
    await expectLater(p.close(), throwsA(isA<UsbTimeout>()));
    expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
    expect(p.isOpen, isFalse);
  });

  test(
      'review 2026-12-14 (Codex probe): an open answered after the caller '
      'gave up is closed, and nothing reopens the device until it is',
      () async {
    final n = FakeNative();
    final u = usb(
        t: const UsbTimeouts(
            control: Duration(milliseconds: 100),
            write: Duration(milliseconds: 100),
            slack: Duration(milliseconds: 100),
            close: Duration(milliseconds: 200),
            open: Duration(milliseconds: 50)));
    final late = Completer<Object?>();
    var held = true;
    n.answer = (c) async => switch (c.method) {
          'open' => late.future,
          'close' when held =>
            throw PlatformException(code: 'busy', message: 'held'),
          _ => null,
        };
    int opens() => n.methods.where((m) => m == 'open').length;
    expect(await u.open(1, UsbPortKind.ftdi), isNull, reason: 'gave up');
    // Unanswered: a second open is busy, without asking native.
    expect(await u.open(1, UsbPortKind.ftdi), isNull);
    expect(opens(), 1);
    // The late answer: handle 7, whose close fails.
    late.complete(7);
    await pumpEventQueue();
    expect(
        n.calls.where((c) => c.method == 'close').single.arguments, {'h': 7});
    expect(await u.open(1, UsbPortKind.ftdi), isNull, reason: 'still held');
    expect(opens(), 1);
    expect(n.methods.where((m) => m == 'close'), hasLength(2),
        reason: 'the stray close was retried');
    // Released: the next open goes through.
    held = false;
    n.answer = (c) async => c.method == 'open' ? 8 : null;
    final p = await u.open(1, UsbPortKind.ftdi);
    expect(p?.handle, 8);
    expect(opens(), 2);
  });

  group('review 2026-12-14 (Codex round 4): one holder per device', () {
    UsbTimeouts fastOpen() => const UsbTimeouts(
        control: Duration(milliseconds: 100),
        write: Duration(milliseconds: 100),
        slack: Duration(milliseconds: 100),
        close: Duration(milliseconds: 200),
        open: Duration(milliseconds: 50));

    test('overlapping opens: one native open; the other device is free',
        () async {
      final n = FakeNative();
      final u = usb(t: fastOpen());
      final first = Completer<Object?>();
      n.answer = (c) async => switch (c.method) {
            'open' when (c.arguments as Map)['id'] == 42 => first.future,
            'open' => 9,
            _ => null,
          };
      int opens(int id) => n.calls
          .where((c) => c.method == 'open' && (c.arguments as Map)['id'] == id)
          .length;
      // Two at once: the second is refused without a native open.
      final a = u.open(42, UsbPortKind.ftdi), b = u.open(42, UsbPortKind.ftdi);
      expect(await b, isNull);
      expect(await a, isNull, reason: 'timed out');
      expect(opens(42), 1);
      // Another device opens meanwhile.
      expect((await u.open(43, UsbPortKind.cdc))?.handle, 9);
      expect(u.holds(42), isTrue);
      // The late handle is closed; only then is 42 free again.
      first.complete(7);
      await pumpEventQueue();
      expect(u.holds(42), isFalse);
      n.answer = (c) async => c.method == 'open' ? 8 : null;
      expect((await u.open(42, UsbPortKind.ftdi))?.handle, 8);
      expect(opens(42), 2);
    });

    test('a close in progress holds the device; a reopen joins it', () async {
      final n = FakeNative();
      final u = usb();
      final p = (await u.open(42, UsbPortKind.ftdi))!;
      final release = Completer<Object?>();
      n.answer = (c) => switch (c.method) {
            'close' => release.future,
            'open' => Future.value(8),
            _ => Future.value(),
          };
      final dropping = p.close(); // unawaited, as the relay transport does
      final reopening = u.open(42, UsbPortKind.ftdi);
      await pumpEventQueue();
      expect(n.methods.where((m) => m == 'open'), hasLength(1),
          reason: 'no second open before the release');
      release.complete(null);
      await dropping;
      expect((await reopening)?.handle, 8);
      expect(n.methods.where((m) => m == 'close'), hasLength(1),
          reason: 'the reopen joined the close in progress');
    });

    test(
        'settle: reports an unanswered open, then a failed late release, '
        'then succeeds', () async {
      final n = FakeNative();
      final u = usb(t: fastOpen());
      final late = Completer<Object?>();
      var held = true;
      n.answer = (c) async => switch (c.method) {
            'open' => late.future,
            'close' when held =>
              throw PlatformException(code: 'busy', message: 'held'),
            _ => null,
          };
      expect(await u.open(42, UsbPortKind.ftdi), isNull);
      await expectLater(u.settle(42), throwsA(isA<UsbIoError>()));
      late.complete(7);
      await pumpEventQueue();
      await expectLater(u.settle(42), throwsA(isA<UsbIoError>()),
          reason: 'the late port did not release');
      held = false;
      await u.settle(42);
      expect(u.holds(42), isFalse);
      await u.settle(42); // nothing held: returns
    });
  });

  group('review 2026-12-14 (Codex probe): close confirms the release', () {
    test('two callers share one attempt; a failure is retried, then done',
        () async {
      final n = FakeNative();
      final p = (await usb().open(1, UsbPortKind.cdc))!;
      var held = true;
      n.answer = (c) async {
        if (c.method != 'close') return null;
        if (held) throw PlatformException(code: 'busy', message: 'held');
        return null;
      };
      final a = p.close(), b = p.close();
      await expectLater(a, throwsA(isA<UsbIoError>()));
      await expectLater(b, throwsA(isA<UsbIoError>()));
      expect(n.methods.where((m) => m == 'close'), hasLength(1));
      held = false;
      await p.close();
      expect(n.methods.where((m) => m == 'close'), hasLength(2));
      await p.close();
      expect(n.methods.where((m) => m == 'close'), hasLength(2),
          reason: 'released: nothing more to ask');
    });

    test('a device whose port did not release is not opened again', () async {
      final n = FakeNative();
      final u = usb();
      final p = (await u.open(1, UsbPortKind.ftdi))!;
      var held = true;
      n.answer = (c) async => switch (c.method) {
            'open' => 8,
            'close' when held =>
              throw PlatformException(code: 'busy', message: 'held'),
            _ => null,
          };
      await expectLater(p.close(), throwsA(isA<UsbIoError>()));
      expect(await u.open(1, UsbPortKind.ftdi), isNull);
      expect(n.methods.where((m) => m == 'open'), hasLength(1));
      // Another device is not held up by it.
      expect(await u.open(2, UsbPortKind.cdc), isNotNull);
      held = false;
      expect((await u.open(1, UsbPortKind.ftdi))?.handle, 8,
          reason: 'the retried close released it');
    });

    test('a port that ended on its own still asks the native side', () async {
      final n = FakeNative();
      final u = usb();
      final p = (await u.open(1, UsbPortKind.cdc))!;
      u.onEvent({'t': 'closed', 'h': 7, 'why': 'detached'});
      expect(p.isOpen, isFalse);
      await p.close();
      expect(n.methods.last, 'close',
          reason: 'ended is not released: native answers when it is');
    });

    test('a failed call closes in the background; the owner joins it',
        () async {
      final n = FakeNative();
      final p = (await usb().open(1, UsbPortKind.cdc))!;
      final release = Completer<Object?>();
      n.answer = (c) => switch (c.method) {
            'write' => Future.error(PlatformException(code: 'io')),
            'close' => release.future,
            _ => Future.value(),
          };
      await expectLater(p.write(Uint8List(1)), throwsA(isA<UsbIoError>()));
      final owner = p.close();
      release.complete(null);
      await owner;
      expect(n.methods.where((m) => m == 'close'), hasLength(1));
    });
  });

  test('CDC never gets 1200 baud', () async {
    final n = FakeNative();
    final p = (await usb().open(1, UsbPortKind.cdc))!;
    expect(() => p.setLineCoding(1200), throwsArgumentError);
    expect(n.methods, ['open']);
  });

  test('events: bytes to their port, closed ends it, attach/detach', () async {
    FakeNative();
    final u = usb();
    final p = (await u.open(1, UsbPortKind.ftdi))!;
    final got = <int>[];
    var ended = false;
    p.input.listen(got.addAll, onDone: () => ended = true);
    final att = <(int, bool)>[];
    u.attachments.listen(att.add);
    u.onEvent({
      't': 'data',
      'h': 7,
      'b': Uint8List.fromList([9])
    });
    u.onEvent({
      't': 'data',
      'h': 8,
      'b': Uint8List.fromList([5])
    });
    u.onEvent({'t': 'detach', 'id': 1});
    u.onEvent({'t': 'closed', 'h': 7, 'why': 'detached'});
    await pumpEventQueue();
    expect(got, [9]);
    expect(ended, isTrue);
    expect(p.endedWhy, 'detached');
    expect(att, [(1, false)]);
    await u.dispose();
  });

  test('open refused or unanswered: null', () async {
    final n = FakeNative()..answer = (c) async => null;
    expect(await usb().open(1, UsbPortKind.cdc), isNull);
    n.answer = (c) => Completer<Object?>().future;
    final u = usb(t: const UsbTimeouts(open: Duration(milliseconds: 100)));
    expect(await u.open(1, UsbPortKind.cdc), isNull);
  });
}
