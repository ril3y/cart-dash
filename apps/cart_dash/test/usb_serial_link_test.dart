import 'dart:async';

import 'package:cart_core/serial_link.dart'
    show ForbiddenFrameException, SerialLinkSetupFailed;
import 'package:cart_dash/src/controller/usb_serial_link.dart';
import 'package:cart_usb/cart_usb.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A fake FTDI port: feed RX with [rx], collect writes in [written]. No
/// plugin, no hardware — exercises exactly what [UsbSerialLink.raw] wraps.
class _FakePort {
  // A per-test fake RX line; dropped with the test.
  // ignore: close_sinks
  final rx = StreamController<Uint8List>();
  final written = <List<int>>[];
  bool closed = false;

  UsbSerialLink link() => UsbSerialLink.raw(
        inputStream: rx.stream,
        writeBytes: (d) async => written.add(List<int>.from(d)),
        closePort: () async => closed = true,
      );
}

void main() {
  // GETINFO (0xC0): the canonical, whitelisted, read-only frame 2b c0 40.
  final getInfo = Uint8List.fromList([0x2b, 0xc0, 0x40]);

  group('read-only guard', () {
    test('forwards a canonical read-only GETINFO frame', () async {
      final f = _FakePort();
      final link = f.link();
      await link.write(getInfo);
      expect(f.written, [
        [0x2b, 0xc0, 0x40]
      ]);
      await link.close();
    });

    test('rejects a well-formed WRITEMEM frame and sends nothing', () async {
      final f = _FakePort();
      final link = f.link();
      // WRITEMEM (0x02) 1 byte @ 0x0001 = 0x00 — structurally valid, but a
      // write opcode, so the guard must refuse it before any byte goes out.
      final writeMem =
          Uint8List.fromList([0x2b, 0x02, 0x03, 0x01, 0x00, 0x00, 0x00, 0xfa]);
      await expectLater(
          link.write(writeMem), throwsA(isA<ForbiddenFrameException>()));
      expect(f.written, isEmpty);
      await link.close();
    });

    test('rejects garbage (no SOB) and sends nothing', () async {
      final f = _FakePort();
      final link = f.link();
      await expectLater(link.write(Uint8List.fromList([0x00, 0x13])),
          throwsA(isA<ForbiddenFrameException>()));
      expect(f.written, isEmpty);
      await link.close();
    });

    test('rejects two frames in one write (not exactly one)', () async {
      final f = _FakePort();
      final link = f.link();
      await expectLater(
          link.write(Uint8List.fromList([0x2b, 0xc0, 0x40, 0x2b, 0xc0, 0x40])),
          throwsA(isA<ForbiddenFrameException>()));
      expect(f.written, isEmpty);
      await link.close();
    });
  });

  group('RX buffering', () {
    test('read returns buffered bytes, honouring maxBytes', () async {
      final f = _FakePort();
      final link = f.link();
      f.rx.add(Uint8List.fromList([1, 2, 3, 4, 5]));
      await Future<void>.delayed(Duration.zero); // let the stream event land
      final first =
          await link.read(timeout: const Duration(seconds: 1), maxBytes: 3);
      expect(first, [1, 2, 3]);
      final rest =
          await link.read(timeout: const Duration(seconds: 1), maxBytes: 512);
      expect(rest, [4, 5]);
      await link.close();
    });

    test('read waits for data then returns it', () async {
      final f = _FakePort();
      final link = f.link();
      final pending = link.read(timeout: const Duration(seconds: 2));
      f.rx.add(Uint8List.fromList([0x2b, 0x00]));
      final got = await pending;
      expect(got, [0x2b, 0x00]);
      await link.close();
    });

    test('read returns empty on timeout with no data', () async {
      final f = _FakePort();
      final link = f.link();
      final got = await link.read(timeout: const Duration(milliseconds: 10));
      expect(got, isEmpty);
      await link.close();
    });

    test('flush discards buffered RX', () async {
      final f = _FakePort();
      final link = f.link();
      f.rx.add(Uint8List.fromList([9, 9, 9]));
      await Future<void>.delayed(Duration.zero);
      await link.flush();
      final got = await link.read(timeout: const Duration(milliseconds: 10));
      expect(got, isEmpty);
      await link.close();
    });
  });

  group('lifecycle', () {
    test('close releases the port and blocks further writes', () async {
      final f = _FakePort();
      final link = f.link();
      await link.close();
      expect(f.closed, isTrue);
      expect(link.isClosed, isTrue);
      await expectLater(
          link.write(getInfo), throwsA(isA<UsbSerialException>()));
    });

    test(
        'review 2026-12-14 (Codex probe): a failed port close is reported, '
        'and the next close asks again', () async {
      var held = true;
      var closes = 0;
      final rx = StreamController<Uint8List>();
      addTearDown(rx.close);
      final link = UsbSerialLink.raw(
          inputStream: rx.stream,
          writeBytes: (_) async {},
          closePort: () async {
            closes++;
            if (held) throw StateError('still held');
          });
      // Two callers at once share one attempt, and both hear it failed.
      final a = link.close(), b = link.close();
      await expectLater(a, throwsA(isA<UsbSerialException>()));
      await expectLater(b, throwsA(isA<UsbSerialException>()));
      expect(closes, 1);
      expect(link.isClosed, isTrue, reason: 'no more writes either way');
      held = false;
      await link.close();
      expect(closes, 2);
      await link.close();
      expect(closes, 2, reason: 'released: nothing more to ask');
    });

    test('a write that never completes: times out, closes the port', () async {
      // The cable (or a hung USB device) stops taking data: the write is
      // bounded, the link closes, and cart_core reconnects.
      // ignore: close_sinks -- dropped with the test.
      final rx = StreamController<Uint8List>();
      var closed = false;
      final link = UsbSerialLink.raw(
        inputStream: rx.stream,
        writeBytes: (_) => Completer<void>().future,
        // Its close never answers either.
        closePort: () {
          closed = true;
          return Completer<void>().future;
        },
        writeTimeout: const Duration(milliseconds: 100),
        closeTimeout: const Duration(milliseconds: 100),
      );
      final sw = Stopwatch()..start();
      await expectLater(
          link.write(getInfo),
          throwsA(isA<UsbSerialException>().having((e) => e.message, 'message',
              'controller cable stopped taking data')));
      expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
      expect(link.isClosed, isTrue);
      // Its close never answered: bounded, and reported (review
      // 2026-12-14), so the owner keeps it rather than opening another.
      await expectLater(link.close(), throwsA(isA<UsbSerialException>()));
      expect(closed, isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
      await expectLater(
          link.write(getInfo), throwsA(isA<UsbSerialException>()));
    });

    test('the read-only guard still runs first on a hung link', () async {
      // ignore: close_sinks -- dropped with the test.
      final rx = StreamController<Uint8List>();
      final link = UsbSerialLink.raw(
        inputStream: rx.stream,
        writeBytes: (_) => Completer<void>().future,
        closePort: () async {},
        writeTimeout: const Duration(milliseconds: 50),
      );
      await expectLater(link.write(Uint8List.fromList([0x00, 0x13])),
          throwsA(isA<ForbiddenFrameException>()));
      expect(link.isClosed, isFalse, reason: 'refused before any I/O');
    });

    test('stream error/done marks the link closed', () async {
      final f = _FakePort();
      final link = f.link();
      await f.rx.close();
      await Future<void>.delayed(Duration.zero);
      expect(link.isClosed, isTrue);
    });
  });

  test(
      'review 2026-12-14 (Codex probe): line setup and close both fail: the '
      'port is handed over, and connect does not open the cable again',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('test/usb-connect');
    final methods = <String>[];
    var held = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (c) async {
      methods.add(c.method);
      return switch (c.method) {
        'devices' => [
            {'id': 1, 'vid': kFtdiVendorId, 'pid': kFtdiProductId},
          ],
        'open' => 7,
        'lineCoding' => throw PlatformException(code: 'io'),
        'close' when held => throw PlatformException(code: 'busy'),
        _ => null,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, null));
    final usb =
        CartUsb(channel: ch, events: const EventChannel('test/usb-connect/e'));
    SerialLinkSetupFailed? failed;
    try {
      await UsbSerialLink.connect(usb: usb);
    } on SerialLinkSetupFailed catch (e) {
      failed = e;
    }
    expect(failed, isNotNull, reason: 'the unreleased port is handed over');
    // A second connect: the device is still held, so no second open.
    await expectLater(
        UsbSerialLink.connect(usb: usb), throwsA(isA<UsbSerialException>()));
    expect(methods.where((m) => m == 'open'), hasLength(1));
    // The owner's retry releases it.
    held = false;
    await failed!.held.close();
    expect(methods.where((m) => m == 'close').length, greaterThan(1));
  });

  test(
      'review 2026-12-14 (Codex round 4): after a timed-out open, the '
      'release check fails until the late port is released', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('test/usb-late');
    final late = Completer<Object?>();
    var held = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (c) async {
      return switch (c.method) {
        'devices' => [
            {'id': 3, 'vid': kFtdiVendorId, 'pid': kFtdiProductId},
          ],
        'open' => late.future,
        'close' when held => throw PlatformException(code: 'busy'),
        _ => null,
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, null));
    final usb = CartUsb(
        channel: ch,
        events: const EventChannel('test/usb-late/e'),
        timeouts: const UsbTimeouts(open: Duration(milliseconds: 50)));
    await expectLater(
        UsbSerialLink.connect(usb: usb), throwsA(isA<UsbSerialException>()));
    // Stop now: the open is still unanswered.
    await expectLater(releaseUsbSerial(), throwsA(isA<UsbIoError>()));
    late.complete(7);
    await pumpEventQueue();
    await expectLater(releaseUsbSerial(), throwsA(isA<UsbIoError>()),
        reason: 'the late port did not release');
    held = false;
    await releaseUsbSerial();
    expect(usb.holds(3), isFalse);
  });
}
