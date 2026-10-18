# Home Widgets Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace Home's launcher tiles with live-data widgets that apps declare and the owner arranges (add, remove, resize, reorder).

**Architecture:** Apps declare `WidgetSpec`s on `AppEntry.widgets`. A new `HomeLayout` (ChangeNotifier, persisted as `home.v1`) holds the owner's ordered placements and resolves them against the `AppRegistry`. `HomePane` draws `HomeLayout.visible`; an edit mode (state on `DashController`) adds remove / resize / drag / Add widget, with a picker. `HomeTile` is deleted.

**Tech Stack:** Flutter 3.38 (Dart 3.10), shared_preferences (`SharedPreferencesAsync`), flutter_test goldens at 1280x720 ratio 1.0.

**Spec:** `docs/specs/2026-10-17-home-widgets-design.md`

## Global Constraints

- All paths below are relative to `apps/cart_dash/` unless they start with `docs/` or `packages/`.
- Run tests from `apps/cart_dash`: `flutter test <file>`. Goldens: `flutter test --update-goldens test/goldens_test.dart` (then re-run without the flag to confirm).
- Widget ids (persisted; never rename): `builtin.media.nowplaying`, `builtin.map.mini`, `builtin.battery.health`, `builtin.charging.status`, `builtin.trip.summary`.
- Default layout, in order: Media nowplaying (wide), Map mini (small), Charging status (small), Battery health (small), Trip summary (small).
- Storage key `home.v1`, JSON `{"placements":[{"widget":id,"size":"small"|"wide"}], "seen":[ids]}`.
- Missing data shows "—", never a made-up number. No widget repeats the stage (SOC, range, speed, kW, gear, ODO, time to full).
- Lighting has no widget.
- Touch targets >= 64 px (existing test `touch targets are 64 px or more`).
- No app or widget is hidden or reduced while moving (owner rule). Edit mode works while moving.
- Commits: explicit paths only (`git add <paths>`), never `git add -A`/`.`. Every commit message ends with:
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_01PuuQkY2hPWW5ireiwyjUJ3
  ```
- Do not commit anything under `art/out/` (untracked scratch).

## Review Focus

1. **Corrupt or old `home.v1`** (bad JSON, an unknown size name, a missing `seen`): Home must come up with a sane layout, never crash. Test in Task 1.
2. **Removing widgets while on the last page**: the page index must clamp and the dots update, no RangeError. Test in Task 4.
3. **Picker with nothing left to add**: show "Every widget is on Home", not an empty pane. Test in Task 4.
4. **Editing while the cart moves**: edit mode keeps working when the bus switches to cruising values. Test in Task 4.
5. **Leaving Home while editing** (rail tap): edit mode ends, so coming back shows the normal Home. Test in Task 4.

## Rulings recorded while planning

- A wide widget closes a pending half row (`half = null`), so the visual order always follows the list order. The old code let a later small tile fill an earlier half row; with owner reordering that would look wrong. Costs nothing for the default layout.
- In edit mode, reordering uses `LongPressDraggable` (press and hold to pick a widget up). A plain swipe still turns pages. Dragging across pages is not supported.
- Hidden placements (disabled app) are kept; after a `move` they sit after the visible ones, so a re-enabled app's widget comes back at the end.
- **Deviation from the spec:** in edit mode, **Add widget is a button in the edit bar** (next to Done), not a tile at the end of the grid. With the default layout (three full rows) a trailing tile would sit alone on a second page where nobody sees it. The Add widget **tile** is still shown when Home is empty and not in edit mode. Both use the key `home.add`, and never at the same time.
- Spec testing ("each built-in widget at each size, day and night, live and missing") is met with one small golden per widget, state and theme that captures the whole widget at both sizes (Task 5), not 40 full-screen shots.

## File map

| File | Responsibility |
|---|---|
| `lib/src/widgets/widget_spec.dart` (new) | `WidgetSize`, `WidgetSpec` |
| `lib/src/widgets/home_layout.dart` (new) | `Placement`, `PlacedWidget`, `HomeLayout` |
| `lib/src/widgets/glance.dart` (new) | `Glance`, `glanceLine`: shared body of data widgets |
| `lib/src/widgets/widget_picker.dart` (new, Task 4) | The Add widget picker |
| `lib/src/registry.dart` | `AppEntry.widgets`; `HomeTile` removed (Task 3) |
| `lib/src/builtins.dart` | Registers widgets; `defaultHomeLayout()` |
| `lib/src/apps/home_app.dart` | Draws `HomeLayout`; edit mode |
| `lib/src/apps/{media,battery,charging,trip}_app.dart` | Each app's widget |
| `lib/src/format.dart` | `shortDateText` (moved from Trip) |
| `lib/src/dash_controller.dart` | `homeLayout`; edit-mode state |
| `lib/main.dart` | Loads `HomeLayout` |
| `lib/src/shell/status_bar.dart` | "On screen" check uses `HomeLayout` |
| `lib/src/apps/settings_app.dart` | Settings › Home |
| `test/home_layout_test.dart` (new) | `HomeLayout` unit tests |
| `test/home_widgets_test.dart` (new) | Widget content + edit mode tests |
| `test/widgets_test.dart`, `test/map_test.dart`, `test/goldens_test.dart` | Updated keys; new goldens |

---

### Task 1: WidgetSpec and HomeLayout

**Files:**
- Create: `lib/src/widgets/widget_spec.dart`
- Create: `lib/src/widgets/home_layout.dart`
- Modify: `lib/src/registry.dart` (add `widgets` to `AppEntry`; keep `homeTile` for now)
- Test: `test/home_layout_test.dart`

**Interfaces:**
- Produces:
  - `enum WidgetSize { small, wide }`
  - `WidgetSpec({required String id, required String title, required Widget Function(BuildContext, WidgetSize) builder, Set<WidgetSize> sizes = const {WidgetSize.small}, WidgetSize defaultSize = WidgetSize.small})`
  - `AppEntry.widgets` (`List<WidgetSpec>`, default `const []`)
  - `Placement(String widgetId, WidgetSize size)`
  - `PlacedWidget(AppEntry app, WidgetSpec spec, WidgetSize size)`
  - `HomeLayout.memory(AppRegistry, List<Placement> defaults)`, `static Future<HomeLayout> load(SharedPreferencesAsync, AppRegistry, List<Placement> defaults)`, `static const key = 'home.v1'`
  - `HomeLayout`: `List<Placement> placements`, `List<PlacedWidget> visible`, `List<PlacedWidget> available`, `bool isPlaced(String)`, `bool isNew(String)`, `void markSeen()`, `void add(String)`, `void remove(String)`, `void resize(String, WidgetSize)`, `void move(String id, int to)`

- [ ] **Step 1: Write the failing tests**

Create `test/home_layout_test.dart`:

```dart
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
      app('b', [spec('b.one', sizes: {WidgetSize.wide}, defaultSize: WidgetSize.wide)]),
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
      final l = await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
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
      final l = await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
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
      final l = await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect([for (final w in l.visible) w.size],
          [WidgetSize.wide, WidgetSize.small]);
    });

    test('unreadable storage falls back to the defaults', () async {
      await prefs.setString(HomeLayout.key, '{"placements": 7');
      final l = await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l), ['a.one', 'b.one']);
      await prefs.setString(HomeLayout.key, jsonEncode({'placements': []}));
      final l2 = await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      expect(ids(l2), isEmpty); // a valid, empty Home (missing `seen` is fine)
    });

    test("a new app's widget is New until the picker is opened", () async {
      await HomeLayout.load(prefs, AppRegistry.memory(apps()), defaults);
      final more = [
        ...apps(),
        app('d', [spec('d.one')])
      ];
      final l = await HomeLayout.load(prefs, AppRegistry.memory(more), defaults);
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
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/home_layout_test.dart`
Expected: FAIL to compile: `widget_spec.dart` / `home_layout.dart` not found.

- [ ] **Step 3: Create `lib/src/widgets/widget_spec.dart`**

```dart
import 'package:flutter/widgets.dart';

/// How much of a Home row a widget takes: half (small) or all of it (wide).
enum WidgetSize { small, wide }

/// A live glance an app offers for Home. It shows data (never just an icon
/// and a label) and tapping it opens its app. See
/// docs/specs/2026-10-17-home-widgets-design.md.
class WidgetSpec {
  const WidgetSpec({
    required this.id,
    required this.title,
    required this.builder,
    this.sizes = const {WidgetSize.small},
    this.defaultSize = WidgetSize.small,
  });

  /// Stable id, persisted in `home.v1`, e.g. `builtin.trip.summary`.
  final String id;

  /// Shown in the Add widget picker.
  final String title;
  final Set<WidgetSize> sizes;
  final WidgetSize defaultSize;
  final Widget Function(BuildContext context, WidgetSize size) builder;
}
```

- [ ] **Step 4: Add `widgets` to `AppEntry` in `lib/src/registry.dart`**

Add the import under the existing imports:

```dart
import 'widgets/widget_spec.dart';
```

In the `AppEntry` doc comment, after the `[homeTile]` line add:

```dart
/// - [widgets]: the live glances it offers for Home (the owner places them).
```

Add `this.widgets = const [],` to the constructor (after `this.homeTile,`) and the field after `final HomeTile? homeTile;`:

```dart
  final List<WidgetSpec> widgets;
```

- [ ] **Step 5: Create `lib/src/widgets/home_layout.dart`**

```dart
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../registry.dart';
import 'widget_spec.dart';

/// One widget the owner put on Home, at a size.
@immutable
class Placement {
  const Placement(this.widgetId, this.size);
  final String widgetId;
  final WidgetSize size;

  @override
  bool operator ==(Object other) =>
      other is Placement && other.widgetId == widgetId && other.size == size;

  @override
  int get hashCode => Object.hash(widgetId, size);

  @override
  String toString() => 'Placement($widgetId, ${size.name})';
}

/// A widget resolved for drawing: its app, its spec and the size to use.
class PlacedWidget {
  const PlacedWidget(this.app, this.spec, this.size);
  final AppEntry app;
  final WidgetSpec spec;
  final WidgetSize size;
}

/// The owner's Home: which widgets, in what order, at what size. Persisted
/// with shared_preferences (`home.v1`), separate from the app order in
/// `registry.v1`. A disabled app's widgets are hidden but keep their
/// placement; unknown ids (an app that went away) are kept but not shown.
/// A new app's widgets are not placed; they are [isNew] until the picker
/// is opened ([markSeen]).
class HomeLayout extends ChangeNotifier {
  HomeLayout._(this._prefs, this._registry, List<Placement> placements,
      Set<String> seen)
      : _placements = [...placements],
        _seen = {...seen} {
    _registry.addListener(notifyListeners);
  }

  static const key = 'home.v1';

  final SharedPreferencesAsync? _prefs;
  final AppRegistry _registry;
  List<Placement> _placements;
  final Set<String> _seen;

  factory HomeLayout.memory(AppRegistry registry, List<Placement> defaults) =>
      HomeLayout._(null, registry, defaults, _allIds(registry));

  static Future<HomeLayout> load(SharedPreferencesAsync prefs,
      AppRegistry registry, List<Placement> defaults) async {
    final raw = await prefs.getString(key);
    if (raw != null) {
      try {
        final j = (jsonDecode(raw) as Map).cast<String, Object?>();
        final sizes = WidgetSize.values.asNameMap();
        final placements = [
          for (final r in j['placements'] as List)
            Placement((r as Map)['widget'] as String,
                sizes[r['size']] ?? WidgetSize.small),
        ];
        final seen = {
          for (final s in (j['seen'] as List?) ?? const []) s as String
        };
        return HomeLayout._(prefs, registry, placements, seen);
      } on Object catch (e) {
        debugPrint('home: ignoring unreadable $key: $e');
      }
    }
    // First run: the defaults, and every widget that exists now counts as
    // seen. Saved at once so a later app's widgets show as New.
    final l = HomeLayout._(prefs, registry, defaults, _allIds(registry));
    await prefs.setString(key, jsonEncode(l._toJson()));
    return l;
  }

  static Set<String> _allIds(AppRegistry r) => {
        for (final a in r.all)
          for (final w in a.widgets) w.id
      };

  ({AppEntry app, WidgetSpec spec})? _find(String id) {
    for (final a in _registry.all) {
      for (final w in a.widgets) {
        if (w.id == id) return (app: a, spec: w);
      }
    }
    return null;
  }

  static WidgetSize _fit(WidgetSpec s, WidgetSize want) {
    if (s.sizes.contains(want)) return want;
    if (s.sizes.contains(s.defaultSize)) return s.defaultSize;
    return s.sizes.first;
  }

  /// Every stored placement, hidden ones included.
  List<Placement> get placements => List.unmodifiable(_placements);

  /// What Home draws, in order: placements whose app is registered and
  /// enabled, at a size the widget supports.
  List<PlacedWidget> get visible => [
        for (final p in _placements)
          if (_find(p.widgetId) case final f?
              when _registry.isEnabled(f.app.id))
            PlacedWidget(f.app, f.spec, _fit(f.spec, p.size)),
      ];

  /// The picker: enabled apps' widgets that are not on Home, in app order.
  List<PlacedWidget> get available => [
        for (final a in _registry.enabled)
          for (final w in a.widgets)
            if (!isPlaced(w.id)) PlacedWidget(a, w, _fit(w, w.defaultSize)),
      ];

  bool isPlaced(String id) => _placements.any((p) => p.widgetId == id);

  bool isNew(String id) => !_seen.contains(id);

  /// The picker was opened: nothing in it is new any more.
  void markSeen() {
    final all = _allIds(_registry);
    if (_seen.containsAll(all)) return;
    _seen.addAll(all);
    _changed();
  }

  /// Adds [id] at the end, at its default size. No-op if unknown or placed.
  void add(String id) {
    final f = _find(id);
    if (f == null || isPlaced(id)) return;
    _placements.add(Placement(id, _fit(f.spec, f.spec.defaultSize)));
    _changed();
  }

  void remove(String id) {
    final before = _placements.length;
    _placements.removeWhere((p) => p.widgetId == id);
    if (_placements.length != before) _changed();
  }

  /// Ignored if the widget does not support [size].
  void resize(String id, WidgetSize size) {
    final f = _find(id);
    final i = _placements.indexWhere((p) => p.widgetId == id);
    if (f == null || i < 0) return;
    if (!f.spec.sizes.contains(size) || _placements[i].size == size) return;
    _placements[i] = Placement(id, size);
    _changed();
  }

  /// Moves [id] to position [to] among the visible widgets (clamped).
  /// Hidden placements go after the visible ones.
  void move(String id, int to) {
    final vis = [for (final w in visible) w.spec.id];
    final from = vis.indexOf(id);
    if (from < 0) return;
    final j = to.clamp(0, vis.length - 1);
    if (from == j) return;
    vis
      ..removeAt(from)
      ..insert(j, id);
    final byId = {for (final p in _placements) p.widgetId: p};
    _placements = [
      for (final v in vis) byId[v]!,
      for (final p in _placements)
        if (!vis.contains(p.widgetId)) p,
    ];
    _changed();
  }

  void _changed() {
    notifyListeners();
    final p = _prefs;
    if (p != null) p.setString(key, jsonEncode(_toJson()));
  }

  Map<String, Object?> _toJson() => {
        'placements': [
          for (final p in _placements)
            {'widget': p.widgetId, 'size': p.size.name}
        ],
        'seen': _seen.toList()..sort(),
      };

  @override
  void dispose() {
    _registry.removeListener(notifyListeners);
    super.dispose();
  }
}
```

- [ ] **Step 6: Run the tests to verify they pass**

Run: `flutter test test/home_layout_test.dart`
Expected: PASS (all 9 tests).

- [ ] **Step 7: Run the full app suite (nothing else should change)**

Run: `flutter test`
Expected: PASS (136 existing tests + 9 new).

- [ ] **Step 8: Commit**

```bash
git add lib/src/widgets/widget_spec.dart lib/src/widgets/home_layout.dart lib/src/registry.dart test/home_layout_test.dart
git commit -m "Home widgets: WidgetSpec on AppEntry and a persisted HomeLayout

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01PuuQkY2hPWW5ireiwyjUJ3"
```

---

### Task 2: The built-in widgets

**Files:**
- Create: `lib/src/widgets/glance.dart`
- Modify: `lib/src/format.dart` (add `shortDateText`)
- Modify: `lib/src/apps/trip_app.dart` (use `shortDateText`; add `TripWidget`)
- Modify: `lib/src/apps/battery_app.dart` (extract `BatteryHealthLoader`; add `BatteryWidget`)
- Modify: `lib/src/apps/charging_app.dart` (add `ChargingWidget`)
- Modify: `lib/src/apps/media_app.dart` (`Transport.playOnly`; add `MediaSmallWidget`)
- Modify: `lib/src/builtins.dart` (register `widgets`; add `defaultHomeLayout()`)
- Test: `test/home_widgets_test.dart`

**Interfaces:**
- Consumes: `WidgetSize`, `WidgetSpec`, `Placement`, `AppEntry.widgets` (Task 1).
- Produces:
  - `List<Placement> defaultHomeLayout()` in `builtins.dart`
  - `Glance({required String label, required String figure, required Key figureKey, TextStyle? figureStyle, bool stale = false, List<Widget> lines = const [], Widget? side})`, `Widget glanceLine(BuildContext, String, {Key? key, Color? color})`
  - `String shortDateText(DateTime at, DateTime now)` in `format.dart`
  - `BatteryHealthLoader`, `BatteryWidget({required WidgetSize size})`, `ChargingWidget({required WidgetSize size})`, `TripWidget({required WidgetSize size})`, `MediaSmallWidget()`
  - Keys: `widget.battery.{grade,label,charges,pack,water}`, `widget.charging.{state,amps,last,volts,ah,temp}`, `widget.trip.{miles,whmi,regen,bar}`, `media.small.{title,play}`

- [ ] **Step 1: Write the failing tests**

Create `test/home_widgets_test.dart`:

```dart
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/trip/trip_meter.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

/// Shows built-in widget [id] at [size] in a test app's pane, inside the
/// full dash (so it has the bus, the controller and the theme).
Future<DashController> pumpSpec(WidgetTester tester, String id, WidgetSize size,
    {Map<String, Object?>? values,
    TripMeter? trip,
    bool history = true,
    bool night = false}) async {
  final spec =
      builtInApps().expand((a) => a.widgets).firstWhere((w) => w.id == id);
  final host = AppEntry(
    id: 'test.host',
    label: 'Host',
    icon: Icons.crop_square,
    pane: (context) => Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: const Key('board'),
        child: SizedBox(
          width: size == WidgetSize.wide ? 512 : 248,
          height: 180,
          child: CartTile(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: spec.builder(context, size),
          ),
        ),
      ),
    ),
  );
  final b = FakeBackend(
      values: values ?? parked(lights: night),
      health: history ? sampleHealth() : null,
      history: history ? sampleHistory() : null);
  final c = await pumpDash(
      tester,
      controllerFor(b,
          app: 'test.host',
          trip: trip,
          theme: night ? ThemeChoice.auto : ThemeChoice.day,
          registry: AppRegistry.memory([...builtInApps(), host])));
  await tester.pump(); // battery health future
  return c;
}

