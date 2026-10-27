// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/line_framer.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// LineFramer (plan §5.1) — the ONLY code that touches raw bytes.
///
/// LAYER 1 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';

/// Push-fed, pure, synchronous byte framer (plan §5.1).
///
/// Rules (each one is a test case, plan §5.1 / §11 `line_framer_test`):
/// - Split on `\n`; strip trailing `\r`; accept bare `\r` as terminator
///   (`\r\n` is ONE terminator, even torn across chunks).
/// - UTF-8 decode with `allowMalformed` AT LINE-EMIT ONLY — a multibyte char
///   torn across chunks reassembles instead of dropping.
/// - Prompt detection: the tail becoming exactly `"> "` at line start emits
///   [PromptSeen] and clears the tail. A tail *ending* with `"> "` but with
///   leading content is held — prompt fires only on exact match, so
///   `"score> "` inside data can never false-fire.
/// - Overlong-tail guard: tail reaching 1 KiB without a terminator → flushed
///   as [OverlongLine], framing keeps going.
///
/// DELIBERATE REFINEMENT of the §5.1 letter ("after each push, tail ==
/// `\"> \"`"): the prompt check runs at every BYTE position, not only at push
/// boundaries. Two reasons, both load-bearing:
/// 1. §10 S3's exit gate — seeded random re-chunking of every fixture must
///    produce an IDENTICAL event stream — forbids any chunk-boundary-
///    dependent decision.
/// 2. The real captures (test/fixtures/transcripts, interleave.bin) contain
///    `"> [DBG][RADIO] Loop …"` delivered in ONE read chunk: the prompt is
///    immediately followed by async output with no newline between. A
///    push-boundary check would swallow that prompt and glue it onto the
///    next line. Byte-position detection emits [PromptSeen] + a clean
///    `[DBG]…` line regardless of how the bytes were torn.
class LineFramer {
  /// Maximum held tail before the overlong flush (plan §5.1: 1 KiB).
  static const int maxTailBytes = 1024;

  /// Cart Dash addition: this framer's own overlong limit (default
  /// [maxTailBytes], BM2's). A full `inbox since 0` reply is one JSON line
  /// of up to 32 records (~10 KiB), which the 1 KiB guard would tear.
  LineFramer({int? tailLimit}) : tailLimit = tailLimit ?? maxTailBytes;
  final int tailLimit;

  static const int _lf = 0x0A; // \n
  static const int _cr = 0x0D; // \r
  static const int _gt = 0x3E; // >
  static const int _sp = 0x20; // space

  final List<int> _tail = <int>[];
  bool _lastWasCr = false;

  /// Feeds one raw chunk (torn anywhere, incl. mid-UTF8) and returns the
  /// events it completes, in order.
  List<FramerEvent> push(Uint8List chunk) {
    final events = <FramerEvent>[];
    for (final byte in chunk) {
      if (byte == _lf) {
        if (_lastWasCr) {
          // Second half of a \r\n pair — the \r already terminated the line.
          _lastWasCr = false;
          continue;
        }
        events.add(LineOut(_takeTail()));
      } else if (byte == _cr) {
        events.add(LineOut(_takeTail()));
        _lastWasCr = true;
      } else {
        _lastWasCr = false;
        _tail.add(byte);
        if (_tail.length == 2 && _tail[0] == _gt && _tail[1] == _sp) {
          // Exact "> " at line start — the CLI prompt (plan §5.1).
          _tail.clear();
          events.add(const PromptSeen());
        } else if (_tail.length >= tailLimit) {
          events.add(OverlongLine(_takeTail()));
        }
      }
    }
    return events;
  }

  /// Drops any held tail. Called on boot banner / reboot (plan §5.3:
  /// "Any state + BootBanner → framer.reset()").
  void reset() {
    _tail.clear();
    _lastWasCr = false;
  }

  String _takeTail() {
    final line = utf8.decode(_tail, allowMalformed: true);
    _tail.clear();
    return line;
  }
}
