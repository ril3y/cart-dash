import 'dart:async';
import 'dart:typed_data';

import 'package:bm2_client/bm2_client.dart';
import 'package:cart_core/cart_core.dart' show MeshConnector, OpenErrorReporter;
import 'package:usb_serial/usb_serial.dart';

/// The relay box on USB: ESP32-S3 native USB (TinyUSB CDC), 0x303A:0x1001
/// (bench 2026-10-27: product "Heltec WiFi LoRa 32 (V3)", serial = Wi-Fi
/// MAC hex). The VID:PID is shared with other S3 boards, so the box is
/// identified by its BM2 `identity`, never by USB descriptors.
const int kRelayBoxVendorId = 0x303A;
const int kRelayBoxProductId = 0x1001;

/// The ROM download mode enumerates as this instead; Cart Dash never opens
/// it (a box in the ROM loader is being flashed).
const String kRomLoaderProduct = 'USB JTAG/serial debug unit';

/// The console's line coding. Anything but 1200: a 1200-baud line coding
/// reboots the box into the ROM loader (arduino-esp32 `USBCDC.cpp`).
const int kConsoleBaud = 115200;

/// One USB device as the transport sees it.
class UsbBoxDevice {
  const UsbBoxDevice(
      {required this.id, required this.vid, required this.pid, this.product});
  final int id;
  final int vid;
  final int pid;
  final String? product;

  bool get isRelayBox =>
      vid == kRelayBoxVendorId &&
      pid == kRelayBoxProductId &&
      product != kRomLoaderProduct;
}

/// An open serial port: the few calls the transport makes.
abstract interface class UsbBoxPort {
  Stream<Uint8List> get input;
  Future<void> setLineCoding(int baud);
  Future<void> setDtr(bool on);
  Future<void> setRts(bool on);
  Future<void> write(Uint8List data);
  Future<void> close();
}

/// The Android USB host API, behind a seam so the transport is testable
/// without the plugin.
abstract interface class UsbBoxHost {
  Future<List<UsbBoxDevice>> devices();

  /// Attach (true) and detach (false) of any USB device, by device id.
  Stream<(int, bool)> get attachments;

  /// Opens [device]; null when Android refuses (permission denied, or
  /// another app has the port).
  Future<UsbBoxPort?> open(UsbBoxDevice device);
}

/// The relay box's USB serial transport for the BM2 console session
/// (docs/specs/relay-box-and-mesh-integration.md §4.2).
///
/// **Line discipline `dtrHighRtsLow`.** Once, right after the port opens:
/// RTS low, then DTR high. The lines are never touched again, RTS is never
/// raised, and the line coding is never 1200 baud. arduino-esp32 keeps its
/// USB reset hooks live on BM2's relay env, so a 1200-baud line coding or
/// the DTR/RTS "reset dance" (DTR low with RTS high first) would reboot
/// the box into the ROM loader and drop every relay. Without DTR high the
/// box prints nothing.
///
/// The plugin (felHR85 UsbSerial 6.1.0 behind `usb_serial` 0.5.2) asserts
/// DTR and RTS together when it opens a CDC port and drops both on close;
/// neither step passes through DTR-low/RTS-high, the first step of the
/// dance, so neither can reset the box **(verify on the QF001 with the
/// relay box: zero resets over 200 open/close cycles, P1b)**.
///
/// **Always drain.** While the port is open a reader is always attached,
/// whether or not the session listens, because the box's USB console
/// blocks (and its watchdog then reboots it) when the host stops reading.
///
/// **No USB host.** The box shares the head unit's host port (through a
/// hub) with the EXCAR cable. When the port lists no devices at all, the
/// head unit has likely flipped it to device mode (the 2026-10-27 trap,
/// `persist.sys.qf.usb.debug`); [lastOpenError] says so instead of a
/// plain "not attached".
class UsbNodeTransport implements NodeTransport, OpenErrorReporter {
  UsbNodeTransport({UsbBoxHost? host}) : _host = host ?? PluginUsbBoxHost();

  final UsbBoxHost _host;

  @override
  final TransportCaps caps = const TransportCaps(
      resetsOnOpen: false, name: 'Relay box (USB)', maxWrite: 512);

  final _bytes = StreamController<Uint8List>.broadcast();
  final _link = StreamController<TransportLink>.broadcast();
  TransportLink _state = TransportLink.detached;
  UsbBoxPort? _port;
  UsbBoxDevice? _device;
  StreamSubscription<Uint8List>? _reader;
  StreamSubscription<(int, bool)>? _attach;

  /// The last open failure, in words for Settings ("Another app has the
  /// relay box").
  String? lastError;

  @override
  String? get lastOpenError => lastError;

  /// Shown when the USB host port lists nothing at all.
  static const String noUsbHost = "No USB host: the head unit's USB port "
      'lists no devices (is it in device mode?)';

  @override
  Stream<Uint8List> get bytes => _bytes.stream;

  @override
  Stream<TransportLink> get link => _link.stream;

  TransportLink get state => _state;

  void _set(TransportLink s) {
    _state = s;
    if (!_link.isClosed) _link.add(s);
  }

