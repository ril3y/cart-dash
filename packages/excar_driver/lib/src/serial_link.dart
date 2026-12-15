import 'dart:async';
import 'dart:typed_data';

import 'package:excar_protocol/excar_protocol.dart';

/// A byte pipe to the controller (FTDI on Android/macOS, TCP bridge,
/// simulator, replay). 38400 8N1 is the link's business, not the driver's.
abstract class SerialLink {
  /// Sends [data] (one complete frame from the controller).
  Future<void> write(Uint8List data);

  /// Waits up to [timeout] for received bytes and returns what is buffered
  /// (at most [maxBytes]); an empty list on timeout.
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512});

  /// Discards received-but-unread bytes (PurgeComm RX before every send).
  Future<void> flush();

  /// Releases the link. Calling it again after it returned is harmless.
  /// It throws only when the link may still hold the port (then the owner
  /// keeps it and closes it again before anything else may open one).
  Future<void> close();
}

/// Thrown by guarded links when asked to send anything but exactly one
/// well-formed, whitelisted, read-only command frame.
class ForbiddenFrameException implements Exception {
  ForbiddenFrameException(this.message);
  final String message;
  @override
  String toString() => 'ForbiddenFrameException: $message';
}

/// Verifies that [frame] is exactly one well-formed host frame whose opcode is
/// in [kReadOnlyOpcodes] and whose checksum is right. Every real link (and
/// the controller itself) calls this before a byte goes out.
HostFrame assertReadOnlyFrame(List<int> frame) {
  if (frame.isEmpty || frame[0] != sob) {
    throw ForbiddenFrameException('frame does not start with SOB');
  }
  final bodies = iterFrames(frame).toList();
  if (bodies.length != 1) {
    throw ForbiddenFrameException(
        'expected exactly one frame, got ${bodies.length}');
  }
  final f = parseHostBody(bodies.single);
  if (f == null) {
    throw ForbiddenFrameException('malformed frame ${hexBytes(frame)}');
  }
  if (!f.isReadOnly) {
    throw ForbiddenFrameException(
        'opcode ${opcodeName(f.cmd)} is not read-only');
  }
  if (!f.checksumOk) {
    throw ForbiddenFrameException('bad checksum ${hexBytes(frame)}');
  }
  // Re-encoding must reproduce the exact bytes (no smuggled trailing data).
  if (hexBytes(encodeCommand(f.cmd, f.data)) != hexBytes(frame)) {
    throw ForbiddenFrameException('non-canonical frame ${hexBytes(frame)}');
  }
  return f;
}

/// Receive buffer with an async "wait for data" used by link implementations.
class RxBuffer {
  final _bytes = <int>[];
  Completer<void>? _waiter;

  int get length => _bytes.length;

  void add(List<int> data) {
    if (data.isEmpty) return;
    _bytes.addAll(data);
    final w = _waiter;
    _waiter = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  void clear() => _bytes.clear();

  Uint8List take(int max) {
    final n = max < _bytes.length ? max : _bytes.length;
    final out = Uint8List.fromList(_bytes.sublist(0, n));
    _bytes.removeRange(0, n);
    return out;
  }

  /// Waits until data is buffered or [timeout] passes, then takes it.
  Future<Uint8List> read(Duration timeout, int maxBytes) async {
    if (_bytes.isEmpty && timeout > Duration.zero) {
      final w = _waiter ??= Completer<void>();
      await w.future.timeout(timeout, onTimeout: () {});
    }
    return take(maxBytes);
  }
}
