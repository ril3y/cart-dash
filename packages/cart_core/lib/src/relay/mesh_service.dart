import 'dart:async';
import 'dart:convert';

import 'package:bm2_client/bm2_client.dart'
    show
        CommandError,
        CommandLane,
        DmReceiptKind,
        InboxSnapshot,
        PendingDmAction,
        SendAckKind,
        parseDmReceiptsPolicy,
        parseInboxSince,
        parsePeersJson,
        parseSendAck;
import 'package:vehicle_bus/vehicle_bus.dart';

import 'accessory_service.dart' show RelayBoxGate;
import 'console_guard.dart';
import 'mesh_node_session.dart';
import 'message_store.dart';
import 'ports.dart';

/// Messaging over the relay box's mesh radio: the [MeshMessagePort] behind
/// the Messages app (docs/specs/2026-10-27-messages-app.md §8, relay spec
/// §6.5). It is the only writer of the [MessageStore]:
///
/// - **Drain.** A live `[DM]`/`[BC]` line or `[EVT] INBOX.RX` only
///   triggers `inbox since <cursor>`; rows come from the drain, so a line
///   and its record are never stored twice. The cursor moves to
///   `highWater` per bound box.
/// - **Restarts.** `highWater` below the cursor means the box restarted:
///   a new epoch, cursor 0, queued DMs go Not sent (its queue is RAM-only),
///   and the first drain of the epoch skips records matching one already
///   stored (same conversation, sender and body within 2 minutes). A
///   detach alone does not start an epoch: native USB re-enumerates on a
///   cable glitch while the box keeps its inbox and record numbers.
/// - **Gaps.** A drain whose first record is past `cursor + 1` adds a gap
///   row ("up to N messages were missed").
/// - **Time.** Rows are stamped at the drain; a catch-up drain spaces them
///   by the box's `rxMs` and marks them approximate.
/// - **Sends** go Sending, then Sent / Queued / Not sent by the ack,
///   Unknown when the link drops before it; the FIFO pending flush moves
///   the oldest Queued; receipts only upgrade (held 30 s when they beat
///   their own ack).
/// - **Read state** is the head unit's; `inbox read <rec>` goes per
///   record of the current epoch, never the bare mark-all.
/// - **Bus:** `mesh.link`, `mesh.unread` (DMs), `mesh.unread_broadcast`,
///   `mesh.last_sender` (newest DM sender), `mesh.peers`. Never a body.
class MeshService implements MeshMessagePort {
  MeshService({
    required RelayBoxGate box,
    required ConsoleGuard guard,
    required BusWriter writer,
    required MessageStore store,
    required SignalQuality quality,
    required DateTime Function() clock,
    required String Function() boxId,
    required String Function() relayLink,
    MeshSelf? Function()? self,
  })  : _box = box,
        _guard = guard,
        _writer = writer,
        _store = store,
        _quality = quality,
        _now = clock,
        _boxId = boxId,
        _relayLink = relayLink,
        _self = self ?? (() => null);

  final RelayBoxGate _box;
  final ConsoleGuard _guard;
  final BusWriter _writer;
  final MessageStore _store;
  final SignalQuality _quality;
  final DateTime Function() _now;
  final String Function() _boxId;
  final String Function() _relayLink;
  final MeshSelf? Function() _self;

  static const Duration peersEvery = Duration(seconds: 10);

  /// A receipt that beat its own ack waits this long for it.
  static const Duration receiptHold = Duration(seconds: 30);

  /// The favourites the box holds (`FAVORITES_CAPACITY`).
  static const int boxFavourites = 16;

  static const String source = 'relay.mesh';

  final _inbound = StreamController<MeshInbound>.broadcast(sync: true);
  StreamSubscription<void>? _storeSub;
  Timer? _peersTimer;
  List<MeshPeer> _peers = const [];
  bool _draining = false;
  bool _drainAgain = false;
  bool _liveDrain = false;

