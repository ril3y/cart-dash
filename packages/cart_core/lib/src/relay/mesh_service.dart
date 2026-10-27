import 'dart:async';

import 'package:bm2_client/bm2_client.dart'
    show
        CommandError,
        CommandLane,
        DmReceiptKind,
        SendAckKind,
        parseInboxSince,
        parsePeersJson,
        parseSendAck;
import 'package:vehicle_bus/vehicle_bus.dart';

import 'accessory_service.dart' show RelayBoxGate;
import 'console_guard.dart';
import 'mesh_node_session.dart';
import 'message_store.dart';
import 'ports.dart';

/// Messaging over the relay box's mesh radio (docs/specs/relay-box-and-
/// mesh-integration.md §6.5): the inbox drain into the head unit's
/// [MessageStore], sends and their states, receipts, the `peers` poll and
/// the `mesh.*` summary. Bodies stay here and in the store; the bus only
/// gets counts and a sender name.
class MeshService implements MeshMessagePort {
  MeshService({
    required RelayBoxGate box,
    required ConsoleGuard guard,
    required BusWriter writer,
    required MessageStore store,
    required SignalQuality quality,
    required DateTime Function() clock,
    required String Function() boxId,
  })  : _box = box,
        _guard = guard,
        _writer = writer,
        _store = store,
        _quality = quality,
        _now = clock,
        _boxId = boxId;

  final RelayBoxGate _box;
  final ConsoleGuard _guard;
  final BusWriter _writer;
  final MessageStore _store;
  final SignalQuality _quality;
  final DateTime Function() _now;
  final String Function() _boxId;

  static const Duration peersEvery = Duration(seconds: 10);
  static const String source = 'relay.mesh';

  StreamSubscription<void>? _storeSub;
  Timer? _peers;
  bool _draining = false;
  bool _drainAgain = false;
  bool _restarted = false;
  int _serial = 0;

  @override
  MessageStore get store => _store;

  void start() {
    _storeSub = _store.changes.listen((_) => _publishSummary());
    _publishSummary();
  }

  Future<void> stop() async {
    _peers?.cancel();
    unawaited(_storeSub?.cancel());
  }

  // ---- lifecycle (called by RelayBox) ------------------------------------

  /// READY and bound: drain, then keep `peers` fresh.
  Future<void> onReady({required bool restarted}) async {
    _restarted = _restarted || restarted;
    _put(Keys.meshLink, 'ready');
    _peers?.cancel();
    _peers = Timer.periodic(peersEvery, (_) => unawaited(_pollPeers()));
    unawaited(_pollPeers());
    await drain();
  }

  void onLost({required bool off}) {
    _peers?.cancel();
    _peers = null;
    _restarted = true; // a box restart may have cleared its inbox
    // `mesh.peers` ages out by itself; unread and last sender are the
    // head unit's own history and stay valid.
    _put(Keys.meshLink, off ? 'off' : 'offline');
  }

  void onEvent(MeshSessionEvent e) {
    switch (e) {
      case MessageArrived() || InboxChanged():
        unawaited(drain());
      case ReceiptArrived(:final receipt):
        final m = _store.outgoingBySeq(receipt.peer.hex, receipt.seq);
        if (m == null) return;
        final next = receipt.kind == DmReceiptKind.read
            ? SendState.read
            : SendState.delivered;
        // Never step back from read to delivered.
        if (m.state == SendState.read) return;
        _store.updateOutgoing(m.id, next);
      default:
        break;
    }
  }

  // ---- drain -------------------------------------------------------------

