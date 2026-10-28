import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/serial_link.dart' show ForbiddenFrameException;
import 'package:cart_dash/src/controller/usb_serial_link.dart';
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
      await link.close();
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
}
