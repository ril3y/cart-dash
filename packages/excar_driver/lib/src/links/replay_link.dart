import 'dart:collection';
import 'dart:typed_data';

import 'package:excar_protocol/excar_protocol.dart';

import '../serial_link.dart';

/// Feeds recorded `.hex` rx lines back to the controller.
///
/// Each recorded request (tx line) owns the queue of replies (rx lines) that
/// followed it, in recorded order, across all given captures. When the
/// controller writes a frame, the next reply recorded for those exact bytes is
/// delivered - including the bit-flipped ones, so the controller has to
/// reject and resend exactly as it did on the real line. Requests that were
/// never recorded get no reply (a timeout). With [repeatLast] an exhausted
/// queue keeps answering with its last *valid* reply (the cart was parked,
/// so the memory did not change).
class ReplayLink implements SerialLink {
  ReplayLink(Iterable<List<CaptureLine>> captures, {this.repeatLast = true}) {
    for (final lines in captures) {
      for (var i = 0; i + 1 < lines.length; i++) {
        if (lines[i].direction == CaptureDirection.tx &&
            lines[i + 1].direction == CaptureDirection.rx) {
          _replies
              .putIfAbsent(hexBytes(lines[i].bytes), () => Queue<Uint8List>())
              .add(lines[i + 1].bytes);
        }
      }
    }
  }

  final bool repeatLast;
  final _replies = <String, Queue<Uint8List>>{};
  final _lastValid = <String, Uint8List>{};
  final _rx = RxBuffer();

  /// Frames written, in order (for asserting the wire sequence).
  final List<Uint8List> written = [];

  /// Frames written for which no recording exists.
  final List<Uint8List> unanswered = [];

  @override
  Future<void> write(Uint8List data) async {
    written.add(data);
    final key = hexBytes(data);
    final q = _replies[key];
    if (q != null && q.isNotEmpty) {
      final r = q.removeFirst();
      if (_valid(r)) _lastValid[key] = r;
      _rx.add(r);
      return;
    }
    final last = _lastValid[key];
    if (repeatLast && last != null) {
      _rx.add(last);
      return;
    }
    unanswered.add(data);
  }

  static bool _valid(Uint8List r) {
    final bodies = iterFrames(r).toList();
    return bodies.length == 1 && checksumOk(bodies.single);
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) =>
      // Nothing more will arrive than what write() queued: don't wait.
      _rx.read(_rx.length > 0 ? timeout : Duration.zero, maxBytes);

  @override
  Future<void> flush() async => _rx.clear();

  @override
  Future<void> close() async {}
}
