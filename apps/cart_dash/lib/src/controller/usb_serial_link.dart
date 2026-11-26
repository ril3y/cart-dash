import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/serial_link.dart'
    show
        ExcarWriteUnavailable,
        RxBuffer,
        SerialConnector,
        SerialLink,
        SerialLinkAbsentException,
        TuningWriteFrame,
        TuningWriteLink,
        assertReadOnlyFrame,
        assertTuningWriteFrame;
import 'package:cart_usb/cart_usb.dart';

import 'controller_writes.dart';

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
/// (packages/cart_usb, the app's own `cartdash/usb` channel, drives the FTDI
/// FT232 chip; there is no kernel `ftdi_sio` on this head unit, so there is
/// no `/dev/ttyUSB*`).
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
///
/// **Never hangs.** A write is bounded by [writeTimeout] (and each transfer
/// in the kernel by cart_usb). A write that fails or gets no answer closes
/// the link and throws; cart_core then reports `ctrl.link` lost and
/// reconnects. [close] returns within [closeTimeout] whatever the cable
/// does.
class UsbSerialLink implements SerialLink, TuningWriteLink {
  /// Wires RX buffering onto [inputStream]; [_writeBytes] and [_closePort]
  /// are the port's raw write/close. Used by [connect] with a real
  /// [UsbPort], and directly by tests with a fake stream/sink (no hardware,
  /// no plugin call).
  UsbSerialLink.raw({
    required Stream<Uint8List> inputStream,
    required Future<void> Function(Uint8List data) writeBytes,
    required Future<void> Function() closePort,
    this.writeTimeout = const Duration(seconds: 3),
    this.closeTimeout = const Duration(seconds: 3),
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
    CartUsb? usb,
  }) async {
    final host = usb ?? CartUsb.instance;
    final hex = '${vendorId.toRadixString(16).padLeft(4, '0')}/'
        '${productId.toRadixString(16).padLeft(4, '0')}';
    final devices = await host.devices();
    final match = devices
        .where((d) => d.vid == vendorId && d.pid == productId)
        .toList(growable: false);
    if (match.isEmpty) {
      throw UsbCableAbsentException(
          'FTDI controller cable (VID/PID $hex) not found; is it plugged '
          'into the head unit?');
    }
    final port = await host.open(match.first.id, UsbPortKind.ftdi);
    if (port == null) {
      // Null when the USB permission is denied or the port is already
      // claimed by another process.
      throw UsbSerialException(
          'USB permission denied or port busy for $hex (grant the USB '
          'dialog on the head unit, then retry)');
    }
    try {
      // 38400 8N1, DTR + RTS asserted — mirrors the Python bridge's
      // open_serial.
      await port.setLineCoding(38400);
      await port.setLines(dtr: true, rts: true);
    } on Object catch (e) {
      await port.close();
      throw UsbSerialException('USB line setup failed for $hex: $e');
    }
    return UsbSerialLink.raw(
      inputStream: port.input,
      writeBytes: port.write,
      closePort: port.close,
    );
  }

  /// One write: no answer in this = the cable (or controller) is hung.
  final Duration writeTimeout;

  /// [close] never waits longer than this.
  final Duration closeTimeout;

  final Future<void> Function(Uint8List data) _writeBytes;
  final Future<void> Function() _closePort;
  final _rx = RxBuffer();
  late final StreamSubscription<Uint8List> _sub;
  bool _closed = false;
  bool _closing = false;

  bool get isClosed => _closed;

  @override
  Future<void> write(Uint8List data) async {
    // READ-ONLY GUARANTEE: reject anything that is not exactly one canonical,
    // whitelisted, read-only frame BEFORE a single byte goes to the cable.
    assertReadOnlyFrame(data);
    if (_closed) throw UsbSerialException('USB serial link closed');
    try {
      await _writeBytes(data).timeout(writeTimeout);
    } on Object catch (e) {
      // Failed or hung: this link is done; cart_core reconnects.
      unawaited(close());
      throw UsbSerialException(e is TimeoutException || e is UsbTimeout
          ? 'controller cable stopped taking data'
          : 'USB write failed: $e');
    }
  }

  /// The one narrow write (drive modes). Only in a build made with
  /// [kControllerWrites]; otherwise refused before anything is sent. Even
  /// then the frame must be exactly what the tuning encoder makes for one
  /// of its four targets ([assertTuningWriteFrame]).
  @override
  Future<void> writeTuning(TuningWriteFrame f) async {
    if (!kControllerWrites) {
      throw ExcarWriteUnavailable('this build is read-only');
    }
    assertTuningWriteFrame(f.bytes);
    if (_closed) throw UsbSerialException('USB serial link closed');
    try {
      await _writeBytes(f.bytes).timeout(writeTimeout);
    } on Object catch (e) {
      unawaited(close());
      throw UsbSerialException(e is TimeoutException || e is UsbTimeout
          ? 'controller cable stopped taking data'
          : 'USB write failed: $e');
    }
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      _rx.read(timeout, maxBytes);

  @override
  Future<void> flush() async => _rx.clear();

  @override
  Future<void> close() async {
    if (_closing) return;
    _closed = _closing = true;
    // Not awaited: a port's event stream may never answer a cancel.
    unawaited(_sub.cancel());
    try {
      await _closePort().timeout(closeTimeout);
    } on Object {
      // Already closed / unplugged, or hung: it closes on its own threads.
    }
  }
}

/// The app's EXCAR `live` seam: hand this to `CartCore.create(serialConnector:
/// ...)` (via `makeBackend`). Opaque, like `tcpBridgeConnector`; it only ever
/// opens a [UsbSerialLink], which is read-only by construction.
const SerialConnector usbSerialConnector = SerialConnector(_openUsb);

Future<SerialLink> _openUsb() => UsbSerialLink.connect();
