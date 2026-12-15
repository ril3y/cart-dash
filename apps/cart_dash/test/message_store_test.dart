// The MessageStore contract (docs/specs/2026-10-27-messages-app.md §8.2),
// run against cart_core's in-memory store and the app's SQLite one, plus
// the SQLite store's own retention (§8.7) and persistence.
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/messages/sqlite_message_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

final t0 = DateTime(2026, 10, 27, 9);
const peer = '89E23971C06E3B42';
const box = 'CA27DA5B0C5E0001';

MeshMessage inbound(String conv, String body, DateTime at,
        {int? rec, String from = peer, int epoch = 0}) =>
    MeshMessage(
        conv: conv,
        dir: MessageDir.inbound,
        peer: from,
        body: body,
        at: at,
        box: box,
        epoch: epoch,
        rec: rec);

void contract(String name, MessageStore Function() make) {
  group(name, () {
    late MessageStore s;
    setUp(() => s = make());

    test('rows, threads and conversations', () {
      final dm = dmConversation(peer);
      expect(s.add(inbound(dm, 'hi', t0, rec: 1)), greaterThan(0));
      expect(
          s.add(inbound(kEveryone, 'all', t0.add(const Duration(minutes: 1)),
              rec: 2)),
          greaterThan(0));
      final out = s.add(MeshMessage(
          conv: dm,
          dir: MessageDir.outbound,
          peer: peer,
          body: 'yo',
          at: t0.add(const Duration(minutes: 2)),
          state: SendState.sending));
      expect(s.thread(dm).map((m) => m.body), ['hi', 'yo']);
      expect(s.conversations().map((c) => c.conv), [dm, kEveryone],
          reason: 'newest activity first');
      expect(s.message(out)?.state, SendState.sending);
      s.update(out, state: SendState.sent, seq: 7);
      expect(s.message(out)?.state, SendState.sent);
      expect(s.outboundBySeq(peer, 7)?.id, out);
      expect(s.outbound(state: SendState.sent).single.id, out);
      expect(s.outbound(state: SendState.queued), isEmpty);
    });

    test('a record is stored once per box boot', () {
      final dm = dmConversation(peer);
      expect(s.add(inbound(dm, 'hi', t0, rec: 1)), greaterThan(0));
      expect(s.add(inbound(dm, 'hi', t0, rec: 1)), 0);
      expect(s.add(inbound(dm, 'hi', t0, rec: 1, epoch: 1)), greaterThan(0));
      expect(s.thread(dm), hasLength(2));
    });

    test('unread counts follow the last-read time; outbound never counts', () {
      final dm = dmConversation(peer);
      s.add(inbound(dm, 'a', t0, rec: 1));
      s.add(inbound(dm, 'b', t0.add(const Duration(minutes: 1)), rec: 2));
      s.add(inbound(kEveryone, 'c', t0, rec: 3));
      s.add(MeshMessage(
          conv: dm,
          dir: MessageDir.outbound,
          peer: peer,
          body: 'me',
          at: t0.add(const Duration(minutes: 5)),
          state: SendState.sent));
      expect((s.unreadDms, s.unreadBroadcast), (2, 1));
      s.setLastRead(dm, t0);
      expect(s.unreadDms, 1);
      s.setLastRead(dm, t0.subtract(const Duration(hours: 1)));
      expect(s.unreadDms, 1, reason: 'last-read never moves back');
      expect(s.conversations().firstWhere((c) => c.conv == dm).unread, 1);
    });

    test('re-drain dedup window', () {
      final dm = dmConversation(peer);
      s.add(inbound(dm, 'same', t0, rec: 1));
      expect(
          s.hasSimilar(
              conv: dm,
              peer: peer,
              body: 'same',
              around: t0.add(const Duration(seconds: 90))),
          isTrue);
      expect(
          s.hasSimilar(
              conv: dm,
              peer: peer,
              body: 'same',
              around: t0.add(const Duration(minutes: 3))),
          isFalse);
    });

    test('petnames, drafts and sync', () {
      s.setPetname(const Petname('89e23971c06e3b42', 'Maria', starred: true));
      expect(s.petname(peer)?.name, 'Maria');
      expect(s.petname(peer)?.starred, isTrue);
      s.removePetname(peer);
      expect(s.petname(peer), isNull);
      s.setSync(const InboxSync(box: box, epoch: 2, cursor: 9, highWater: 9));
      expect(s.sync(box)?.cursor, 9);
      final dm = dmConversation(peer);
      s.add(inbound(dm, 'x', t0, rec: 1));
      s.setDraft(dm, 'half a th');
      expect(s.conversations().single.draft, 'half a th');
    });

    test('paging back', () {
      final dm = dmConversation(peer);
      for (var i = 0; i < 10; i++) {
        s.add(inbound(dm, 'm$i', t0.add(Duration(minutes: i)), rec: i + 1));
      }
      final last = s.thread(dm, limit: 4);
      expect(last.map((m) => m.body), ['m6', 'm7', 'm8', 'm9']);
      expect(s.thread(dm, beforeId: last.first.id, limit: 2).map((m) => m.body),
          ['m4', 'm5']);
    });
  });
}