void main() {
  test('built-in widgets: unique ids, defaults supported, Lighting has none',
      () {
    final apps = builtInApps();
    final all = apps.expand((a) => a.widgets).toList();
    expect(all.map((w) => w.id).toSet().length, all.length);
    for (final w in all) {
      expect(w.sizes, contains(w.defaultSize), reason: w.id);
    }
    expect(apps.firstWhere((a) => a.id == 'builtin.lighting').widgets, isEmpty);
    expect(defaultHomeLayout().map((p) => p.widgetId), [
      'builtin.media.nowplaying',
      'builtin.map.mini',
      'builtin.charging.status',
      'builtin.battery.health',
      'builtin.trip.summary',
    ]);
  });

  group('battery', () {
    testWidgets('small: grade and charges, no pack figures', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.battery.health', WidgetSize.small);
      expect(text(tester, 'widget.battery.grade'), 'C');
      expect(text(tester, 'widget.battery.label'), 'Needs attention');
      expect(text(tester, 'widget.battery.charges'),
          '${sampleHealth().totalCharges} charges');
      expect(find.byKey(const Key('widget.battery.pack')), findsNothing);
      c.dispose();
    });

    testWidgets('wide: pack volts and amps, watering', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.battery.health', WidgetSize.wide);
      expect(text(tester, 'widget.battery.pack'), '50.4 V · 0.0 A');
      expect(text(tester, 'widget.battery.water'), sampleHealth().wateringLine);
      c.dispose();
    });

    testWidgets('no history: dashes, not numbers', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.battery.health', WidgetSize.small,
          history: false);
      expect(text(tester, 'widget.battery.grade'), '—');
      expect(text(tester, 'widget.battery.label'), 'No charge history');
      expect(find.byKey(const Key('widget.battery.charges')), findsNothing);
      c.dispose();
    });
  });

  group('charging', () {
    testWidgets('unplugged: state and when the last charge ended',
        (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.charging.status', WidgetSize.small,
          trip: sampleTrip());
      expect(text(tester, 'widget.charging.state'), 'Not plugged in');
      expect(text(tester, 'widget.charging.last'), 'Last charge Oct 16');
      c.dispose();
    });

    testWidgets('unplugged with no trip history: no date line',
        (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.charging.status', WidgetSize.small);
      expect(find.byKey(const Key('widget.charging.last')), findsNothing);
      c.dispose();
    });

    testWidgets('charging, wide: stage, amps, volts, Ah, temp', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.charging.status', WidgetSize.wide,
          values: equalizing());
      expect(text(tester, 'widget.charging.state'), 'Equalize stage');
      expect(text(tester, 'widget.charging.amps'), '2.8 A');
      expect(text(tester, 'widget.charging.volts'), '62.4 V');
      expect(text(tester, 'widget.charging.ah'), '141.6 Ah this charge');
      expect(text(tester, 'widget.charging.temp'), '— °C battery');
      // Time to full is on the arch, never here.
      expect(find.textContaining('Full in'), findsOneWidget);
      c.dispose();
    });
  });

  group('trip', () {
    testWidgets('small: miles and Wh/mi', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.trip.summary', WidgetSize.small,
          trip: sampleTrip());
      expect(text(tester, 'widget.trip.miles'), '3.4 mi');
      expect(text(tester, 'widget.trip.whmi'), '139 Wh/mi');
      expect(find.byKey(const Key('widget.trip.bar')), findsNothing);
      c.dispose();
    });

    testWidgets('wide: regen share and the bar', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.trip.summary', WidgetSize.wide,
          trip: sampleTrip());
      expect(text(tester, 'widget.trip.regen'), 'Regen 15 %');
      expect(find.byKey(const Key('widget.trip.bar')), findsOneWidget);
      c.dispose();
    });

    testWidgets('a new drive: dashes', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.trip.summary', WidgetSize.wide);
      expect(text(tester, 'widget.trip.miles'), '0.0 mi');
      expect(text(tester, 'widget.trip.whmi'), '— Wh/mi');
      expect(text(tester, 'widget.trip.regen'), 'Regen —');
      c.dispose();
    });
  });

  group('media', () {
    testWidgets('small: title and play/pause only', (tester) async {
      final c = await pumpSpec(
          tester, 'builtin.media.nowplaying', WidgetSize.small);
      expect(text(tester, 'media.small.title'), 'Back Nine Sunset');
      expect(find.byKey(const Key('media.small.play')), findsOneWidget);
      expect(find.byKey(const Key('media.small.prev')), findsNothing);
      expect(find.byKey(const Key('media.small.next')), findsNothing);
      final playing = c.media.state.value.playing;
      await tester.tap(find.byKey(const Key('media.small.play')));
      await tester.pump();
      expect(c.media.state.value.playing, !playing);
      c.dispose();
    });

    testWidgets('wide: the now-playing card', (tester) async {
      final c =
          await pumpSpec(tester, 'builtin.media.nowplaying', WidgetSize.wide);
      expect(find.byKey(const Key('media.tile.title')), findsOneWidget);
      c.dispose();
    });
  });

  group('map', () {
    testWidgets('live mini map with a fix', (tester) async {
      final c = await pumpSpec(tester, 'builtin.map.mini', WidgetSize.small);
      expect(find.byKey(const Key('map.tile.view')), findsOneWidget);
      expect(text(tester, 'map.tile.label'), 'Map');
      c.dispose();
    });

    testWidgets('no fix says so', (tester) async {
      final c = await pumpSpec(tester, 'builtin.map.mini', WidgetSize.small,
          values: {...parked(), ...gpsAt(4, fix: false)});
      expect(text(tester, 'map.tile.label'), 'Map · No GPS');
      c.dispose();
    });
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/home_widgets_test.dart`
Expected: FAIL: `defaultHomeLayout` undefined; `builtin.*` widget ids not found (`firstWhere` "No element").

- [ ] **Step 3: Create `lib/src/widgets/glance.dart`**

```dart
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

/// The body of a data widget on Home: a small label, one main figure and a
/// line or two under it. A wide widget adds a [side] column. "—" stands in
/// for anything missing; a stale figure is drawn faint.
class Glance extends StatelessWidget {
  const Glance({
    super.key,
    required this.label,
    required this.figure,
    required this.figureKey,
    this.figureStyle,
    this.stale = false,
    this.lines = const [],
    this.side,
  });

  final String label;
  final String figure;
  final Key figureKey;

  /// Defaults to `numberL`; words (a charge state) use a smaller style.
  final TextStyle? figureStyle;
  final bool stale;
  final List<Widget> lines;
  final Widget? side;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final main = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(label, style: t.caption.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(figure,
            key: figureKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: (figureStyle ?? t.numberL)
                .copyWith(color: stale ? p.textFaint : p.text)),
        for (final l in lines) ...[const SizedBox(height: 2), l],
      ],
    );
    final s = side;
    if (s == null) return main;
    return Row(children: [
      Expanded(child: main),
      const SizedBox(width: 20),
      Expanded(child: s),
    ]);
  }

  /// A side column of [glanceLine]s, vertically centred.
  static Widget column(List<Widget> children) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: children,
      );
}

