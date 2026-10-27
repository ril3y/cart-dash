import 'dart:async';

/// One message the cart's mesh radio received, as drained from the box
/// inbox (docs/specs/relay-box-and-mesh-integration.md §6.5).
class MeshMessage {
  const MeshMessage({
    required this.box,
    required this.rec,
    required this.from,
    required this.dm,
    required this.text,
    required this.receivedAt,
    this.read = false,
  });

  /// The relay box's node id: [rec] counts per box (and per box boot).
  final String box;

  /// The box's inbox record number.
  final int rec;

  /// Sender, 16 hex.
  final String from;

  /// A direct message; false = broadcast.
  final bool dm;

  /// Printable text as the firmware delivered it (it already replaced
  /// non-printable bytes). Shown as plain text: no links, nothing acted on.
  final String text;
  final DateTime receivedAt;
  final bool read;

  /// The conversation it belongs to: the DM peer, or `broadcast`.
  String get thread => dm ? from : kBroadcastThread;

  MeshMessage copyWith({bool? read}) => MeshMessage(
        box: box,
        rec: rec,
        from: from,
        dm: dm,
        text: text,
        receivedAt: receivedAt,
        read: read ?? this.read,
      );
}

/// The Broadcast channel's thread id.
const String kBroadcastThread = 'broadcast';

/// Where an outgoing message is (spec §6.5).
enum SendState {
  /// Accepted by the box; waiting for key exchange with the peer.
  queued,

  /// The box sent it. No receipt yet; a missing receipt stays here and is
  /// never shown as failed.
  sent,

  /// The peer's node decrypted it.
  delivered,

  /// The recipient opened it.
  read,

  /// The link dropped mid-send: it may or may not have gone out. "Unknown,
  /// check before resending".
  unknown,

  /// The box refused it (encrypt or radio failure).
  failed,
}

class OutgoingMessage {
  OutgoingMessage({
    required this.id,
    required this.to,
    required this.text,
    required this.at,
    this.state = SendState.queued,
    this.seq,
  });

  /// Local id.
  final String id;

  /// DM peer (16 hex), or null for a broadcast.
  final String? to;
  final String text;
  final DateTime at;
  SendState state;

  /// The box's message seq, the key receipts come back under.
  int? seq;

  String get thread => to ?? kBroadcastThread;
}

/// Message history on the head unit. cart_core's `MeshService` writes it
/// (inbox drain, sends, receipts); the Messages app reads it. The app
/// supplies a persistent implementation; [MemoryMessageStore] is the
/// in-memory one for tests and the simulator.
///
/// UI-agnostic on purpose: it knows threads, records and send states, not
/// screens.
abstract interface class MessageStore {
  /// Fires after every change.
  Stream<void> get changes;

  /// The drain cursor for [box] ("synced through"), 0 when never drained.
  int inboxCursor(String box);
  void setInboxCursor(String box, int highWater);

  /// Adds a drained record. Returns false (and keeps nothing) when the
  /// store already has `(box, rec)` for the same boot of the box.
  bool addInbound(MeshMessage m);

  void addOutgoing(OutgoingMessage m);
  void updateOutgoing(String id, SendState state, {int? seq});

  /// The outgoing message the box gave [seq] to [peer], if any.
  OutgoingMessage? outgoingBySeq(String peer, int seq);

  /// Marks a received message read on the head unit.
  void markRead(MeshMessage m);

  /// Unread received messages (`mesh.unread`).
  int get unread;

  /// The newest received message, for `mesh.last_sender`.
  MeshMessage? get latest;

  /// A petname for [nodeId] (`fav`), or null.
  String? nameOf(String nodeId);

  /// Every message of [thread], oldest first.
  List<Object> thread(String thread);
}

/// In-memory [MessageStore].
class MemoryMessageStore implements MessageStore {
  MemoryMessageStore({Map<String, String> names = const {}})
      : _names = Map.of(names);

  final Map<String, String> _names;
  final _changes = StreamController<void>.broadcast(sync: true);
  final Map<String, int> _cursors = {};
  final List<MeshMessage> inbound = [];
  final List<OutgoingMessage> outgoing = [];

  @override
  Stream<void> get changes => _changes.stream;

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  int inboxCursor(String box) => _cursors[box] ?? 0;

  @override
  void setInboxCursor(String box, int highWater) {
    _cursors[box] = highWater;
  }

  @override
  bool addInbound(MeshMessage m) {
    // A record pulled twice (the drain and the live line) never doubles.
    // After a box reboot the cursor resets and rec numbers start again, so
    // only a near-simultaneous same-text record counts as the same one.
    final dup = inbound.any((x) =>
        x.box == m.box &&
        x.rec == m.rec &&
        x.from == m.from &&
        x.text == m.text);
    if (dup) return false;
    inbound.add(m);
    _changed();
    return true;
  }

  @override
  void addOutgoing(OutgoingMessage m) {
    outgoing.add(m);
    _changed();
  }

  @override
  void updateOutgoing(String id, SendState state, {int? seq}) {
    for (final m in outgoing) {
      if (m.id != id) continue;
      m.state = state;
      if (seq != null) m.seq = seq;
      _changed();
    }
  }

  @override
  OutgoingMessage? outgoingBySeq(String peer, int seq) {
    for (final m in outgoing.reversed) {
      if (m.seq == seq && m.to == peer) return m;
    }
    return null;
  }

  @override
  void markRead(MeshMessage m) {
    final i = inbound.indexWhere((x) => x.box == m.box && x.rec == m.rec);
    if (i < 0 || inbound[i].read) return;
    inbound[i] = inbound[i].copyWith(read: true);
    _changed();
  }

  @override
  int get unread => inbound.where((m) => !m.read).length;

  @override
  MeshMessage? get latest => inbound.isEmpty ? null : inbound.last;

  @override
  String? nameOf(String nodeId) => _names[nodeId];

  @override
  List<Object> thread(String thread) {
    final all = <(DateTime, Object)>[
      for (final m in inbound)
        if (m.thread == thread) (m.receivedAt, m),
      for (final m in outgoing)
        if (m.thread == thread) (m.at, m),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final e in all) e.$2];
  }

  Future<void> dispose() => _changes.close();
}
