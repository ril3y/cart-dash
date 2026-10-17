import 'dart:typed_data';

import 'errors.dart';
import 'framing.dart';
import 'status.dart';

/// A decoded target->host reply.
class ExcarResponse {
  const ExcarResponse(this.status, this.data);
  final int status;
  final Uint8List data;
  bool get ok => isOkStatus(status);
  bool get isInvCmd => status == stsInvCmd;
  @override
  bool operator ==(Object other) =>
      other is ExcarResponse &&
      other.status == status &&
      hexBytes(other.data) == hexBytes(data);
  @override
  int get hashCode => Object.hash(status, hexBytes(data));
  @override
  String toString() => 'ExcarResponse(${statusName(status)}'
      '${data.isEmpty ? '' : ', ${hexBytes(data)}'})';
}

/// Byte-at-a-time decoder for target->host frames.
///
/// Replies carry no length byte, so the caller states how many data bytes a
/// successful reply has; error replies (status >= 0x80) carry none. If the
/// status has bit 0x40 set a length byte follows (variable-length replies;
/// no read uses them, parsed defensively).
///
/// Tolerates leading garbage and echoes: bytes before the first unescaped SOB
/// are ignored, a lone SOB inside a frame restarts the frame, and with
/// [suppressEchoOf] set a frame whose first byte equals that command is
/// skipped (half-duplex echo suppression, as in mcbc12; off by default).
///
/// A completed frame whose bytes do not sum to 0 raises [ChecksumException]:
/// callers resend the identical request and never repair the data.
class ResponseReader {
  ResponseReader(this.expectedLength, {this.suppressEchoOf});

  final int expectedLength;
  final int? suppressEchoOf;

  final List<int> _buf = [];
  bool _inFrame = false;
  bool _lastSob = false;
  bool _skipping = false;

  /// Feeds [chunk]; returns the reply once complete, else null.
  /// Bytes after a completed frame in the same chunk are ignored.
  ExcarResponse? feed(List<int> chunk) {
    for (final b in chunk) {
      final r = _byte(b);
      if (r != null) return r;
    }
    return null;
  }

  ExcarResponse? _byte(int b) {
    if (b == sob) {
      if (_lastSob) {
        // Escaped literal 0x2B.
        _lastSob = false;
        if (_inFrame && !_skipping) {
          _buf.add(sob);
          return _maybeDone();
        }
        return null;
      }
      _lastSob = true;
      return null;
    }
    if (_lastSob) {
      // SOB followed by a non-SOB: a new frame starts here.
      _lastSob = false;
      _inFrame = true;
      _skipping = false;
      _buf.clear();
    }
    if (!_inFrame || _skipping) return null;
    _buf.add(b);
    if (_buf.length == 1 && suppressEchoOf != null && b == suppressEchoOf) {
      _skipping = true;
      return null;
    }
    return _maybeDone();
  }

  ExcarResponse? _maybeDone() {
    final status = _buf[0];
    final int need;
    final int dataStart;
    if (!isOkStatus(status)) {
      need = 2;
      dataStart = 1;
    } else if (status & stsLengthFollowsBit != 0) {
      if (_buf.length < 2) return null;
      need = 1 + 1 + _buf[1] + 1;
      dataStart = 2;
    } else {
      need = 1 + expectedLength + 1;
      dataStart = 1;
    }
    if (_buf.length < need) return null;
    final body = List<int>.of(_buf.take(need));
    _inFrame = false;
    _buf.clear();
    if (!checksumOk(body)) throw ChecksumException(body);
    return ExcarResponse(
        status, Uint8List.fromList(body.sublist(dataStart, need - 1)));
  }
}

/// Builds a target->host frame. For simulators, bridges and tests only; it
/// lives in `package:excar_protocol/target.dart`, not the main library.
Uint8List encodeResponse(int status, [List<int> data = const []]) {
  final body = [status & 0xFF, ...data];
  body.add(checksum(body));
  return Uint8List.fromList([sob, ...stuff(body)]);
}
