// Trips › Now / History / Trends in the real pane (~1136 px full width, ~608 px beside the stage),
// the trip detail, what a controller without some keys gets, and the
// minimum-length setting.
import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/charge_views.dart';
import 'package:cart_dash/src/apps/settings_app.dart' show SettingsPane;
import 'package:cart_dash/src/apps/trip_views.dart';
import 'package:cart_dash/src/apps/trips_app.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/driving_hud.dart' show DrivingHud;
import 'package:cart_dash/src/time/wall_clock.dart';
import 'package:cart_dash/src/trip/trip_meter.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pump();
}

void main() {
  testWidgets(
      'Now: this drive and the recorded trip as a live chart, side by side '
      'full width (focus), stacked beside the stage', (tester) async {
    final c = controllerFor(FakeBackend(values: cruising()),
        app: 'builtin.trip', trip: sampleTrip(), sessionLog: sampleTripLog());
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(tester.getSize(find.byType(TripsPane)).width,
        inInclusiveRange(1100, 1140));
    Finder chartBox() => find.byKey(const Key('trips.chart'));
    expect(
        tester.getTopLeft(chartBox()).dx,
        greaterThan(
            tester.getTopRight(find.byKey(const Key('trip.miles.charge'))).dx),
        reason: 'the table left, the chart beside it');
    c.registry.setFocus('builtin.trip', false);
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'no overflow');
    final pane = tester.getSize(find.byType(TripsPane));
    expect(pane.width, inInclusiveRange(590, 630));
    expect(
        tester.getTopLeft(chartBox()).dy,
        greaterThan(tester
            .getBottomLeft(find.byKey(const Key('trip.miles.charge')))
            .dy),
        reason: 'stacked: the chart under the table');
    expect(c.sessionLog.currentTrip, isNotNull, reason: 'resumed');
    expect(find.textContaining('Recording this trip'), findsOneWidget);
    expect(find.byKey(const Key('trip.miles.drive')), findsOneWidget);
    final chart =
        tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.chart')));
    expect(chart.live, isTrue);
    expect([for (final l in chart.lines) l.unit], ['mph', 'A']);
    expect(chart.lines.first.points.length, greaterThan(300));
    await tapKey(tester, 'trips.chart.volts');
    final volts =
        tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.chart')));
    expect([for (final l in volts.lines) l.unit], ['V', 'A']);
    c.dispose();
  });

  testWidgets(
      'energy measured over only part of the miles: said, with the share; '
      'not shown when complete', (tester) async {
    var c = controllerFor(FakeBackend(values: cruising()),
        app: 'builtin.trip', trip: sampleTrip(), sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    expect(find.byKey(const Key('trip.metered.drive')), findsNothing);
    c.dispose();

    final j = sampleTrip().toJson();
    // This drive: 5.48 km, of which 2.74 with pack data (a new-format
    // save: no distance of unknown coverage).
    (j['total']! as Map)
      ..['meteredKm'] = 11.74
      ..['unknownKm'] = 0.0;
    ((j['drive']! as Map)['base'] as Map)
      ..['meteredKm'] = 9.0
      ..['unknownKm'] = 0.0;
    ((j['sinceCharge']! as Map)['base'] as Map)
      ..['meteredKm'] = 0.0
      ..['unknownKm'] = 0.0;
    final partial = TripMeter.fromJson(sampleTrip().config, j);
    c = controllerFor(FakeBackend(values: cruising()),
        app: 'builtin.trip', trip: partial, sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(
        tester.widget<Text>(find.byKey(const Key('trip.metered.drive'))).data,
        '1.7 of 3.4 mi');
    expect(find.text('Energy measured'), findsOneWidget);
    c.dispose();

    // Mixed: 5 mi from an older build, then 1 metered + 1 unmetered mi.
    final legacy = sampleTrip().toJson();
    for (final t in [
      legacy['total']! as Map,
      (legacy['drive']! as Map)['base'] as Map,
      (legacy['sinceCharge']! as Map)['base'] as Map,
    ]) {
      t
        ..remove('meteredKm')
        ..remove('meteredWh')
        ..remove('unknownKm');
    }
    final mixed = TripMeter.fromJson(sampleTrip().config, legacy);
    var at = kNow.add(const Duration(minutes: 1));
    for (final pack in [true, false]) {
      for (var i = 0; i <= 360; i++) {
        mixed.add(TripSample(
            at: at,
            speedMph: 10,
            packVolts: pack ? 50 : null,
            packAmps: pack ? 30 : null,
            charging: false,
            pluggedIn: false));
        at = at.add(const Duration(milliseconds: 1000));
      }
    }
    c = controllerFor(FakeBackend(values: cruising()),
        app: 'builtin.trip', trip: mixed, sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(
        tester.widget<Text>(find.byKey(const Key('trip.metered.drive'))).data,
        '1.0 of 2.0 mi (+3.4 older)');
    c.dispose();
  });

  testWidgets('history: kept trips newest first, then one with its route',
      (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.history');
    expect(tester.takeException(), isNull);
    expect(
        find.descendant(
            of: find.byKey(const Key('trips.history.0')),
            matching: find.textContaining('Driving now')),
        findsOneWidget);
    final row = find.byKey(const Key('trips.history.1'));
    expect(find.descendant(of: row, matching: find.textContaining('Wh/mi')),
        findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('34 m')),
        findsOneWidget);
    await tester.tap(row);
    await tester.pump();
    expect(find.byKey(const Key('trips.detail')), findsOneWidget);
    expect(find.byType(FlutterMap), findsOneWidget);
    final polylines = tester.widget<PolylineLayer>(find.byType(PolylineLayer));
    expect(polylines.polylines.length, greaterThan(1),
        reason: 'coloured by speed');
    final chart =
        tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.chart')));
    expect(chart.live, isFalse);
    expect(chart.lines.first.points, isNotEmpty);
    for (final f in ['Distance', 'Wh/mi', 'Energy used', 'Pack resistance']) {
      expect(find.byKey(Key('trips.fact.$f')), findsOneWidget, reason: f);
    }
    expect(
        tester
            .widget<Text>(find.byKey(const Key('trips.fact.Pack resistance')))
            .data,
        '≈ 25 mΩ');
    expect(find.byKey(const Key('trips.gap.current')), findsNothing);
    await tapKey(tester, 'pane.back');
    expect(find.byKey(const Key('trips.history')), findsOneWidget);
    c.dispose();
  });

  testWidgets('no pack current, no odometer: said, not shown as zero',
      (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip',
        sessionLog:
            sampleTripLog(open: false, current: false, odometer: false));
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.history');
    final row = find.byKey(const Key('trips.history.0'));
    expect(find.descendant(of: row, matching: find.text('— Wh/mi')),
        findsOneWidget);
    await tester.tap(row);
    await tester.pump();
    // Under the summary grid.
    await tester.dragUntilVisible(find.byKey(const Key('trips.gap.current')),
        find.byType(ListView).last, const Offset(0, -200));
    expect(find.byKey(const Key('trips.gap.current')), findsOneWidget);
    expect(find.byKey(const Key('trips.fact.Energy used')), findsNothing);
    expect(find.byKey(const Key('trips.fact.Wh/mi')), findsNothing);
    // Distance from GPS instead of the odometer.
    expect(find.byKey(const Key('trips.fact.Distance')), findsOneWidget);
    expect(find.textContaining('(GPS)'), findsOneWidget);
    c.dispose();
  });

  testWidgets('Now names what the controller does not publish', (tester) async {
    final values = {...parked()}..remove(Keys.packCurrent);
    final c = controllerFor(FakeBackend(values: values), app: 'builtin.trip');
    await pumpDash(tester, c);
    expect(find.byKey(const Key('trips.gap.current')), findsOneWidget);
    c.dispose();
  });

  testWidgets('trends: Wh/mi and the low voltage per trip', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    expect(tester.takeException(), isNull);
    TimeSeriesChart chart(String id) =>
        tester.widget<TimeSeriesChart>(find.byKey(Key('trips.trends.$id')));
    // One chart per figure, one scale each; a trip is a dot.
    for (final id in ['whmi', 'volts']) {
      expect(chart(id).lines, hasLength(1), reason: id);
      expect(chart(id).lines.single.points, hasLength(6), reason: id);
      expect(chart(id).lines.single.dots, isTrue, reason: id);
    }
    // Each day sagged lower: the newest trip has the lowest voltage.
    final v = chart('volts').lines.single.points;
    expect(v.last.v, lessThan(v.first.v));
    // Date ticks fall on the owner's midnights, one a day.
    final ticks = chart('volts').xTicks!(v.first.t - 1, v.last.t + 1);
    expect(ticks, isNotEmpty);
    for (final t in ticks) {
      final w = displayClock
          .wall(DateTime.fromMillisecondsSinceEpoch((t * 1000).round()));
      expect((w.hour, w.minute), (0, 0));
    }
    c.dispose();
  });

  testWidgets('Settings › Trips: the minimum length reaches the detector',
      (tester) async {
    final c =
        controllerFor(FakeBackend(values: parked()), app: 'builtin.settings');
    await pumpDash(tester, c);
    // Below the fold since Settings › Bluetooth.
    await tester.scrollUntilVisible(
        find.byKey(const Key('settings.page.trips')), 200,
        scrollable: find.descendant(
            of: find.byType(SettingsPane), matching: find.byType(Scrollable)));
    expect(find.text('Kept past 500 yd'), findsOneWidget);
    await tapKey(tester, 'settings.page.trips');
    await tester.tap(find.text('1 mi'));
    await tester.pump();
    expect(c.settings.tripKeepMeters, closeTo(1609.344, 1e-6));
    expect(c.sessionLog.tripKeepMeters, closeTo(1609.344, 1e-6));
    c.dispose();
  });

  testWidgets(
      'the live chart: the speed axis starts at 0 (never -2..2 at a '
      'standstill; reverse plots as its size); amps keep regen',
      (tester) async {
    final t0 = kNow.subtract(const Duration(minutes: 5));
    List<SamplePoint> at(List<double> vs) => [
          for (final (i, v) in vs.indexed)
            SamplePoint(t0.add(Duration(seconds: 10 * i)), value: v)
        ];
    for (final speeds in [
      [0.0, 0.0, 0.0],
      [0.0, -3.0, 0.0],
      [12.0, 18.0, 25.0],
    ]) {
      await tester.pumpWidget(CartTheme(
        palette: CartPalette.day,
        child: MaterialApp(
          home: SizedBox(
            width: 600,
            height: 400,
            child: SessionChart(
              chartKey: const Key('trips.chart'),
              spec: ChartSpec.tripSpeed,
              session: SessionRecord(
                  type: SessionTypes.trip,
                  sim: false,
                  startedAt: t0,
                  lastSeenAt: kNow),
              samples: {
                Keys.speedMph: at(speeds),
                // Into the pack: regen 20 A, then a 60 A draw.
                Keys.batteryCurrent: at([20, 0, -60]),
              },
              end: kNow,
              live: true,
            ),
          ),
        ),
      ));
      final chart =
          tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.chart')));
      final speed = chart.lines.first, amps = chart.lines.last;
      expect(speed.unit, 'mph');
      expect(speed.zeroBased, isTrue);
      expect(speed.points.every((p) => p.v >= 0), isTrue, reason: '$speeds');
      final s = TimeSeriesChart.scaleOf([speed]);
      expect(s.lo, 0, reason: '$speeds');
      expect(s.hi, greaterThanOrEqualTo(speeds.reduce(math.max)));
      expect(amps.zeroBased, isTrue);
      expect(TimeSeriesChart.scaleOf([amps]).lo, lessThan(0),
          reason: 'regen stays below the line');
    }
  });

  // ---- Review findings on the redesign (2026-12-15) -----------------------

  testWidgets(
      'first drive with speed only: Volts says it is missing and Speed '
      'stays reachable', (tester) async {
    final store = MemoryLogStore();
    final start = kNow.subtract(const Duration(minutes: 10));
    store.addSamples([
      for (var s = 0; s < 600; s += 2)
        SampleRow(Keys.speedMph, start.add(Duration(seconds: s)), value: 10)
    ]);
    store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: true,
        startedAt: start,
        startKnown: true,
        lastSeenAt: kNow,
        startSoc: 90));
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    expect(find.byKey(const Key('trips.last')), findsNothing,
        reason: 'no earlier trip');
    await tapKey(tester, 'trips.chart.volts');
    expect(find.text('No voltage readings on this trip yet'), findsOneWidget);
    await tapKey(tester, 'trips.chart.speed');
    final chart =
        tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.chart')));
    expect(chart.live, isTrue);
    expect(chart.lines.first.points, isNotEmpty);
    c.dispose();
  });

  test('a series is drawable only with two readings inside the gap', () {
    SamplePoint at(int s, [double? v = 1]) =>
        SamplePoint(kNow.add(Duration(seconds: s)), value: v);
    expect(tripDrawable([at(0), at(60)]), isTrue);
    expect(tripDrawable([at(0), at(121)]), isFalse, reason: 'gap breaks it');
    expect(tripDrawable([at(0), at(10, null), at(20, double.nan)]), isFalse);
    expect(
        tripDrawable([at(0), at(60)],
            from: kNow.add(const Duration(seconds: 30))),
        isFalse,
        reason: 'only one reading in the window');
  });

  for (final side in InfoSide.values) {
    testWidgets('empty History and Trends stay clear of the HUD (${side.name})',
        (tester) async {
      final c = controllerFor(FakeBackend(values: cruising()),
          app: 'builtin.trip',
          sessionLog: SessionLog(MemoryLogStore(), clock: () => kNow),
          settings: DashSettings.memory(infoSide: side));
      await pumpDash(tester, c);
      final hud = tester.getRect(find.byType(DrivingHud));
      for (final (view, key) in [
        ('history', 'trips.history.empty'),
        ('trends', 'trips.trends.empty'),
      ]) {
        await tapKey(tester, 'trips.view.$view');
        await tester.pump();
        final text = tester.getRect(find.byKey(Key(key)));
        expect(text.overlaps(hud), isFalse, reason: '$view: $text vs $hud');
      }
      c.dispose();
    });
  }

  group('Trends date ticks', () {
    tearDown(() => displayClock = const WallClock());
    double sec(DateTime t) => t.millisecondsSinceEpoch / 1000;
    DateTime at(double t) =>
        DateTime.fromMillisecondsSinceEpoch((t * 1000).round());

    test('midnights on the calendar across both DST changes', () {
      displayClock = const WallClock(zoneId: 'America/New_York');
      for (final (from, to) in [
        (DateTime.utc(2026, 3, 5, 15), DateTime.utc(2026, 3, 11, 15)),
        (DateTime.utc(2026, 10, 29, 15), DateTime.utc(2026, 11, 4, 15)),
      ]) {
        final ticks = tripDayTicks(sec(from), sec(to));
        expect(ticks, hasLength(6));
        for (final t in ticks) {
          final w = displayClock.wall(at(t));
          expect((w.hour, w.minute), (0, 0), reason: '$w');
        }
        final days = {for (final t in ticks) displayClock.wall(at(t)).day};
        expect(days, hasLength(6), reason: 'one tick per calendar day');
      }
    });

    test('two drives on one day get hour ticks with times', () {
      displayClock = const WallClock(zoneId: 'America/New_York');
      final a = sec(DateTime.utc(2026, 7, 1, 14)); // 10:00 EDT
      final b = sec(DateTime.utc(2026, 7, 1, 18)); // 14:00 EDT
      final ticks = tripDayTicks(a - 1800, b + 1800);
      expect(ticks.length, inInclusiveRange(3, 24));
      expect(tripTickText(ticks.first), contains(':'));
    });

    test('ten years of trips stay a bounded number of ticks', () {
      final a = sec(DateTime.utc(2016));
      final b = sec(DateTime.utc(2026));
      expect(tripDayTicks(a, b).length, lessThanOrEqualTo(24));
    });
  });

  testWidgets(
      'Trends with sparse data: figures stay, each chart has its own '
      'empty state, one trip is a dot', (tester) async {
    final store = MemoryLogStore();
    for (final (d, metrics) in [
      (3, {TripMetrics.minVLoad: 47.9, TripMetrics.rPackMohm: 10.0}),
      (2, {TripMetrics.minVLoad: 47.7, TripMetrics.rPackMohm: 30.0}),
    ]) {
      final start = kNow.subtract(Duration(days: d));
      final s = store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: true,
          startedAt: start,
          startKnown: true,
          lastSeenAt: start.add(const Duration(minutes: 20)),
          endedAt: start.add(const Duration(minutes: 20)),
          endReason: EndReasons.keyOff));
      store.putMetrics(s.id!, metrics, version: const TripAnalyzer().version);
    }
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    expect(tester.takeException(), isNull);
    // Voltage-only trips: the volts chart, no empty Wh/mi axes.
    expect(find.byKey(const Key('trips.trends.volts')), findsOneWidget);
    expect(find.byKey(const Key('trips.trends.whmi')), findsNothing);
    expect(find.byKey(const Key('trips.trends.whmi.none')), findsOneWidget);
    // The resistance median of 10 and 30 is 20.
    expect(
        tester
            .widget<Text>(find.byKey(const Key('trips.trend.Pack resistance')))
            .data,
        '≈ 20 mΩ');
    expect(find.text('1 trip so far: a trend needs two'), findsNothing);
    c.dispose();
  });

  testWidgets(
      'Trends beside the stage: one voltage trip shows its hint without '
      'overflowing the title line', (tester) async {
    final store = MemoryLogStore();
    final start = kNow.subtract(const Duration(days: 2));
    final s = store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: true,
        startedAt: start,
        startKnown: true,
        lastSeenAt: start.add(const Duration(minutes: 20)),
        endedAt: start.add(const Duration(minutes: 20)),
        endReason: EndReasons.keyOff));
    store.putMetrics(s.id!, {TripMetrics.minVLoad: 47.7},
        version: const TripAnalyzer().version);
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    c.registry.setFocus('builtin.trip', false);
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    expect(tester.takeException(), isNull);
    expect(find.text('1 trip so far: a trend needs two'), findsOneWidget);
    expect(find.byKey(const Key('trips.trends.unit.V')), findsOneWidget);
    c.dispose();
  });

  test('median of an even count is the mean of the middle two', () {
    expect(medianOf([]), isNull);
    expect(medianOf([10]), 10);
    expect(medianOf([10, 30]), 20);
    expect(medianOf([1, 2, 9]), 2);
  });

  // ---- Round 2 review (2026-12-15) ------------------------------------------

  SessionLog openTripOnly(DateTime from, DateTime to, {bool sim = true}) {
    final store = MemoryLogStore();
    store.addSamples([
      for (var t = from; t.isBefore(to); t = t.add(const Duration(seconds: 2)))
        SampleRow(Keys.speedMph, t, value: 10)
    ]);
    store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: sim,
        startedAt: from,
        startKnown: true,
        lastSeenAt: kNow,
        startSoc: 90));
    return SessionLog(store, clock: () => kNow);
  }

  testWidgets('a window with nothing in it keeps the pickers (All comes back)',
      (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip',
        sessionLog: openTripOnly(kNow.subtract(const Duration(minutes: 100)),
            kNow.subtract(const Duration(minutes: 90))));
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    TimeSeriesChart chart() =>
        tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.chart')));
    expect(chart().lines.first.points, isNotEmpty);
    await tapKey(tester, 'charging.window.30');
    expect(find.text('No speed readings in the last 30 m'), findsOneWidget);
    expect(find.byKey(const Key('charging.window.all')), findsOneWidget);
    await tapKey(tester, 'charging.window.all');
    expect(chart().lines.first.points, isNotEmpty);
    c.dispose();
  });

  testWidgets('a simulated trip is not "recording" once the controller is live',
      (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip',
        backendFactory: (cfg) => FakeBackend(config: cfg),
        sessionLog: openTripOnly(
            kNow.subtract(const Duration(minutes: 10)), kNow,
            sim: true));
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    expect(c.sessionLog.currentTrip?.sim, isTrue);
    // Live controller, key state not known yet: the detector holds the
    // simulated trip open for now.
    await c.applySources(const SourceConfig(excar: SourceMode.bridge));
    c.sessionLog.recorder.tick(kNow);
    await tester.pump();
    expect(c.simulated, isFalse);
    expect(c.sessionLog.currentTrip?.sim, isTrue, reason: 'still open');
    final status =
        tester.widget<Text>(find.byKey(const Key('trips.status'))).data!;
    expect(status, isNot(contains('Recording')));
    expect(find.byKey(const Key('trips.chart')), findsNothing);
    expect(find.byKey(const Key('trips.none')), findsOneWidget);
    c.dispose();
  });

  testWidgets('a failed last-trip lookup says so and recovers by itself',
      (tester) async {
    final store = _FlakyStore();
    final start = kNow.subtract(const Duration(days: 1));
    store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: true,
        startedAt: start,
        startKnown: true,
        lastSeenAt: start.add(const Duration(minutes: 20)),
        endedAt: start.add(const Duration(minutes: 20)),
        endReason: EndReasons.keyOff));
    store.failLastTrip = 1 << 20; // failing until the store recovers
    // Key off: the recorder is idle, so no log change rebuilds the view.
    final c = controllerFor(
        FakeBackend(values: {...parked(), Keys.ctrlLink: 'off'}),
        app: 'builtin.trip',
        sessionLog: SessionLog(store, clock: () => kNow));
    await pumpDash(tester, c);
    expect(find.text('Could not read the trip history: trying again'),
        findsOneWidget);
    store.failLastTrip = 0; // recovered; nothing else rebuilds the view
    final rev = c.sessionLog.revision;
    await tester.pump(const Duration(seconds: 6));
    expect(c.sessionLog.revision, rev, reason: 'the log stayed idle');
    expect(find.byKey(const Key('trips.last')), findsOneWidget);
    c.dispose();
  });
}

/// Fails the last-trip lookup (the only `sessions` call with limit 2) the
/// next [failLastTrip] times.
class _FlakyStore extends MemoryLogStore {
  int failLastTrip = 0;

  @override
  List<SessionRecord> sessions(String type,
      {required bool sim, int limit = 200}) {
    if (limit == 2 && failLastTrip > 0) {
      failLastTrip--;
      throw StateError('store busy');
    }
    return super.sessions(type, sim: sim, limit: limit);
  }
}