/// One line under a [Glance] figure or in its side column.
Widget glanceLine(BuildContext context, String text,
        {Key? key, Color? color}) =>
    Text(text,
        key: key,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.type.small.copyWith(color: color));
```

- [ ] **Step 4: Move the short date into `lib/src/format.dart`**

Append to `lib/src/format.dart`:

```dart
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "2:05" today, "Oct 15" before.
String shortDateText(DateTime at, DateTime now) {
  final l = at.toLocal();
  if (l.year == now.year && l.month == now.month && l.day == now.day) {
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    return '$h:${l.minute.toString().padLeft(2, '0')}';
  }
  return '${_months[l.month - 1]} ${l.day}';
}
```

In `lib/src/apps/trip_app.dart`, delete the `static const _months = [...]` list and the `static String _started(...)` method, and change the `started` metric to:

```dart
          _Metric('started', 'Started',
              (x) => shortDateText(x.startedAt, dash.now())),
```

(`format.dart` is already imported there: `fixed` comes from it.)

- [ ] **Step 5: Add `TripWidget` to `lib/src/apps/trip_app.dart`**

Add imports at the top (keep the existing ones):

```dart
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
```

Append:

```dart
/// Home widget: this drive's miles and Wh/mi; wide adds the regen share
/// and a draw-vs-regen bar.
class TripWidget extends StatelessWidget {
  const TripWidget({super.key, required this.size});
  final WidgetSize size;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return ListenableBuilder(
      listenable: dash.trip,
      builder: (context, _) {
        final p = context.palette;
        final d = dash.trip.meter.drive;
        final w = d.whPerMile;
        final regen = d.regenPct;
        return Glance(
          label: 'This drive',
          figure: '${fixed(d.miles, 1)} mi',
          figureKey: const Key('widget.trip.miles'),
          lines: [
            glanceLine(context, w == null ? '— Wh/mi' : '${w.round()} Wh/mi',
                key: const Key('widget.trip.whmi')),
          ],
          side: size == WidgetSize.wide
              ? Glance.column([
                  glanceLine(context,
                      regen == null ? 'Regen —' : 'Regen ${regen.round()} %',
                      key: const Key('widget.trip.regen'),
                      color: regen == null ? null : p.charge),
                  const SizedBox(height: 10),
                  _RegenBar(
                      share: regen == null ? 0 : (regen / 100).clamp(0.0, 1.0)),
                ])
              : null,
        );
      },
    );
  }
}

/// Draw vs regen for this drive: the green end is the share won back.
class _RegenBar extends StatelessWidget {
  const _RegenBar({required this.share});
  final double share;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        key: const Key('widget.trip.bar'),
        height: 8,
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(color: p.text),
          FractionallySizedBox(
            alignment: Alignment.centerRight,
            widthFactor: share,
            child: ColoredBox(color: p.charge),
          ),
        ]),
      ),
    );
  }
}
```

- [ ] **Step 6: Extract `BatteryHealthLoader` and add `BatteryWidget` in `lib/src/apps/battery_app.dart`**

Add imports (keep existing ones; add any of these that are missing):

```dart
import '../backend.dart';
import '../format.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
```

Replace the `BatteryPane` class and its `_BatteryPaneState` (the code from `class BatteryPane extends StatefulWidget` through the end of `_BatteryPaneState`) with:

```dart
/// Loads the battery health view for the current backend and watering log,
/// again when either changes. Shared by the pane and the Home widget.
class BatteryHealthLoader extends StatefulWidget {
  const BatteryHealthLoader({super.key, required this.builder});
  final Widget Function(
      BuildContext context, AsyncSnapshot<BatteryHealthView> snap) builder;

