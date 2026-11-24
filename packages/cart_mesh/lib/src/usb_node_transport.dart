import 'dart:async';
import 'dart:typed_data';

import 'package:bm2_client/bm2_client.dart';
import 'package:cart_core/cart_core.dart'
    show
        MeshConnector,
        OpenErrorReporter,
        RelayDiag,
        RelayStatus,
        UsbResettable;
import 'package:cart_usb/cart_usb.dart';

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
      {required this.id,
      required this.vid,
      required this.pid,
      this.product,
      this.interfaceClasses = const []});
  final int id;
  final int vid;
  final int pid;

  /// Null before the app has USB permission for it.
  final String? product;

  /// Each interface's class (known without permission).
  final List<int> interfaceClasses;

  /// The ESP32-S3 ROM loader (its USB-Serial-JTAG): same VID:PID as the
  /// box, plus a vendor-class (255) JTAG interface. Told by the interfaces
  /// too, since the product name is hidden until permission is granted
  /// (K706, 2026-11-23: the app opened a box in its loader and raised DTR,
  /// which holds the boot pin low, so every reset booted the loader again).
  bool get isRomLoader =>
      product == kRomLoaderProduct || interfaceClasses.contains(255);

  bool get isRelayBox =>
      vid == kRelayBoxVendorId && pid == kRelayBoxProductId && !isRomLoader;
}

/// An open serial port: the few calls the transport makes.
abstract interface class UsbBoxPort {
  Stream<Uint8List> get input;
  Future<void> setLineCoding(int baud);
  Future<void> setDtr(bool on);
  Future<void> setRts(bool on);
  Future<void> write(Uint8List data);
  Future<void> close();

