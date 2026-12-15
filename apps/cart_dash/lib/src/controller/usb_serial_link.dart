import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/serial_link.dart'
    show
        ExcarWriteUnavailable,
        RxBuffer,
        SerialConnector,
        SerialLink,
        SerialLinkAbsentException,
        SerialLinkSetupFailed,
        TuningWriteFrame,
        TuningWriteLink,
        assertReadOnlyFrame,
        assertTuningWriteFrame;
import 'package:cart_setup/cart_setup.dart'
    show AutoCable, CableChoice, UsbCable;
import 'package:cart_usb/cart_usb.dart';

import 'controller_cables.dart';
import 'controller_writes.dart';

export 'controller_cables.dart' show kFtdiVendorId, kFtdiProductId;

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
/// [write] can send are single, canonical, whitelisted read-only FreeMASTER
/// frames. No other bytes, no BREAK — like `TcpSerialLink`, this is
/// enforced in code, not by convention. The one other path, [writeTuning],
/// exists only in a build made with `CARTDASH_CONTROLLER_WRITES` and sends
/// only frames [assertTuningWriteFrame] accepts (docs/safety.md).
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
    bool pinnedCable = false,
    this.writeTimeout = const Duration(seconds: 3),
    this.closeTimeout = const Duration(seconds: 3),
  })  : _pinnedCable = pinnedCable,
        _writeBytes = writeBytes,
        _closePort = closePort {
    _sub = inputStream.listen(
      _rx.add,
      onError: (_) => _closed = true,
      onDone: () => _closed = true,
    );
  }

  /// Opens one supported controller cable. A pin includes its product name
  /// when supplied. An ambiguous match stays disconnected.
  static Future<UsbSerialLink> connect({
    CableChoice? match,
    void Function(String?)? onSelectionIssue,
    int? vendorId,
    int? productId,
    CartUsb? usb,
  }) async {
    if (match != null && (vendorId != null || productId != null)) {
      throw ArgumentError('choose a cable match or a VID/PID');
    }
    final choice = match ??
        (vendorId == null && productId == null
            ? const AutoCable()
            : UsbCable(
                vid: vendorId ?? kFtdiVendorId,
                pid: productId ?? kFtdiProductId));
    final host = usb ?? CartUsb.instance;
    final selected = selectControllerCable(await host.devices(), choice);
    final device = selected.device;
    onSelectionIssue?.call(device == null ? selected.message : null);
    if (device == null) {
      throw UsbCableAbsentException(selected.message);
    }
    final hex = '${device.vid.toRadixString(16).padLeft(4, '0')}/'
        '${device.pid.toRadixString(16).padLeft(4, '0')}';
    _opened.add((host, device.id));
    final port = await host.open(device.id, UsbPortKind.ftdi);
    if (port == null) {
      // Null when the USB permission is denied or the port is already
      // claimed by another process.
      throw UsbSerialException(
          'USB permission denied or port busy for $hex (grant the USB '
          'dialog on the head unit, then retry)');
    }
    final link = UsbSerialLink.raw(
      inputStream: port.input,
      pinnedCable: choice is UsbCable,
      writeBytes: port.write,
      closePort: port.close,
    );
    try {
      // 38400 8N1, DTR + RTS asserted — mirrors the Python bridge's
      // open_serial.
      await port.setLineCoding(38400);
      await port.setLines(dtr: true, rts: true);
    } on Object catch (e) {
      final failed = UsbSerialException('USB line setup failed for $hex: $e');
      try {
        await link.close();
      } on Object {
        // Not released: hand it over so the core closes it again before
        // any other open (review 2026-12-14).
        throw SerialLinkSetupFailed(link, failed);
      }
      throw failed;
    }
    return link;
  }

  /// One write: no answer in this = the cable (or controller) is hung.
  final Duration writeTimeout;

  final bool _pinnedCable;

  /// [close] never waits longer than this.
  final Duration closeTimeout;

  final Future<void> Function(Uint8List data) _writeBytes;
  final Future<void> Function() _closePort;
  final _rx = RxBuffer();
  late final StreamSubscription<Uint8List> _sub;
  bool _closed = false;
  bool _cancelled = false;

  /// The port's close in flight (shared by concurrent calls); cleared when
  /// it fails, so the next close asks again.
  Future<void>? _closingPort;

  /// The port answered its close: released. (Natively the release runs on
  /// the channel's one worker thread, ahead of any later open.)
  bool _released = false;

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
      // The owner closes it again (and keeps it until that succeeds).
      unawaited(close().then((_) {}, onError: (Object _) {}));
      throw UsbSerialException(e is TimeoutException || e is UsbTimeout
          ? 'controller cable stopped taking data'
          : 'USB write failed: $e');
    }
  }

  /// The one narrow write (drive modes). Only in a build made with
  /// [kControllerWrites]; otherwise refused before anything is sent. Even
  /// then the frame must be exactly what the tuning encoder makes for one
  /// of its targets in `kTuningTargets` ([assertTuningWriteFrame]).
  @override
  Future<void> writeTuning(TuningWriteFrame f) async {
    if (_pinnedCable) {
      throw ExcarWriteUnavailable('a pinned controller cable is read-only');
    }
    if (!kControllerWrites) {
      throw ExcarWriteUnavailable('this build is read-only');
    }
    assertTuningWriteFrame(f.bytes);
    if (_closed) throw UsbSerialException('USB serial link closed');
    try {
      await _writeBytes(f.bytes).timeout(writeTimeout);
    } on Object catch (e) {
      // The owner closes it again (and keeps it until that succeeds).
      unawaited(close().then((_) {}, onError: (Object _) {}));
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
    if (_released) return;
    _closed = true;
    if (!_cancelled) {
      _cancelled = true;
      // Not awaited: a port's event stream may never answer a cancel.
      unawaited(_sub.cancel());
    }
    final pending = _closingPort ??= _closePort().timeout(closeTimeout);
    try {
      await pending;
      _released = true;
    } on Object catch (e) {
      // Not known to be released (the channel failed, or no answer in
      // time): say so, so the owner keeps it and asks again.
      if (identical(_closingPort, pending)) _closingPort = null;
      throw UsbSerialException('USB port close failed: $e');
    }
  }
}

