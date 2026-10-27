// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/poller.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// Poller (plan §3 `poller.dart`, §6).
///
/// LAYER 2 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import 'dart:async';

import 'command_runner.dart';
import 'session_clock.dart';

/// `peers` @ 10 s on the poll lane, pausable (plan §3, §6).
///
/// Runs only in READY; the poll lane never delays a user send by more than
/// one in-flight command (plan §5.3 lanes; risk 10). A tick is skipped while
/// the previous poll is still unresolved so the queue never accumulates
/// stacked `peers` commands behind a slow node.
class Poller {
  /// Poll cadence (plan §6: `peers` seed + 10 s poll lane).
  static const Duration interval = Duration(seconds: 10);

  final CommandRunner runner;

  /// Receives each successful `peers` response for PeerStore ingestion.
  final void Function(CommandResult result) onPeersResult;

  /// Time source (fake in tests).
  final SessionClock clock;

  Poller({
    required this.runner,
    required this.onPeersResult,
    SessionClock? clock,
  }) : clock = clock ?? const SystemClock();

  TimerHandle? _timer;
  bool _running = false;
  bool _paused = false;
  bool _pollInFlight = false;

  /// Starts the periodic `peers` poll (idempotent).
  void start() {
    if (_running) return;
    _running = true;
    _paused = false;
    _schedule();
  }

  /// Pauses without losing cadence configuration (e.g. during BOOT_WAIT /
  /// RECONNECT_WAIT).
  void pause() {
    if (!_running || _paused) return;
    _paused = true;
    _timer?.cancel();
    _timer = null;
  }

  /// Resumes after [pause].
  void resume() {
    if (!_running || !_paused) return;
    _paused = false;
    _schedule();
  }

  /// Stops and releases the timer.
  void stop() {
    _running = false;
    _paused = false;
    _timer?.cancel();
    _timer = null;
  }

  void _schedule() {
    _timer?.cancel();
    _timer = clock.start(interval, _tick);
  }

  void _tick() {
    if (!_running || _paused) return;
    _schedule();
    if (_pollInFlight) return; // never stack polls behind a slow node
    _pollInFlight = true;
    unawaited(
      runner
          .run('peers', lane: CommandLane.poll)
          .then<void>((result) {
            _pollInFlight = false;
            onPeersResult(result);
          })
          .catchError((Object _) {
            // Timeout/abort: the session FSM owns recovery; just release the slot.
            _pollInFlight = false;
          }),
    );
  }
}

/// Node Health acquisition (design spec §7 D64/D65): the section command set,
/// run SEQUENTIALLY — one await at a time, so a user send can preempt at
/// every dequeue and the one-in-flight law is untouched. On-screen-entry and
/// pull-to-refresh only; there is NO timer here (D65: "this screen must never
/// compete with messaging for the CLI lane").
class HealthPoll {
  /// D64 command order (`identity` is already held by the session).
  static const List<String> commands = [
    'status',
    'power',
    'radio',
    'dm status',
    'signals',
  ];

  /// Runs the D64 set through [run] (typically
  /// `session.runJson(cmd, lane: CommandLane.poll)`), collecting each
  /// command's response lines. A command that fails (timeout, abort, drift)
  /// is simply ABSENT from the result — the UI keeps its stale section values
  /// under the "updated …" caption instead of blanking (D66).
  static Future<Map<String, List<String>>> fetch(
    Future<CommandResult> Function(String command) run,
  ) async {
    final sections = <String, List<String>>{};
    for (final command in commands) {
      try {
        sections[command] = (await run(command)).lines;
      } on Object {
        // Absent → stale section kept (D66); the session FSM owns recovery.
      }
    }
    return sections;
  }
}
