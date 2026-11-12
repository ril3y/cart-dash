// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/command_runner.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// CommandRunner (plan §5.3).
///
/// LAYER 2 — pure Dart, no Flutter/plugin/DB imports (plan §3 hard rule).
library;

import 'dart:async';

import 'session_clock.dart';

/// Queue lanes: `user` preempts `poll` at dequeue (plan §5.3).
enum CommandLane { user, poll }

/// Why in-flight/queued commands were aborted (plan §5.3:
/// "abortAll(reason) gives every waiter a typed error").
enum CommandAbortReason { reboot, detach, shutdown }

/// Typed error delivered to every waiter on abort or timeout.
class CommandError implements Exception {
  final CommandAbortReason? abortReason;
  final String message;
  const CommandError(this.message, {this.abortReason});

  @override
  String toString() =>
      'CommandError($message'
      '${abortReason == null ? '' : ', ${abortReason!.name}'})';
}

/// A completed command: its collected response lines (echo already stripped,
/// async traffic already routed away by the classifier).
class CommandResult {
  final String command;
  final List<String> lines;
  const CommandResult(this.command, this.lines);
}

class _PendingCommand {
  final String command;
  final CommandLane lane;
  final Duration timeout;
  final Completer<CommandResult> completer = Completer<CommandResult>();

  _PendingCommand(this.command, this.lane, this.timeout);
}

/// Single FIFO, strictly ONE command in flight — polls + sends + console
/// share the firmware's one 576-byte line buffer (plan §5.3).
///
/// - Two lanes; [CommandLane.user] preempts [CommandLane.poll] at dequeue.
/// - Writes `cmd + "\r"` (never `\r\n` — double prompt).
/// - Best-effort echo strip: drop the first collected line equal to the sent
///   command. Echo handling lives HERE, not in the classifier (plan §5.2).
/// - Collect ResponseLines until PromptSeen → resolve.
/// - Timeout (3 s) → resync: swallow lines until next PromptSeen or 1 s of
///   silence, send a bare `\r` probe, wait for prompt, only then release the
///   queue — a lost prompt costs one command, never the session.
/// - `reboot` special-cased (no completion).
class CommandRunner {
  /// Default per-command timeout before the resync ladder (plan §5.3: 3 s).
  static const Duration defaultTimeout = Duration(seconds: 3);

  /// Resync swallow phase: silence long enough to conclude the node has said
  /// its piece and a probe is safe (plan §5.3: 1 s).
  static const Duration resyncSilence = Duration(seconds: 1);

  /// How long a resync probe waits for its prompt before being re-sent.
  static const Duration probeRetry = Duration(seconds: 3);

  /// Sends one already-terminated command line to the transport. Injected so
  /// the runner stays transport-agnostic and plainly testable.
  final Future<void> Function(String wire) send;

  /// Time source for the timeout / resync timers (fake in tests).
  final SessionClock clock;

  CommandRunner({required this.send, SessionClock? clock})
    : clock = clock ?? const SystemClock();

  final List<_PendingCommand> _userQueue = [];
  final List<_PendingCommand> _pollQueue = [];

  _PendingCommand? _inFlight;
  List<String> _collected = [];
  bool _echoPending = false;
  TimerHandle? _timeoutTimer;

  bool _resyncing = false;
  bool _probeSent = false;
  TimerHandle? _silenceTimer;
  TimerHandle? _probeTimer;

  int _orphanCount = 0;

  /// True when nothing is in flight AND no resync is in progress — a
  /// ResponseLine arriving now is an orphan (plan §5.2 rule 7). The session
  /// uses this to promote ResponseLine → OrphanLine on its line stream.
  bool get isIdle => _inFlight == null && !_resyncing;

  /// Lines that arrived with nothing in flight — the firmware-drift smoke
  /// alarm (plan §5.2 rule 7); surfaced on the Connect screen console.
  int get orphanCount => _orphanCount;

  /// Optional hook invoked for each orphan line (console tail rendering).
  void Function(String line)? onOrphanLine;

  /// Enqueues [command]; resolves with its response at the next PromptSeen,
  /// or fails with [CommandError] (timeout after resync, or abort).
  /// `reboot` resolves immediately after the write (plan §5.3 special case).
  Future<CommandResult> run(
    String command, {
    CommandLane lane = CommandLane.user,
    Duration timeout = defaultTimeout,
  }) {
    final pending = _PendingCommand(command, lane, timeout);
    (lane == CommandLane.user ? _userQueue : _pollQueue).add(pending);
    _pump();
    return pending.completer.future;
  }