/// The app's EXCAR `live` seam: hand this to `CartCore.create(serialConnector:
/// ...)` (via `makeBackend`). Opaque, like `tcpBridgeConnector`; it only ever
/// opens a [UsbSerialLink], which is read-only by construction in the
/// default build (see [UsbSerialLink.writeTuning] for the writes build).
///
/// Its release check runs at the end of a core stop: every cable device
/// [UsbSerialLink.connect] tried to open must be free (no open still
/// unanswered, no port unreleased), or the stop fails and is retried.
const SerialConnector usbSerialConnector =
    SerialConnector(_openUsb, release: releaseUsbSerial);

/// Creates the live link for the installed controller's cable selection.
SerialConnector usbSerialConnectorFor(CableChoice match,
        {CartUsb? usb, void Function(String?)? onSelectionIssue}) =>
    SerialConnector(
        () => UsbSerialLink.connect(
            match: match, usb: usb, onSelectionIssue: onSelectionIssue),
        release: releaseUsbSerial);

/// The (host, device) pairs [UsbSerialLink.connect] has tried to open.
final Set<(CartUsb, int)> _opened = {};

/// Settles every cable device [UsbSerialLink.connect] tried to open; throws
/// (and keeps the rest for the next call) while any may still be held.
Future<void> releaseUsbSerial() async {
  for (final d in [..._opened]) {
    await d.$1.settle(d.$2);
    _opened.remove(d);
  }
}

Future<SerialLink> _openUsb() => UsbSerialLink.connect();
