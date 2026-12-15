import 'dart:async';

// Message history on the head unit (docs/specs/2026-10-27-messages-app.md
// §8.1-8.5). MeshService is the only writer; the Messages app reads a
// read-only MessageView. The app supplies the persistent store
// (SqliteMessageStore); MemoryMessageStore here is for tests and the sim.

/// The Everyone (broadcast) conversation id.
const String kEveryone = 'all';

/// A DM conversation's id: `dm:<16 hex>`.
String dmConversation(String node) => 'dm:${node.toUpperCase()}';

enum MessageDir {
  inbound,
  outbound,

  /// A gap marker: the box evicted records the dash never saw
  /// ("Some messages may be missing here").
  gap,
}

/// Where an outgoing message is (messages spec §4.4). A missing receipt is
/// never a state change: Sent stays Sent.
enum SendState {
  /// Written to the box, no ack yet.
  sending,

  /// The box parked a DM while it exchanges keys with the peer.
  queued,

  /// The box sent it (our node transmitted; nothing about the peer).
  sent,

  /// The peer's node decrypted it.
  delivered,

  /// The recipient opened it.
  read,

  /// The link dropped after the write and before the ack: it may have
  /// gone out. "Unknown, check before resending".
  unknown,

  /// The box refused it, dropped a queued DM, or restarted while it was
  /// queued (its queue is RAM-only).
  notSent;

  /// Receipts only ever move a message forward.
  int get rank => switch (this) {
        sending || queued || unknown || notSent => 0,
        sent => 1,
        delivered => 2,
        read => 3,
      };
}

/// One row of the `messages` table (messages spec §8.2).
class MeshMessage {
  const MeshMessage({
    this.id = 0,
    required this.conv,
    required this.dir,
    required this.body,
    required this.at,
    this.peer,
    this.atApprox = false,
    this.state,
    this.hint,
    this.seq,
    this.box,
    this.epoch = 0,
    this.rec,
  });

  /// Row id (0 before the store assigns one).
  final int id;

  /// [kEveryone] or `dm:<16hex>`.
  final String conv;
  final MessageDir dir;

  /// The other node: the sender (inbound) or the DM peer (outbound); null
  /// for our own broadcasts and gap rows.
  final String? peer;

  /// Printable text as the firmware delivered it (inbound) or as sanitized
  /// for the wire (outbound). Shown as plain text, nothing acted on.
  final String body;

  /// Head-unit time: of the drain for inbound (spaced by the box's `rxMs`
  /// in a catch-up drain), of the write for outbound.
  final DateTime at;

  /// [at] was estimated (a catch-up drain): shown as `~9:12`.
  final bool atApprox;

  /// Outbound only.
  final SendState? state;

  /// Why a message is Not sent (or other detail), for the long form.
  final String? hint;

  /// The box's seq from the `dm send` ack: receipts come back under it.
  final int? seq;

  /// The bound box's node id (inbound and gap rows).
  final String? box;

  /// The box boot this record belongs to (record numbers restart with it).
  final int epoch;

  /// The box's inbox record number (inbound).
  final int? rec;

  bool get isDm => conv.startsWith('dm:');

  MeshMessage copyWith({int? id, SendState? state, int? seq, String? hint}) =>
      MeshMessage(
        id: id ?? this.id,
        conv: conv,
        dir: dir,
        body: body,
        at: at,
        peer: peer,
        atApprox: atApprox,
        state: state ?? this.state,
        hint: hint ?? this.hint,
        seq: seq ?? this.seq,
        box: box,
        epoch: epoch,
        rec: rec,
      );

  @override
  String toString() => 'MeshMessage(#$id $conv ${dir.name}'
      '${state == null ? '' : ' ${state!.name}'}'
      '${rec == null ? '' : ' rec=$rec/$epoch'})';
}

/// One row of `conversations`, with its unread count.
class Conversation {
  const Conversation({
    required this.conv,
    required this.lastAt,
    this.lastReadAt,
    this.draft,
    this.muted = false,
    this.unread = 0,
  });
  final String conv;
  final DateTime lastAt;
  final DateTime? lastReadAt;
  final String? draft;
  final bool muted;

  /// Inbound rows newer than [lastReadAt].
  final int unread;
}