  /// `inbox since <cursor>` into the store; the cursor moves to
  /// `highWater`. After a box restart, or when `highWater` is below the
  /// cursor (the box rebooted and its RAM inbox restarted), the cursor
  /// resets to 0.
  Future<void> drain() async {
    if (!_box.canCommand) return;
    if (_draining) {
      _drainAgain = true;
      return;
    }
    _draining = true;
    try {
      do {
        _drainAgain = false;
        final box = _boxId();
        var cursor = _restarted ? 0 : _store.inboxCursor(box);
        var snap = parseInboxSince((await _box.session!
                .run(_guard.inboxSince(cursor), lane: CommandLane.poll))
            .lines);
        if (snap == null) return;
        if (snap.highWater < cursor) {
          cursor = 0;
          snap = parseInboxSince((await _box.session!
                  .run(_guard.inboxSince(0), lane: CommandLane.poll))
              .lines);
          if (snap == null) return;
        }
        _restarted = false;
        for (final r in snap.messages) {
          _store.addInbound(MeshMessage(
            box: box,
            rec: r.rec,
            from: r.from.hex,
            dm: r.isDm,
            text: r.text,
            receivedAt: _now(),
            read: r.read,
          ));
        }
        _store.setInboxCursor(box, snap.highWater);
      } while (_drainAgain);
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    } finally {
      _draining = false;
    }
  }

  Future<void> _pollPeers() async {
    if (!_box.canCommand) return;
    try {
      final r = await _box.session!
          .run(_guard.session('peers'), lane: CommandLane.poll);
      final peers = parsePeersJson(r.lines.join(), _now());
      _put(Keys.meshPeers, peers.length);
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    }
  }

  // ---- the port ----------------------------------------------------------

  @override
  String? get sendBlockedReason =>
      _box.canCommand ? null : 'Relay box offline, not sent';

  @override
  SanitizedText preview(String text) => sanitizeMessage(text);

  @override
  Future<OutgoingMessage> send(String text, {String? to}) async {
    final blocked = sendBlockedReason;
    if (blocked != null) throw MeshSendBlocked(blocked);
    final GuardedLine line;
    try {
      line = to == null ? _guard.send(text) : _guard.dmSend(to, text);
    } on ConsoleRefused catch (e) {
      throw MeshSendBlocked(e.reason);
    }
    final m = OutgoingMessage(
      id: 'out-${++_serial}-${_now().microsecondsSinceEpoch}',
      to: to?.toUpperCase(),
      text: sanitizeMessage(text).text,
      at: _now(),
    );
    _store.addOutgoing(m);
    try {
      final r = await _box.session!.run(line);
      final acks = r.lines.map(parseSendAck).nonNulls;
      final ack = acks.isEmpty ? null : acks.last;
      final state = switch (ack?.kind) {
        SendAckKind.sent => SendState.sent,
        SendAckKind.queuedOnNode => SendState.queued,
        SendAckKind.failed => SendState.failed,
        // A reply with no ack shape: it reached the box; call it sent.
        null => SendState.sent,
      };
      _store.updateOutgoing(m.id, state, seq: ack?.seq);
    } on SessionNotReady catch (e) {
      // Nothing went out.
      _store.updateOutgoing(m.id, SendState.failed);
      throw MeshSendBlocked(e.reason);
    } on CommandError {
      // A timeout, detach or reboot mid-send: the line may or may not have
      // reached the radio. "Unknown, check before resending", never failed.
      _store.updateOutgoing(m.id, SendState.unknown);
    }
    return m;
  }

  @override
  Future<void> markRead(MeshMessage message) async {
    _store.markRead(message);
    if (!_box.canCommand || message.box != _boxId()) return;
    try {
      await _box.session!
          .run(_guard.inboxRead(message.rec), lane: CommandLane.poll);
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    }
  }

  // ---- summary -----------------------------------------------------------

  void _publishSummary() {
    _put(Keys.meshUnread, _store.unread);
    final latest = _store.latest;
    _put(
        Keys.meshLastSender,
        latest == null
            ? null
            : _store.nameOf(latest.from) ?? latest.from.substring(0, 8));
  }

  void _put(String key, Object? value) =>
      _writer.put(key, value, quality: _quality, source: source, at: _now());
}