  @override
  State<BatteryHealthLoader> createState() => _BatteryHealthLoaderState();
}

class _BatteryHealthLoaderState extends State<BatteryHealthLoader> {
  Future<BatteryHealthView>? _future;
  DashBackend? _for;
  int _wateringCount = -1;

  void _refresh(DashController dash) {
    final w = dash.settings.watering;
    if (_for != dash.backend || _wateringCount != w.length) {
      _for = dash.backend;
      _wateringCount = w.length;
      _future = dash.backend.batteryHealth(watering: w);
    }
  }

  @override
  Widget build(BuildContext context) {
    _refresh(context.dash);
    return FutureBuilder<BatteryHealthView>(
        future: _future, builder: widget.builder);
  }
}

class BatteryPane extends StatelessWidget {
  const BatteryPane({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Battery', back: true),
      Expanded(
        child: BatteryHealthLoader(
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.history_toggle_off_rounded,
                      size: 48, color: context.palette.textDim),
                  const SizedBox(height: 12),
                  Text('Battery health needs the charge history',
                      textAlign: TextAlign.center,
                      style: context.type.body
                          .copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(
                      'History sync is wired in M2; in M0 only the simulated '
                      'charger has history.',
                      textAlign: TextAlign.center,
                      style: context.type.small),
                ]),
              );
            }
            final v = snap.data;
            if (v == null) {
              return const Center(child: CircularProgressIndicator());
            }
            return _BatteryBody(view: v);
          },
        ),
      ),
    ]);
  }
}
```

Append:

```dart
/// Home widget: health grade and charges logged; wide adds the pack's
/// volts and amps and the watering line. Not the SOC (it is on the arch).
class BatteryWidget extends StatelessWidget {
  const BatteryWidget({super.key, required this.size});
  final WidgetSize size;

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final profile = context.dash.profile;
    return BatteryHealthLoader(builder: (context, snap) {
      final v = snap.hasError ? null : snap.data;
      final volts = fixed(bus.number(Keys.packVoltage), 1);
      final amps = fixed(profile.packSign(bus.number(Keys.packCurrent)), 1);
      return Glance(
        label: 'Battery',
        figure: v?.grade ?? '—',
        figureKey: const Key('widget.battery.grade'),
        lines: [
          glanceLine(context, v == null ? 'No charge history' : v.gradeLabel,
              key: const Key('widget.battery.label')),
          if (v != null)
            glanceLine(context, '${v.totalCharges} charges',
                key: const Key('widget.battery.charges')),
        ],
        side: size == WidgetSize.wide
            ? Glance.column([
                glanceLine(context, '${volts ?? '—'} V · ${amps ?? '—'} A',
                    key: const Key('widget.battery.pack')),
                if (v != null)
                  glanceLine(context, v.wateringLine,
                      key: const Key('widget.battery.water'),
                      color: v.wateringOverdue ? context.palette.warn : null),
              ])
            : null,
      );
    });
  }
}
```

- [ ] **Step 7: Add `ChargingWidget` to `lib/src/apps/charging_app.dart`**

Add imports (keep existing ones; add any missing):

```dart
import '../format.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
```

Change the doc comment on `chargingSubtitle` to `/// The charge state in a few words (only what the stage doesn't say).`

Append:

```dart
/// Home widget. Unplugged: the state and when the last charge ended (the
/// start of the "since charge" trip). Charging: the stage and amps; wide
/// adds volts, Ah this charge and battery temperature. Never time to full
/// (the arch shows it).
class ChargingWidget extends StatelessWidget {
  const ChargingWidget({super.key, required this.size});
  final WidgetSize size;

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final dash = context.dash;
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final since = dash.trip.meter.sinceCharge.startedAt;
    final amps = fixed(bus.number(Keys.chargerAmps), 1);
    final volts = fixed(bus.number(Keys.chargerVolts), 1);
    final ah = fixed(bus.number(Keys.chargerAmpHours), 1);
    final temp = fixed(bus.number(Keys.chargerBatteryTempC));
    return Glance(
      label: 'Charging',
      figure: chargingSubtitle(context) ?? 'Charging',
      figureKey: const Key('widget.charging.state'),
      figureStyle: context.type.numberM,
      lines: [
        if (charging)
          glanceLine(context, '${amps ?? '—'} A',
              key: const Key('widget.charging.amps'))
        else if (since.year >= 2000)
          glanceLine(
              context, 'Last charge ${shortDateText(since, dash.now())}',
              key: const Key('widget.charging.last')),
      ],
      side: size == WidgetSize.wide
          ? Glance.column([
              glanceLine(context, '${volts ?? '—'} V',
                  key: const Key('widget.charging.volts')),
              glanceLine(context, '${ah ?? '—'} Ah this charge',
                  key: const Key('widget.charging.ah')),
              glanceLine(context, '${temp ?? '—'} °C battery',
                  key: const Key('widget.charging.temp')),
            ])
          : null,
    );
  }
}
```

- [ ] **Step 8: Media: `Transport.playOnly` and `MediaSmallWidget` in `lib/src/apps/media_app.dart`**

In `Transport`, add the parameter `this.playOnly = false` to the constructor and the field:

```dart
  /// Only play/pause (the small Home widget).
  final bool playOnly;
```

In `Transport.build`, replace the final `return Row(...)` with:

```dart
    final play = button(
        'play',
        state.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        state.playing ? 'Pause' : 'Play',
        media.togglePlay,
        primary: true);
    if (playOnly) return play;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      button('prev', Icons.skip_previous_rounded, 'Previous', media.previous),
      SizedBox(width: size * .2),
      play,
      SizedBox(width: size * .2),
      button('next', Icons.skip_next_rounded, 'Next', media.next),
    ]);
```

Change `MediaTile`'s doc comment to `/// The wide Home widget: art, title, artist · phone, transport, progress.` and append after `MediaTile`:

```dart
/// The small Home widget: title, artist · phone, play/pause.
class MediaSmallWidget extends StatelessWidget {
  const MediaSmallWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return _Media(builder: (context, m, s) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(s.track?.title ?? 'Media',
            key: const Key('media.small.title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.body.copyWith(fontWeight: FontWeight.w700)),
        Text(_subtitle(s),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: t.small),
        const Spacer(),
        Transport(
            media: m,
            state: s,
            size: 64,
            keyPrefix: 'media.small',
            playOnly: true),
      ]);
    });
  }
}
```

- [ ] **Step 9: Register the widgets in `lib/src/builtins.dart`**

Add imports:

```dart
import 'widgets/home_layout.dart';
import 'widgets/widget_spec.dart';
```

Add a `widgets:` list to these entries (leave `homeTile` in place for now; Task 3 removes it):

Media:
```dart
        widgets: [
          WidgetSpec(
            id: 'builtin.media.nowplaying',
            title: 'Now playing',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            defaultSize: WidgetSize.wide,
            builder: (_, size) => size == WidgetSize.wide
                ? const MediaTile()
                : const MediaSmallWidget(),
          ),
        ],
```

Map:
```dart
        widgets: [
          WidgetSpec(
            id: 'builtin.map.mini',
            title: 'Mini map',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, __) => const MapTile(),
          ),
        ],
```

Charging:
```dart
        widgets: [
          WidgetSpec(
            id: 'builtin.charging.status',
            title: 'Charge status',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => ChargingWidget(size: size),
          ),
        ],
```

Battery:
```dart
        widgets: [
          WidgetSpec(
            id: 'builtin.battery.health',
            title: 'Battery health',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => BatteryWidget(size: size),
          ),
        ],
```

Trip:
```dart
        widgets: [
          WidgetSpec(
            id: 'builtin.trip.summary',
            title: 'This drive',
            sizes: const {WidgetSize.small, WidgetSize.wide},
            builder: (_, size) => TripWidget(size: size),
          ),
        ],
```

Append to the file:

```dart
/// Home on first run: today's first page.
List<Placement> defaultHomeLayout() => const [
      Placement('builtin.media.nowplaying', WidgetSize.wide),
      Placement('builtin.map.mini', WidgetSize.small),
      Placement('builtin.charging.status', WidgetSize.small),
      Placement('builtin.battery.health', WidgetSize.small),
      Placement('builtin.trip.summary', WidgetSize.small),
    ];
```

- [ ] **Step 10: Run the new tests**

Run: `flutter test test/home_widgets_test.dart`
Expected: PASS (16 tests). If `widget.battery.pack` shows `-0.0 A`, the profile's `packSign` flips 0.0; fix by normalising in `BatteryWidget`: `final a = profile.packSign(...); final amps = fixed(a == 0 ? 0.0 : a, 1);` and re-run.

- [ ] **Step 11: Run the full suite**

Run: `flutter test`
Expected: PASS (Home still draws the old tiles; goldens unchanged).

- [ ] **Step 12: Commit**

```bash
git add lib/src/widgets/glance.dart lib/src/format.dart lib/src/apps/trip_app.dart lib/src/apps/battery_app.dart lib/src/apps/charging_app.dart lib/src/apps/media_app.dart lib/src/builtins.dart test/home_widgets_test.dart
git commit -m "Home widgets: live widgets for Media, Map, Charging, Battery and Trip

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01PuuQkY2hPWW5ireiwyjUJ3"
```

---

### Task 3: Home draws the HomeLayout; HomeTile goes