  void _watch() {
    _attach ??= _host.attachments.listen((e) {
      final (id, attached) = e;
      if (!attached && id == _device?.id) {
        _gone('relay box detached');
      } else if (attached && _state == TransportLink.detached) {
        _set(TransportLink.attached);
      }
    });
  }

  @override
  Future<void> open() async {
    _watch();
    if (_port != null) return;
    final all = await _host.devices();
    final boxes = all.where((d) => d.isRelayBox).toList();
    if (boxes.isEmpty) {
      _set(TransportLink.detached);
      throw OpenFailed(
          lastError = all.isEmpty ? noUsbHost : 'Relay box not attached');
    }
    final device = boxes.first;
    _set(TransportLink.opening);
    final port = await _host.open(device);
    if (port == null) {
      _set(TransportLink.error);
      // The BM2 phone app filters the same VID:PID; whichever app opens
      // first owns the port.
      throw OpenFailed(lastError = 'Another app has the relay box, or USB '
          'permission was denied');
    }
    _device = device;
    _port = port;
    // Drain from the first byte: attached before any line changes.
    _reader = port.input.listen(
      (data) {
        if (!_bytes.isClosed) _bytes.add(data);
      },
      onError: (Object _) => _gone('USB read failed'),
      onDone: () => _gone('USB port closed'),
    );
    try {
      await port.setLineCoding(kConsoleBaud);
      await port.setRts(false);
      await port.setDtr(true);
    } on Object catch (e) {
      await _drop();
      _set(TransportLink.error);
      throw OpenFailed(lastError = 'USB line setup failed: $e');
    }
    lastError = null;
    _set(TransportLink.open);
  }

  @override
  Future<void> write(Uint8List data) async {
    final port = _port;
    if (port == null || _state != TransportLink.open) throw const PortGone();
    for (var off = 0; off < data.length; off += caps.maxWrite) {
      final end =
          off + caps.maxWrite < data.length ? off + caps.maxWrite : data.length;
      try {
        await port.write(Uint8List.sublistView(data, off, end));
      } on Object catch (e) {
        if (_port == null) throw const PortGone();
        throw WriteFailed('USB write failed: $e');
      }
    }
  }

  /// Closes the port (the plugin drops DTR, so the box drops its console
  /// output instead of blocking). Call before the head unit sleeps.
  @override
  Future<void> close() async {
    await _drop();
    if (_state == TransportLink.open || _state == TransportLink.opening) {
      _set(TransportLink.attached);
    }
  }

  void _gone(String why) {
    if (_port == null && _state == TransportLink.detached) return;
    unawaited(_drop());
    _set(TransportLink.detached);
    if (!_bytes.isClosed) _bytes.addError(PortGone(why));
  }

  Future<void> _drop() async {
    final port = _port;
    _port = null;
    _device = null;
    // Not awaited: a plugin event stream may never answer a cancel.
    unawaited(_reader?.cancel());
    _reader = null;
    try {
      await port?.close();
    } on Object {
      // Already gone.
    }
  }

  Future<void> dispose() async {
    await _drop();
    await _attach?.cancel();
    unawaited(_bytes.close());
    unawaited(_link.close());
  }
}

/// [UsbBoxHost] over the `usb_serial` plugin.
class PluginUsbBoxHost implements UsbBoxHost {
  @override
  Future<List<UsbBoxDevice>> devices() async => [
        for (final d in await UsbSerial.listDevices())
          if (d.deviceId != null && d.vid != null && d.pid != null)
            UsbBoxDevice(
                id: d.deviceId!,
                vid: d.vid!,
                pid: d.pid!,
                product: d.productName),
      ];

  @override
  Stream<(int, bool)> get attachments =>
      (UsbSerial.usbEventStream ?? const Stream<UsbEvent>.empty())
          .where((e) => e.device?.deviceId != null)
          .map((e) => (
                e.device!.deviceId!,
                e.event == UsbEvent.ACTION_USB_ATTACHED,
              ));

  @override
  Future<UsbBoxPort?> open(UsbBoxDevice device) async {
    final port = await UsbSerial.createFromDeviceId(device.id, UsbSerial.CDC);
    if (port == null || !await port.open()) return null;
    final input = port.inputStream;
    if (input == null) {
      await port.close();
      return null;
    }
    return _PluginPort(port, input);
  }
}

class _PluginPort implements UsbBoxPort {
  _PluginPort(this._port, this.input);
  final UsbPort _port;
  @override
  final Stream<Uint8List> input;

  @override
  Future<void> setLineCoding(int baud) {
    if (baud == 1200) {
      throw ArgumentError('1200 baud reboots the relay box into its loader');
    }
    return _port.setPortParameters(
        baud, UsbPort.DATABITS_8, UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
  }

  @override
  Future<void> setDtr(bool on) => _port.setDTR(on);
  @override
  Future<void> setRts(bool on) => _port.setRTS(on);
  @override
  Future<void> write(Uint8List data) => _port.write(data);
  @override
  Future<void> close() async {
    await _port.close();
  }
}

/// The app's relay `live` seam: hand this to `CartCore.create(meshConnector:
/// ...)` (via `makeBackend`). Opaque, like `usbSerialConnector`.
const MeshConnector usbMeshConnector = MeshConnector(_openUsb);

NodeTransport _openUsb() => UsbNodeTransport();
