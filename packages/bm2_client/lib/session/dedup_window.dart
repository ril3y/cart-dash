// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/dedup_window.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// DedupWindow (plan §3 `dedup_window.dart`, §5.4).
///
/// LAYER 2 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import '../protocol/models.dart';

/// Inbound-message dedup (plan §5.4): `[DM]/[BC] From` lines carry no seq →
/// key = `src|body|bucket(5 s)` as idempotence only. The window RESETS on
/// reboot (per-boot counters restart — the same body after a reboot must NOT
/// dedup, plan §11 `dedup_window_test`).
///
/// Seq-keyed upgrade path is table-driven for the day firmware emits DM.RX
/// on the wire — do not build on it now (plan §5.4).
class DedupWindow {
  /// Bucket width (plan §5.4: 5 s; mvp-first's 2 s was under-justified).
  static const Duration bucket = Duration(seconds: 5);

  /// Prune trigger: entries whose bucket is stale get dropped once the map
  /// grows past this, bounding memory under `log debug` chatter (risk 9).
  static const int _pruneAbove = 512;

  /// `src|body` → bucket index of the last accepted sighting.
  final Map<String, int> _seen = {};

  /// Returns true when [msg] is NEW (caller should ingest it); false when it
  /// is a duplicate within the same 5 s bucket. Time comes from
  /// [InboundMsg.receivedAt], so the window needs no clock of its own.
  bool accept(InboundMsg msg) {
    final b = msg.receivedAt.millisecondsSinceEpoch ~/ bucket.inMilliseconds;
    final key = '${msg.src.hex}|${msg.body}';
    final prev = _seen[key];
    _seen[key] = b;
    if (_seen.length > _pruneAbove) {
      _seen.removeWhere((_, seenBucket) => seenBucket < b - 1);
    }
    return prev == null || prev != b;
  }

  /// Clears the window. Called on every reboot detection (plan §5.3).
  void reset() => _seen.clear();
}
