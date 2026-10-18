import 'dart:convert';

import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

WidgetSpec spec(String id,
        {Set<WidgetSize> sizes = const {WidgetSize.small},
        WidgetSize defaultSize = WidgetSize.small}) =>
    WidgetSpec(
        id: id,
        title: id,
        sizes: sizes,
        defaultSize: defaultSize,
        builder: (_, __) => const SizedBox());

AppEntry app(String id, List<WidgetSpec> widgets) => AppEntry(
    id: id,
    label: id,
    icon: Icons.extension_outlined,
    pane: (_) => const SizedBox(),
    widgets: widgets);

List<AppEntry> apps() => [
      app('a', [
        spec('a.one', sizes: {WidgetSize.small, WidgetSize.wide}),
        spec('a.two'),
      ]),
      app('b', [
        spec('b.one', sizes: {WidgetSize.wide}, defaultSize: WidgetSize.wide)
      ]),
      app('c', []),
    ];

const defaults = [
  Placement('a.one', WidgetSize.wide),
  Placement('b.one', WidgetSize.wide),
];

List<String> ids(HomeLayout l) => [for (final w in l.visible) w.spec.id];

void main() {
  test('starts with the defaults; nothing is new', () {
    final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
    expect(ids(l), ['a.one', 'b.one']);
    expect(l.visible.first.size, WidgetSize.wide);
    expect(l.isNew('a.two'), isFalse);
  });

  test('add, remove, resize, move', () {
    final l = HomeLayout.memory(AppRegistry.memory(apps()), defaults);
    l.add('a.two');
    expect(ids(l), ['a.one', 'b.one', 'a.two']);
    l.add('a.two'); // already placed: no-op
    l.add('nope'); // unknown: no-op
    expect(ids(l), ['a.one', 'b.one', 'a.two']);
    l.resize('a.one', WidgetSize.small);
    expect(l.visible.first.size, WidgetSize.small);
    l.resize('b.one', WidgetSize.small); // b.one is wide-only: ignored
    expect(l.visible[1].size, WidgetSize.wide);
    l.move('a.two', 0);
    expect(ids(l), ['a.two', 'a.one', 'b.one']);
    l.move('a.two', 99); // clamps to the end
    expect(ids(l), ['a.one', 'b.one', 'a.two']);
    l.remove('a.one');
    expect(ids(l), ['b.one', 'a.two']);
  });

  test('available: enabled apps only, nothing already placed', () {
    final r = AppRegistry.memory(apps());
    final l = HomeLayout.memory(r, defaults);
    expect([for (final w in l.available) w.spec.id], ['a.two']);
    r.setEnabled('a', false);
    expect(l.available, isEmpty);
  });

  test('a disabled app drops off Home and comes back', () {
    final r = AppRegistry.memory(apps());
    final l = HomeLayout.memory(r, defaults);
    var notified = 0;
    l.addListener(() => notified++);
    r.setEnabled('a', false);
    expect(ids(l), ['b.one']);
    expect(l.placements.length, 2);
    expect(notified, greaterThan(0));
    r.setEnabled('a', true);
    expect(ids(l), ['a.one', 'b.one']);
  });

  group('persistence', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    test('saves and reloads', () async {
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      l.add('a.two');
      l.resize('a.one', WidgetSize.small);
      await Future<void>.delayed(Duration.zero);
      final again =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(again), ['a.one', 'b.one', 'a.two']);
      expect(again.visible.first.size, WidgetSize.small);
    });

    test('an unknown widget is kept but not shown', () async {
      await prefs.setString(
          HomeLayout.key,
          jsonEncode({
            'placements': [
              {'widget': 'gone.app', 'size': 'small'},
              {'widget': 'a.two', 'size': 'small'},
            ],
            'seen': ['a.one', 'a.two', 'b.one'],
          }));
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l), ['a.two']);
      expect(l.placements.map((p) => p.widgetId), contains('gone.app'));
    });

    test('a size the widget does not support falls back to its default',
        () async {
      await prefs.setString(
          HomeLayout.key,
          jsonEncode({
            'placements': [
              {'widget': 'b.one', 'size': 'small'},
              {'widget': 'a.two', 'size': 'huge'},
            ],
            'seen': [],
          }));
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect([for (final w in l.visible) w.size],
          [WidgetSize.wide, WidgetSize.small]);
    });

    test('an unknown stored size name is the default size, e.g. wide',
        () async {
      final reg = AppRegistry.memory([
        app('m', [
          spec('m.one',
              sizes: {WidgetSize.small, WidgetSize.wide},
              defaultSize: WidgetSize.wide),
        ]),
      ]);
      await prefs.setString(
          HomeLayout.key,
          jsonEncode({
            'placements': [
              {'widget': 'm.one', 'size': 'huge'},
            ],
            'seen': [],
          }));
      final l = await HomeLayout.load(prefs, reg, defaults);
      expect(l.visible.single.size, WidgetSize.wide);
      expect(l.placements.single.size, WidgetSize.wide);
    });

    test('unreadable storage falls back to the defaults', () async {
      await prefs.setString(HomeLayout.key, '{"placements": 7');
      final l =
          await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l), ['a.one', 'b.one']);
      await prefs.setString(HomeLayout.key, jsonEncode({'placements': []}));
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
}
