import 'dart:async';
import 'dart:convert';

import 'package:bm2_client/bm2_client.dart';

import 'console_guard.dart';
import 'relay_diag.dart';

/// The box's BLE console posture, from `ble` (spec §6.1).
enum BlePosture {
  /// Pairing needs the box's static PIN (LESC bond): fine.
  pinSet,

  /// BLE is down.
  off,

  /// Advertising without a PIN: the whole console to anyone in range. A
  /// red alarm.
  open,

  /// `ble` gave nothing recognisable.
  unknown;

  static BlePosture parse(List<String> lines) {
    String? field(String name) {
      for (final l in lines) {
        final m = RegExp('^$name:\\s*(.*)\$').firstMatch(l.trim());
        if (m != null) return m.group(1)!.trim();
      }
      return null;
    }

    final pairing = field('Pairing'), state = field('State');
    if (pairing == null && state == null) return unknown;
    if (state == 'down' || field('Mode') == 'off') return off;
    if (pairing != null && pairing.startsWith('passkey (set)')) return pinSet;
    return open;
  }
}

/// What PROVISIONING learned about the box.
class BoxFacts {
  const BoxFacts({
    required this.nodeId,
    required this.publicKey,
    required this.roles,
    required this.ble,
  });

  final String nodeId;
  final String? publicKey;

  /// Roles `control gpio list` declared.
  final Set<String> roles;
  final BlePosture ble;
}

/// Something the session saw. Message bodies only ever travel inside
/// cart_core (to `MeshService`), never onto the bus.
sealed class MeshSessionEvent {
  const MeshSessionEvent();
}

/// READY (first time and after every re-provision).
final class SessionReady extends MeshSessionEvent {
  const SessionReady(this.facts);
  final BoxFacts facts;
}

/// The link went away (detach, box reboot, shutdown).
final class SessionLost extends MeshSessionEvent {
  const SessionLost(this.why);
  final String why;
}

/// `[DM]`/`[BC] From …`.
final class MessageArrived extends MeshSessionEvent {
  const MessageArrived(this.msg);
  final InboundMsg msg;
}

/// `[EVT] INBOX.RX`: a record landed in the box inbox.
final class InboxChanged extends MeshSessionEvent {
  const InboxChanged();
}

/// `[EVT] DM.RECEIPT`.
final class ReceiptArrived extends MeshSessionEvent {
  const ReceiptArrived(this.receipt);
  final DmReceipt receipt;
}

/// `[INF][DM] Pending DM sent|re-queued|dropped`: the box flushed the
/// oldest DM it had queued for a key exchange (FIFO; no peer on the line).
final class PendingFlushed extends MeshSessionEvent {
  const PendingFlushed(this.action);
  final PendingDmAction action;
}

/// Another device took (or left) the box's console (spec §6.4).
final class YieldChanged extends MeshSessionEvent {
  const YieldChanged({required this.yielded});
  final bool yielded;
}

/// A transport that can say why its last open failed ("No USB host",
/// "Another app has the relay box"), for the relay status card.
/// `cart_mesh`'s USB transport implements it.
abstract interface class OpenErrorReporter {
  String? get lastOpenError;
}

/// The session is not READY (or has yielded); nothing was sent.
class SessionNotReady implements Exception {
  const SessionNotReady(this.reason);
  final String reason;
  @override
  String toString() => 'SessionNotReady: $reason';
}

/// One line of the read-only diagnostics log.
class ConsoleLogLine {
  const ConsoleLogLine(this.at, this.text, {this.outbound = false});
  final DateTime at;
  final String text;
  final bool outbound;
}

/// Cart Dash's single BM2 console client to the relay box: one
/// [NodeSession] (one command queue, user lane ahead of poll lane), its
/// output demultiplexed into [events], every write through [ConsoleGuard]
/// (spec §3, §4.2).
///
/// Provisions with [ProvisionProfile.cartDash] and opens every link with
/// the guard's line-kill. The box is USB-only (owner, 2026-10-27) and its
/// BLE console is meant to be off; should a phone still reach it, the
/// `[BLE] client connected` line makes the session yield: commands stop,
/// output keeps draining, and [YieldChanged] fires both ways.
///
/// The transport always drains while open, and [stop] closes it cleanly
/// (the USB port drops DTR, so the box drops its output instead of
/// blocking).
class MeshNodeSession {
  MeshNodeSession({
    required NodeTransport transport,
    SessionClock? clock,
    DateTime Function()? now,
  })  : _now = now ?? DateTime.now,
        _transport = transport,
        _session = NodeSession(
          transport: transport,
          clock: clock,
          profile: ProvisionProfile.cartDash,
          openPreamble: ConsoleGuard.lineKill(),
          // A full `inbox since 0` is one JSON line of up to 32 records
          // (~10 KiB); BM2's 1 KiB overlong guard would tear it.
          framer: LineFramer(tailLimit: inboxLineLimit),
        );

