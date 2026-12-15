import 'dart:convert';

import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const small = GridSpan.small, wide = GridSpan.wide, tall = GridSpan.tall;
const large = GridSpan.large, full = GridSpan.full;

WidgetSpec spec(String id,
        {List<GridSpan> spans = const [small], GridSpan defaultSpan = small}) =>
    WidgetSpec(
        id: id,
        title: id,
        spans: spans,
        defaultSpan: defaultSpan,
        builder: (_, __) => const SizedBox());

AppEntry app(String id, List<WidgetSpec> widgets) => AppEntry(
    id: id,
    label: id,
    icon: Icons.extension_outlined,
    pane: (_) => const SizedBox(),
    widgets: widgets);

const anySpan = [small, wide, tall, large, full];

List<AppEntry> apps() => [
      app('a', [
        spec('a.one', spans: anySpan),
        spec('a.two'),
        spec('a.three', spans: [small, wide]),
      ]),
      app('b', [
        spec('b.one', spans: [wide], defaultSpan: wide),
        spec('b.two'),
        spec('b.three'),
      ]),
      app('c', []),
    ];

const defaults = [
  Placement('a.one', span: wide),
  Placement('b.one', row: 1, span: wide),
];

List<String> ids(HomeLayout l) => [for (final w in l.visible) w.spec.id];

/// `id@page:col,row:span` for each visible widget, in reading order.
List<String> where(HomeLayout l) => [
      for (final w in l.visible)
        // ignore: no_adjacent_strings_in_list -- one entry, split for width.
        '${w.spec.id}@${w.placement.page}:${w.placement.col},'
            '${w.placement.row}:${w.span}'
    ];

/// No two visible widgets share a cell, and all are inside the grid.
void expectValid(HomeLayout l) {
  final v = [for (final w in l.visible) w.placement];
  for (final p in v) {
    expect(p.col + p.span.cols, lessThanOrEqualTo(kHomeCols), reason: '$p');
    expect(p.row + p.span.rows, lessThanOrEqualTo(kHomeRows), reason: '$p');
    for (final q in v) {
      if (!identical(p, q)) expect(p.overlaps(q), isFalse, reason: '$p $q');
    }
  }
  final pages = {for (final p in l.placements) p.page}.toList()..sort();
  expect(pages, [for (var i = 0; i < pages.length; i++) i],
      reason: 'no empty pages');
}