/// The owner's name for a node (1-19 printable ASCII), and whether its
/// broadcasts may banner.
class Petname {
  const Petname(this.node, this.name, {this.starred = false});
  final String node;
  final String name;
  final bool starred;
}

/// The drain position for one bound box (`sync` table).
class InboxSync {
  const InboxSync(
      {required this.box,
      required this.epoch,
      required this.cursor,
      required this.highWater});
  final String box;
  final int epoch;
  final int cursor;
  final int highWater;
}

/// What the Messages app may read (messages spec §8.1): nothing here
/// writes.
abstract interface class MessageView {
  /// Fires after every change.
  Stream<void> get changes;

  /// Every conversation, newest activity first (Everyone included once it
  /// has a row).
  List<Conversation> conversations();

  /// [conv]'s rows, oldest first: the [limit] newest, or those before
  /// [beforeId] (paging back).
  List<MeshMessage> thread(String conv, {int? beforeId, int limit = 50});

  MeshMessage? message(int id);

  /// [conv]'s unread inbound rows that Hear may speak, oldest first (by
  /// time, then id), at most [limit]: DMs, and broadcasts only from nodes
  /// with a petname (an unknown broadcaster is never read aloud, and is
  /// skipped rather than blocking the rows after it).
  List<MeshMessage> unreadForHear(String conv, {int limit = 5});

  /// Unread: inbound, newer than its conversation's read-through time and
  /// not read on its own ([MessageStore.markMessageRead]).
  bool isUnread(MeshMessage m);

  /// Unread inbound DMs (`mesh.unread`) ...
  int get unreadDms;

  /// ... and unread broadcasts (`mesh.unread_broadcast`).
  int get unreadBroadcast;

  Petname? petname(String node);
  List<Petname> get petnames;
}

/// Message history, written only by `MeshService` (messages spec §8.1).
/// The app persists it (SQLite); [MemoryMessageStore] keeps it in memory.
abstract interface class MessageStore implements MessageView {
  InboxSync? sync(String box);
  void setSync(InboxSync sync);

  /// Stores [m] and returns its new id; returns 0 (and keeps nothing)
  /// when an inbound row with the same `(box, epoch, rec)` exists.
  int add(MeshMessage m);

  void update(int id, {SendState? state, int? seq, String? hint});

  /// An inbound row in [conv] from [peer] with [body] within [within] of
  /// [around] (the re-drain dedup after a guessed restart, §8.3).
  bool hasSimilar(
      {required String conv,
      required String? peer,
      required String body,
      required DateTime around,
      Duration within = const Duration(minutes: 2)});

  /// Outbound rows, optionally only those in [state], oldest first.
  List<MeshMessage> outbound({SendState? state});

  /// The outbound DM to [peer] the box gave [seq].
  MeshMessage? outboundBySeq(String peer, int seq);

  void setLastRead(String conv, DateTime through);

  /// Marks the one inbound row [id] read, leaving its conversation's
  /// read-through time (and every other row) alone. Durable; repeating it
  /// changes nothing.
  void markMessageRead(int id);
  void setPetname(Petname p);
  void removePetname(String node);
  void setDraft(String conv, String? draft);
}

/// In-memory [MessageStore].
class MemoryMessageStore implements MessageStore {
  MemoryMessageStore({Iterable<Petname> petnames = const []}) {
    for (final p in petnames) {
      _names[p.node.toUpperCase()] = p;
    }
  }

  final _changes = StreamController<void>.broadcast(sync: true);
  final List<MeshMessage> _rows = [];
  final Map<String, InboxSync> _sync = {};
  final Map<String, Petname> _names = {};
  final Map<String, DateTime> _lastRead = {};
  final Set<int> _readIds = {};
  final Map<String, String> _drafts = {};
  int _next = 0;

  /// Every row, in insertion order (tests).
  List<MeshMessage> get rows => List.unmodifiable(_rows);

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Stream<void> get changes => _changes.stream;

  @override
  InboxSync? sync(String box) => _sync[box];

  @override
  void setSync(InboxSync sync) => _sync[sync.box] = sync;

  @override
  int add(MeshMessage m) {
    if (m.dir == MessageDir.inbound && m.rec != null) {
      final dup = _rows.any((x) =>
          x.dir == MessageDir.inbound &&
          x.box == m.box &&
          x.epoch == m.epoch &&
          x.rec == m.rec);
      if (dup) return 0;
    }
    final row = m.copyWith(id: ++_next);
    _rows.add(row);
    _changed();
    return row.id;
  }