  final NodeTransport _transport;
  final NodeSession _session;

  /// Why the transport last failed to open, when it can say.
  String? get lastOpenError => switch (_transport) {
        final OpenErrorReporter r => r.lastOpenError,
        _ => null,
      };
  final DateTime Function() _now;

  final _events = StreamController<MeshSessionEvent>.broadcast(sync: true);
  final List<StreamSubscription<Object?>> _subs = [];
  BoxFacts? _facts;
  bool _ready = false;
  bool _yielded = false;
  bool _started = false;

  /// The framer's overlong-line limit.
  static const int inboxLineLimit = 16 * 1024;

  /// Lines kept for Settings › Devices › Relay box › Diagnostics.
  static const int logLength = 200;
  final List<ConsoleLogLine> _log = [];

  int _detaches = 0, _timeouts = 0, _reboots = 0, _stalls = 0, _silents = 0;
  Timer? _silentTimer;

  /// An open port with no prompt from the box this long: the box is stuck
  /// ([_silentAtOpen]). A box shows its prompt within seconds of an open,
  /// a cold boot included.
  static const Duration silentAfter = Duration(seconds: 20);
  DateTime? _lastBanner;

  /// Banner lines this close together are one boot.
  static const Duration bannerSpan = Duration(seconds: 10);

  /// A command (queued or in flight) unanswered this long means the box
  /// stopped answering: the link is re-opened ([_stalled]). Far beyond a
  /// command's own 3 s timeout plus a resync with a box that answers.
  static const Duration stuckAfter = Duration(seconds: 20);
  SessionPhase _phase = SessionPhase.disconnected;

  Stream<MeshSessionEvent> get events => _events.stream;

  /// Facts from the latest PROVISIONING (null before the first READY).
  BoxFacts? get facts => _facts;

  bool get ready => _ready;
  bool get yielded => _yielded;
  SessionPhase get phase => _session.currentPhase;

  /// Detaches, command timeouts and box reboots since the session started.
  int get detaches => _detaches;
  int get timeouts => _timeouts;
  int get reboots => _reboots;

  /// Times the box stopped answering and the link was re-opened: mid
  /// session ([stuckAfter]) or at open ([silentAfter]).
  int get stalls => _stalls + _silents;

  /// USB port resets the transport did ([UsbResettable]); 0 without one.
  int get usbResets => switch (_transport) {
        final UsbResettable r => r.usbResets,
        _ => 0,
      };

  List<ConsoleLogLine> get log => List.unmodifiable(_log);

  void start() {
    if (_started) return;
    _started = true;
    _subs
      ..add(_session.phase.listen(_onPhase))
      ..add(_session.lines.listen(_onLine))
      ..add(_session.becameReady.listen((_) => _onReady()));
    unawaited(_session.connect());
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    _silentTimer?.cancel();
    _silentTimer = null;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    await _session.disconnect();
    _setReady(false, 'stopped');
    unawaited(_events.close());
  }

  /// Drops and re-opens the link (Settings › Diagnostics › Re-provision).
  Future<void> reprovision() async {
    if (!_started) return;
    _setReady(false, 're-provision');
    await _session.disconnect();
    unawaited(_session.connect());
  }

  /// Runs one guarded line. Refused with [SessionNotReady] unless READY
  /// and not yielded; fails with [CommandError] on a timeout, a detach or
  /// a reboot mid-command.
  Future<CommandResult> run(GuardedLine g,
      {CommandLane lane = CommandLane.user}) async {
    if (!_ready) throw const SessionNotReady('relay box offline');
    if (_yielded) {
      throw const SessionNotReady('another device has the relay box');
    }
    _logLine(g.line, outbound: true);
    final watch = Timer(stuckAfter, () => _stalled(g.line));
    try {
      return await _session.runner.run(g.line, lane: lane);
    } on CommandError catch (e) {
      if (e.abortReason == null) _timeouts++;
      rethrow;
    } finally {
      watch.cancel();
    }
  }

  /// The port is open but the box has shown no prompt for [silentAfter]
  /// (the session keeps knocking forever): the same stuck console as
  /// [_stalled], met at open (K706, 2026-11-22: after a USB suspend the
  /// box took the line setup and the probes and never answered). Reset
  /// the USB port, if the transport can, and open again.
  void _silentAtOpen() {
    _silentTimer = null;
    if (!_started || _phase != SessionPhase.bootWait) return;
    _silents++;
    final why = 'no prompt ${silentAfter.inSeconds} s after opening';
    final reset = _transport is UsbResettable;
    _logLine('($why: ${reset ? 'resetting USB and ' : ''}re-opening the link)');
    RelayDiag.log('silent #$_silents: $why');
    if (_transport case final UsbResettable r) r.resetBeforeNextOpen(why);
    unawaited(reprovision());
  }

