// Tides: the pane's states, the chooser, the Home widget at each span, and
// goldens (pane day and night, the empty first run, the chooser, the
// widgets). Synthetic tide and made-up stations (tide_fixtures.dart).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/tides_app.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/tides/tide_model.dart';
import 'package:cart_dash/src/tides/tide_service.dart';
import 'package:cart_dash/src/tides/tide_store.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sky/sky.dart' show MoonPhase;

import 'helpers.dart';
import 'tide_fixtures.dart';

/// Installs the shared service: [table] and [stations] cached, [prefs]
/// saved, offline unless [online].
TideService installTides({
  TideTable? table,
  List<TideStation>? stations,
  TidePrefs prefs = const TidePrefs(),
  bool online = false,
  FakeTideApi? api,
}) {
  final s = TideService(
    store: MemoryTideStore(
        table: table,
        stations: stations == null ? null : StationList(stations, kNow),
        prefs: prefs),
    api: api ?? FakeTideApi(),
    network: () async => online,
    now: () => kNow,
    acceptSimulatedFix: true,
    chunkPause: Duration.zero,
  );
  TideService.shared = s;
  addTearDown(() {
    s.dispose();
    TideService.shared = null;
  });
  return s;
}

TideTable sampleTable() => syntheticTable(kNow, back: 3, ahead: 120);

/// Parked, with or without a fix near the made-up harbor.
Map<String, Object?> values({bool night = false, bool fix = true}) => {
      ...parked(lights: night),
      if (fix) ...{
        Keys.gpsFix: true,
        Keys.gpsLat: kHarbor.lat + .02,
        Keys.gpsLon: kHarbor.lon,
      } else ...{
        Keys.gpsFix: false,
        Keys.gpsLat: null,
        Keys.gpsLon: null,
      },
    };

Future<void> openTides(WidgetTester tester,
    {bool night = false,
    bool fix = true,
    bool reduce = false,
    InfoSide side = InfoSide.left}) async {
  final c = controllerFor(FakeBackend(values: values(night: night, fix: fix)),
      app: 'builtin.tides',
      settings: DashSettings.memory(
          theme: night ? ThemeChoice.auto : ThemeChoice.day, infoSide: side));
  await pumpDash(tester, c);
  await tester.pump(const Duration(milliseconds: 300));
  _open = c;
}

/// The widget at Home's cell sizes (248 x 188 a cell, 16 px gaps): 1x1
/// over 2x1, or the 2x2 alone.
AppEntry board({bool large = false}) {
  final spec = builtInApps()
      .expand((a) => a.widgets)
      .firstWhere((w) => w.id == 'builtin.tides.now');
  Widget cell(BuildContext context, GridSpan s, double w, double h) => SizedBox(
        width: w,
        height: h,
        child: CartTile(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: spec.builder(context, s),
        ),
      );
  return AppEntry(
    id: 'test.board',
    label: 'Board',
    icon: Icons.crop_square,
    pane: (context) => Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: const Key('board'),
        child: SizedBox(
          width: 512,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: large
                  ? [cell(context, GridSpan.large, 512, 392)]
                  : [
                      cell(context, GridSpan.small, 248, 188),
                      const SizedBox(height: 16),
                      cell(context, GridSpan.wide, 512, 188),
                    ]),
        ),
      ),
    ),
  );
}

Future<void> openBoard(WidgetTester tester,
    {bool night = false, bool large = false}) async {
  final c = controllerFor(FakeBackend(values: values(night: night)),
      app: 'test.board',
      theme: night ? ThemeChoice.auto : ThemeChoice.day,
      registry: AppRegistry.memory([...builtInApps(), board(large: large)]));
  _open = c;
  await pumpDash(tester, c);
  await tester.pump(const Duration(milliseconds: 300));
}

DashController? _open;

/// A widget test that disposes the open controller inside the test body
/// (its timers must be gone before the test ends).
void tidesTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox());
      _open?.dispose();
      _open = null;
    });

String text(WidgetTester tester, String key) {
  final w = tester.widget(find.byKey(Key(key)));
  return w is Text ? (w.data ?? w.textSpan!.toPlainText()) : '$w';
}