  @override
  void update(int id, {SendState? state, int? seq, String? hint}) {
    final i = _rows.indexWhere((r) => r.id == id);
    if (i < 0) return;
    _rows[i] = _rows[i].copyWith(state: state, seq: seq, hint: hint);
    _changed();
  }

  @override
  bool hasSimilar(
          {required String conv,
          required String? peer,
          required String body,
          required DateTime around,
          Duration within = const Duration(minutes: 2)}) =>
      _rows.any((r) =>
          r.dir == MessageDir.inbound &&
          r.conv == conv &&
          r.peer == peer &&
          r.body == body &&
          r.at.difference(around).abs() <= within);

  @override
  List<MeshMessage> outbound({SendState? state}) => [
        for (final r in _rows)
          if (r.dir == MessageDir.outbound &&
              (state == null || r.state == state))
            r
      ];

  @override
  MeshMessage? outboundBySeq(String peer, int seq) {
    for (final r in _rows.reversed) {
      if (r.dir == MessageDir.outbound && r.seq == seq && r.peer == peer) {
        return r;
      }
    }
    return null;
  }

  @override
  void setLastRead(String conv, DateTime through) {
    final was = _lastRead[conv];
    if (was != null && !through.isAfter(was)) return;
    _lastRead[conv] = through;
    _changed();
  }

  @override
  void markMessageRead(int id) {
    final m = message(id);
    if (m == null || m.dir != MessageDir.inbound) return;
    if (!_readIds.add(id)) return;
    _changed();
  }

  @override
  bool isUnread(MeshMessage m) {
    if (m.dir != MessageDir.inbound || _readIds.contains(m.id)) return false;
    final read = _lastRead[m.conv];
    return read == null || m.at.isAfter(read);
  }

  @override
  List<MeshMessage> unreadForHear(String conv, {int limit = 5}) {
    final rows = [
      for (final r in _rows)
        if (r.conv == conv &&
            isUnread(r) &&
            (r.isDm || petname(r.peer ?? '') != null))
          r
    ]..sort((a, b) {
        final c = a.at.compareTo(b.at);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    return rows.length <= limit ? rows : rows.sublist(0, limit);
  }

  @override
  void setPetname(Petname p) {
    _names[p.node.toUpperCase()] = p;
    _changed();
  }

  @override
  void removePetname(String node) {
    if (_names.remove(node) != null) _changed();
  }

  @override
  void setDraft(String conv, String? draft) {
    if (draft == null || draft.isEmpty) {
      _drafts.remove(conv);
    } else {
      _drafts[conv] = draft;
    }
    _changed();
  }

  int _unread(String conv) =>
      _rows.where((r) => r.conv == conv && isUnread(r)).length;

  @override
  List<Conversation> conversations() {
    final last = <String, DateTime>{};
    for (final r in _rows) {
      final t = last[r.conv];
      if (t == null || r.at.isAfter(t)) last[r.conv] = r.at;
    }
    return [
      for (final e in last.entries)
        Conversation(
            conv: e.key,
            lastAt: e.value,
            lastReadAt: _lastRead[e.key],
            draft: _drafts[e.key],
            unread: _unread(e.key)),
    ]..sort((a, b) => b.lastAt.compareTo(a.lastAt));
  }

  @override
  List<MeshMessage> thread(String conv, {int? beforeId, int limit = 50}) {
    final all = [
      for (final r in _rows)
        if (r.conv == conv && (beforeId == null || r.id < beforeId)) r
    ]..sort((a, b) => a.at.compareTo(b.at));
    return all.length <= limit ? all : all.sublist(all.length - limit);
  }

  @override
  MeshMessage? message(int id) {
    for (final r in _rows) {
      if (r.id == id) return r;
    }
    return null;
  }

  @override
  int get unreadDms => {
        for (final r in _rows)
          if (r.isDm) r.conv
      }.fold(0, (n, c) => n + _unread(c));

  @override
  int get unreadBroadcast => _unread(kEveryone);

  @override
  Petname? petname(String node) => _names[node.toUpperCase()];

  @override
  List<Petname> get petnames => List.unmodifiable(_names.values);

  Future<void> dispose() => _changes.close();
}