  /// The next drain is the first of a new epoch (re-drain dedup applies).
  bool _freshEpoch = false;

  /// `(epoch, rec)` already marked read on the box this session.
  final Set<(int, int)> _boxRead = {};

  /// Receipts that arrived before their ack, by `peer|seq`.
  final Map<String, (DmReceiptKind, DateTime)> _early = {};

  @override
  MessageView get view => _store;

  @override
  Stream<MeshInbound> get inbound => _inbound.stream;

  @override
  List<MeshPeer> get peers => _peers;

  @override
  MeshSelf? get self => _self();

  @override
  String get link {
    final l = _relayLink();
    return l == 'ready' && _quality == SignalQuality.sim ? 'sim' : l;
  }

  void start() {
    _storeSub = _store.changes.listen((_) => _publishSummary());
    _publishSummary();
  }

  Future<void> stop() async {
    _peersTimer?.cancel();
    unawaited(_storeSub?.cancel());
    unawaited(_inbound.close());
  }

  // ---- lifecycle (called by RelayBox) ------------------------------------

  /// READY and bound: drain, then keep `peers` fresh.
  Future<void> onReady() async {
    _put(Keys.meshLink, 'ready');
    _peersTimer?.cancel();
    _peersTimer = Timer.periodic(peersEvery, (_) => unawaited(_pollPeers()));
    unawaited(_pollPeers());
    await drain();
  }

  void onLost({required bool off}) {
    _peersTimer?.cancel();
    _peersTimer = null;
    _put(Keys.meshLink, off ? 'off' : 'offline');
  }

  void onEvent(MeshSessionEvent e) {
    switch (e) {
      case MessageArrived() || InboxChanged():
        _liveDrain = true;
        unawaited(drain());
      case ReceiptArrived(:final receipt):
        _onReceipt(receipt.peer.hex, receipt.seq, receipt.kind);
      case PendingFlushed(:final action):
        _onPendingFlush(action);
      default:
        break;
    }
  }

  // ---- drain -------------------------------------------------------------

  Future<InboxSnapshot?> _inboxSince(int cursor) async =>
      parseInboxSince((await _box.session!
              .run(_guard.inboxSince(cursor), lane: CommandLane.poll))
          .lines);