**Files:**
- Modify: `lib/src/apps/home_app.dart` (rewrite)
- Modify: `lib/src/dash_controller.dart` (`homeLayout`)
- Modify: `lib/main.dart` (load `HomeLayout`)
- Modify: `lib/src/shell/status_bar.dart` (`_onScreen`)
- Modify: `lib/src/registry.dart` (delete `HomeTile`, `homeTile`)
- Modify: `lib/src/builtins.dart` (delete `homeTile:` lines; update doc comment)
- Modify: `lib/src/apps/trip_app.dart` (delete `tripSubtitle`)
- Modify: `test/widgets_test.dart`, `test/map_test.dart`
- Regenerate: `test/goldens/*.png`

**Interfaces:**
- Consumes: `HomeLayout`, `PlacedWidget`, `defaultHomeLayout()`, built-in widget ids (Tasks 1-2).
- Produces:
  - `DashController({..., HomeLayout? homeLayout})`, `DashController.homeLayout`
  - `HomeWidgetView({required PlacedWidget placed})` with key `home.<widgetId>` (e.g. `home.builtin.charging.status`)
  - `HomePane.rows(List<PlacedWidget?>)`: a `null` cell is reserved for Task 4's Add widget cell

- [ ] **Step 1: Update the existing tests to the new keys (they will fail)**

In `test/widgets_test.dart`:

1. Test `home tiles open apps in the pane; back returns home`: replace the loop and tap with

```dart
      // The default layout.
      for (final id in [
        'media.nowplaying',
        'map.mini',
        'charging.status',
        'battery.health',
        'trip.summary'
      ]) {
        expect(find.byKey(Key('home.builtin.$id')), findsOneWidget);
      }
      await tester.tap(find.byKey(const Key('home.builtin.charging.status')));
```

2. Test `disable and reorder from Apps > Edit`: replace the last two `expect`s with

```dart
      expect(find.byKey(const Key('home.builtin.battery.health')), findsNothing);
      expect(find.byKey(const Key('home.builtin.trip.summary')), findsOneWidget);
```

3. Test `disabling Media takes it off the rail and Home`: `Key('home.builtin.media')` becomes `Key('home.builtin.media.nowplaying')`.

4. Test `registration API: ...`: rename to `'registration API: a registered app gets widgets, a pane, a status widget and the same pane while moving'`; replace `homeTile: HomeTile(subtitle: (_) => 'Lap 3'),` with

```dart
        widgets: [
          WidgetSpec(
              id: 'test.timer.laps',
              title: 'Laps',
              builder: (_, __) => const Text('Lap 3', key: Key('timer.widget'))),
        ],
```

and right after the `pumpDash(...)` call add

```dart
      // A new app's widget is not on Home until the owner adds it.
      expect(find.byKey(const Key('timer.widget')), findsNothing);
      c.homeLayout.add('test.timer.laps');
      await tester.pump();
      expect(find.byKey(const Key('timer.widget')), findsOneWidget);
```

5. Test `home pages: dots appear once the tiles need a second page`: replace `homeTile: const HomeTile()),` with

```dart
              widgets: [
                WidgetSpec(
                    id: 'test.extra$i.w',
                    title: 'Extra $i',
                    builder: (_, __) => const Text('x'))
              ]),
```

change the comment and first controller to

```dart
      // The default layout fits one page (Media; Map + Charging; Battery
      // + Trip).
      final plain = await pumpDash(
          tester, controllerFor(FakeBackend(values: parked())));
```

and after the second `pumpDash` (the one with `more`) insert before the `expect`:

```dart
      for (var i = 0; i < 3; i++) {
        c.homeLayout.add('test.extra$i.w');
      }
      await tester.pump();
```

6. Delete the test `home tile: this drive miles and Wh/mi` (covered by `test/home_widgets_test.dart`).

7. Test `touch targets are 64 px or more`: replace `for (final id in ['media', 'charging', 'battery', 'lighting'])` with `for (final id in ['media.nowplaying', 'map.mini', 'charging.status', 'battery.health', 'trip.summary'])`.

8. Add `import 'package:cart_dash/src/widgets/widget_spec.dart';` to the imports.

In `test/map_test.dart` lines 301 and 303: `Key('home.builtin.map')` becomes `Key('home.builtin.map.mini')`.

Run: `flutter test test/widgets_test.dart test/map_test.dart`
Expected: FAIL (`homeLayout` not defined on `DashController`; `home.builtin.*.*` keys not found).

- [ ] **Step 2: Add `homeLayout` to `lib/src/dash_controller.dart`**

Add imports:

```dart
import 'builtins.dart';
import 'widgets/home_layout.dart';
```

Constructor: add the parameter `HomeLayout? homeLayout,` after `MapTiles? mapTiles,`, and add to the initializer list after the `mapTiles = ...` line:

```dart
        homeLayout =
            homeLayout ?? HomeLayout.memory(registry, defaultHomeLayout()),
```

Add the field after `final MapTiles mapTiles;`:

```dart
  /// The owner's widgets on Home (`home.v1`).
  final HomeLayout homeLayout;
```

In `dispose()`, add `homeLayout.dispose();` before `trip.dispose();`.

- [ ] **Step 3: Load it in `lib/main.dart`**

Add `import 'src/widgets/home_layout.dart';`. After `final registry = await AppRegistry.load(prefs, builtInApps());` add:

```dart
  final homeLayout =
      await HomeLayout.load(prefs, registry, defaultHomeLayout());
```

and pass `homeLayout: homeLayout,` to `DashController(...)` after `registry: registry,`.

- [ ] **Step 4: Rewrite `lib/src/apps/home_app.dart`**

```dart
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../widgets/home_layout.dart';
import '../widgets/widget_spec.dart';

/// Home: the owner's widgets ([HomeLayout]) in order, two columns, three
/// rows a page (a wide widget takes a whole row), paged sideways with dots
/// when there is more than one page. Tapping a widget opens its app in this
/// pane; the car stage stays.
class HomePane extends StatefulWidget {
  const HomePane({super.key});

  static const double gap = 16;
  static const int rowsPerPage = 3;

  /// Rows: a wide widget alone, small ones in pairs, in list order (a wide
  /// widget closes a half-filled row). A null cell is small.
  static List<List<PlacedWidget?>> rows(List<PlacedWidget?> cells) {
    final out = <List<PlacedWidget?>>[];
    List<PlacedWidget?>? half;
    for (final c in cells) {
      if (c != null && c.size == WidgetSize.wide) {
        out.add([c]);
        half = null;
      } else if (half != null) {
        half.add(c);
        half = null;
      } else {
        half = [c];
        out.add(half);
      }
    }
    return out;
  }

  @override
  State<HomePane> createState() => _HomePaneState();
}

class _HomePaneState extends State<HomePane> {
  final _pager = PageController();
  int _page = 0;

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final layout = context.dash.homeLayout;
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) {
        final all = HomePane.rows(layout.visible);
        final pages = <List<List<PlacedWidget?>>>[
          for (var i = 0; i < all.length; i += HomePane.rowsPerPage)
            all.sublist(i, (i + HomePane.rowsPerPage).clamp(0, all.length)),
        ];
        return LayoutBuilder(builder: (context, box) {
          const rows = HomePane.rowsPerPage, gap = HomePane.gap;
          final rowHeight = (box.maxHeight - 24 - gap * rows) / rows;
          return Column(children: [
            Expanded(
              child: PageView(
                controller: _pager,
                onPageChanged: (i) => setState(() => _page = i),
                children: [
                  for (final page in pages)
                    Column(children: [
                      for (final row in page) ...[
                        SizedBox(
                          height: rowHeight,
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final (i, c) in row.indexed) ...[
                                  if (i > 0) const SizedBox(width: gap),
                                  Expanded(child: HomeWidgetView(placed: c!)),
                                ],
                                if (row.length == 1 &&
                                    row.single!.size == WidgetSize.small)
                                  const Expanded(child: SizedBox()),
                              ]),
                        ),
                        const SizedBox(height: gap),
                      ],
                    ]),
                ],
              ),
            ),
            SizedBox(
              height: 24,
              child: pages.length > 1
                  ? PageDots(count: pages.length, index: _page)
                  : null,
            ),
          ]);
        });
      },
    );
  }
}

/// One widget on Home: its live content in a tile; tapping opens its app.
class HomeWidgetView extends StatelessWidget {
  const HomeWidgetView({super.key, required this.placed});
  final PlacedWidget placed;

  @override
  Widget build(BuildContext context) {
    final spec = placed.spec;
    return CartTile(
      key: Key('home.${spec.id}'),
      semanticLabel: spec.title,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      onTap: () => context.dashRead.open(placed.app.id),
      child: spec.builder(context, placed.size),
    );
  }
}
```

- [ ] **Step 5: Status bar: "on screen" uses the layout (`lib/src/shell/status_bar.dart`)**

Replace `_onScreen` with:

```dart
  /// An app's status widget hides while the app itself is on screen (its
  /// pane, or Home with one of its widgets).
  static bool _onScreen(DashController dash, String id) =>
      dash.currentApp == id ||
      (dash.currentApp == kHomeAppId &&
          dash.homeLayout.visible.any((w) => w.app.id == id));
```

- [ ] **Step 6: Delete `HomeTile`**

In `lib/src/registry.dart`: delete the `HomeTile` class, the `homeTile` constructor parameter and field, and the `[homeTile]` doc line.

In `lib/src/builtins.dart`: delete every `homeTile: ...` line. Replace the doc comment on `builtInApps` with:

```dart
/// Built-in apps, registered through the same API mini apps will use.
/// Default order (rail and Apps drawer): Home, Media, Map, Charging, Battery,
/// Trip, Lighting, Apps, Settings. Home shows the owner's widgets
/// ([defaultHomeLayout] on first run); Lighting and Settings have none.
```

In `lib/src/apps/trip_app.dart`: delete `tripSubtitle` and its doc comment.

Run: `flutter analyze lib test`
Expected: `No issues found!` (fix any leftover `HomeTile`/`tripSubtitle` references it names).

- [ ] **Step 7: Run the updated tests**