  /// No answer to [line] for [stuckAfter], queue time included: the box
  /// has stopped answering with its port still open (the K706 cart,
  /// 2026-11-22: a resync that never saw a prompt left every command
  /// queued for 13 h while the link read READY). Drop and re-open the
  /// link: tiles say offline meanwhile, and READY again re-reads them.
  void _stalled(String line) {
    if (!_started || !_ready) return;
    _stalls++;
    final why = 'no answer to "$line" in ${stuckAfter.inSeconds} s';
    final reset = _transport is UsbResettable;
    _logLine('($why: ${reset ? 'resetting USB and ' : ''}re-opening the link)');
    RelayDiag.log('stall #$_stalls: $why');
    if (_transport case final UsbResettable r) r.resetBeforeNextOpen(why);
    unawaited(reprovision());
  }

  void _onPhase(SessionPhase p) {
    final was = _phase;
    _phase = p;
    if (p == SessionPhase.bootWait && was != SessionPhase.bootWait) {
      _silentTimer?.cancel();
      _silentTimer = Timer(silentAfter, _silentAtOpen);
    } else if (p != SessionPhase.bootWait) {
      _silentTimer?.cancel();
      _silentTimer = null;
    }
    switch (p) {
      case SessionPhase.reconnectWait:
        // Each failed re-open passes through here too; count the drop once.
        if (was != SessionPhase.reconnectWait && was != SessionPhase.opening) {
          _detaches++;
        }
        _setReady(false, 'detached');
      case SessionPhase.bootWait || SessionPhase.opening:
        _setReady(false, 'reconnecting');
      case SessionPhase.disconnected:
        _setReady(false, 'disconnected');
      case SessionPhase.provisioning || SessionPhase.ready:
        break;
    }
  }

  void _setReady(bool ready, String why) {
    if (_ready == ready) return;
    _ready = ready;
    if (!ready) {
      RelayDiag.log('link lost: $why');
      if (_yielded) {
        _yielded = false;
        _emit(const YieldChanged(yielded: false));
      }
      _emit(SessionLost(why));
    }
  }

  void _onReady() {
    final id = _session.ownIdentity;
    if (id == null) return;
    final p = _session.provisioned;
    _facts = BoxFacts(
      nodeId: id.nodeId.hex,
      publicKey: id.publicKey,
      roles: _roles(p['control gpio list']?.lines ?? const []),
      ble: BlePosture.parse(p['ble']?.lines ?? const []),
    );
    _ready = true;
    RelayDiag.log('ready: ${_facts!.nodeId}');
    _emit(SessionReady(_facts!));
  }

  static Set<String> _roles(List<String> lines) {
    for (final l in lines) {
      if (!l.trim().startsWith('{')) continue;
      try {
        final j = jsonDecode(l);
        if (j is Map<String, Object?> && j['gpios'] is List) {
          return {
            for (final g in j['gpios']! as List)
              if (g is Map<String, Object?> && g['role'] is String)
                g['role']! as String,
          };
        }
      } on FormatException {
        continue;
      }
    }
    return const {};
  }

  void _onLine(ClassifiedLine l) {
    _logLine(l.raw);
    switch (l) {
      case InboundDm(:final msg) || InboundBc(:final msg):
        _emit(MessageArrived(msg));
      case EvtLine(category: 'INBOX', event: 'RX'):
        _emit(const InboxChanged());
      case EvtLine(category: 'DM', event: 'RECEIPT'):
        final r = parseDmReceipt(l);
        if (r != null) _emit(ReceiptArrived(r));
      case PendingDmLine(:final action):
        _emit(PendingFlushed(action));
      case BootBanner():
        // One boot prints several banner lines: count the boot once.
        final now = _now();
        final last = _lastBanner;
        _lastBanner = now;
        if (last == null || now.difference(last) > bannerSpan) _reboots++;
      case DiagLine(tag: 'BLE'):
        _onBleLine(l.raw);
      default:
        break;
    }
  }

  /// `[BLE] client connected` on the shared output: a phone took the BLE
  /// console (which should be off). The head unit yields (spec §6.4).
  void _onBleLine(String raw) {
    final connected = raw.startsWith('[BLE] client connected');
    final disconnected = raw.startsWith('[BLE] client disconnected');
    if (!connected && !disconnected) return;
    if (connected == _yielded) return;
    _yielded = connected;
    _emit(YieldChanged(yielded: connected));
  }

  void _logLine(String text, {bool outbound = false}) {
    _log.add(ConsoleLogLine(_now(), text, outbound: outbound));
    if (_log.length > logLength) _log.removeAt(0);
  }

  void _emit(MeshSessionEvent e) {
    if (!_events.isClosed) _events.add(e);
  }
}
