import 'dart:async';

import 'package:flutter/services.dart';

/// Which driver the native side runs for a port.
enum UsbPortKind {
  /// USB CDC-ACM (the relay box: ESP32-S3 TinyUSB).
  cdc,

  /// FTDI FT232 (the controller cable).
  ftdi,
}

/// One attached USB device.
class UsbDeviceInfo {
  const UsbDeviceInfo(
      {required this.id,
      required this.vid,
      required this.pid,
      this.product,
      this.interfaceClasses = const []});
  final int id;
  final int vid;
  final int pid;

  /// Null until the app has USB permission for the device (Android hides
  /// the strings before then); [interfaceClasses] are always known.
  final String? product;

  /// Each interface's class, in order (2 CDC control, 10 CDC data, 255
  /// vendor).
  final List<int> interfaceClasses;

  @override
  String toString() => 'UsbDeviceInfo($id, '
      '${vid.toRadixString(16).padLeft(4, '0')}:'
      '${pid.toRadixString(16).padLeft(4, '0')}, $product)';
}

/// A USB call that got no answer in time. The port is closed by then.
class UsbTimeout implements Exception {
  const UsbTimeout(this.what, this.after);
  final String what;
  final Duration after;
  @override
  String toString() => 'UsbTimeout: $what (no answer in ${after.inSeconds} s)';
}

/// A USB call the native side reported as failed (`timeout` when the kernel
/// gave up on the transfer, `io` otherwise).
class UsbIoError implements Exception {
  const UsbIoError(this.code, this.message);
  final String code;
  final String? message;
  @override
  String toString() => 'UsbIoError($code): $message';
}

/// The bounds, shared by both sides (the native ones go with each call).
class UsbTimeouts {
  const UsbTimeouts({
    this.control = const Duration(milliseconds: 500),
    this.write = const Duration(milliseconds: 1000),
    this.slack = const Duration(milliseconds: 1500),
    this.close = const Duration(seconds: 2),
    this.open = const Duration(seconds: 60),
  });

  /// Each control transfer (line coding, DTR/RTS), in the kernel.
  final Duration control;

  /// Each bulk OUT transfer, in the kernel.
  final Duration write;

  /// How much longer this side waits for the reply than the kernel bound.
  final Duration slack;

  /// Close: never awaited longer than this.
  final Duration close;

  /// Open, including the owner tapping the USB permission dialog.
  final Duration open;
}

/// The head unit's USB host, over `cartdash/usb`.
class CartUsb {
  CartUsb(
      {MethodChannel channel = const MethodChannel('cartdash/usb'),
      EventChannel events = const EventChannel('cartdash/usb/events'),
      this.timeouts = const UsbTimeouts()})
      : _ch = channel,
        _events = events;

  /// The app's one host (one event subscription for every port).
  static final CartUsb instance = CartUsb();

  final MethodChannel _ch;
  final EventChannel _events;
  final UsbTimeouts timeouts;

  final _attach = StreamController<(int, bool)>.broadcast();
  final Map<int, CartUsbPort> _ports = {};
  StreamSubscription<dynamic>? _sub;

  void _listen() {
    _sub ??=
        _events.receiveBroadcastStream().listen(onEvent, onError: (Object _) {
      // The channel itself failed: nothing to route.
    });
  }

  /// Stops listening (tests; the app's [instance] lives as long as the
  /// app).
  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }

  /// Routes one native event (public for tests).
  void onEvent(dynamic e) {
    if (e is! Map) return;
    switch (e['t']) {
      case 'data':
        final b = e['b'];
        if (b is Uint8List) _ports[e['h']]?._data(b);
      case 'closed':
        _ports.remove(e['h'])?._ended(e['why'] as String? ?? 'closed');
      case 'attach':
        if (e['id'] case final int id) _attach.add((id, true));
      case 'detach':
        if (e['id'] case final int id) _attach.add((id, false));
    }
  }

  /// Attach (true) and detach (false) of any USB device, by device id.
  Stream<(int, bool)> get attachments {
    _listen();
    return _attach.stream;
  }

  Future<List<UsbDeviceInfo>> devices() async {
    final list = await _ch
        .invokeListMethod<Object?>('devices')
        .timeout(timeouts.close, onTimeout: () => const []);
    return [
      for (final d in list ?? const [])
        if (d
            case {
              'id': final int id,
              'vid': final int vid,
              'pid': final int pid
            })
          UsbDeviceInfo(
              id: id,
              vid: vid,
              pid: pid,
              product: d['product'] as String?,
              interfaceClasses: [
                for (final c in (d['classes'] as List?) ?? const [])
                  if (c is int) c,
              ]),
    ];
  }

  /// Opens and claims device [id] (asking for the USB permission first if
  /// needed). Null when refused: permission denied, another app has it, no
  /// such device, or no answer within [UsbTimeouts.open].
  Future<CartUsbPort?> open(int id, UsbPortKind kind) async {
    _listen();
    final int? h;
    try {
      h = await _ch.invokeMethod<int>('open', {
        'id': id,
        'kind': kind.name,
        'controlMs': timeouts.control.inMilliseconds,
      }).timeout(timeouts.open);
    } on TimeoutException {
      return null;
    } on PlatformException {
      return null;
    }
    if (h == null) return null;
    return _ports[h] = CartUsbPort._(this, h);
  }

  Future<T?> _call<T>(String method, Map<String, Object?> args, Duration limit,
      CartUsbPort port) async {
    try {
      return await _ch.invokeMethod<T>(method, args).timeout(limit);
    } on TimeoutException {
      _abandon(port, '$method timed out');
      throw UsbTimeout(method, limit);
    } on PlatformException catch (e) {
      _abandon(port, '$method failed: ${e.message ?? e.code}');
      throw UsbIoError(e.code, e.message);
    }
  }

  /// A port whose call failed or never answered: closed, never reused.
  void _abandon(CartUsbPort port, String why) {
    if (_ports.remove(port.handle) == null) return;
    port._ended(why);
    unawaited(_ch
        .invokeMethod<void>('close', {'h': port.handle})
        .timeout(timeouts.close)
        .catchError((Object _) {}));
  }
}