Run: `flutter test test/widgets_test.dart test/map_test.dart test/home_widgets_test.dart test/home_layout_test.dart`
Expected: PASS.

- [ ] **Step 8: Regenerate the goldens and look at them**

Run: `flutter test --update-goldens test/goldens_test.dart`, then `flutter test test/goldens_test.dart`
Expected: PASS. Open `test/goldens/home_day.png`, `home_night.png`, `home_charging_day.png` and `home_moving_day.png`: the same layout as before, with Charging, Battery and Trip now showing figures (grade "C", "Not plugged in", "0.0 mi"/"3.4 mi"), and no Lighting tile anywhere.

- [ ] **Step 9: Full suite**

Run: `flutter test`
Expected: PASS.

- [ ] **Step 10: Commit**

```bash
git add lib/src/apps/home_app.dart lib/src/dash_controller.dart lib/main.dart lib/src/shell/status_bar.dart lib/src/registry.dart lib/src/builtins.dart lib/src/apps/trip_app.dart test/widgets_test.dart test/map_test.dart test/goldens
git commit -m "Home draws the owner's widgets; launcher tiles are gone

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01PuuQkY2hPWW5ireiwyjUJ3"
```

---

### Task 4: Edit mode, the picker, and Settings › Home

**Files:**
- Modify: `lib/src/dash_controller.dart` (edit-mode state)
- Modify: `lib/src/apps/home_app.dart` (replace with the version below)
- Create: `lib/src/widgets/widget_picker.dart`
- Modify: `lib/src/apps/settings_app.dart` (Home entry and page)
- Modify: `test/widgets_test.dart` (touch targets)
- Test: `test/home_widgets_test.dart` (new group `edit mode`)

**Interfaces:**
- Consumes: `HomeLayout` (`visible`, `available`, `isNew`, `markSeen`, `add`, `remove`, `resize`, `move`), `HomePane.rows`, `PaneHeader({title, back, onBack})`, `SectionLabel(String)`.
- Produces:
  - `DashController.editingHome`, `editHome()`, `doneEditingHome()`; `open(id)` and `openSettings()` end edit mode when leaving Home.
  - Keys: `home.done`, `home.add`, `home.edit.remove.<id>`, `home.edit.size.<id>`, `picker.<id>`, `picker.<id>.new`, `picker.empty`, `settings.page.home`, `settings.home.edit`.

- [ ] **Step 1: Write the failing tests**

Append to `main()` in `test/home_widgets_test.dart`:

```dart
  group('edit mode', () {
    Future<DashController> home(WidgetTester tester,
            {List<AppEntry> extra = const []}) =>
        pumpDash(
            tester,
            controllerFor(FakeBackend(values: parked()),
                registry: AppRegistry.memory([...builtInApps(), ...extra])));

    Future<void> tap(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    List<String> placed(DashController c) =>
        [for (final w in c.homeLayout.visible) w.spec.id];

    testWidgets('long-press enters edit mode; taps no longer open apps',
        (tester) async {
      final c = await home(tester);
      await tester.longPress(find.byKey(const Key('home.builtin.trip.summary')));
      await tester.pump();
      expect(c.editingHome, isTrue);
      expect(find.byKey(const Key('home.done')), findsOneWidget);
      expect(find.byKey(const Key('home.add')), findsOneWidget);
      await tester.tap(find.byKey(const Key('home.builtin.trip.summary')));
      await tester.pump();
      expect(c.currentApp, 'builtin.home');
      await tap(tester, 'home.done');
      expect(c.editingHome, isFalse);
      expect(find.byKey(const Key('home.add')), findsNothing);
      c.dispose();
    });

    testWidgets('remove and resize', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      await tap(tester, 'home.edit.remove.builtin.battery.health');
      expect(placed(c), isNot(contains('builtin.battery.health')));
      await tap(tester, 'home.edit.size.builtin.trip.summary');
      expect(c.homeLayout.visible.last.size, WidgetSize.wide);
      expect(find.byKey(const Key('widget.trip.bar')), findsOneWidget);
      c.dispose();
    });

    testWidgets('drag to reorder (press and hold, then move)', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      final from = tester
          .getCenter(find.byKey(const Key('home.builtin.trip.summary')));
      final to =
          tester.getCenter(find.byKey(const Key('home.builtin.map.mini')));
      final g = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveTo(to);
      await tester.pump();
      await g.up();
      await tester.pump();
      expect(placed(c).indexOf('builtin.trip.summary'), 1);
      c.dispose();
    });

    testWidgets('Add widget: the picker lists what is not on Home',
        (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      c.homeLayout.remove('builtin.battery.health');
      await tester.pump();
      await tap(tester, 'home.add');
      expect(find.byKey(const Key('picker.builtin.battery.health')),
          findsOneWidget);
      expect(find.byKey(const Key('picker.builtin.trip.summary')),
          findsNothing);
      await tap(tester, 'picker.builtin.battery.health');
      expect(placed(c).last, 'builtin.battery.health');
      // Back on Home, still editing.
      expect(find.byKey(const Key('home.done')), findsOneWidget);
      c.dispose();
    });

    testWidgets("a new app's widget is marked New, once", (tester) async {
      final extra = AppEntry(
        id: 'test.garage',
        label: 'Garage',
        icon: Icons.garage_outlined,
        pane: (_) => const SizedBox(),
        widgets: [
          WidgetSpec(
              id: 'test.garage.door',
              title: 'Door',
              builder: (_, __) => const Text('Closed')),
        ],
      );
      final registry = AppRegistry.memory([...builtInApps(), extra]);
      // Home was set up before Garage existed: only the built-ins are seen.
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              registry: registry,
              homeLayout: HomeLayout.memory(registry, defaultHomeLayout(),
                  seen: {
                    for (final a in builtInApps())
                      for (final w in a.widgets) w.id
                  })));
      c.editHome();
      await tester.pump();
      await tap(tester, 'home.add');
      expect(find.byKey(const Key('picker.test.garage.door.new')),
          findsOneWidget);
      expect(find.byKey(const Key('picker.test.garage.door')), findsOneWidget);
      await tap(tester, 'pane.back');
      await tap(tester, 'home.add');
      expect(find.byKey(const Key('picker.test.garage.door.new')),
          findsNothing);
      c.dispose();
    });

    testWidgets('picker with nothing left says so', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      for (final w in c.homeLayout.available) {
        c.homeLayout.add(w.spec.id);
      }
      await tester.pump();
      await tap(tester, 'home.add');
      expect(find.byKey(const Key('picker.empty')), findsOneWidget);
      c.dispose();
    });

    testWidgets('an empty Home shows Add widget (not editing)',
        (tester) async {
      final c = await home(tester);
      for (final w in [...c.homeLayout.visible]) {
        c.homeLayout.remove(w.spec.id);
      }
      await tester.pump();
      expect(c.editingHome, isFalse);
      expect(find.byKey(const Key('home.add')), findsOneWidget);
      c.dispose();
    });

    testWidgets('removing the last page clamps the page and the dots',
        (tester) async {
      final more = [
        for (var i = 0; i < 4; i++)
          AppEntry(
              id: 'test.extra$i',
              label: 'Extra $i',
              icon: Icons.extension_outlined,
              pane: (_) => const SizedBox(),
              widgets: [
                WidgetSpec(
                    id: 'test.extra$i.w',
                    title: 'Extra $i',
                    builder: (_, __) => const Text('x'))
              ]),
      ];
      final c = await home(tester, extra: more);
      for (var i = 0; i < 4; i++) {
        c.homeLayout.add('test.extra$i.w');
      }
      c.editHome();
      await tester.pump();
      expect(find.byType(PageDots), findsOneWidget);
      await tester.fling(find.byType(PageView), const Offset(-400, 0), 2000);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      for (var i = 0; i < 4; i++) {
        c.homeLayout.remove('test.extra$i.w');
      }
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('home.builtin.media.nowplaying')),
          findsOneWidget);
      c.dispose();
    });

    testWidgets('editing keeps working while moving', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b));
      c.editHome();
      await tester.pump();
      b.put(cruising());
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.editingHome, isTrue);
      await tap(tester, 'home.edit.remove.builtin.map.mini');
      expect(placed(c), isNot(contains('builtin.map.mini')));
      c.dispose();
    });

    testWidgets('leaving Home ends edit mode', (tester) async {
      final c = await home(tester);
      c.editHome();
      await tester.pump();
      await tap(tester, 'rail.builtin.media');
      expect(c.editingHome, isFalse);
      await tap(tester, 'rail.builtin.home');
      expect(find.byKey(const Key('home.done')), findsNothing);
      c.dispose();
    });

    testWidgets('Settings › Home › Edit widgets opens Home in edit mode',
        (tester) async {
      final c = await home(tester);
      c.openSettings();
      await tester.pump();
      expect(find.byKey(const Key('settings.page.home')), findsOneWidget);
      await tap(tester, 'settings.page.home');
      await tap(tester, 'settings.home.edit');
      expect(c.currentApp, 'builtin.home');
      expect(c.editingHome, isTrue);
      c.dispose();
    });
  });
```

The New-badge test needs two small additions, made in Step 3 and Step 4: `HomeLayout.memory` takes an optional `seen`, and `controllerFor` (in `test/helpers.dart`) takes an optional `homeLayout`.

Add `import 'package:cart_dash/src/widgets/home_layout.dart';` to the test imports.

Run: `flutter test test/home_widgets_test.dart`
Expected: FAIL to compile (`editingHome`, `editHome`, `seen:`, `homeLayout:` undefined).

- [ ] **Step 2: Edit-mode state in `lib/src/dash_controller.dart`**

Add after `String? _sourceError;`:

```dart
  bool _editingHome = false;
```

Add after the `settingsPage` getter:

