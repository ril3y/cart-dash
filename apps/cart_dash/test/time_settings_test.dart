// Settings › Time & date: the dash's own time zone (the K706's system zone
// is stuck on Asia/Shanghai), 12/24 h, persistence, and the page at the head
// unit's ~512 px pane width.
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/format.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/time/system_time.dart';
import 'package:cart_dash/src/time/time_page.dart';
import 'package:cart_dash/src/time/wall_clock.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// 21:01 UTC on Oct 26 2026: 17:01 EDT in New York, 05:01 next day in
/// Shanghai (what the head unit's system zone shows).
final kUtc = DateTime.utc(2026, 10, 26, 21, 1);

class FakeSystemTime implements SystemTime {
  String zone = 'Asia/Shanghai';
  final set = <String>[];
  bool refuse = false;

  @override
  Future<SystemTimeStatus> status() async => SystemTimeStatus(
      zone: zone, utc: kUtc, autoTime: true, autoTimeZone: true);

  @override
  Future<SetZoneResult> setZone(String id) async {
    set.add(id);
    if (refuse) return const SetZoneResult(ok: false, error: 'refused');
    zone = id;
    return SetZoneResult(ok: true, method: 'property', zone: id);
  }

  @override
  Future<bool> openDateSettings() async => true;
}

