// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/protocol/line_classifier.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// LineClassifier (plan §5.2) — async-first, ordered rule table.
///
/// LAYER 1 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import 'boot_detector.dart';
import 'models.dart';
import 'parsers.dart';

/// Async-first, ordered rule table — data, not logic (plan §5.2).
///
/// Runs on EVERY line before attribution to any pending command — async
/// traffic interleaves mid-response; a `peers` reply with a `[BC] From …` in
/// the middle yields a clean JSON response AND an inbound bubble, in order.
///
/// Rule table (plan §5.2):
///  1. `^\[DM\] From ([0-9A-F]{16}): ` → [InboundDm] — exactly `From `;
///     `[DM] Sent N bytes encrypted` is a RESPONSE line and must not match.
///  2. `^\[BC\] From ([0-9A-F]{16}): ` → [InboundBc]
///  3. `^\[EVT\] CAT.EVENT k=v…` → [EvtLine] (only DM.QUEUED consumed in v1).
///     The legacy timestamped shape the live firmware also emits under
///     `log debug` (`[EVT] 5815 PACKET_TX RSSI=0 …`, sends.bin) does not fit
///     CAT.EVENT and is routed to the console as a [DiagLine] with tag `EVT`
///     — NOT to rule 7, where the debug-level chatter would drown the orphan
///     counter (the firmware-drift smoke alarm).
///  4. boot banner set → [BootBanner] — session FSM, top priority
///  5. `^\[(INF|WRN)\]\[DM\] Pending DM sent/re-queued/dropped` →
///     [PendingDmLine] — the plan says INF only, but the real wire emits
///     `dropped` at WARN (DmHandler.cpp `LOG_WARN_T`); rule 5 runs before
///     rule 6, so the WRN shape is caught before the diag fallback
///  6. `^\[(INF|WRN|ERR|DBG|RX|TX|AUTH|MERGE|Power|RadioTask|BLE|CLITask|NodeTask)\]`
///     → [DiagLine]. The last four are UNTAGGED task/lifecycle lines measured
///     on hardware in the 2026-08-21 noise-attribution session (byte-level
///     ground truth over USB): `[RadioTask] irqPending() fallback`,
///     `[BLE] client connected` / `[BLE] client disconnected, advertising`,
///     `[CLITask] Started`, `[NodeTask] Started`. They are async diagnostics,
///     not command responses; without them each one counts as noise.
///     NOTE: never widen this to a generic `^\[\w+\]` — `[DM] Sent N bytes
///     encrypted` is a RESPONSE line and must keep falling through to rule 7.
///  7. otherwise → [ResponseLine] (the session decides orphan-vs-attributed;
///     echo handling lives in CommandRunner, NOT here — the classifier stays
///     pure of queue state)
class LineClassifier {
  final BootDetector bootDetector;

  /// Clock for stamping inbound messages (dedup bucket, plan §5.4).
  /// Injectable for tests; defaults to [DateTime.now].
  final DateTime Function() now;

  LineClassifier({BootDetector? bootDetector, DateTime Function()? now})
    : bootDetector = bootDetector ?? BootDetector(),
      now = now ?? DateTime.now;

  static final RegExp _diagRe = RegExp(
    r'^\[(INF|WRN|ERR|DBG|RX|TX|AUTH|MERGE|Power|RadioTask|BLE|CLITask|NodeTask)\]',
  );

  /// Classifies one complete line into exactly one [ClassifiedLine] subtype
  /// per the ordered rule table. Never returns [OrphanLine] — that promotion
  /// happens downstream, where in-flight state lives (plan §5.2 rule 7).
  ClassifiedLine classify(String line) {
    // Rules 1–2: inbound traffic.
    final inbound = parseInbound(line, now());
    if (inbound != null) {
      return inbound.kind == InboundKind.dm
          ? InboundDm(line, inbound)
          : InboundBc(line, inbound);
    }

    // Rule 3: [EVT] lines.
    if (line.startsWith('[EVT] ')) {
      final evt = parseEvtLine(line);
      if (evt != null) return evt;
      return DiagLine(line, 'EVT'); // legacy timestamped [EVT] shape
    }

    // Rule 4: boot banner — session FSM, top priority.
    if (bootDetector.isBannerLine(line)) return BootBanner(line);

    // Rule 5: pending-DM flush lines (must precede rule 6's INF match).
    final pending = parsePendingDmAction(line);
    if (pending != null) return PendingDmLine(line, pending);

    // Rule 6: diagnostic tags → console tail.
    final diag = _diagRe.firstMatch(line);
    if (diag != null) return DiagLine(line, diag.group(1)!);

    // Rule 7: everything else is a response line.
    return ResponseLine(line);
  }
}