void main() {
  group('spring tides and the moon', () {
    MoonPhase at(double phase) => MoonPhase(phase: phase, illumination: .5);
    test('springs within three days of a new or full moon name it', () {
      expect(springMoonLabel(RangePhase.spring, at(.02)), 'New moon');
      expect(springMoonLabel(RangePhase.spring, at(.97)), 'New moon');
      expect(springMoonLabel(RangePhase.spring, at(.55)), 'Full moon');
      expect(springMoonLabel(RangePhase.spring, at(.25)), isNull);
      // Neaps at a full moon (it happens with an odd station): no label.
      expect(springMoonLabel(RangePhase.neap, at(.5)), isNull);
      expect(springMoonLabel(RangePhase.building, at(0)), isNull);
    });
  });

  group('pane', () {
    tidesTest('with predictions: the read-out, station and the note',
        (tester) async {
      final s = installTides(
          table: sampleTable(),
          stations: sampleStations(),
          prefs: TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon));
      await openTides(tester);
      final n = s.current!;
      expect(text(tester, 'tides.state'), n.rising ? 'RISING' : 'FALLING');
      expect(
          text(tester, 'tides.height'), '${n.heightFt.toStringAsFixed(1)} ft');
      expect(text(tester, 'tides.next'),
          startsWith(n.next.high ? 'High ' : 'Low '));
      expect(find.text('Example Harbor, Test Sound'), findsOneWidget);
      expect(text(tester, 'tides.distance'), contains('mi'));
      expect(text(tester, 'tides.note'), contains('wind moves'));
      expect(find.byKey(const Key('tides.trend')), findsOneWidget);
      expect(find.byKey(const Key('tides.moon')), findsOneWidget);
      for (var i = 0; i < 7; i++) {
        expect(find.byKey(Key('tides.week.$i')), findsOneWidget);
      }
      // Tomorrow.
      await tester.tap(find.byKey(const Key('tides.day.1')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('TOMORROW'), findsOneWidget);
      expect(find.byKey(const ValueKey('tides.curve.1')), findsOneWidget);
    });

    tidesTest('first run without a fix: waiting for GPS', (tester) async {
      installTides();
      await openTides(tester, fix: false);
      expect(find.byKey(const Key('tides.empty.nofix')), findsOneWidget);
      expect(find.text('Waiting for GPS'), findsOneWidget);
      expect(find.byKey(const Key('tides.choose')), findsOneWidget);
    });

    tidesTest('a fix but offline, nothing cached: connect to Wi-Fi',
        (tester) async {
      installTides();
      await openTides(tester);
      expect(find.byKey(const Key('tides.empty.offline')), findsOneWidget);
      expect(find.text('Connect to Wi-Fi'), findsOneWidget);
      expect(find.byKey(const Key('tides.retry')), findsOneWidget);
    });

    tidesTest('station known, predictions not yet: names the station',
        (tester) async {
      installTides(stations: sampleStations());
      await openTides(tester);
      expect(find.byKey(const Key('tides.empty.offline')), findsOneWidget);
      expect(find.textContaining('Example Harbor'), findsWidgets);
    });

    tidesTest('online: finds the station, downloads, then shows the tide',
        (tester) async {
      final api = FakeTideApi();
      final s = installTides(online: true, api: api);
      await openTides(tester);
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(api.calls.first, 'stations');
      expect(s.table!.station, kHarbor);
      expect(find.byKey(const Key('tides.height')), findsOneWidget);
    });

    tidesTest('choosing a station', (tester) async {
      final s = installTides(
          table: sampleTable(),
          stations: sampleStations(),
          prefs: TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon));
      await openTides(tester);
      await tester.tap(find.byKey(const Key('tides.station')));
      await tester.pump();
      expect(find.text('Tide station'), findsOneWidget);
      expect(find.byKey(const Key('tides.chooser.auto')), findsOneWidget);
      // Nearest first.
      final rows = [kHarbor, kInlet, kBay]
          .map((x) =>
              tester.getTopLeft(find.byKey(Key('tides.chooser.${x.id}'))).dy)
          .toList();
      expect(rows, orderedEquals([...rows]..sort()));
      await tester.tap(find.byKey(Key('tides.chooser.${kBay.id}')));
      await tester.pump();
      expect(s.manual, isTrue);
      expect(s.station, kBay);
      expect(find.text('Tide station'), findsNothing);
    });

    tidesTest('the chooser without a station list, offline', (tester) async {
      installTides(table: sampleTable());
      await openTides(tester);
      await tester.tap(find.byKey(const Key('tides.station')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('tides.chooser.empty')), findsOneWidget);
      expect(find.text('Connect to Wi-Fi'), findsOneWidget);
    });

    tidesTest('reduced motion: nothing animates', (tester) async {
      installTides(table: sampleTable(), stations: sampleStations());
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await openTides(tester);
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.byKey(const Key('tides.height')), findsOneWidget);
    });
  });

  group('widget', () {
    tidesTest('1x1 and 2x1, with data, fit their cells', (tester) async {
      final s = installTides(table: sampleTable(), stations: sampleStations());
      await openBoard(tester);
      final n = s.current!;
      expect(find.byKey(const Key('widget.tides.height')), findsNWidgets(2));
      expect(find.byKey(const Key('widget.tides.arrow')), findsNWidgets(2));
      expect(find.byKey(const Key('widget.tides.curve')), findsOneWidget);
      expect(find.byKey(const Key('widget.tides.water')), findsNothing);
      for (final e in find.byKey(const Key('widget.tides.next')).evaluate()) {
        expect(
            (e.widget as Text).data, startsWith(n.next.high ? 'High' : 'Low'));
      }
    });

    tidesTest('2x2: curve and trend, no separate water staff', (tester) async {
      installTides(table: sampleTable(), stations: sampleStations());
      await openBoard(tester, large: true);
      expect(find.byKey(const Key('widget.tides.height')), findsOneWidget);
      expect(find.byKey(const Key('widget.tides.curve')), findsOneWidget);
      expect(find.byKey(const Key('widget.tides.water')), findsNothing);
      expect(find.byKey(const Key('widget.tides.trend')), findsOneWidget);
      expect(find.byKey(const Key('widget.tides.other')), findsOneWidget);
    });

    tidesTest('without data: a dash and why', (tester) async {
      installTides();
      await openBoard(tester);
      expect(find.text('—'), findsNWidgets(2));
      expect(find.text('Needs Wi-Fi once'), findsNWidgets(2));
    });

    tidesTest('without data, 2x2', (tester) async {
      installTides();
      await openBoard(tester, large: true);
      expect(find.text('—'), findsOneWidget);
    });
  });

  group('goldens', () {
    for (final night in [false, true]) {
      final mode = night ? 'night' : 'day';
      tidesTest('tides ($mode)', (tester) async {
        installTides(
            table: sampleTable(),
            stations: sampleStations(),
            prefs: TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon));
        await openTides(tester, night: night);
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/tides_$mode.png'));
      });

      for (final large in [false, true]) {
        final name = 'widget_tides_${large ? 'large_' : ''}$mode';
        tidesTest(name, (tester) async {
          installTides(table: sampleTable(), stations: sampleStations());
          await openBoard(tester, night: night, large: large);
          await expectLater(find.byKey(const Key('board')),
              matchesGoldenFile('goldens/$name.png'));
        });
      }
    }

    tidesTest('tides first run (day)', (tester) async {
      installTides();
      await openTides(tester, fix: false);
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/tides_nofix_day.png'));
    });

    for (final side in InfoSide.values) {
      tidesTest('the chooser clears the HUD (${side.name})', (tester) async {
        installTides(
            table: sampleTable(),
            stations: sampleStations(),
            prefs: TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon));
        await openTides(tester, side: side);
        await tester.tap(find.byKey(const Key('tides.station')));
        await tester.pump();
        await tester.pump(); // HudAvoid measures after the first frame.
        expect(find.byType(DrivingHud), findsOneWidget);
        expect(find.text('Nearest station'), findsOneWidget);
        expect(
            find.descendant(
                of: find.byKey(const Key('tides.chooser')),
                matching: find.byIcon(Icons.check_rounded)),
            findsOneWidget);
        expect(
            behindHud(tester, find.byKey(const Key('tides.chooser'))), isEmpty);
      });
    }

    tidesTest('tides chooser (day)', (tester) async {
      installTides(
          table: sampleTable(),
          stations: sampleStations(),
          prefs: TidePrefs(lastLat: kHarbor.lat, lastLon: kHarbor.lon));
      await openTides(tester);
      await tester.tap(find.byKey(const Key('tides.station')));
      await tester.pump();
      await tester.pump(); // HudAvoid measures after the first frame.
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/tides_chooser_day.png'));
    });
  });
}
