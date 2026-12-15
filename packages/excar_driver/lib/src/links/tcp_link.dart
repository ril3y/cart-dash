import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../serial_link.dart';

/// [SerialLink] over TCP to `tools/excar_tcp_bridge.py` (Mac-side FTDI
/// bridge, port 5331; from the Android emulator use `10.0.2.2:5331` or
/// `adb reverse tcp:5331 tcp:5331`).
///
/// Every frame is checked by [assertReadOnlyFrame] before it is sent; the
/// bridge checks the same whitelist again on its side.
class TcpSerialLink implements SerialLink {
  TcpSerialLink._(this._socket) {
    _sub = _socket.listen(_rx.add,
        onDone: () => _closed = true, onError: (_) => _closed = true);
  }

  static const int defaultPort = 5331;

  static Future<TcpSerialLink> connect(String host,
      {int port = defaultPort,
      Duration timeout = const Duration(seconds: 3)}) async {
    // Owned (and closed) by the TcpSerialLink it is handed to.
    // ignore: close_sinks
    final s = await Socket.connect(host, port, timeout: timeout);
    s.setOption(SocketOption.tcpNoDelay, true);
    return TcpSerialLink._(s);
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  final _rx = RxBuffer();
  bool _closed = false;

  bool get isClosed => _closed;

  @override
  Future<void> write(Uint8List data) async {
    assertReadOnlyFrame(data);
    if (_closed) throw const SocketException('bridge connection closed');
    _socket.add(data);
    await _socket.flush();
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      _rx.read(timeout, maxBytes);

  @override
  Future<void> flush() async => _rx.clear();

  @override
  Future<void> close() async {
    _closed = true;
    try {
      await _sub.cancel();
      await _socket.close();
    } on Object {
      // A graceful close failed; destroy below releases the socket anyway.
    } finally {
      _socket.destroy();
    }
  }
}