void main() {
  test('starts with the defaults; nothing is new', () {
    final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
    expect(where(l), ['a.one@0:0,0:2x1', 'b.one@0:0,1:2x1']);
    expect(l.isNew('a.two'), isFalse);
    expect(l.pages.single.index, 0);
  });

  test('the built-in default is one page, as before', () {
    final l = HomeLayout.memory(
        AppRegistry.memory(builtInApps()), defaultHomeLayout());
    expect(where(l), [
      'builtin.media.nowplaying@0:0,0:2x1',
      'builtin.map.mini@0:0,1:1x1',
      'builtin.charging.status@0:1,1:1x1',
      'builtin.battery.health@0:0,2:1x1',
      'builtin.trip.summary@0:1,2:1x1',
    ]);
  });

  test('overlapping defaults are spread to free cells', () {
    final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
      Placement('a.two'),
      Placement('b.two'),
      Placement('b.three'),
    ]);
    expect(
        where(l), ['a.two@0:0,0:1x1', 'b.two@0:1,0:1x1', 'b.three@0:0,1:1x1']);
    expectValid(l);
  });

  group('add', () {
    test('first free cell of the page; a full page gets a new one after it',
        () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
      l.add('a.two', page: 0);
      expect(where(l).last, 'a.two@0:0,2:1x1');
      l.add('b.two', page: 0);
      expect(where(l).last, 'b.two@0:1,2:1x1');
      l.add('b.three', page: 0); // page 0 is full
      expect(where(l).last, 'b.three@1:0,0:1x1');
      l.add('a.two'); // already placed: no-op
      l.add('nope'); // unknown: no-op
      expect(l.visible.length, 5);
      expectValid(l);
    });

    test('a full page in the middle: the new page goes right after it', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
        Placement('a.one', span: full),
        Placement('b.one', page: 1, span: wide),
      ]);
      l.add('a.two', page: 0);
      expect(where(l), [
        'a.one@0:0,0:2x3',
        'a.two@1:0,0:1x1',
        'b.one@2:0,0:2x1',
      ]);
    });

    test('onto the new page past the last', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
      l.add('a.two', page: l.newPage);
      expect(where(l).last, 'a.two@1:0,0:1x1');
      expect(l.pages.length, 2);
    });

    test('with no page: the last page', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
        Placement('a.one', span: full),
        Placement('b.one', page: 1, span: wide),
      ]);
      l.add('a.two');
      expect(where(l).last, 'a.two@1:0,1:1x1');
    });
  });

  group('resize', () {
    test('grows in both directions and pushes what it lands on', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
        Placement('a.one'),
        Placement('a.two', col: 1),
        Placement('b.two', row: 1),
        Placement('b.three', row: 1, col: 1),
      ]);
      l.resize('a.one', large);
      expect(where(l), [
        'a.one@0:0,0:2x2',
        'a.two@0:0,2:1x1',
        'b.two@0:1,2:1x1',
        'b.three@1:0,0:1x1',
      ]);
      expectValid(l);
      l.resize('a.one', tall);
      expect(where(l).first, 'a.one@0:0,0:1x2');
      l.resize('a.one', full);
      expect(l.pages.first.widgets.single.spec.id, 'a.one');
      expect(l.pages.length, 2);
      expectValid(l);
    });

    test('an unsupported span is ignored', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
      l.resize('b.one', small); // wide only
      expect(where(l), ['a.one@0:0,0:2x1', 'b.one@0:0,1:2x1']);
    });

    test('kept inside the grid: a corner moves when it would stick out', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()),
          const [Placement('a.one', col: 1, row: 2)]);
      l.resize('a.one', large);
      expect(where(l), ['a.one@0:0,1:2x2']);
      // Growing up and left from the handle's opposite corner.
      l.resize('a.one', small, col: 1, row: 2);
      expect(where(l), ['a.one@0:1,2:1x1']);
    });
  });

  group('move', () {
    test('onto another widget: it moves to the next free cell', () {
      final l = HomeLayout.memory(
          AppRegistry.memory(builtInApps()), defaultHomeLayout());
      l.move('builtin.trip.summary', page: 0, col: 0, row: 1);
      expect(where(l), [
        'builtin.media.nowplaying@0:0,0:2x1',
        'builtin.trip.summary@0:0,1:1x1',
        'builtin.charging.status@0:1,1:1x1',
        'builtin.battery.health@0:0,2:1x1',
        'builtin.map.mini@0:1,2:1x1',
      ]);
      expectValid(l);
    });

    test('to a new page, and the emptied page closes up', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
        Placement('a.two'),
        Placement('b.two', page: 1),
      ]);
      l.move('b.two', page: l.newPage, col: 1, row: 2);
      expect(where(l), ['a.two@0:0,0:1x1', 'b.two@1:1,2:1x1']);
      l.move('a.two', page: 1, col: 0, row: 0);
      expect(where(l), ['a.two@0:0,0:1x1', 'b.two@0:1,2:1x1']);
      expect(l.pages.length, 1);
      expectValid(l);
    });

    test('a widget too big for what is left goes to a later page', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
        Placement('b.one', span: wide),
        Placement('a.two', row: 1),
        Placement('b.two', row: 1, col: 1),
        Placement('b.three', row: 2),
      ]);
      l.move('a.two', page: 0, col: 1, row: 0);
      // b.one (2x1) has no 2x1 hole left on page 0.
      expect(where(l), [
        'a.two@0:1,0:1x1',
        'b.two@0:1,1:1x1',
        'b.three@0:0,2:1x1',
        'b.one@1:0,0:2x1',
      ]);
      expectValid(l);
    });

    test('out-of-range cells are clamped', () {
      final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
      l.move('a.one', page: 0, col: 5, row: 9);
      expect(where(l).last, 'a.one@0:0,2:2x1');
    });
  });

  test('remove closes up an emptied page', () {
    final l = HomeLayout.memory(AppRegistry.memory(apps()), const [
      Placement('a.two'),
      Placement('b.two', page: 1),
      Placement('b.three', page: 2),
    ]);
    l.remove('b.two');
    expect(where(l), ['a.two@0:0,0:1x1', 'b.three@1:0,0:1x1']);
  });

  test('available: enabled apps only, nothing already placed', () {
    final r = AppRegistry.memory(apps());
    final l = HomeLayout.memory(r, defaults);
    expect([for (final w in l.available) w.spec.id],
        ['a.two', 'a.three', 'b.two', 'b.three']);
    r.setEnabled('a', false);
    expect([for (final w in l.available) w.spec.id], ['b.two', 'b.three']);
  });

  test('a disabled app drops off Home, takes no room, and comes back', () {
    final r = AppRegistry.memory(apps());
    final l = HomeLayout.memory(r, defaults);
    var notified = 0;
    l.addListener(() => notified++);
    r.setEnabled('a', false);
    expect(ids(l), ['b.one']);
    expect(l.placements.length, 2);
    expect(notified, greaterThan(0));
    // Its cells are free meanwhile.
    l.move('b.one', page: 0, col: 0, row: 0);
    r.setEnabled('a', true);
    // b.one keeps the cells; a.one comes back in the next free ones.
    expect(where(l), ['b.one@0:0,0:2x1', 'a.one@0:0,1:2x1']);
    expectValid(l);
  });

  test('a disabled app: its own page is skipped, not lost', () {
    final r = AppRegistry.memory(apps());
    final l = HomeLayout.memory(r, const [
      Placement('a.two'),
      Placement('b.two', page: 1),
    ]);
    r.setEnabled('b', false);
    expect([for (final p in l.pages) p.index], [0]);
    r.setEnabled('b', true);
    expect([for (final p in l.pages) p.index], [0, 1]);
  });

  group('persistence', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    test('saves and reloads pages, cells and spans', () async {
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      l.add('a.two', page: l.newPage);
      l.resize('a.one', tall);
      l.move('a.two', page: 1, col: 1, row: 2);
      await Future<void>.delayed(Duration.zero);
      final again =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(where(again), where(l));
      expect(where(again).last, 'a.two@1:1,2:1x1');
      final j = jsonDecode((await prefs.getString(HomeLayout.key))!) as Map;
      expect((j['placements'] as List).first, {
        'widget': 'a.one',
        'page': 0,
        'col': 0,
        'row': 0,
        'cols': 1,
        'rows': 2
      });
    });

    test('an unknown widget is kept but not shown', () async {
      await prefs.setString(
          HomeLayout.key,
          jsonEncode({
            'placements': [
              {'widget': 'gone.app', 'page': 0, 'col': 0, 'row': 0},
              {'widget': 'a.two', 'page': 0, 'col': 0, 'row': 0},
            ],
            'seen': ['a.one', 'a.two', 'b.one'],
          }));
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(where(l), ['a.two@0:0,0:1x1']);
      expect(l.placements.map((p) => p.widgetId), contains('gone.app'));
    });

    test('a span the widget does not support falls back to its default',
        () async {
      await prefs.setString(
          HomeLayout.key,
          jsonEncode({
            'placements': [
              {'widget': 'b.one', 'page': 0, 'col': 0, 'row': 0, 'cols': 1},
              {'widget': 'a.two', 'page': 0, 'col': 0, 'row': 1, 'cols': 2},
              {'widget': 'a.three', 'page': 0, 'col': 0, 'row': 2, 'cols': 9},
            ],
            'seen': <Object?>[],
          }));
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(where(l),
          ['b.one@0:0,0:2x1', 'a.two@0:0,1:1x1', 'a.three@0:0,2:2x1']);
    });

    test(
        'review 2026-12-14 (Codex probe) a malformed sibling preserves '
        'valid custom placements and seen ids', () async {
      for (final key in [HomeLayout.key, HomeLayout.legacyKey]) {
        await prefs.remove(HomeLayout.key);
        await prefs.setString(
            key,
            jsonEncode({
              'placements': [
                null,
                {'widget': 'a.two', 'row': 2, 'size': 'small'},
                {'widget': 32},
                {'widget': 'gone.custom', 'col': 1},
              ],
              'seen': [4, 'a.two'],
            }));
        final layout =
            await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
        expect(
            layout.placements.map((p) => p.widgetId), ['a.two', 'gone.custom']);
        expect(layout.isNew('a.two'), isFalse);
        expect(layout.isNew('a.one'), isTrue);
        layout.dispose();
      }
    });

    test(
        'review 2026-12-14 (Codex probe) unreadable top-level data '
        'survives loading and opening the picker', () async {
      for (final raw in ['{', '{"placements":7}', '[null]']) {
        await prefs.setString(HomeLayout.key, raw);
        final registry = AppRegistry.memory(apps());
        final layout = await HomeLayout.load(prefs, registry, defaults);
        expect(ids(layout), ['a.one', 'b.one']);
        layout.markSeen();
        await Future<void>.delayed(Duration.zero);
        expect(await prefs.getString(HomeLayout.key), raw);
        layout.add('a.two');
        await Future<void>.delayed(Duration.zero);
        final again = await HomeLayout.load(prefs, registry, defaults);
        expect(ids(again), contains('a.two'));
        again.dispose();
        layout.dispose();
      }
    });

    test('unreadable storage falls back to the defaults', () async {
      await prefs.setString(HomeLayout.key, '{"placements": 7');
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l), ['a.one', 'b.one']);
      await prefs.setString(
          HomeLayout.key, jsonEncode({'placements': <Object?>[]}));
      final l2 =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l2), isEmpty); // a valid, empty Home (missing `seen` is fine)
    });

    test("a new app's widget is New until the picker is opened", () async {
      await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      final more = [
        ...apps(),
        app('d', [spec('d.one')])
      ];
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(more), defaults);
      expect(l.isNew('d.one'), isTrue);
      expect(l.isNew('a.two'), isFalse);
      expect(ids(l), isNot(contains('d.one'))); // not placed automatically
      l.markSeen();
      await Future<void>.delayed(Duration.zero);
      final again =
          await HomeLayout.load(prefs, AppRegistry.memory(more), defaults);
      expect(again.isNew('d.one'), isFalse);
    });
  });

  group('migration from home.v1', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    Future<void> v1(List<(String, String)> list, {List<String>? seen}) =>
        prefs.setString(
            HomeLayout.legacyKey,
            jsonEncode({
              'placements': [
                for (final (w, s) in list) {'widget': w, 'size': s}
              ],
              if (seen != null) 'seen': seen,
            }));

    test('the old default lands on the same cells', () async {
      await v1([
        ('builtin.media.nowplaying', 'wide'),
        ('builtin.map.mini', 'small'),
        ('builtin.charging.status', 'small'),
        ('builtin.battery.health', 'small'),
        ('builtin.trip.summary', 'small'),
      ]);
      final l = await HomeLayout.load(
          prefs, AppRegistry.memory(builtInApps()), const []);
      expect(
          where(l),
          where(HomeLayout.memory(
              AppRegistry.memory(builtInApps()), defaultHomeLayout())));
    });

    test('rows of two, a wide row alone, three rows a page; nothing lost',
        () async {
      await v1([
        ('a.two', 'small'),
        ('a.one', 'wide'), // closes a half-filled row
        ('b.two', 'small'),
        ('b.three', 'small'),
        ('b.one', 'wide'), // second page
        ('a.three', 'huge'), // unknown size: the default (small)
      ], seen: [
        'a.one'
      ]);
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(where(l), [
        'a.two@0:0,0:1x1',
        'a.one@0:0,1:2x1',
        'b.two@0:0,2:1x1',
        'b.three@0:1,2:1x1',
        'b.one@1:0,0:2x1',
        'a.three@1:0,1:1x1',
      ]);
      expect(l.isNew('a.one'), isFalse);
      expect(l.isNew('a.two'), isTrue);
      // Saved as v2; v1 is left for an older build.
      expect(await prefs.getString(HomeLayout.key), isNotNull);
      expect(await prefs.getString(HomeLayout.legacyKey), isNotNull);
      final again =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(where(again), where(l));
    });

    test('hidden widgets follow the visible ones', () async {
      final r = AppRegistry.memory(apps());
      r.setEnabled('a', false);
      await v1([
        ('a.one', 'wide'),
        ('gone.app', 'small'),
        ('b.two', 'small'),
        ('b.three', 'small'),
      ]);
      final l = await HomeLayout.load(prefs, r, defaults);
      expect(where(l), ['b.two@0:0,0:1x1', 'b.three@0:1,0:1x1']);
      expect([for (final p in l.placements) p.widgetId],
          ['b.two', 'b.three', 'a.one', 'gone.app']);
      r.setEnabled('a', true);
      expect(where(l).last, 'a.one@0:0,1:2x1');
    });

    test('an unreadable v1 is the defaults', () async {
      await prefs.setString(HomeLayout.legacyKey, 'nope');
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l), ['a.one', 'b.one']);
    });
  });
}
