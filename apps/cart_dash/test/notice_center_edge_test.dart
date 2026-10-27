// NoticeCenter rules not covered by the panel tests: when a replaced
// notice counts as news again, a ring full of sticky notices, ids posted
// in the same instant, damaged storage, and listeners only on real change.
import 'dart:convert';

import 'package:cart_dash/src/control/notice_center.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final _t = DateTime.utc(2026, 10, 26, 19);

void main() {
  NoticeCenter center({int capacity = kNoticeCapacity}) =>
      NoticeCenter.memory(capacity: capacity, clock: () => _t);

  group('a replaced notice is news again when', () {
    late NoticeCenter c;
    setUp(() {
      c = center()
        ..post(
            kind: 'weather',
            title: 'Flood Watch',
            body: 'until 8 PM',
            severity: NoticeSeverity.attention,
            dedupeKey: 'wx')
        ..markAllSeen();
    });

    test('the title changes', () {
      c.post(
          kind: 'weather',
          title: 'Flood Warning',
          severity: NoticeSeverity.attention,
          dedupeKey: 'wx');
      expect(c.byKey('wx')!.seen, isFalse);
    });

    test('it gets more serious', () {
      c.post(
          kind: 'weather',
          title: 'Flood Watch',
          body: 'until 8 PM',
          severity: NoticeSeverity.safety,
          dedupeKey: 'wx');
      expect(c.byKey('wx')!.seen, isFalse);
      expect(c.badge, NoticeBadge.safety);
    });

    test('but not when only the body changes or it gets quieter', () {
      final id = c.byKey('wx')!.id;
      c.post(
          kind: 'weather',
          title: 'Flood Watch',
          body: 'extended to 10 PM',
          severity: NoticeSeverity.info,
          dedupeKey: 'wx');
      final n = c.byKey('wx')!;
      expect(n.seen, isTrue);
      expect(n.id, id, reason: 'a replacement keeps its id');
      expect(n.body, 'extended to 10 PM');
      expect(c.notices, hasLength(1));
      expect(c.badge, NoticeBadge.none);
    });
  });

  test('a ring of sticky notices only: the oldest goes anyway', () {
    final c = center(capacity: 2);
    for (var i = 0; i < 3; i++) {
      c.post(kind: 'k', title: 't$i', sticky: true, dedupeKey: 'd$i');
    }
    expect([for (final n in c.notices) n.title], ['t2', 't1']);
  });

  test('two posts in the same instant get different ids', () {
    final c = center();
    final a = c.post(kind: 'k', title: 'a');
    final b = c.post(kind: 'k', title: 'b');
    expect(a.id, isNot(b.id));
    expect(c.dismiss(a.id), isTrue);
    expect(c.notices.single.id, b.id);
    expect(c.dismiss('nope'), isFalse);
  });

  test('listeners hear real changes only', () {
    final c = center()..post(kind: 'k', title: 'a', dedupeKey: 'a');
    var heard = 0;
    c.addListener(() => heard++);
    c.removeKey('missing');
    c.unstick('a'); // not sticky
    c.clearAll(); // removes 'a'
    expect(heard, 1);
    c.clearAll(); // nothing left
    c.markAllSeen(); // nothing unseen
    expect(heard, 1);
    c.post(kind: 'k', title: 'b');
    c.markAllSeen();
    expect(heard, 3);
    expect(c.unseenCount, 0);
  });

  test('after dispose nothing is announced', () {
    final c = center();
    var heard = 0;
    c.addListener(() => heard++);
    c.dispose();
    // A producer racing the shutdown must not throw.
    c.post(kind: 'k', title: 'late');
    expect(heard, 0);
  });

  test('toString says what it is', () {
    final n = center().post(
        kind: 'fault', title: 'Overheat', severity: NoticeSeverity.safety);
    expect(
        n.toString(),
        allOf(contains('fault'), contains('safety'), contains('Overheat'),
            contains('unseen')));
  });

  group('storage', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    test('rows it cannot read are skipped; an unknown severity is info',
        () async {
      await prefs.setString(
          NoticeCenter.key,
          jsonEncode([
            {
              'id': '1',
              'kind': 'k',
              'title': 'kept',
              'at': _t.toIso8601String(),
              'severity': 'catastrophic',
            },
            {'id': '2', 'kind': 'k', 'title': 'no time'},
            {'id': 3, 'kind': 'k', 'title': 'id not text', 'at': '2026'},
            'not a row',
          ]));
      final c = await NoticeCenter.load(prefs);
      expect(c.notices.single.title, 'kept');
      expect(c.notices.single.severity, NoticeSeverity.info);
    });

    test('a saved ring longer than the capacity is trimmed on load', () async {
      await prefs.setString(
          NoticeCenter.key,
          jsonEncode([
            for (var i = 0; i < 5; i++)
              {
                'id': '$i',
                'kind': 'k',
                'title': 't$i',
                'at': _t.toIso8601String()
              }
          ]));
      final c = await NoticeCenter.load(prefs, capacity: 3);
      expect([for (final n in c.notices) n.id], ['0', '1', '2']);
    });

    test('not a list at all: empty, and the next change saves over it',
        () async {
      await prefs.setString(NoticeCenter.key, '{"oops": true}');
      final c = await NoticeCenter.load(prefs, clock: () => _t);
      expect(c.notices, isEmpty);
      c.post(kind: 'k', title: 'fresh');
      await pumpEventQueue();
      final again = await NoticeCenter.load(prefs);
      expect(again.notices.single.title, 'fresh');
    });
  });
}