/// One open port. Any failed or unanswered call closes it: its [input]
/// ends and every later call throws.
class CartUsbPort {
  CartUsbPort._(this._usb, this.handle);

  final CartUsb _usb;
  final int handle;
  final _in = StreamController<Uint8List>.broadcast();
  String? _endedWhy;

  /// The bytes read, as they come; done when the port closes for any
  /// reason (detach, a failed call, [close]).
  Stream<Uint8List> get input => _in.stream;

  /// Why the port ended, or null while it is open.
  String? get endedWhy => _endedWhy;
  bool get isOpen => _endedWhy == null;

  void _data(Uint8List b) {
    if (!_in.isClosed) _in.add(b);
  }

  void _ended(String why) {
    _endedWhy ??= why;
    if (!_in.isClosed) unawaited(_in.close());
  }

  void _check(String what) {
    if (_endedWhy != null) throw UsbIoError('closed', '$what: $_endedWhy');
  }

  Duration get _controlLimit => _usb.timeouts.control + _usb.timeouts.slack;

  /// The line coding (8N1 at [baud]). CDC refuses 1200 (it reboots an
  /// ESP32-S3 into its ROM loader), on both sides.
  Future<void> setLineCoding(int baud) async {
    _check('lineCoding');
    if (baud == 1200) {
      throw ArgumentError('1200 baud reboots the relay box into its loader');
    }
    await _usb._call<void>(
        'lineCoding', {'h': handle, 'baud': baud}, _controlLimit, this);
  }

  /// DTR and/or RTS (the other line keeps its last state).
  Future<void> setLines({bool? dtr, bool? rts}) async {
    _check('lines');
    await _usb._call<void>(
        'lines', {'h': handle, 'dtr': dtr, 'rts': rts}, _controlLimit, this);
  }

  /// Writes all of [data]; throws [UsbTimeout] or [UsbIoError] (and the
  /// port is closed) when the device does not take it in time.
  Future<void> write(Uint8List data) async {
    _check('write');
    final t = _usb.timeouts;
    // The native side bounds each transfer; the reply may need one per
    // 512 bytes.
    final transfers = (data.length / 512).ceil().clamp(1, 1 << 20);
    await _usb._call<void>(
        'write',
        {'h': handle, 'data': data, 'timeoutMs': t.write.inMilliseconds},
        t.write * transfers + t.slack,
        this);
  }

  /// A USB port reset of the device (`USBDEVFS_RESET`), then the port is
  /// closed: the device re-enumerates in place, its firmware keeps
  /// running, and the owner opens it again. True when the reset was done.
  /// Returns within [resetLimit] whatever the device does.
  Future<bool> reset() async {
    if (_usb._ports.remove(handle) == null || _endedWhy != null) return false;
    _ended('usb reset');
    try {
      final rc = await _usb._ch
          .invokeMethod<int>('reset', {'h': handle}).timeout(resetLimit);
      return rc == 0;
    } on Object {
      return false;
    }
  }

  /// The native side first waits out the port's threads (each bounded by
  /// its transfer timeout), then resets.
  static const Duration resetLimit = Duration(seconds: 20);

  /// Closes the port; returns within [UsbTimeouts.close] whatever the
  /// device does.
  Future<void> close() async {
    if (_usb._ports.remove(handle) == null && _endedWhy != null) return;
    _ended('closed');
    try {
      await _usb._ch.invokeMethod<void>(
          'close', {'h': handle}).timeout(_usb.timeouts.close);
    } on Object {
      // Gone already, or the native side is still finishing: it closes
      // the connection on its own thread either way.
    }
  }
}