void main() {
  tearDown(() => displayClock = const WallClock());

  group('wall clock', () {
    test('21:01 UTC is 17:01 EDT in New York', () {
      const ny = WallClock(zoneId: 'America/New_York');
      final w = ny.wall(kUtc);
      expect((w.year, w.month, w.day, w.hour, w.minute), (2026, 10, 26, 17, 1));
      expect(ny.time(kUtc), '5:01');
      expect(
          const WallClock(zoneId: 'America/New_York', use24h: true).time(kUtc),
          '17:01');
      expect(ny.abbreviation(kUtc), 'EDT');
      expect(ny.offset(kUtc), const Duration(hours: -4));
      expect(utcOffsetText(ny.offset(kUtc)), 'UTC−4');
    });

    test('follows DST: EST after Nov 1', () {
      const ny = WallClock(zoneId: 'America/New_York', use24h: true);
      final after = DateTime.utc(2026, 11, 2, 21, 1);
      expect(ny.time(after), '16:01');
      expect(ny.abbreviation(after), 'EST');
    });

    test('Shanghai is the next morning; half-hour offsets', () {
      const sh = WallClock(zoneId: 'Asia/Shanghai', use24h: true);
      expect(sh.time(kUtc), '05:01');
      expect(sh.wall(kUtc).day, 27);
      expect(
          utcOffsetText(const WallClock(zoneId: 'Asia/Kolkata').offset(kUtc)),
          'UTC+5:30');
      expect(utcOffsetText(Duration.zero), 'UTC');
    });

    test('12-hour clock: midnight and noon read 12', () {
      const utc = WallClock(zoneId: 'UTC');
      expect(utc.time(DateTime.utc(2026, 1, 1, 0, 5)), '12:05');
      expect(utc.time(DateTime.utc(2026, 1, 1, 12, 5)), '12:05');
    });

    test('unknown zone or none falls back to the system zone', () {
      final local = kUtc.toLocal();
      expect(
          const WallClock(zoneId: 'Mars/Olympus').wall(kUtc).hour, local.hour);
      expect(const WallClock().wall(kUtc).hour, local.hour);
    });

    test('zone list: geographic ids, sorted, no legacy aliases', () {
      final all = allZoneIds();
      expect(all, contains('America/New_York'));
      expect(all, contains('UTC'));
      expect(all, isNot(contains('US/Eastern')));
      expect(all, isNot(contains('EST5EDT')));
      expect(all.length, greaterThan(300));
      for (final (id, _) in kCommonZones) {
        expect(isKnownZone(id), isTrue, reason: id);
      }
      expect(zoneLabel('America/New_York'), 'Eastern');
      expect(zoneLabel('America/Argentina/Buenos_Aires'), 'Buenos Aires');
    });

    test('dates in lists use the chosen zone', () {
      displayClock = const WallClock(zoneId: 'America/New_York');
      // Same New York day: a time.
      expect(shortDateText(DateTime.utc(2026, 10, 26, 13, 30), kUtc), '9:30');
      // 03:00 UTC Oct 26 is Oct 25 in New York.
      expect(shortDateText(DateTime.utc(2026, 10, 26, 3), kUtc), 'Oct 25');
      displayClock = const WallClock(zoneId: 'America/New_York', use24h: true);
      expect(shortDateText(DateTime.utc(2026, 10, 26, 19, 30), kUtc), '15:30');
    });
  });

  group('settings', () {
    late SharedPreferencesAsync prefs;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      prefs = SharedPreferencesAsync();
    });

    test('zone and 24 h persist in settings.v1', () async {
      final s =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(s.timeZone, isNull);
      expect(s.use24h, isFalse);
      s.timeZone = 'America/Chicago';
      s.use24h = true;
      await Future<void>.delayed(Duration.zero);
      final again =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(again.timeZone, 'America/Chicago');
      expect(again.use24h, isTrue);
      again.timeZone = null;
      await Future<void>.delayed(Duration.zero);
      final third =
          await DashSettings.load(prefs, defaultColor: const Color(0xFFFFFFFF));
      expect(third.timeZone, isNull);
      expect(third.use24h, isTrue);
    });
  });

  group('status bar clock', () {
    testWidgets('shows the chosen zone and follows changes', (tester) async {
      final s = DashSettings.memory(timeZone: 'America/New_York');
      final c = controllerFor(FakeBackend(values: parked()),
          settings: s, clock: () => kUtc);
      await pumpDash(tester, c);
      String clock() =>
          tester.widget<Text>(find.byKey(const Key('status.clock'))).data!;
      expect(clock(), '5:01');
      s.use24h = true;
      await tester.pump();
      expect(clock(), '17:01');
      s.timeZone = 'America/Los_Angeles';
      await tester.pump();
      expect(clock(), '14:01');
      c.dispose();
    });
  });

  group('Time & date page', () {
    Future<DashController> mount(WidgetTester tester, DashSettings s,
        {SystemTime? system}) async {
      final c = controllerFor(FakeBackend(values: parked()),
          settings: s, clock: () => kUtc);
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(DashScope(
        controller: c,
        child: BusScope(
          model: c.bus,
          child: CartTheme(
            palette: CartPalette.day,
            child: MaterialApp(
                debugShowCheckedModeBanner: false,
                home: Scaffold(
                    body: Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                            width: 512,
                            height: 600,
                            child: TimePage(onBack: () {}, system: system))))),
          ),
        ),
      ));
      await tester.pump();
      return c;
    }

    testWidgets('pick a zone, 24 h, set the system zone', (tester) async {
      final s = DashSettings.memory();
      final sys = FakeSystemTime();
      final c = await mount(tester, s, system: sys);

      // Head unit's zone is shown for transparency; US zones listed first.
      expect(find.textContaining('Asia/Shanghai'), findsOneWidget);
      expect(find.textContaining('21:01 UTC'), findsOneWidget);
      expect(find.byKey(const Key('time.zone.system')), findsOneWidget);
      expect(find.byKey(const Key('time.setSystem')), findsNothing);
      // Automatic (GPS) leads, chosen until a zone is picked by hand.
      expect(find.byKey(const Key('time.zone.auto')), findsOneWidget);
      expect(s.autoTimeZone, isTrue);

      final ny = find.byKey(const Key('time.zone.America/New_York'));
      await tester.scrollUntilVisible(ny, 100,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(ny);
      await tester.pump();
      expect(s.timeZone, 'America/New_York');
      expect(s.autoTimeZone, isFalse, reason: 'picked by hand');
      await tester.scrollUntilVisible(find.byKey(const Key('time.now')), -100,
          scrollable: find.byType(Scrollable).first);
      expect(
          tester.widget<Text>(find.byKey(const Key('time.now'))).data, '5:01');
      expect(find.textContaining('EDT'), findsWidgets);

      await tester.tap(find.byKey(const Key('time.24h')));
      await tester.pump();
      expect(s.use24h, isTrue);
      expect(
          tester.widget<Text>(find.byKey(const Key('time.now'))).data, '17:01');

      // System zone differs: offer to set it; restart note afterwards.
      await tester.tap(find.byKey(const Key('time.setSystem')));
      await tester.pumpAndSettle();
      expect(sys.set, ['America/New_York']);
      expect(tester.widget<Text>(find.byKey(const Key('time.message'))).data,
          contains('after the head unit restarts'));
      expect(find.byKey(const Key('time.setSystem')), findsNothing);
      c.dispose();
    });

    testWidgets('a refused system change says so', (tester) async {
      final s = DashSettings.memory(timeZone: 'America/Chicago');
      final sys = FakeSystemTime()..refuse = true;
      final c = await mount(tester, s, system: sys);
      await tester.tap(find.byKey(const Key('time.setSystem')));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('time.message'))).data,
          'refused');
      expect(s.timeZone, 'America/Chicago');
      c.dispose();
    });

    testWidgets('search finds any IANA zone; no system section off-device',
        (tester) async {
      final s = DashSettings.memory();
      final c = await mount(tester, s);
      expect(find.byKey(const Key('time.system')), findsNothing);
      await tester.enterText(find.byKey(const Key('time.search')), 'tokyo');
      await tester.pump();
      expect(find.byKey(const Key('time.zone.Asia/Tokyo')), findsOneWidget);
      expect(find.byKey(const Key('time.zone.America/New_York')), findsNothing);
      await tester.tap(find.byKey(const Key('time.zone.Asia/Tokyo')));
      await tester.pump();
      expect(s.timeZone, 'Asia/Tokyo');

      await tester.enterText(find.byKey(const Key('time.search')), 'buenos');
      await tester.pump();
      expect(find.byKey(const Key('time.zone.America/Argentina/Buenos_Aires')),
          findsOneWidget);
      await tester.enterText(find.byKey(const Key('time.search')), 'zzzz');
      await tester.pump();
      expect(find.byKey(const Key('time.noMatch')), findsOneWidget);
      c.dispose();
    });

    testWidgets('Settings lists Time & date', (tester) async {
      final c = controllerFor(FakeBackend(values: parked()),
          app: 'builtin.settings',
          settings: DashSettings.memory(timeZone: 'America/New_York'),
          clock: () => kUtc);
      await pumpDash(tester, c);
      expect(
          tester
              .widget<Text>(find.byKey(const Key('settings.page.time.value')))
              .data,
          '5:01 · Eastern');
      await tester.tap(find.byKey(const Key('settings.page.time')));
      await tester.pump();
      expect(find.byType(TimePage), findsOneWidget);
      c.dispose();
    });
  });
}
