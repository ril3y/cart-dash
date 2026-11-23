import 'dart:async';
import 'dart:typed_data';

import 'package:bm2_client/bm2_client.dart';
import 'package:cart_mesh/cart_mesh.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every line change in order.
class FakePort implements UsbBoxPort {
  final calls = <String>[];
  // ignore: close_sinks -- lives as long as the test.
  final input_ = StreamController<Uint8List>.broadcast();
  final written = <List<int>>[];
  bool closed = false;

  @override
  Stream<Uint8List> get input => input_.stream;
  @override
  Future<void> setLineCoding(int baud) async => calls.add('baud $baud');
  @override
  Future<void> setDtr(bool on) async => calls.add('dtr $on');
  @override
  Future<void> setRts(bool on) async => calls.add('rts $on');
  @override
  Future<void> write(Uint8List data) async => written.add(data);
  @override
  Future<void> close() async {
    closed = true;
    calls.add('close');
  }

  @override
  Future<bool> reset() async {
    closed = true;
    calls.add('reset');
    return true;
  }
}

class FakeHost implements UsbBoxHost {
  FakeHost(this.list);
  List<UsbBoxDevice> list;
  // ignore: close_sinks -- lives as long as the test.
  final attach = StreamController<(int, bool)>.broadcast();
  FakePort? port = FakePort();
  int opens = 0;

  @override
  Future<List<UsbBoxDevice>> devices() async => list;
  @override
  Stream<(int, bool)> get attachments => attach.stream;
  @override
  Future<UsbBoxPort?> open(UsbBoxDevice device) async {
    opens++;
    return port;
  }
}

const box = UsbBoxDevice(
    id: 7, vid: 0x303A, pid: 0x1001, product: 'Heltec WiFi LoRa 32 (V3)');

void main() {
  test('the ROM loader is never the relay box, even before permission', () {
    const box = UsbBoxDevice(
        id: 1, vid: 0x303A, pid: 0x1001, interfaceClasses: [2, 10]);
    const loaderNamed = UsbBoxDevice(
        id: 2, vid: 0x303A, pid: 0x1001, product: 'USB JTAG/serial debug unit');
    // Before USB permission Android gives no product name: the loader's
    // vendor-class JTAG interface still gives it away.
    const loaderUnnamed = UsbBoxDevice(
        id: 3, vid: 0x303A, pid: 0x1001, interfaceClasses: [2, 10, 255]);
    expect(box.isRelayBox, isTrue);
    expect(loaderNamed.isRelayBox, isFalse);
    expect(loaderUnnamed.isRelayBox, isFalse);
    expect(loaderUnnamed.isRomLoader, isTrue);
  });

  test('line discipline: RTS low then DTR high, once; never 1200 baud',
      () async {
    final host = FakeHost([box]);
    final t = UsbNodeTransport(host: host);
    await t.open();
    expect(t.state, TransportLink.open);
    expect(host.port!.calls, ['baud 115200', 'rts false', 'dtr true']);
    await t.write(Uint8List.fromList('identity\r'.codeUnits));
    await t.close();
    expect(host.port!.calls, ['baud 115200', 'rts false', 'dtr true', 'close'],
        reason: 'the lines are never touched again; RTS is never raised');
  });

  test('always drains, even with nobody listening', () async {
    final host = FakeHost([box]);
    final t = UsbNodeTransport(host: host);
    await t.open();
    expect(host.port!.input_.hasListener, isTrue);
    final got = <int>[];
    host.port!.input_.add(Uint8List.fromList([1, 2]));
    await pumpEventQueue();
    final sub = t.bytes.listen(got.addAll);
    host.port!.input_.add(Uint8List.fromList([3]));
    await pumpEventQueue();
    expect(got, [3]);
    await sub.cancel();
    await t.dispose();
  });

  test('only the relay box: not the ROM loader, not the FTDI cable', () async {
    final host = FakeHost([
      const UsbBoxDevice(id: 1, vid: 0x0403, pid: 0x6001),
      const UsbBoxDevice(
          id: 2,
          vid: 0x303A,
          pid: 0x1001,
          product: 'USB JTAG/serial debug unit'),
    ]);
    final t = UsbNodeTransport(host: host);
    await expectLater(t.open(), throwsA(isA<OpenFailed>()));
    expect(host.opens, 0);
    expect(t.lastError, 'Relay box not attached');
  });

  test('no USB devices at all: "No USB host"', () async {
    final t = UsbNodeTransport(host: FakeHost([]));
    await expectLater(t.open(), throwsA(isA<OpenFailed>()));
    expect(t.lastOpenError, UsbNodeTransport.noUsbHost);
  });

  test('a busy port: "Another app has the relay box"', () async {
    final host = FakeHost([box])..port = null;
    final t = UsbNodeTransport(host: host);
    await expectLater(t.open(), throwsA(isA<OpenFailed>()));
    expect(t.lastError, startsWith('Another app has the relay box'));
  });

  test('detach: PortGone on the byte stream, link detached; re-attach',
      () async {
    final host = FakeHost([box]);
    final t = UsbNodeTransport(host: host);
    final links = <TransportLink>[];
    final errors = <Object>[];
    t.link.listen(links.add);
    t.bytes.listen((_) {}, onError: errors.add);
    await t.open();
    host.attach.add((7, false));
    await pumpEventQueue();
    expect(errors.single, isA<PortGone>());
    expect(t.state, TransportLink.detached);
    expect(host.port!.closed, isTrue);
    await expectLater(t.write(Uint8List(1)), throwsA(isA<PortGone>()));
    host.attach.add((9, true));
    await pumpEventQueue();
    expect(links.last, TransportLink.attached);
    host.port = FakePort();
    await t.open();
    expect(t.state, TransportLink.open);
    await t.dispose();
  });

  test('writes are chunked to maxWrite', () async {
    final host = FakeHost([box]);
    final t = UsbNodeTransport(host: host);
    await t.open();
    await t.write(Uint8List(1200));
    expect(host.port!.written.map((w) => w.length), [512, 512, 176]);
    await t.dispose();
  });
}