void main() {
  contract('MemoryMessageStore', MemoryMessageStore.new);
  contract(
      'SqliteMessageStore', () => SqliteMessageStore.memory(clock: () => t0));

  group('SqliteMessageStore', () {
    test('retention: broadcasts 30 days, DMs a year', () {
      var now = t0;
      final s = SqliteMessageStore.memory(clock: () => now);
      final dm = dmConversation(peer);
      s.add(inbound(kEveryone, 'old bc', t0.subtract(const Duration(days: 31)),
          rec: 1));
      s.add(inbound(kEveryone, 'new bc', t0.subtract(const Duration(days: 29)),
          rec: 2));
      s.add(inbound(dm, 'old dm', t0.subtract(const Duration(days: 366)),
          rec: 3));
      s.add(inbound(dm, 'new dm', t0.subtract(const Duration(days: 300)),
          rec: 4));
      s.prune();
      expect(s.thread(kEveryone).map((m) => m.body), ['new bc']);
      expect(s.thread(dm).map((m) => m.body), ['new dm']);
      now = t0.add(const Duration(days: 2));
      s.prune();
      expect(s.thread(kEveryone), isEmpty);
    });

    test('survives a reopen', () async {
      final dir = Directory.systemTemp.createTempSync('messages');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/messages.db';
      final a = SqliteMessageStore.open(path, clock: () => t0);
      final dm = dmConversation(peer);
      a.add(inbound(dm, 'kept', t0, rec: 1));
      a.setPetname(const Petname(peer, 'Maria'));
      a.setLastRead(dm, t0);
      await a.close();
      final b = SqliteMessageStore.open(path, clock: () => t0);
      expect(b.thread(dm).single.body, 'kept');
      expect(b.petname(peer)?.name, 'Maria');
      expect(b.unreadDms, 0);
      await b.close();
    });

    test(
        'review 2026-12-14 (Codex probe) v1 prefix and exact heard IDs '
        'survive reopen with tied times and a skipped broadcaster', () async {
      final dir = Directory.systemTemp.createTempSync('messages-v1');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/messages.db';
      // Create an actual v1 database with the original tables and no heard column.
      final db = sqlite3.open(path);
      db.execute('''
        CREATE TABLE messages(id INTEGER PRIMARY KEY AUTOINCREMENT, conv TEXT NOT NULL,
        dir TEXT NOT NULL, peer TEXT, body TEXT NOT NULL, at INTEGER NOT NULL,
        at_approx INTEGER NOT NULL DEFAULT 0, state TEXT, hint TEXT, seq INTEGER,
        box TEXT, epoch INTEGER NOT NULL DEFAULT 0, rec INTEGER)''');
      db.execute(
          'CREATE TABLE conversations(conv TEXT PRIMARY KEY, last_read_at INTEGER, draft TEXT, muted INTEGER DEFAULT 0)');
      db.execute(
          'CREATE TABLE petnames(node TEXT PRIMARY KEY, name TEXT NOT NULL, starred INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL)');
      db.execute(
          'CREATE TABLE sync(box TEXT PRIMARY KEY, epoch INTEGER, cursor INTEGER, high_water INTEGER)');
      db.execute('INSERT INTO messages(conv, dir, body, at) VALUES(?, ?, ?, ?)',
          [kEveryone, 'inbound', 'already read', t0.millisecondsSinceEpoch]);
      db.execute('INSERT INTO conversations(conv,last_read_at) VALUES(?,?)',
          [kEveryone, t0.millisecondsSinceEpoch]);
      db.userVersion = 1;
      db.dispose();

      var s = SqliteMessageStore.open(path, clock: () => t0);
      expect(s.unreadBroadcast, 0);
      s.setPetname(const Petname(peer, 'Maria'));
      final stamp = t0.add(const Duration(minutes: 1));
      s.add(inbound(kEveryone, 'unknown', stamp, from: '1122334455667788'));
      final first = s.add(inbound(kEveryone, 'first', stamp));
      final second = s.add(inbound(kEveryone, 'second', stamp));
      expect(s.unreadForHear(kEveryone).map((m) => m.id), [first, second]);
      s.markMessageRead(first);
      expect(s.unreadBroadcast, 2);
      await s.close();
      s = SqliteMessageStore.open(path, clock: () => t0);
      expect(s.unreadForHear(kEveryone).single.id, second);
      expect(s.conversations().single.unread, 2);
      s.markMessageRead(second);
      expect(s.unreadBroadcast, 1);
      expect(s.unreadForHear(kEveryone), isEmpty);
      await s.close();
    });

    test('clear history keeps names', () {
      final s = SqliteMessageStore.memory(clock: () => t0);
      s.add(inbound(kEveryone, 'x', t0, rec: 1));
      s.setPetname(const Petname(peer, 'Maria'));
      s.clearHistory();
      expect(s.conversations(), isEmpty);
      expect(s.petname(peer), isNotNull);
    });
  });
}
