// Ported from BattleMesh 2.0 (BM2): battlemesh2/app/lib/session/node_session.dart
// at commit c63d0f1 (read-only port for Cart Dash; see
// packages/bm2_client/README.md for what changed and why).
/// NodeSession FSM (plan §5.3).
///
/// LAYER 2 — pure Dart. May import the transport INTERFACE
/// (`transport/node_transport.dart` is plugin-free by design), never the
/// usb_serial implementation (plan §3 hard rule).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../protocol/line_classifier.dart';
import '../protocol/line_framer.dart';
import '../protocol/models.dart';
import '../protocol/parsers.dart' show parseIdentity;
import '../transport/node_transport.dart';
import 'command_runner.dart';
import 'dedup_window.dart';
import 'provision_profile.dart';
import 'session_clock.dart';

/// Connection FSM phases (plan §5.3):
///
/// ```
/// DISCONNECTED → OPENING → BOOT_WAIT (15 s budget; if caps.resetsOnOpen
///     expect the banner, but tolerate one either way — drivers pulse lines;
///     probe with a bare "\r" at 2 s and every 3 s after (chatter must not
///     starve the knock — 2026-08-20 field fix); exit on PromptSeen or
///     banner-settled+prompt)
///   → PROVISIONING: `json on` (NEVER `json save`) → `log debug` →
///     `identity` (own id drives convKeys) → seed `status`, `peers`
///   → READY: poller runs; JSON-drift watchdog (prose where JSON expected →
///     resend `json on`, retry once; second failure → treat as reboot)
/// Any state + BootBanner → framer.reset(), dedup reset, abortAll(reboot)
///     → BOOT_WAIT.
/// PortGone/detach → RECONNECT_WAIT: hold state, auto-reopen on matching
///     re-attach (backoff 1 s/2 s/5 s for open-failures on a still-attached
///     device).
/// ```
enum SessionPhase {
  disconnected,
  opening,
  bootWait,
  provisioning,
  ready,
  reconnectWait,
}

/// Owns Framer / Classifier / Runner / FSM for one transport
/// (plan §6: `sessionProvider (owns Framer/Classifier/Runner/FSM)`).
class NodeSession {
  /// BOOT_WAIT budget (plan §5.3: 15 s). On expiry the session sends another
  /// bare-`\r` probe and restarts the budget — it keeps knocking rather than
  /// giving up on a slow boot.
  static const Duration bootWaitBudget = Duration(seconds: 15);

  /// Delay before the first bare-`\r` wake probe in BOOT_WAIT.
  ///
  /// Deliberately NOT gated on line quiet (deviation from plan §5.3's "after
  /// 2 s quiet", recorded there): on a BLE reconnect the node has not
  /// rebooted, so `log debug` chatter from the previous session flows
  /// continuously and a quiet gate starves the probe indefinitely — the
  /// 2026-08-20 field bug ("keeps waking the node console"). A bare CR is
  /// harmless, so we knock on a schedule instead of waiting for silence.
  static const Duration wakeProbeQuiet = Duration(seconds: 2);

  /// Interval between repeated wake probes while BOOT_WAIT lasts.
  static const Duration wakeProbeInterval = Duration(seconds: 3);