  /// A USB port reset of the device, then the port is closed: the device
  /// re-enumerates in place and its firmware keeps running. True when the
  /// reset was done.
  Future<bool> reset();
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
/// The port (packages/cart_usb, the app's own `cartdash/usb` channel)
/// touches neither line on open or close: only the two steps above ever
/// change them, so nothing passes through DTR-low/RTS-high, the first step
/// of the dance **(verify on the QF001 with the relay box: zero resets over
/// 200 open/close cycles, P1b)**.
///
/// **Never hangs.** Every port call is bounded ([callTimeout],
/// [writeTimeout]; the native side also bounds each transfer in the kernel,
/// which felHR85 UsbSerial did not: a hung box froze the K706 on
/// 2026-10-28). A write that fails or gets no answer closes the port and
/// reports the link detached with [lastError] saying why; the session's
/// reconnect then reopens it (a hung box keeps failing its line setup, with
/// the session's backoff, until it is replugged or recovers). A close is
/// never awaited past [callTimeout].
///
/// **Always drain.** While the port is open a reader is always attached,
/// whether or not the session listens, because the box's USB console
/// blocks (and its watchdog then reboots it) when the host stops reading.
///
/// **A stuck USB console is reset, not just reopened.** BM2 on TinyUSB
/// takes a USB bus suspend (a gap in the host's frames of 3 ms or more,
/// as when the head unit sleeps or wakes) for an unplug: the box stays
/// enumerated with the same address and keeps its relays, but its console
/// takes no data and says nothing until a bus reset or a power cycle.
/// Closing and reopening the port does not bring it back (K706,
/// 2026-11-22: reproduced with a 0.3 s suspend; a USB port reset brought
/// it back with every relay held). So when the box stops taking data, its
/// line setup fails, or the session reports it unanswered
/// ([resetBeforeNextOpen]), the next open first resets the device's USB
/// port ([UsbBoxPort.reset]). Resets are at least [minResetGap] apart;
/// after [giveUpAfter] in a row with no answer, resets slow to one per
/// [retryResetEvery] and [lastError] says the head unit's USB is stuck
/// ([RelayStatus.headUnitUsbStuck]), until the box's first byte back.
/// Every step goes to [RelayDiag].
///
/// **Why "head unit" once USB resets fail.** The box stays enumerated,
/// takes its line setup and its writes, and sends nothing back: on the
/// K706 that has been the head unit's USB host every time it was tested,
/// not the box. 2026-11-23: the box sat silent through 110 USB resets and
/// two chip reboots; a head-unit restart alone brought it back in 4 s,
/// and a mark left in the box's RTC memory showed it never lost power
/// (it runs off the cart's 12 V). So the owner is told to restart the head
/// unit, and to turn the cart off and on only if that does not help (a box
/// that is itself hung needs its power cycled).
///
/// **No USB host.** The box shares the head unit's host port (through a
/// hub) with the EXCAR cable. When the port lists no devices at all, the
/// head unit has likely flipped it to device mode (the 2026-10-27 trap,
/// `persist.sys.qf.usb.debug`); [lastOpenError] says so instead of a
/// plain "not attached".
class UsbNodeTransport
    implements NodeTransport, OpenErrorReporter, UsbResettable {
  UsbNodeTransport(
      {UsbBoxHost? host,
      this.callTimeout = const Duration(seconds: 3),
      this.writeTimeout = const Duration(seconds: 3),
      this.minResetGap = const Duration(seconds: 30),
      this.retryResetEvery = const Duration(minutes: 5),
      this.giveUpAfter = 2,
      this.reenumerateWait = const Duration(milliseconds: 1500),
      DateTime Function()? clock})
      : _host = host ?? CartUsbBoxHost(),
        _now = clock ?? DateTime.now;

  final DateTime Function() _now;

  /// USB resets at least this far apart.
  final Duration minResetGap;

  /// Once [giveUpAfter] resets in a row went unanswered: one more this
  /// often (the box may come back on its own).
  final Duration retryResetEvery;

  /// Resets in a row with no byte from the box before [lastError] says the
  /// head unit's USB is stuck.
  final int giveUpAfter;

  /// After a reset, before the device is listed and opened again.
  final Duration reenumerateWait;

  String? _resetWhy;
  DateTime? _lastResetAt;
  int _unanswered = 0;

  @override
  int usbResets = 0;

  /// Why the next open resets the USB port first, or null.
  String? get pendingReset => _resetWhy;

  @override
  void resetBeforeNextOpen(String why) => _resetWhy ??= why;

  bool get _gaveUp => _unanswered >= giveUpAfter;

  bool _mayReset() {
    final last = _lastResetAt;
    if (last == null) return true;
    final since = _now().difference(last);
    return since >= (_gaveUp ? retryResetEvery : minResetGap);
  }

  String get _hostStuck => '${RelayStatus.headUnitUsbStuck}: the relay box '
      'is connected '
      'but nothing comes back, even after $usbResets USB '
      'reset${usbResets == 1 ? '' : 's'}. Restart the head unit (the relays '
      'hold meanwhile); if that does not help, turn the cart off and on';

  final UsbBoxHost _host;

  /// Line setup and close: no answer in this = the box is hung.
  final Duration callTimeout;

  /// One write of up to [TransportCaps.maxWrite] bytes.
  final Duration writeTimeout;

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
  Future<void>? _opening;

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

  /// One open at a time, and one claim: a second caller waits for the
  /// first.
  @override
  Future<void> open() {
    _watch();
    if (_port != null) return Future.value();
    return _opening ??= _open().whenComplete(() => _opening = null);
  }

  Future<void> _open({bool mayReset = true}) async {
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
    final why = _resetWhy;
    if (mayReset && why != null && _mayReset()) {
      _resetWhy = null;
      usbResets++;
      _unanswered++;
      _lastResetAt = _now();
      bool ok;
      try {
        ok = await port.reset().timeout(callTimeout * 7);
      } on Object {
        ok = false;
      }
      RelayDiag.log('USB reset #$usbResets ${ok ? 'done' : 'FAILED'} '
          '(in a row: $_unanswered): $why');
      _set(TransportLink.attached);
      // The device re-enumerates in place: list and open it afresh.
      await Future<void>.delayed(reenumerateWait);
      return _open(mayReset: false);
    }
    _device = device;
    _port = port;
    // Drain from the first byte: attached before any line changes.
    _reader = port.input.listen(
      (data) {
        if (_unanswered > 0) {
          RelayDiag.log('box answering again after $_unanswered USB '
              'reset${_unanswered == 1 ? '' : 's'}');
          _unanswered = 0;
          lastError = null;
        }
        if (!_bytes.isClosed) _bytes.add(data);
      },
      onError: (Object _) => _gone('USB read failed'),
      onDone: () => _gone('USB port closed'),
    );
    try {
      await port.setLineCoding(kConsoleBaud).timeout(callTimeout);
      await port.setRts(false).timeout(callTimeout);
      await port.setDtr(true).timeout(callTimeout);
    } on Object catch (e) {
      await _drop();
      _set(TransportLink.error);
      final why = e is TimeoutException
          ? 'Relay box not answering on USB'
          : 'USB line setup failed: $e';
      RelayDiag.log('open failed: $why');
      // A box whose console is stuck refuses its line setup: reset next.
      resetBeforeNextOpen(why);
      throw OpenFailed(lastError = _gaveUp ? _hostStuck : why);
    }
    // The port opens fine while the head unit's USB is stuck (only nothing
    // comes back): keep saying so until the box's first byte.
    lastError = _gaveUp ? _hostStuck : null;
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
        await port
            .write(Uint8List.sublistView(data, off, end))
            .timeout(writeTimeout);
      } on Object catch (e) {
        if (!identical(_port, port)) throw const PortGone();
        // A box that stops taking data is hung, not slow: drop the port
        // and let the session reconnect.
        final why = e is TimeoutException || e is UsbTimeout
            ? 'Relay box stopped taking data on USB'
            : 'USB write failed: $e';
        RelayDiag.log('write failed: $why');
        resetBeforeNextOpen(why);
        lastError = _gaveUp ? _hostStuck : why;
        _gone(why);
        throw PortGone(why);
      }
    }
  }

  /// Closes the port (releasing it drops the box's DTR, so the box drops
  /// its console output instead of blocking). Call before the head unit
  /// sleeps.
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
      await port?.close().timeout(callTimeout);
    } on Object {
      // Already gone, or hung: the port closes on its own threads.
    }
  }

  Future<void> dispose() async {
    await _drop();
    await _attach?.cancel();
    unawaited(_bytes.close());
    unawaited(_link.close());
  }
}

