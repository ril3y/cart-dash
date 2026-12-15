import 'package:cart_core/serial_link.dart'
    show ExcarWriteUnavailable, TuningWriteFrame;
import 'package:cart_dash/src/controller/usb_serial_link.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_usb/cart_usb.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A pinned link must reject even before examining the tuning frame.
class _UninspectedFrame implements TuningWriteFrame {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('pinned cable inspected a tuning frame');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/controller-cable');
  const events = EventChannel('test/controller-cable-events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const cable = UsbCable(vid: 0x403, pid: 0x6001, product: 'Drive');
  Map<String, Object?> device(int id, int vid, int pid,
          [String? product, String? serial]) =>
      {'id': id, 'vid': vid, 'pid': pid, 'product': product, 'serial': serial};

  late CartUsb usb;
  late List<Map<String, Object?>> devices;
  late List<MethodCall> calls;
  late bool permitted;
  setUp(() {
    devices = [
      device(90, 0x303a, 0x1001, 'BattleMesh'),
      device(32, 0x0403, 0x6001, 'Diagnostic'),
      device(47, 0x0403, 0x6001, 'Drive'),
    ];
    calls = [];
    permitted = true;
    usb = CartUsb(channel: channel, events: events);
    messenger.setMockMethodCallHandler(
        const MethodChannel('test/controller-cable-events'), (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'devices' => devices,
        'open' => permitted ? 700 : null,
        _ => null,
      };
    });
  });
  tearDown(() async {
    await releaseUsbSerial();
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('test/controller-cable-events'), null);
  });

  test('a named pin opens its own FTDI and refuses the tuning path', () async {
    final link = await UsbSerialLink.connect(match: cable, usb: usb);
    final open = calls.singleWhere((call) => call.method == 'open');
    expect(open.arguments, containsPair('id', 47));
    expect(open.arguments, containsPair('kind', 'ftdi'));
    expect(calls.where((call) => call.method == 'lineCoding'), hasLength(1));
    await expectLater(
        link.writeTuning(_UninspectedFrame()),
        throwsA(isA<ExcarWriteUnavailable>()
            .having((e) => e.toString(), 'reason', contains('pinned'))));
    expect(calls.where((call) => call.method == 'write'), isEmpty);
    await link.close();
    await releaseUsbSerial();
    expect(usb.holds(47), isFalse);
  });

  test(
      'a USB serial pin follows replug and fails closed on hidden or duplicate serials',
      () async {
    const pin =
        UsbCable(vid: 0x0403, pid: 0x6001, product: 'Drive', serial: 'B');
    for (final ids in [(4, 7), (7, 4)]) {
      devices = [
        device(ids.$1, 0x403, 0x6001, 'Drive', 'A'),
        device(ids.$2, 0x403, 0x6001, 'Drive', 'B')
      ];
      final link = await UsbSerialLink.connect(match: pin, usb: usb);
      expect(calls.lastWhere((c) => c.method == 'open').arguments,
          containsPair('id', ids.$2));
      await link.close();
    }
    for (final serials in <List<String?>>[
      [null],
      ['b'],
      ['B', 'B'],
      ['B', null]
    ]) {
      devices = [
        for (var i = 0; i < serials.length; i++)
          device(i, 0x403, 0x6001, 'Drive', serials[i])
      ];
      await expectLater(UsbSerialLink.connect(match: pin, usb: usb),
          throwsA(isA<UsbCableAbsentException>()));
    }
    expect(calls.where((c) => c.method == 'open'), hasLength(2));
  });

  test(
      'an ambiguous automatic cable reports its reason and resolving a pin clears it',
      () async {
    final issues = <String?>[];
    await expectLater(
        UsbSerialLink.connect(
            match: const AutoCable(), usb: usb, onSelectionIssue: issues.add),
        throwsA(isA<UsbCableAbsentException>()));
    expect(issues, [contains('Multiple cables')]);
    expect(calls.where((c) => c.method == 'open'), isEmpty);
    final link = await UsbSerialLink.connect(
        match: cable, usb: usb, onSelectionIssue: issues.add);
    expect(issues.last, isNull);
    await link.close();
  });

  test('a lost pin, duplicate matches and unsupported chips never open',
      () async {
    final rows = [
      (<Map<String, Object?>>[device(7, 0x0403, 0x6001, 'Spare')], cable),
      (
        [
          device(7, 0x0403, 0x6001, 'Drive'),
          device(8, 0x0403, 0x6001, 'Drive')
        ],
        cable
      ),
      ([device(7, 0x0403, 0x6001)], cable),
      ([device(8, 0x303a, 0x1001)], const UsbCable(vid: 0x303a, pid: 0x1001)),
      ([device(9, 0x10c4, 0xea60)], const UsbCable(vid: 0x10c4, pid: 0xea60)),
    ];
    for (final (attached, pin) in rows) {
      devices = attached;
      await expectLater(UsbSerialLink.connect(match: pin, usb: usb),
          throwsA(isA<UsbCableAbsentException>()));
    }
    expect(calls.where((call) => call.method == 'open'), isEmpty);
  });

  test('a denied matching port can reconnect when permission changes',
      () async {
    permitted = false;
    await expectLater(
        UsbSerialLink.connect(match: cable, usb: usb),
        throwsA(isA<UsbSerialException>().having(
            (e) => e.message, 'reason', contains('permission denied'))));
    expect(calls.where((call) => call.method == 'lineCoding'), isEmpty);
    permitted = true;
    final link = await UsbSerialLink.connect(match: cable, usb: usb);
    expect(calls.where((call) => call.method == 'open'), hasLength(2));
    await link.close();
  });
}
