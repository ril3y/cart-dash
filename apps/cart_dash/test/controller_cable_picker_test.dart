import 'dart:async';

import 'package:cart_dash/src/setup/controller_cable_picker.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_usb/cart_usb.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the chooser returns draft choices and disables the relay',
      (tester) async {
    final changes = StreamController<(int, bool)>.broadcast();
    addTearDown(changes.close);
    final picked = <CableChoice>[];
    final devices = [
      const UsbDeviceInfo(id: 1, vid: 0x303a, pid: 0x1001, product: 'Relay'),
      const UsbDeviceInfo(id: 2, vid: 0x0403, pid: 0x6001, product: 'FT232'),
    ];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ControllerCablePicker(
                selected: const AutoCable(),
                loadDevices: () async => devices,
                attachments: changes.stream,
                onSelected: picked.add))));
    await tester.pumpAndSettle();
    expect(find.textContaining('0403:6001'), findsOneWidget);
    expect(find.textContaining('Auto', findRichText: true),
        findsAtLeastNWidgets(2));
    expect(find.textContaining('Relay box, not a controller cable'),
        findsOneWidget);
    await tester.tap(find.text('Relay'));
    expect(picked, isEmpty);
    await tester.tap(find.text('FT232'));
    await tester.tap(find.text('Automatic'));
    expect(picked, [
      const UsbCable(vid: 0x0403, pid: 0x6001, product: 'FT232'),
      const AutoCable()
    ]);
  });

  testWidgets('the picker shows and returns the serial for identical products',
      (tester) async {
    final picked = <CableChoice>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ControllerCablePicker(
                selected: const AutoCable(),
                loadDevices: () async => [
                      for (final (id, serial) in [(1, 'A'), (2, 'B')])
                        UsbDeviceInfo(
                            id: id,
                            vid: 0x403,
                            pid: 0x6001,
                            product: 'Bridge',
                            serial: serial),
                    ],
                attachments: const Stream.empty(),
                onSelected: picked.add))));
    await tester.pumpAndSettle();
    expect(find.text('Bridge'), findsNWidgets(2));
    await tester.tap(find.textContaining('Serial B'));
    expect(
        picked.single,
        const UsbCable(
            vid: 0x403, pid: 0x6001, product: 'Bridge', serial: 'B'));
  });

  testWidgets(
      'refresh and attach update the list; late reads cannot restore a detached cable',
      (tester) async {
    final changes = StreamController<(int, bool)>.broadcast();
    addTearDown(changes.close);
    final reads = <Completer<List<UsbDeviceInfo>>>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ControllerCablePicker(
                selected: const UsbCable(
                    vid: 0x0403, pid: 0x6001, product: 'Saved FT232'),
                loadDevices: () {
                  final c = Completer<List<UsbDeviceInfo>>();
                  reads.add(c);
                  return c.future;
                },
                attachments: changes.stream,
                onSelected: (_) {}))));
    changes.add((3, false));
    await tester.pump();
    expect(reads, hasLength(2));
    reads[1].complete([]);
    await tester.pumpAndSettle();
    expect(find.text('No USB devices connected'), findsOneWidget);
    expect(find.textContaining('Saved cable: Saved FT232'), findsOneWidget);
    reads.first.complete([
      const UsbDeviceInfo(
          id: 3, vid: 0x0403, pid: 0x6001, product: 'stale cable')
    ]);
    await tester.pumpAndSettle();
    expect(find.text('stale cable'), findsNothing);
    await tester.tap(find.byTooltip('Refresh USB devices'));
    await tester.pump();
    reads.last.completeError(StateError('test USB failure'));
    await tester.pumpAndSettle();
    expect(find.text('Could not list USB devices'), findsOneWidget);
    changes.add((4, true));
    await tester.pump();
    reads.last.complete([const UsbDeviceInfo(id: 4, vid: 0x10c4, pid: 0xea60)]);
    await tester.pumpAndSettle();
    expect(find.textContaining('CP210x: chip not supported'), findsOneWidget);
    expect(find.text('Could not list USB devices'), findsNothing);
    expect(find.textContaining('Name shown after USB access'), findsOneWidget);
  });
}