  /// Open-failure backoff ladder for a still-attached device (plan §5.3).
  /// The last rung repeats until the port opens.
  static const List<Duration> reconnectBackoff = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
  ];

  final NodeTransport transport;
  final SessionClock clock;

  /// The framer/classifier seams are injectable so the session is testable
  /// independently of the S3 protocol deliverable; production wiring uses the
  /// real `protocol/` implementations by default.
  final LineFramer framer;
  final LineClassifier classifier;

  /// The inbound dedup window this session resets on every reboot
  /// (plan §5.3); the chat store calls [DedupWindow.accept] on ingest.
  final DedupWindow dedup;

  /// The single command queue (one in flight, user preempts poll).
  late final CommandRunner runner;

  /// Cart Dash addition: what PROVISIONING sends (default: BM2's own).
  final ProvisionProfile profile;

  /// Cart Dash addition: bytes written once right after every successful
  /// open, before BOOT_WAIT's first `\r` probe (Cart Dash's line-kill: BS
  /// bytes that empty a command torn by the last detach, so the probe can
  /// never execute it). Null = nothing (BM2's behaviour).
  final Uint8List? openPreamble;

  final Map<String, CommandResult> _provisioned = {};

  /// Cart Dash addition: the results of [profile]'s seed steps from the
  /// latest PROVISIONING, by command (cleared on every re-provision).
  Map<String, CommandResult> get provisioned => Map.unmodifiable(_provisioned);

  NodeSession({
    required this.transport,
    SessionClock? clock,
    LineFramer? framer,
    LineClassifier? classifier,
    DedupWindow? dedup,
    this.profile = ProvisionProfile.bm2App,
    this.openPreamble,
  }) : clock = clock ?? const SystemClock(),
       framer = framer ?? LineFramer(),
       classifier = classifier ?? LineClassifier(),
       dedup = dedup ?? DedupWindow() {
    runner = CommandRunner(send: _writeWire, clock: this.clock);
  }

  SessionPhase _phase = SessionPhase.disconnected;
  final _phaseCtrl = StreamController<SessionPhase>.broadcast();
  final _linesCtrl = StreamController<ClassifiedLine>.broadcast();
  final _readyCtrl = StreamController<void>.broadcast();

  NodeId? _ownId;
  IdentityInfo? _ownIdentity;

  /// Bumped on every reboot/detach/disconnect; in-flight async flows compare
  /// their captured generation and abandon themselves when stale.
  int _generation = 0;

  StreamSubscription<Uint8List>? _bytesSub;
  StreamSubscription<TransportLink>? _linkSub;
  TimerHandle? _bootBudgetTimer;
  TimerHandle? _probeTimer;
  TimerHandle? _reconnectTimer;
  int _reconnectAttempt = 0;
  Completer<void>? _connectCompleter;

  /// FSM phase changes, for the Connect screen's plain-language captions
  /// ("Node rebooting — this is normal for Heltec V3", plan §7).
  Stream<SessionPhase> get phase => _phaseCtrl.stream;

  /// Current phase snapshot.
  SessionPhase get currentPhase => _phase;

  /// Every classified line, post-framer, in arrival order — stores subscribe
  /// for inbound bubbles ([InboundDm]/[InboundBc]), the pending-flush FIFO
  /// flip ([PendingDmLine]), `[EVT] DM.QUEUED`, and the console tail.
  /// A [ResponseLine] arriving with the runner idle is promoted to
  /// [OrphanLine] here (plan §5.2 rule 7).
  Stream<ClassifiedLine> get lines => _linesCtrl.stream;

  /// Own node id, known once PROVISIONING's `identity` completes — drives
  /// convKeys (plan §5.3).
  NodeId? get ownId => _ownId;

  /// Full identity (id + public key as printed), for the Node Health
  /// IDENTITY card (design spec D58/D64: "identity is already held by the
  /// session" — no re-fetch on screen entry).
  IdentityInfo? get ownIdentity => _ownIdentity;

  /// Fired each time READY is reached (first connect and after every
  /// re-provisioning) — the chat store retries queuedOnPhone sends here
  /// (plan §5.4).
  Stream<void> get becameReady => _readyCtrl.stream;

  /// Opens the transport and drives the FSM to READY. The returned future
  /// completes when READY is first reached (or when [disconnect] is called
  /// before that). Reconnects/reboots after the first READY are reported via
  /// [phase] and [becameReady], not this future.
  Future<void> connect() {
    if (_phase != SessionPhase.disconnected) {
      return _connectCompleter?.future ?? Future<void>.value();
    }
    _connectCompleter = Completer<void>();
    _bytesSub = transport.bytes.listen(
      _onChunk,
      onError: _onByteError,
      cancelOnError: false,
    );
    _linkSub = transport.link.listen(_onLink);
    unawaited(_openTransport());
    return _connectCompleter!.future;
  }

  /// Tears down: abortAll(shutdown), transport close, → DISCONNECTED.
  Future<void> disconnect() async {
    _generation++;
    _cancelBootTimers();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    runner.abortAll(CommandAbortReason.shutdown);
    // NEVER `await` StreamSubscription.cancel() here: cancel() returns the
    // shared root-zone null-future, and awaiting it inside a widget test's
    // FakeAsync zone parks the continuation where flushMicrotasks can never
    // reach it — the binding deadlocks on the next pump. Cancel is
    // fire-and-forget on these plain stream subscriptions anyway.
    unawaited(_bytesSub?.cancel());
    _bytesSub = null;
    unawaited(_linkSub?.cancel());
    _linkSub = null;
    final completer = _connectCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(); // never READY — callers observe phase instead
    }
    await transport.close();
    _setPhase(SessionPhase.disconnected);
  }

  /// Runs [command] under the JSON-drift watchdog (plan §5.3 READY): prose
  /// where JSON was expected → resend `json on`, retry once; a second failure
  /// treats the node as rebooted and throws.
  Future<CommandResult> runJson(
    String command, {
    CommandLane lane = CommandLane.user,
  }) async {
    final result = await _runJsonChecked(command, _generation, lane: lane);
    if (result == null) {
      throw CommandError(
        'json drift on "$command"',
        abortReason: CommandAbortReason.reboot,
      );
    }
    return result;
  }

  // --------------------------------------------------------------------- //
  // Transport plumbing
  // --------------------------------------------------------------------- //

  Future<void> _writeWire(String wire) =>
      transport.write(Uint8List.fromList(utf8.encode(wire)));

  void _sendRaw(String text) {
    unawaited(
      _writeWire(text).catchError((Object _) {
        // Failure here means the port is going away; the detach path owns it.
      }),
    );
  }

  Future<void> _openTransport() async {
    final gen = _generation;
    _setPhase(SessionPhase.opening);
    try {
      await transport.open();
    } on Object {
      if (gen != _generation) return;
      _scheduleReconnect();
      return;
    }
    if (gen != _generation) return;
    _reconnectAttempt = 0;
    final preamble = openPreamble;
    if (preamble != null) {
      unawaited(
        transport.write(preamble).catchError((Object _) {
          // The port is going away; the detach path owns it.
        }),
      );
    }
    _enterBootWait();
  }

  void _scheduleReconnect() {
    _setPhase(SessionPhase.reconnectWait);
    final rung = _reconnectAttempt < reconnectBackoff.length
        ? _reconnectAttempt
        : reconnectBackoff.length - 1;
    _reconnectAttempt++;
    final gen = _generation;
    _reconnectTimer?.cancel();
    _reconnectTimer = clock.start(reconnectBackoff[rung], () {
      if (gen != _generation || _phase != SessionPhase.reconnectWait) return;
      unawaited(_openTransport());
    });
  }

  void _onByteError(Object error) {
    if (error is PortGone) _onDetach();
  }

  void _onLink(TransportLink state) {
    if (state == TransportLink.detached) _onDetach();
  }

  void _onDetach() {
    if (_phase == SessionPhase.disconnected ||
        _phase == SessionPhase.reconnectWait) {
      return; // idempotent: link event + PortGone both report the same yank
    }
    _generation++;
    _cancelBootTimers();
    runner.abortAll(CommandAbortReason.detach);
    _reconnectAttempt = 0;
    _scheduleReconnect();
  }

  // --------------------------------------------------------------------- //
  // Byte → line → route
  // --------------------------------------------------------------------- //

  void _onChunk(Uint8List chunk) {
    for (final event in framer.push(chunk)) {
      switch (event) {
        case LineOut(:final line):
          _handleLine(line);
        case OverlongLine(:final line):
          _handleLine(line);
        case PromptSeen():
          if (_phase == SessionPhase.bootWait) {
            _onBootPrompt();
          } else {
            runner.feedPromptSeen();
          }
      }
    }
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return; // blank lines carry nothing
    final classified = classifier.classify(line);
    switch (classified) {
      case BootBanner():
        _emitLine(classified);
        _onBannerLine();
      case ResponseLine():
        // Promote to OrphanLine when nothing is in flight (plan §5.2 rule 7);
        // the runner counts it either way.
        _emitLine(runner.isIdle ? OrphanLine(line) : classified);
        runner.feedResponseLine(line);
      default:
        _emitLine(classified);
    }
  }

  void _emitLine(ClassifiedLine line) {
    if (!_linesCtrl.isClosed) _linesCtrl.add(line);
  }

  void _onBannerLine() {
    switch (_phase) {
      case SessionPhase.bootWait:
        return; // banner settling; the quiet timer was already restarted
      case SessionPhase.disconnected:
        return;
      case SessionPhase.opening:
      case SessionPhase.provisioning:
      case SessionPhase.ready:
      case SessionPhase.reconnectWait:
        _treatAsReboot();
    }
  }

  /// Any state + BootBanner (or a fatal JSON drift): framer.reset(), dedup
  /// reset, abortAll(reboot) → BOOT_WAIT (plan §5.3).
  void _treatAsReboot() {
    _generation++;
    framer.reset();
    dedup.reset();
    _enterBootWait();
  }

  // --------------------------------------------------------------------- //
  // BOOT_WAIT
  // --------------------------------------------------------------------- //

  void _enterBootWait() {
    // Entering BOOT_WAIT always resets the wire: whatever was in flight is
    // gone with the old prompt discipline (also clears any runner resync).
    runner.abortAll(CommandAbortReason.reboot);
    _cancelBootTimers();
    _setPhase(SessionPhase.bootWait);
    _bootBudgetTimer = clock.start(bootWaitBudget, _onBootBudgetExpired);
    _scheduleProbe(wakeProbeQuiet);
  }

  void _scheduleProbe(Duration delay) {
    _probeTimer?.cancel();
    _probeTimer = clock.start(delay, _onProbeDue);
  }

  void _onProbeDue() {
    if (_phase != SessionPhase.bootWait) return;
    _sendRaw('\r');
    _scheduleProbe(wakeProbeInterval); // keep knocking; chatter can't starve us
  }

  void _onBootBudgetExpired() {
    if (_phase != SessionPhase.bootWait) return;
    // Keep knocking: another probe, another budget.
    _sendRaw('\r');
    _bootBudgetTimer = clock.start(bootWaitBudget, _onBootBudgetExpired);
  }

  void _onBootPrompt() {
    _cancelBootTimers();
    _setPhase(SessionPhase.provisioning);
    unawaited(_provision(_generation));
  }

  void _cancelBootTimers() {
    _bootBudgetTimer?.cancel();
    _bootBudgetTimer = null;
    _probeTimer?.cancel();
    _probeTimer = null;
  }

  // --------------------------------------------------------------------- //
  // PROVISIONING → READY
  // --------------------------------------------------------------------- //

  Future<void> _provision(int gen) async {
    try {
      _provisioned.clear();
      // NEVER `json save` (plan §5.3). Cart Dash: from [profile].
      for (final command in profile.setup) {
        await runner.run(command);
        if (gen != _generation) return;
      }

      final identityResult = await _runJsonChecked('identity', gen);
      if (identityResult == null || gen != _generation) return;
      final identity = parseIdentity(identityResult.lines);
      if (identity == null) {
        _treatAsReboot(); // JSON came back but without a node id — drift
        return;
      }
      _ownId = identity.nodeId;
      _ownIdentity = identity;

      for (final step in profile.seed) {
        final result = step.json
            ? await _runJsonChecked(step.command, gen)
            : await runner.run(step.command);
        if (result == null || gen != _generation) return;
        _provisioned[step.command] = result;
      }

      _setPhase(SessionPhase.ready);
      if (!_readyCtrl.isClosed) _readyCtrl.add(null);
      final completer = _connectCompleter;
      if (completer != null && !completer.isCompleted) completer.complete();
    } on Object catch (_) {
      if (gen != _generation) return; // a newer flow (reboot/detach) owns it
      // Provisioning failure ladder: retreat to BOOT_WAIT and re-probe.
      _enterBootWait();
    }
  }

  /// Runs [command] and applies the JSON-drift ladder (plan §5.3): prose →
  /// resend `json on`, retry once; second prose → [_treatAsReboot] and null.
  /// Also returns null when the generation went stale mid-flight.
  Future<CommandResult?> _runJsonChecked(
    String command,
    int gen, {
    CommandLane lane = CommandLane.user,
  }) async {
    var result = await runner.run(command, lane: lane);
    if (_looksJson(result.lines)) return result;
    if (gen != _generation) return null;
    await runner.run('json on');
    if (gen != _generation) return null;
    result = await runner.run(command, lane: lane);
    if (_looksJson(result.lines)) return result;
    if (gen != _generation) return null;
    _treatAsReboot();
    return null;
  }

  bool _looksJson(List<String> lines) {
    for (final line in lines) {
      final t = line.trim();
      if (t.startsWith('{') || t.startsWith('[')) return true;
    }
    return false;
  }

  void _setPhase(SessionPhase phase) {
    _phase = phase;
    if (!_phaseCtrl.isClosed) _phaseCtrl.add(phase);
  }
}