  /// `inbox since <cursor>` into the store (see the class doc).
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
        final live = _liveDrain;
        _liveDrain = false;
        final box = _boxId();
        var sync = _store.sync(box) ??
            InboxSync(box: box, epoch: 0, cursor: 0, highWater: 0);
        var snap = await _inboxSince(sync.cursor);
        if (snap == null) return;
        if (snap.highWater < sync.cursor) {
          sync = _newEpoch(sync);
          snap = await _inboxSince(0);
          if (snap == null) return;
        }
        _ingest(snap, sync, live: live);
        _store.setSync(InboxSync(
            box: box,
            epoch: sync.epoch,
            cursor: snap.highWater,
            highWater: snap.highWater));
        _freshEpoch = false;
      } while (_drainAgain);
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    } finally {
      _draining = false;
    }
  }

  /// The box restarted: a new epoch from record 0; anything still queued
  /// on it is gone.
  InboxSync _newEpoch(InboxSync was) {
    _freshEpoch = true;
    _boxRead.clear();
    for (final m in _store.outbound(state: SendState.queued)) {
      _store.update(m.id,
          state: SendState.notSent, hint: 'relay box restarted');
    }
    return InboxSync(
        box: was.box, epoch: was.epoch + 1, cursor: 0, highWater: 0);
  }

  void _ingest(InboxSnapshot snap, InboxSync sync, {required bool live}) {
    final records = snap.messages;
    if (records.isEmpty) return;
    final now = _now();
    final first = records.first.rec;
    if (first > sync.cursor + 1) {
      final missed = first - sync.cursor - 1;
      _store.add(MeshMessage(
          conv: kEveryone,
          dir: MessageDir.gap,
          body: 'Up to $missed message${missed == 1 ? '' : 's'} may be '
              'missing here (the relay box keeps only its last 32)',
          at: now.subtract(const Duration(milliseconds: 1)),
          box: sync.box,
          epoch: sync.epoch));
    }
    // A live line drains one record at about its own time; a catch-up
    // drain spaces records by the box's clock and says they are estimates.
    final approx = !live || records.length > 1;
    final lastRx = records.last.rxMs;
    for (final r in records) {
      final from = r.from.hex;
      final conv = r.isDm ? dmConversation(from) : kEveryone;
      final at = approx
          ? now.subtract(
              Duration(milliseconds: (lastRx - r.rxMs).clamp(0, 1 << 31)))
          : now;
      if (_freshEpoch &&
          _store.hasSimilar(conv: conv, peer: from, body: r.text, around: at)) {
        continue;
      }
      final id = _store.add(MeshMessage(
          conv: conv,
          dir: MessageDir.inbound,
          peer: from,
          body: r.text,
          at: at,
          atApprox: approx,
          box: sync.box,
          epoch: sync.epoch,
          rec: r.rec));
      if (id == 0) continue;
      final name = _store.petname(from);
      if (!_inbound.isClosed) {
        _inbound.add(MeshInbound(
            id: id,
            conv: conv,
            from: from,
            dm: r.isDm,
            petname: name?.name,
            starred: name?.starred ?? false));
      }
    }
  }

  Future<void> _pollPeers() async {
    if (!_box.canCommand) return;
    try {
      final r = await _box.session!
          .run(_guard.session('peers'), lane: CommandLane.poll);
      final now = _now();
      _peers = [
        for (final p in parsePeersJson(r.lines.join(), now))
          MeshPeer(p.id.hex, score: p.score, rssi: p.rssi, heardAt: now),
      ];
      _put(Keys.meshPeers, _peers.length);
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    }
  }

  // ---- sends -------------------------------------------------------------

  @override
  String? get sendBlockedReason => switch (_relayLink()) {
        _ when _box.canCommand => null,
        'yielded' => 'Another device has the relay box',
        _ => 'Relay box offline, not sent',
      };

  @override
  SanitizedText preview(String text) => sanitizeMessage(text);

  @override
  Future<int> send(String conv, String text) async {
    final blocked = sendBlockedReason;
    if (blocked != null) throw MeshSendBlocked(blocked);
    final peer = conv == kEveryone
        ? null
        : conv.startsWith('dm:')
            ? conv.substring(3).toUpperCase()
            : throw MeshSendBlocked('unknown conversation "$conv"');
    final GuardedLine line;
    try {
      line = peer == null ? _guard.send(text) : _guard.dmSend(peer, text);
    } on ConsoleRefused catch (e) {
      throw MeshSendBlocked(e.reason);
    }
    final id = _store.add(MeshMessage(
        conv: conv,
        dir: MessageDir.outbound,
        peer: peer,
        body: sanitizeMessage(text).text,
        at: _now(),
        state: SendState.sending));
    await _write(id, line, dm: peer != null);
    return id;
  }

  Future<void> _write(int id, GuardedLine line, {required bool dm}) async {
    try {
      final r = await _box.session!.run(line);
      final acks = r.lines.map(parseSendAck).nonNulls;
      final ack = acks.isEmpty ? null : acks.last;
      final (state, hint) = switch (ack?.kind) {
        SendAckKind.sent => (SendState.sent, null),
        SendAckKind.queuedOnNode => (SendState.queued, null),
        SendAckKind.failed => (SendState.notSent, ack?.detail),
        // A reply with no ack shape: it reached the box; call it sent.
        null => (SendState.sent, null),
      };
      // seq 0 is the node's "untracked": no receipt will ever come.
      final seq = dm && (ack?.seq ?? 0) > 0 ? ack!.seq : null;
      _store.update(id, state: state, seq: seq, hint: hint);
      if (seq != null) _applyEarlyReceipt(id);
    } on SessionNotReady catch (e) {
      // Nothing went out.
      _store.update(id, state: SendState.notSent, hint: e.reason);
    } on CommandError {
      // A timeout, detach or reboot after the write: it may have gone out.
      _store.update(id, state: SendState.unknown);
    }
  }

  @override
  Future<int> resend(int id, {bool confirmed = false}) async {
    final m = _store.message(id);
    if (m == null || m.dir != MessageDir.outbound) {
      throw const MeshSendBlocked('no such message');
    }
    switch (m.state) {
      case SendState.notSent:
        break;
      case SendState.unknown when confirmed:
        break;
      case SendState.unknown:
        throw const MeshSendBlocked('It may already have gone out: hold to '
            'send again');
      default:
        throw const MeshSendBlocked('already sent');
    }
    return send(m.conv, m.body);
  }

  void _onPendingFlush(PendingDmAction action) {
    final queued = _store.outbound(state: SendState.queued);
    if (queued.isEmpty) return;
    final oldest = queued.first;
    switch (action) {
      case PendingDmAction.sent:
        _store.update(oldest.id, state: SendState.sent);
        _applyEarlyReceipt(oldest.id);
      case PendingDmAction.dropped:
        _store.update(oldest.id,
            state: SendState.notSent, hint: 'the relay box dropped it');
      case PendingDmAction.requeued:
        break;
    }
  }

  void _onReceipt(String peer, int seq, DmReceiptKind kind) {
    final m = _store.outboundBySeq(peer, seq);
    if (m == null || m.state == SendState.sending) {
      _early['$peer|$seq'] = (kind, _now());
      return;
    }
    _upgrade(m, kind);
  }

  void _applyEarlyReceipt(int id) {
    final m = _store.message(id);
    final seq = m?.seq;
    if (m == null || seq == null) return;
    final early = _early.remove('${m.peer}|$seq');
    if (early == null) return;
    final (kind, at) = early;
    if (_now().difference(at) > receiptHold) return;
    _upgrade(m, kind);
  }

  void _upgrade(MeshMessage m, DmReceiptKind kind) {
    final next =
        kind == DmReceiptKind.read ? SendState.read : SendState.delivered;
    // Only forward, and never from a state with no ack yet.
    final now = m.state;
    if (now == null || now.rank == 0 && now != SendState.queued) return;
    if (next.rank <= now.rank) return;
    _store.update(m.id, state: next);
  }

  // ---- read state, petnames, receipts ------------------------------------

  @override
  Future<void> markRead(String conv, DateTime through) async {
    _store.setLastRead(conv, through);
    final box = _boxId();
    final epoch = _store.sync(box)?.epoch ?? 0;
    if (!_box.canCommand) return;
    for (final m in _store.thread(conv, limit: 1 << 20)) {
      final rec = m.rec;
      if (m.dir != MessageDir.inbound ||
          rec == null ||
          m.box != box ||
          m.epoch != epoch ||
          m.at.isAfter(through) ||
          !_boxRead.add((epoch, rec))) {
        continue;
      }
      if (!await _boxReadOne(epoch, rec)) return;
    }
  }

  @override
  Future<void> markHeard(int id) async {
    final m = _store.message(id);
    if (m == null || m.dir != MessageDir.inbound) return;
    _store.markMessageRead(id);
    final rec = m.rec;
    final box = _boxId();
    final epoch = _store.sync(box)?.epoch ?? 0;
    if (!_box.canCommand ||
        rec == null ||
        m.box != box ||
        m.epoch != epoch ||
        !_boxRead.add((epoch, rec))) {
      return;
    }
    await _boxReadOne(epoch, rec);
  }

  /// `inbox read <rec>` (already noted in [_boxRead]); a failure forgets
  /// the note so a later read sends it again. False when it failed.
  Future<bool> _boxReadOne(int epoch, int rec) async {
    try {
      await _box.session!.run(_guard.inboxRead(rec), lane: CommandLane.poll);
      return true;
    } on SessionNotReady {
      _boxRead.remove((epoch, rec));
      return false;
    } on CommandError {
      _boxRead.remove((epoch, rec));
      return false;
    }
  }

  @override
  Future<void> setPetname(String node, String? name,
      {bool starred = false}) async {
    final id = node.toUpperCase();
    final n = name == null ? null : sanitizeMessage(name).text.trim();
    if (n == null || n.isEmpty) {
      _store.removePetname(id);
      await _mirror(() => _guard.favDel(id));
      return;
    }
    if (n.length > kMaxPetnameLength) {
      throw const ConsoleRefused(
          'petname must be 1-$kMaxPetnameLength characters');
    }
    _store.setPetname(Petname(id, n, starred: starred));
    if (_store.petnames.length <= boxFavourites) {
      await _mirror(() => _guard.favAdd(id, n));
    }
  }

  Future<void> _mirror(GuardedLine Function() line) async {
    if (!_box.canCommand) return;
    try {
      await _box.session!.run(line(), lane: CommandLane.poll);
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    }
  }

  @override
  Future<int> importPetnames() async {
    if (!_box.canCommand) return 0;
    try {
      final r = await _box.session!.run(_guard.favList());
      var added = 0;
      for (final l in r.lines) {
        if (!l.trim().startsWith('{')) continue;
        final j = jsonDecode(l);
        if (j is! Map<String, Object?> || j['favorites'] is! List) continue;
        for (final f in j['favorites']! as List) {
          if (f is! Map<String, Object?>) continue;
          final node = f['nodeId'], name = f['name'];
          if (node is! String || name is! String) continue;
          if (_store.petname(node) != null) continue;
          final n = sanitizeMessage(name).text.trim();
          if (n.isEmpty) continue;
          _store.setPetname(Petname(
              node.toUpperCase(),
              n.length > kMaxPetnameLength
                  ? n.substring(0, kMaxPetnameLength)
                  : n,
              starred: f['notifyLoud'] == true));
          added++;
        }
      }
      return added;
    } on SessionNotReady {
      return 0;
    } on CommandError {
      return 0;
    } on FormatException {
      return 0;
    }
  }

  @override
  Future<ReceiptPolicy> receiptPolicy() => _receipts(_guard.dmReceipts());

  @override
  Future<ReceiptPolicy> setReadReceipts(bool on) async {
    await _receipts(_guard.dmReceipts(read: on));
    return receiptPolicy();
  }

  Future<ReceiptPolicy> _receipts(GuardedLine line) async {
    if (!_box.canCommand) {
      return ReceiptPolicy(error: sendBlockedReason ?? 'offline');
    }
    try {
      final p = parseDmReceiptsPolicy((await _box.session!.run(line)).lines);
      return ReceiptPolicy(read: p.read, delivery: p.delivery, error: p.error);
    } on SessionNotReady catch (e) {
      return ReceiptPolicy(error: e.reason);
    } on CommandError catch (e) {
      return ReceiptPolicy(error: e.message);
    }
  }

  @override
  void setDraft(String conv, String? draft) => _store.setDraft(conv, draft);

  // ---- summary -----------------------------------------------------------

  void _publishSummary() {
    _put(Keys.meshUnread, _store.unreadDms);
    _put(Keys.meshUnreadBroadcast, _store.unreadBroadcast);
    MeshMessage? newest;
    for (final c in _store.conversations()) {
      if (!c.conv.startsWith('dm:')) continue;
      for (final m in _store.thread(c.conv, limit: 20).reversed) {
        if (m.dir != MessageDir.inbound) continue;
        if (newest == null || m.at.isAfter(newest.at)) newest = m;
        break;
      }
    }
    final from = newest?.peer;
    _put(
        Keys.meshLastSender,
        from == null
            ? null
            : _store.petname(from)?.name ?? from.substring(0, 8));
  }

  void _put(String key, Object? value) =>
      _writer.put(key, value, quality: _quality, source: source, at: _now());
}
