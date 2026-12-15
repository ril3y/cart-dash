import 'package:cart_dash/src/controller/controller_cables.dart';
import 'package:cart_setup/cart_setup.dart';
import 'package:cart_usb/cart_usb.dart';
import 'package:flutter_test/flutter_test.dart';

UsbDeviceInfo cable(int id, String? product,
        {int vid = 0x0403, int pid = 0x6001}) =>
    UsbDeviceInfo(id: id, vid: vid, pid: pid, product: product);

void main() {
  test('only the supported FT232 is automatic on the owner device list', () {
    final devices = [
      cable(8, 'BattleMesh', vid: 0x303a, pid: 0x1001),
      cable(20, 'owner'),
      cable(6, 'camera', vid: 0x046d, pid: 0x0825)
    ];
    final rows = classifyUsbDevices(devices);
    expect(rows.where((r) => r.automatic).single.device.id, 20);
    expect(selectControllerCable(devices, const AutoCable()).device,
        same(devices[1]));
    expect(selectControllerCable([], const AutoCable()).status,
        ControllerCableStatus.absent);
  });

  test('pins compare the exact visible product and survive USB id changes', () {
    const pin = UsbCable(vid: 0x0403, pid: 0x6001, product: 'Dash');
    final devices = [cable(2, 'dash'), cable(4, 'Dash')];
    expect(selectControllerCable(devices, pin).device?.id, 4);
    expect(selectControllerCable([cable(9, 'Dash')], pin).device?.id, 9);
    expect(selectControllerCable([cable(4, 'Different')], pin).status,
        ControllerCableStatus.absent);
    expect(selectControllerCable([cable(4, 'Dash', pid: 0x6010)], pin).status,
        ControllerCableStatus.absent);
  });

  test('a hidden or duplicate identity never resolves a pinned cable', () {
    const pin = UsbCable(vid: 0x0403, pid: 0x6001, product: 'Dash');
    expect(selectControllerCable([cable(2, null)], pin).status,
        ControllerCableStatus.hiddenProduct);
    for (final candidates in [
      [cable(2, 'Dash'), cable(3, null)],
      [cable(2, 'Dash'), cable(3, 'Dash')],
    ]) {
      expect(selectControllerCable(candidates, pin).status,
          ControllerCableStatus.ambiguous);
      expect(selectControllerCable(candidates, const AutoCable()).status,
          ControllerCableStatus.ambiguous);
      expect(
          classifyUsbDevices(candidates).every((r) => r.match.device == null),
          isTrue);
    }
    final hidden = classifyUsbDevices([cable(2, '   ')]).single;
    expect(hidden.pin.product, isNull);
    expect(hidden.match.device?.id, 2);
  });

  test('chip classification disables unsupported and reserved adapters', () {
    final devices = [
      cable(3, null, vid: 0x303a, pid: 0x1001),
      cable(4, 'FT232', vid: 0x303a, pid: 0x0002),
      cable(5, null, vid: 0x10c4, pid: 0xea60),
      cable(6, null, vid: 0x1a86, pid: 0x7523),
      cable(7, null, vid: 0x067b, pid: 0x2303),
      cable(8, 'FTDI', pid: 0x9999),
    ];
    final rows = classifyUsbDevices(devices);
    expect(rows.map((r) => r.chip), [
      ControllerCableChip.relay,
      ControllerCableChip.relay,
      ControllerCableChip.cp210x,
      ControllerCableChip.ch34x,
      ControllerCableChip.pl2303,
      ControllerCableChip.unknown
    ]);
    expect(rows.map((r) => r.match.status), [
      ControllerCableStatus.reserved,
      ControllerCableStatus.reserved,
      ...List.filled(4, ControllerCableStatus.unsupported)
    ]);
    expect(rows.every((r) => !r.automatic && r.match.device == null), isTrue);
  });
}
