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

  test('a close the platform never answers returns anyway', () async {
    final n = FakeNative();
    final p = (await usb().open(1, UsbPortKind.cdc))!;
    n.answer = (c) => Completer<Object?>().future;
    final sw = Stopwatch()..start();
    await p.close();
    expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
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