```dart
  /// Home is in edit mode (long-press a widget, or Settings › Home).
  bool get editingHome => _editingHome;

  /// Opens Home in edit mode.
  void editHome() {
    _current = kHomeAppId;
    _editingHome = true;
    notifyListeners();
  }

  void doneEditingHome() {
    if (!_editingHome) return;
    _editingHome = false;
    notifyListeners();
  }
```

In `open(String id)`, after the first `if (...) return;` line add:

```dart
    if (id != kHomeAppId && _editingHome) {
      _editingHome = false;
      notifyListeners();
    }
```

In `openSettings`, add `_editingHome = false;` before `notifyListeners();`.

- [ ] **Step 3: `HomeLayout.memory` takes an optional `seen` (`lib/src/widgets/home_layout.dart`)**

Replace the `memory` factory with:

```dart
  /// [seen] defaults to every widget that exists now (nothing is New).
  factory HomeLayout.memory(AppRegistry registry, List<Placement> defaults,
          {Set<String>? seen}) =>
      HomeLayout._(null, registry, defaults, seen ?? _allIds(registry));
```

- [ ] **Step 4: `controllerFor` takes an optional `homeLayout` (`test/helpers.dart`)**

Add the parameter `HomeLayout? homeLayout,` after `AppRegistry? registry,` and pass `homeLayout: homeLayout,` to `DashController(...)` after `registry: ...`. Add `import 'package:cart_dash/src/widgets/home_layout.dart';`.

- [ ] **Step 5: Create `lib/src/widgets/widget_picker.dart`**

```dart
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../shell/pane.dart';
import 'home_layout.dart';
import 'widget_spec.dart';

/// Add widget: every enabled app's widgets that are not on Home, grouped by
/// app, each drawn live (not interactive) at its default size. Widgets never
/// seen in the picker before are marked New (cleared once it has opened).
class WidgetPicker extends StatefulWidget {
  const WidgetPicker({super.key, required this.layout, required this.onClose});
  final HomeLayout layout;
  final VoidCallback onClose;

  @override
  State<WidgetPicker> createState() => _WidgetPickerState();
}

class _WidgetPickerState extends State<WidgetPicker> {
  late final Set<String> _new;

  @override
  void initState() {
    super.initState();
    final l = widget.layout;
    _new = {
      for (final w in l.available)
        if (l.isNew(w.spec.id)) w.spec.id
    };
    WidgetsBinding.instance.addPostFrameCallback((_) => l.markSeen());
  }

  @override
  Widget build(BuildContext context) {
    final avail = widget.layout.available;
    final byApp = <String, List<PlacedWidget>>{};
    for (final w in avail) {
      (byApp[w.app.label] ??= []).add(w);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Add widget', back: true, onBack: widget.onClose),
      const SizedBox(height: 8),
      Expanded(
        child: avail.isEmpty
            ? Center(
                child: Text('Every widget is on Home',
                    key: const Key('picker.empty'), style: context.type.body))
            : ListView(children: [
                for (final e in byApp.entries) ...[
                  SectionLabel(e.key),
                  for (final w in e.value)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _Entry(
                        placed: w,
                        isNew: _new.contains(w.spec.id),
                        onTap: () {
                          widget.layout.add(w.spec.id);
                          widget.onClose();
                        },
                      ),
                    ),
                ],
              ]),
      ),
    ]);
  }
}

class _Entry extends StatelessWidget {
  const _Entry(
      {required this.placed, required this.isNew, required this.onTap});
  final PlacedWidget placed;
  final bool isNew;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final spec = placed.spec;
    return CartTile(
      key: Key('picker.${spec.id}'),
      semanticLabel: 'Add ${spec.title}',
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(spec.title,
              style: t.body.copyWith(fontWeight: FontWeight.w700)),
          if (isNew) ...[
            const SizedBox(width: 10),
            Container(
              key: Key('picker.${spec.id}.new'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              decoration: BoxDecoration(
                  color: p.accent, borderRadius: BorderRadius.circular(12)),
              child: Text('New',
                  style: t.caption.copyWith(
                      color: p.background, fontWeight: FontWeight.w700)),
            ),
          ],
        ]),
        const SizedBox(height: 10),
        SizedBox(
          height: 150,
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: placed.size == WidgetSize.wide ? 1 : .5,
            child: IgnorePointer(child: spec.builder(context, placed.size)),
          ),
        ),
      ]),
    );
  }
}
```

- [ ] **Step 6: Replace `lib/src/apps/home_app.dart` with the edit-mode version**

```dart
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../widgets/home_layout.dart';
import '../widgets/widget_picker.dart';
import '../widgets/widget_spec.dart';

/// Home: the owner's widgets ([HomeLayout]) in order, two columns, three
/// rows a page (a wide widget takes a whole row), paged sideways with dots
/// when there is more than one page. Tapping a widget opens its app in this
/// pane; the car stage stays. Long-press (or Settings › Home) enters edit
/// mode: × removes, the size button toggles small/wide, press-and-hold
/// drags to reorder, and Add widget (in the edit bar) opens the picker. An
/// empty Home shows an Add widget tile.
class HomePane extends StatefulWidget {
  const HomePane({super.key});

  static const double gap = 16;
  static const int rowsPerPage = 3;

  /// Rows: a wide widget alone, small ones in pairs, in list order (a wide
  /// widget closes a half-filled row). A null cell (Add widget) is small.
  static List<List<PlacedWidget?>> rows(List<PlacedWidget?> cells) {
    final out = <List<PlacedWidget?>>[];
    List<PlacedWidget?>? half;
    for (final c in cells) {
      if (c != null && c.size == WidgetSize.wide) {
        out.add([c]);
        half = null;
      } else if (half != null) {
        half.add(c);
        half = null;
      } else {
        half = [c];
        out.add(half);
      }
    }
    return out;
  }

  @override
  State<HomePane> createState() => _HomePaneState();
}

class _HomePaneState extends State<HomePane> {
  final _pager = PageController();
  int _page = 0;
  bool _picking = false;

  @override
  void dispose() {
    _pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final layout = dash.homeLayout;
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) {
        if (_picking) {
          return WidgetPicker(
              layout: layout,
              onClose: () => setState(() => _picking = false));
        }
        final editing = dash.editingHome;
        final placed = layout.visible;
        void pick() => setState(() => _picking = true);
        // The Add widget tile only for an empty Home outside edit mode;
        // while editing, Add widget is in the edit bar.
        final cells = <PlacedWidget?>[
          ...placed,
          if (!editing && placed.isEmpty) null,
        ];
        final all = HomePane.rows(cells);
        final pages = <List<List<PlacedWidget?>>>[
          for (var i = 0; i < all.length; i += HomePane.rowsPerPage)
            all.sublist(i, (i + HomePane.rowsPerPage).clamp(0, all.length)),
        ];
        if (_page >= pages.length) {
          _page = pages.length - 1;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _pager.hasClients) _pager.jumpToPage(_page);
          });
        }
        return Column(children: [
          if (editing) _EditBar(onAdd: pick, onDone: dash.doneEditingHome),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              const rows = HomePane.rowsPerPage, gap = HomePane.gap;
              final rowHeight = (box.maxHeight - 24 - gap * rows) / rows;
              return Column(children: [
                Expanded(
                  child: PageView(
                    controller: _pager,
                    onPageChanged: (i) => setState(() => _page = i),
                    children: [
                      for (final page in pages)
                        Column(children: [
                          for (final row in page) ...[
                            SizedBox(
                              height: rowHeight,
                              child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final (i, c) in row.indexed) ...[
                                      if (i > 0) const SizedBox(width: gap),
                                      Expanded(
                                        child: c == null
                                            ? _AddCell(onTap: pick)
                                            : HomeWidgetView(
                                                placed: c,
                                                editing: editing,
                                                index: placed.indexOf(c)),
                                      ),
                                    ],
                                    if (row.length == 1 &&
                                        (row.single == null ||
                                            row.single!.size ==
                                                WidgetSize.small))
                                      const Expanded(child: SizedBox()),
                                  ]),
                            ),
                            const SizedBox(height: gap),
                          ],
                        ]),
                    ],
                  ),
                ),
                SizedBox(
                  height: 24,
                  child: pages.length > 1
                      ? PageDots(count: pages.length, index: _page)
                      : null,
                ),
              ]);
            }),
          ),
        ]);
      },
    );
  }
}

/// One widget on Home. Normal: tap opens its app, long-press enters edit
/// mode. Editing: press and hold to drag it onto another widget's place,
/// × removes it, the size button toggles small/wide.
class HomeWidgetView extends StatelessWidget {
  const HomeWidgetView(
      {super.key, required this.placed, this.editing = false, this.index = 0});
  final PlacedWidget placed;
  final bool editing;

  /// Position among the visible widgets (the drop target index).
  final int index;

  @override
  Widget build(BuildContext context) {
    final spec = placed.spec;
    final dash = context.dashRead;
    final tile = CartTile(
      key: Key('home.${spec.id}'),
      semanticLabel: spec.title,
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
      onTap: editing ? null : () => dash.open(placed.app.id),
      child: IgnorePointer(
          ignoring: editing, child: spec.builder(context, placed.size)),
    );
    if (!editing) {
      return GestureDetector(onLongPress: dash.editHome, child: tile);
    }
    final layout = dash.homeLayout;
    final p = context.palette;
    final wide = placed.size == WidgetSize.wide;
    return LayoutBuilder(builder: (context, box) {
      return DragTarget<String>(
        onWillAcceptWithDetails: (d) => d.data != spec.id,
        onAcceptWithDetails: (d) => layout.move(d.data, index),
        builder: (context, over, _) => LongPressDraggable<String>(
          data: spec.id,
          feedback: Container(
            width: box.maxWidth,
            height: box.maxHeight,
            decoration: BoxDecoration(
              color: p.surfaceHigh.withValues(alpha: .9),
              borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
              border: Border.all(color: p.accent, width: 2),
            ),
          ),
          childWhenDragging: Opacity(opacity: .3, child: tile),
          child: Container(
            foregroundDecoration: over.isEmpty
                ? null
                : BoxDecoration(
                    borderRadius:
                        BorderRadius.circular(CartMetrics.tileRadius),
                    border: Border.all(color: p.accent, width: 3)),
            child: Stack(children: [
              Positioned.fill(child: tile),
              Positioned(
                top: 0,
                right: 0,
                child: _EditButton(
                  key: Key('home.edit.remove.${spec.id}'),
                  icon: Icons.close_rounded,
                  label: 'Remove ${spec.title}',
                  onTap: () => layout.remove(spec.id),
                ),
              ),
              if (spec.sizes.length > 1)
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: _EditButton(
                    key: Key('home.edit.size.${spec.id}'),
                    icon: wide
                        ? Icons.close_fullscreen_rounded
                        : Icons.open_in_full_rounded,
                    label: wide ? 'Make small' : 'Make wide',
                    onTap: () => layout.resize(spec.id,
                        wide ? WidgetSize.small : WidgetSize.wide),
                  ),
                ),
            ]),
          ),
        ),
      );
    });
  }
}

/// A 64 px edit control: a dark disc with a light icon.
class _EditButton extends StatelessWidget {
  const _EditButton(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 64,
          height: 64,
          child: Center(
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
              child: Icon(icon, size: 22, color: p.background),
            ),
          ),
        ),
      ),
    );
  }
}

/// Edit mode's top bar: title, Add widget, Done.
class _EditBar extends StatelessWidget {
  const _EditBar({required this.onAdd, required this.onDone});
  final VoidCallback onAdd;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return SizedBox(
      height: 64,
      child: Row(children: [
        Text('Edit Home', style: t.title.copyWith(fontSize: 24)),
        const Spacer(),
        TextButton.icon(
          key: const Key('home.add'),
          style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
          onPressed: onAdd,
          icon: Icon(Icons.add_rounded, color: p.text),
          label: Text('Add widget',
              style: t.body.copyWith(fontWeight: FontWeight.w600)),
        ),
        const SizedBox(width: 8),
        TextButton(
          key: const Key('home.done'),
          style: TextButton.styleFrom(minimumSize: const Size(96, 64)),
          onPressed: onDone,
          child: Text('Done',
              style: t.body
                  .copyWith(fontWeight: FontWeight.w700, color: p.accent)),
        ),
      ]),
    );
  }
}

class _AddCell extends StatelessWidget {
  const _AddCell({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return CartTile(
      key: const Key('home.add'),
      semanticLabel: 'Add widget',
      onTap: onTap,
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.add_rounded, size: 40, color: p.text),
        const SizedBox(height: 10),
        Text('Add widget', style: t.body.copyWith(fontWeight: FontWeight.w600)),
      ]),
    );
  }
}
```

