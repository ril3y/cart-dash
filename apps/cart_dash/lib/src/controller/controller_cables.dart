import 'package:cart_setup/cart_setup.dart';
import 'package:cart_usb/cart_usb.dart';

/// The FT232 serial interface driven by the Android USB host channel.
const int kFtdiVendorId = 0x0403;
const int kFtdiProductId = 0x6001;

enum ControllerCableChip {
  ft232('FTDI FT232'),
  cp210x('CP210x'),
  ch34x('CH340/CH341'),
  pl2303('PL2303'),
  relay('Relay box or bootloader'),
  unknown('Unrecognized USB device');

  const ControllerCableChip(this.label);
  final String label;
}

ControllerCableChip _chip(int vid, int pid) => switch ((vid, pid)) {
      (0x303a, _) => ControllerCableChip.relay,
      (kFtdiVendorId, kFtdiProductId) => ControllerCableChip.ft232,
      (0x10c4, 0xea60 || 0xea70 || 0xea71) => ControllerCableChip.cp210x,
      (0x1a86, 0x7523 || 0x5523) => ControllerCableChip.ch34x,
      (0x067b, 0x2303) => ControllerCableChip.pl2303,
      _ => ControllerCableChip.unknown,
    };

enum ControllerCableStatus {
  matched,
  absent,
  ambiguous,
  hiddenProduct,
  hiddenSerial,
  unsupported,
  reserved
}

class ControllerCableMatch {
  const ControllerCableMatch(this.status, this.message, [this.device]);
  final ControllerCableStatus status;
  final String message;
  final UsbDeviceInfo? device;
}

/// USB ids change on replug. Re-resolve the physical filter on every open;
/// product strings hidden by Android must never disambiguate a named pin.
ControllerCableMatch selectControllerCable(
    List<UsbDeviceInfo> devices, CableChoice choice) {
  final pin = choice is UsbCable ? choice : null;
  final vid = pin?.vid ?? kFtdiVendorId, pid = pin?.pid ?? kFtdiProductId;
  final chip = _chip(vid, pid);
  if (chip == ControllerCableChip.relay) {
    return const ControllerCableMatch(
        ControllerCableStatus.reserved, 'Relay box, not a controller cable.');
  }
  if (chip != ControllerCableChip.ft232) {
    return ControllerCableMatch(ControllerCableStatus.unsupported,
        '${chip.label}: chip not supported by this build.');
  }
  final product = pin?.product;
  final serial = pin?.serial;
  final possible = devices
      .where((d) =>
          d.vid == vid &&
          d.pid == pid &&
          (product == null ||
              _visible(d.product) == null ||
              product == d.product) &&
          (serial == null || _visible(d.serial) == null || serial == d.serial))
      .toList();
  if (possible.isEmpty) {
    return const ControllerCableMatch(
        ControllerCableStatus.absent, 'Controller cable not connected.');
  }
  if (possible.length > 1) {
    return const ControllerCableMatch(ControllerCableStatus.ambiguous,
        'Multiple cables match. Disconnect the other adapter or select a unique visible product or serial.');
  }
  final device = possible.single;
  if (product != null && _visible(device.product) == null) {
    return const ControllerCableMatch(ControllerCableStatus.hiddenProduct,
        'The selected cable name is hidden until USB access is allowed.');
  }
  if (serial != null && _visible(device.serial) == null) {
    return const ControllerCableMatch(ControllerCableStatus.hiddenSerial,
        'The selected cable serial is unavailable. Check USB access and reconnect.');
  }
  return ControllerCableMatch(
      ControllerCableStatus.matched, chip.label, device);
}

String? _visible(String? descriptor) =>
    (descriptor?.trim().isEmpty ?? true) ? null : descriptor;

class ControllerCableRow {
  const ControllerCableRow(
      this.device, this.chip, this.pin, this.match, this.automatic);
  final UsbDeviceInfo device;
  final ControllerCableChip chip;
  final UsbCable pin;
  final ControllerCableMatch match;
  final bool automatic;
}

List<ControllerCableRow> classifyUsbDevices(List<UsbDeviceInfo> devices) {
  final auto = selectControllerCable(devices, const AutoCable()).device;
  return List.unmodifiable([
    for (final d in devices) _row(d, devices, auto),
  ]);
}

ControllerCableRow _row(
    UsbDeviceInfo d, List<UsbDeviceInfo> devices, UsbDeviceInfo? auto) {
  final pin = UsbCable(
      vid: d.vid,
      pid: d.pid,
      product: _visible(d.product),
      serial: _visible(d.serial));
  return ControllerCableRow(d, _chip(d.vid, d.pid), pin,
      selectControllerCable(devices, pin), identical(auto, d));
}