/// [UsbBoxHost] over the app's `cartdash/usb` channel.
class CartUsbBoxHost implements UsbBoxHost {
  CartUsbBoxHost([CartUsb? usb]) : _usb = usb ?? CartUsb.instance;
  final CartUsb _usb;

  @override
  Future<List<UsbBoxDevice>> devices() async => [
        for (final d in await _usb.devices())
          UsbBoxDevice(
              id: d.id,
              vid: d.vid,
              pid: d.pid,
              product: d.product,
              interfaceClasses: d.interfaceClasses),
      ];

  @override
  Stream<(int, bool)> get attachments => _usb.attachments;

  @override
  Future<UsbBoxPort?> open(UsbBoxDevice device) async {
    final port = await _usb.open(device.id, UsbPortKind.cdc);
    return port == null ? null : _CartPort(port);
  }
}

class _CartPort implements UsbBoxPort {
  _CartPort(this._port);
  final CartUsbPort _port;

  @override
  Stream<Uint8List> get input => _port.input;

  @override
  Future<void> setLineCoding(int baud) => _port.setLineCoding(baud);
  @override
  Future<void> setDtr(bool on) => _port.setLines(dtr: on);
  @override
  Future<void> setRts(bool on) => _port.setLines(rts: on);
  @override
  Future<void> write(Uint8List data) => _port.write(data);
  @override
  Future<void> close() => _port.close();
  @override
  Future<bool> reset() => _port.reset();
}

/// The app's relay `live` seam: hand this to `CartCore.create(meshConnector:
/// ...)` (via `makeBackend`). Opaque, like `usbSerialConnector`.
const MeshConnector usbMeshConnector = MeshConnector(_openUsb);

NodeTransport _openUsb() => UsbNodeTransport();