If `CartMetrics.tileRadius` is not exported by `cart_ui`, use the same constant `map_app.dart` uses (`CartMetrics.tileRadius` is already used there, so it is).

- [ ] **Step 7: Settings › Home (`lib/src/apps/settings_app.dart`)**

In `SettingsPane.build`'s `switch`, after the `'display'` case add:

```dart
      'home' => _Page(title: 'Home', onBack: back, child: const _HomeSection()),
```

In `_Root.build`, after the `_Entry('display', ...)` entry add:

```dart
      _Entry('home', Icons.dashboard_customize_outlined, 'Home',
          value: '${dash.homeLayout.visible.length} widgets'),
```

Update the `SettingsPane` doc comment's page list to `(Faults first, with the active count; Display; Home; Charger; Data sources; About)`.

Append:

```dart
class _HomeSection extends StatelessWidget {
  const _HomeSection();

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final n = dash.homeLayout.visible.length;
    return _Row(
      label: 'Widgets',
      sub: '$n on Home. You can also long-press Home to edit it.',
      child: TextButton(
        key: const Key('settings.home.edit'),
        style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
        onPressed: dash.editHome,
        child: const Text('Edit widgets'),
      ),
    );
  }
}
```

- [ ] **Step 8: Touch targets cover the edit controls (`test/widgets_test.dart`)**

In `touch targets are 64 px or more`, before `c.open('builtin.charging');` add:

```dart
    c.editHome();
    await tester.pump();
    check(keyed('home.edit.'));
    check(keyed('home.add'));
    check(keyed('home.done'));
    c.doneEditingHome();
    await tester.pump();
```

- [ ] **Step 9: Run the tests**

Run: `flutter test test/home_widgets_test.dart test/widgets_test.dart`
Expected: PASS. If the drag test leaves the order unchanged, increase the hold to `Duration(milliseconds: 800)` (LongPressDraggable's default delay is `kLongPressTimeout`, 500 ms) and add `await tester.pump(const Duration(milliseconds: 50));` after `moveTo`.

- [ ] **Step 10: Regenerate goldens (Settings gained an entry) and run everything**

Run: `flutter test --update-goldens test/goldens_test.dart`, then `flutter test`
Expected: PASS. Check `test/goldens/settings_day.png` shows the new "Home · 5 widgets" row and nothing else moved off screen.

- [ ] **Step 11: Commit**

```bash
git add lib/src/dash_controller.dart lib/src/apps/home_app.dart lib/src/widgets/widget_picker.dart lib/src/widgets/home_layout.dart lib/src/apps/settings_app.dart test/helpers.dart test/home_widgets_test.dart test/widgets_test.dart test/goldens
git commit -m "Home edit mode: remove, resize, drag, Add widget picker, Settings > Home

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01PuuQkY2hPWW5ireiwyjUJ3"
```

---

### Task 5: Widget and edit-mode goldens

**Files:**
- Modify: `test/goldens_test.dart`
- Create: `test/goldens/widget_*.png`, `test/goldens/home_edit_*.png`, `test/goldens/home_picker_day.png`

**Interfaces:**
- Consumes: built-in widget ids, `DashController.editHome()`, keys `home.add` (Tasks 2-4).

- [ ] **Step 1: Add the goldens to `test/goldens_test.dart`**

Add imports:

```dart
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
```

Append inside `main()`:

```dart
  // Each built-in widget at both sizes, with live data and with nothing on
  // the bus ("—"), day and night: one small golden per widget and state.
  const widgetShots = {
    'media': 'builtin.media.nowplaying',
    'map': 'builtin.map.mini',
    'battery': 'builtin.battery.health',
    'charging': 'builtin.charging.status',
    'trip': 'builtin.trip.summary',
  };
  for (final e in widgetShots.entries) {
    for (final live in [true, false]) {
      for (final night in [false, true]) {
        final name =
            'widget_${e.key}_${live ? 'live' : 'missing'}_${night ? 'night' : 'day'}';
        testWidgets(name, (tester) async {
          final spec = builtInApps()
              .expand((a) => a.widgets)
              .firstWhere((w) => w.id == e.value);
          Widget cell(BuildContext context, WidgetSize size) => SizedBox(
                width: size == WidgetSize.wide ? 512 : 248,
                height: 180,
                child: CartTile(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                  child: spec.builder(context, size),
                ),
              );
          final host = AppEntry(
            id: 'test.board',
            label: 'Board',
            icon: Icons.crop_square,
            pane: (context) => Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: const Key('board'),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (spec.sizes.contains(WidgetSize.small))
                    cell(context, WidgetSize.small),
                  const SizedBox(height: 16),
                  if (spec.sizes.contains(WidgetSize.wide))
                    cell(context, WidgetSize.wide),
                ]),
              ),
            ),
          );
          final values = live
              ? (e.key == 'charging' ? equalizing(lights: night) : parked(lights: night))
              : <String, Object?>{Keys.bodyLights: night};
          final b = FakeBackend(
              values: values,
              health: live ? sampleHealth() : null,
              history: live ? sampleHistory() : null);
          final c = controllerFor(b,
              app: 'test.board',
              trip: live ? sampleTrip() : null,
              theme: night ? ThemeChoice.auto : ThemeChoice.day,
              registry: AppRegistry.memory([...builtInApps(), host]));
          await pumpDash(tester, c);
          await tester.pump();
          await expectLater(
              find.byKey(const Key('board')), matchesGoldenFile('goldens/$name.png'));
          c.dispose();
        });
      }
    }
  }

  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    testWidgets('home edit ($mode)', (tester) async {
      final c = controllerFor(FakeBackend(values: parked(lights: night)),
          theme: night ? ThemeChoice.auto : ThemeChoice.day);
      await pumpDash(tester, c);
      c.editHome();
      await tester.pump();
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/home_edit_$mode.png'));
      c.dispose();
    });
  }

  testWidgets('home picker (day)', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        theme: ThemeChoice.day);
    await pumpDash(tester, c);
    c.homeLayout.remove('builtin.battery.health');
    c.homeLayout.remove('builtin.trip.summary');
    c.editHome();
    await tester.pump();
    await tester.tap(find.byKey(const Key('home.add')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/home_picker_day.png'));
    c.dispose();
  });
```

- [ ] **Step 2: Generate and inspect**

Run: `flutter test --update-goldens test/goldens_test.dart`, then `flutter test test/goldens_test.dart`
Expected: PASS. Open every new `test/goldens/widget_*_missing_*.png`: each figure is "—" (or "Not plugged in" / "0.0 mi" / "Map · No GPS"), nothing overflows (no yellow-black stripes), and nothing is a made-up number. Open `home_edit_day.png`: × and size buttons on every widget, "Add widget" and "Done" in the bar at the top, still one page. Open `home_picker_day.png`: Battery and Trip listed with live previews.

- [ ] **Step 3: Full suite and analyzer**

Run: `flutter analyze lib test` then `flutter test`
Expected: `No issues found!`; all tests PASS.

- [ ] **Step 4: Commit**

```bash
git add test/goldens_test.dart test/goldens
git commit -m "Goldens: every Home widget live and missing, day and night; edit mode and picker

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01PuuQkY2hPWW5ireiwyjUJ3"
```
