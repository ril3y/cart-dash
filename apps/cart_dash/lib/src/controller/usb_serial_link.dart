import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/serial_link.dart'
    show
        RxBuffer,
        SerialConnector,
        SerialLink,
        SerialLinkAbsentException,
        assertReadOnlyFrame;
import 'package:usb_serial/usb_serial.dart';

/// FTDI FT232 on the head unit (the cart's controller cable).
const int kFtdiVendorId = 0x0403;
const int kFtdiProductId = 0x6001;

/// Thrown when the FTDI cable is missing, busy, or the user denies the
/// Android USB permission dialog. Message is safe to show in the UI.
class UsbSerialException implements Exception {
  UsbSerialException(this.message);
  final String message;
  @override
  String toString() => 'UsbSerialException: $message';
}

/// No FTDI cable on the USB bus (`ctrl.link` = `none`, not `lost`).
class UsbCableAbsentException extends UsbSerialException
    implements SerialLinkAbsentException {
  UsbCableAbsentException(super.message);
}

/// Read-only [SerialLink] over the FTDI cable, via Android's USB host API
/// (the `usb_serial` plugin wraps `UsbManager` + the FTDI FT232 chip; there
/// is no kernel `ftdi_sio` on this head unit, so there is no `/dev/ttyUSB*`).
///
/// 38400 8N1, DTR on, RTS on — exactly what `tools/excar_tcp_bridge.py`'s
/// `open_serial` sets (pyserial defaults DTR and RTS high; the bridge then
/// re-asserts DTR). RX is buffered with [RxBuffer], the same as
/// `TcpSerialLink`.
///
/// Every [write] goes through [assertReadOnlyFrame] FIRST, so the only bytes
/// that can ever reach the controller are single, canonical, whitelisted
/// read-only FreeMASTER frames. No other bytes, no BREAK — like
/// `TcpSerialLink`, this guarantee is enforced in code, not by convention.
class UsbSerialLink implements SerialLink {
  /// Wires RX buffering onto [inputStream]; [_writeBytes] and [_closePort]
  /// are the port's raw write/close. Used by [connect] with a real
  /// [UsbPort], and directly by tests with a fake stream/sink (no hardware,
  /// no plugin call).
  UsbSerialLink.raw({
    required Stream<Uint8List> inputStream,
    required Future<void> Function(Uint8List data) writeBytes,
    required Future<void> Function() closePort,
  })  : _writeBytes = writeBytes,
        _closePort = closePort {
    _sub = inputStream.listen(
      _rx.add,
      onError: (_) => _closed = true,
      onDone: () => _closed = true,
    );
  }

  /// Opens the first FTDI cable matching [vendorId]/[productId]. Triggers the
  /// Android USB permission dialog on first use; the owner may need to tap it
  /// on the head unit. Throws [UsbSerialException] (device not present, port
  /// busy, or permission denied) with a message safe to show.
  static Future<UsbSerialLink> connect({
    int vendorId = kFtdiVendorId,
    int productId = kFtdiProductId,
  }) async {
    final hex = '${vendorId.toRadixString(16).padLeft(4, '0')}/'
        '${productId.toRadixString(16).padLeft(4, '0')}';
    final devices = await UsbSerial.listDevices();
    final match = devices
        .where((d) => d.vid == vendorId && d.pid == productId)
        .toList(growable: false);
    if (match.isEmpty) {
      throw UsbCableAbsentException(
          'FTDI controller cable (VID/PID $hex) not found; is it plugged '
          'into the head unit?');
    }
    final port = await match.first.create();
    if (port == null) {
      throw UsbSerialException('could not create USB port for $hex');
    }
    final opened = await port.open();
    if (!opened) {
      // open() returns false when the USB permission is denied or the port
      // is already claimed by another process.
      throw UsbSerialException(
          'USB permission denied or port busy for $hex (grant the USB '
          'dialog on the head unit, then retry)');
    }
    // 38400 8N1, DTR + RTS asserted — mirrors the Python bridge's open_serial.
    await port.setPortParameters(
        38400, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
    await port.setDTR(true);
    await port.setRTS(true);
    final stream = port.inputStream;
    if (stream == null) {
      await port.close();
      throw UsbSerialException('USB port for $hex has no input stream');
    }
    return UsbSerialLink.raw(
      inputStream: stream,
      writeBytes: (data) async => port.write(data),
      closePort: () async => port.close(),
    );
  }

  final Future<void> Function(Uint8List data) _writeBytes;
  final Future<void> Function() _closePort;
  final _rx = RxBuffer();
  late final StreamSubscription<Uint8List> _sub;
  bool _closed = false;

  bool get isClosed => _closed;

  @override
  Future<void> write(Uint8List data) async {
    // READ-ONLY GUARANTEE: reject anything that is not exactly one canonical,
    // whitelisted, read-only frame BEFORE a single byte goes to the cable.
    assertReadOnlyFrame(data);
    if (_closed) throw UsbSerialException('USB serial link closed');
    await _writeBytes(data);
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      _rx.read(timeout, maxBytes);

  @override
  Future<void> flush() async => _rx.clear();

  @override
  Future<void> close() async {
    _closed = true;
    await _sub.cancel();
    try {
      await _closePort();
    } on Object {
      // Already closed / unplugged.
    }
  }
}

/// The app's EXCAR `live` seam: hand this to `CartCore.create(serialConnector:
/// ...)` (via `makeBackend`). Opaque, like `tcpBridgeConnector`; it only ever
/// opens a [UsbSerialLink], which is read-only by construction.
const SerialConnector usbSerialConnector = SerialConnector(_openUsb);

Future<SerialLink> _openUsb() => UsbSerialLink.connect();