  void _pump() {
    if (_inFlight != null || _resyncing) return;
    // ignore: omit_local_variable_types -- verbatim from BM2.
    final _PendingCommand? next = _userQueue.isNotEmpty
        ? _userQueue.removeAt(0)
        : (_pollQueue.isNotEmpty ? _pollQueue.removeAt(0) : null);
    if (next == null) return;

    _inFlight = next;
    _collected = [];
    _echoPending = true;

    final isReboot = next.command.trim() == 'reboot';
    if (!isReboot) {
      _timeoutTimer = clock.start(next.timeout, _onTimeout);
    }

    send('${next.command}\r')
        .then((_) {
          if (isReboot && !next.completer.isCompleted) {
            // Plan §5.3: `reboot` is special-cased — no prompt will ever come.
            if (identical(_inFlight, next)) {
              _inFlight = null;
              _collected = [];
            }
            next.completer.complete(CommandResult(next.command, const []));
            _pump();
          }
        })
        // ignore: discarded_futures -- verbatim from BM2; catchError completes it.
        .catchError((Object e) {
          if (next.completer.isCompleted) return;
          if (identical(_inFlight, next)) {
            _timeoutTimer?.cancel();
            _timeoutTimer = null;
            _inFlight = null;
            _collected = [];
          }
          next.completer.completeError(CommandError('write failed: $e'));
          _pump();
        });
  }

  /// Feeds one classifier ResponseLine. With a command in flight it is
  /// collected; during a resync it is swallowed; otherwise it is an orphan —
  /// counted and surfaced via [orphanCount]/[onOrphanLine] (plan §5.2 rule 7).
  void feedResponseLine(String line) {
    if (_resyncing) {
      // Swallow phase: each straggler restarts the 1 s silence window; lines
      // after the probe are swallowed too (plan §5.3).
      if (!_probeSent) _restartSilenceTimer();
      return;
    }
    final inFlight = _inFlight;
    if (inFlight == null) {
      _orphanCount++;
      onOrphanLine?.call(line);
      return;
    }
    if (_echoPending) {
      _echoPending = false;
      if (line.trim() == inFlight.command.trim()) return; // echo stripped
    }
    _collected.add(line);
  }

  /// Feeds one framer PromptSeen — completes the in-flight command or ends a
  /// resync (a genuine prompt means we are back in sync, plan §5.3).
  void feedPromptSeen() {
    if (_resyncing) {
      _endResync();
      return;
    }
    final inFlight = _inFlight;
    if (inFlight == null) return; // idle prompt (wake probe, boot chatter)
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _inFlight = null;
    final lines = List<String>.unmodifiable(_collected);
    _collected = [];
    inFlight.completer.complete(CommandResult(inFlight.command, lines));
    _pump();
  }

  void _onTimeout() {
    final failed = _inFlight;
    _inFlight = null;
    _collected = [];
    _timeoutTimer = null;
    if (failed != null && !failed.completer.isCompleted) {
      failed.completer.completeError(
        CommandError('timeout: no prompt for "${failed.command}"'),
      );
    }
    _resyncing = true;
    _probeSent = false;
    _restartSilenceTimer();
  }

  void _restartSilenceTimer() {
    _silenceTimer?.cancel();
    _silenceTimer = clock.start(resyncSilence, _sendProbe);
  }

  void _sendProbe() {
    _probeSent = true;
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _probeTimer?.cancel();
    _probeTimer = clock.start(probeRetry, _sendProbe);
    // Transport failure here surfaces through the session's detach path.
    // ignore: discarded_futures -- verbatim from BM2; errors are swallowed.
    send('\r').catchError((Object _) {});
  }

  void _endResync() {
    _resyncing = false;
    _probeSent = false;
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _probeTimer?.cancel();
    _probeTimer = null;
    _pump();
  }

  /// Fails the in-flight command and every queued waiter with a typed
  /// [CommandError] (plan §5.3). Called on reboot banner, detach, shutdown.
  /// Also clears any resync in progress — the caller is resetting the wire.
  void abortAll(CommandAbortReason reason) {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _probeTimer?.cancel();
    _probeTimer = null;
    _resyncing = false;
    _probeSent = false;

    final victims = <_PendingCommand>[?_inFlight, ..._userQueue, ..._pollQueue];
    _inFlight = null;
    _collected = [];
    _userQueue.clear();
    _pollQueue.clear();
    for (final v in victims) {
      if (!v.completer.isCompleted) {
        v.completer.completeError(
          CommandError('aborted: ${reason.name}', abortReason: reason),
        );
      }
    }
  }
}
