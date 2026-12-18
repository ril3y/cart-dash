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
import 'package:latlong2/latlong.dart' show LatLng;

import 'helpers.dart';

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pump();
}

/// The trip map on screen fits the trip; one finger does not move it,
/// a pinch zooms in, and the fit button brings the whole trip back.
Future<void> expectPinchZoom(WidgetTester tester) async {
  final map = find.byKey(const Key('trips.route'));
  double zoom() => MapCamera.of(tester.element(
          find.descendant(of: map, matching: find.byType(PolylineLayer))))
      .zoom;
  await tester.pumpAndSettle();
  final fitted = zoom();
  expect(find.byKey(const Key('trips.route.fit')), findsNothing);
  // One finger: nothing moves.
  await tester.drag(map, const Offset(60, 0));
  await tester.pumpAndSettle();
  expect(zoom(), fitted);
  expect(find.byKey(const Key('trips.route.fit')), findsNothing);
  // Pinch out.
  final mid = tester.getCenter(map);
  final a = await tester.startGesture(mid - const Offset(20, 0));
  final b = await tester.startGesture(mid + const Offset(20, 0));
  for (var i = 1; i <= 8; i++) {
    await a.moveTo(mid - Offset(20.0 + i * 10, 0));
    await b.moveTo(mid + Offset(20.0 + i * 10, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await a.up();
  await b.up();
  await tester.pumpAndSettle();
  expect(zoom(), greaterThan(fitted + .5));
  await tapKey(tester, 'trips.route.fit');
  await tester.pumpAndSettle();
  expect(zoom(), closeTo(fitted, .01));
  expect(find.byKey(const Key('trips.route.fit')), findsNothing);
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

  Future<void> tapDot(WidgetTester tester, String chart, Object id) async {
    final f = find.byKey(Key('trips.trends.$chart'));
    final o = TimeSeriesChart.dotOffsetOf(
        tester.state<State<TimeSeriesChart>>(f), id)!;
    await tester.tapAt(tester.getTopLeft(f) + o);
    await tester.pump();
    // The route map fits its camera on its first layout; the route and
    // its markers paint on the next frame.
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('trip detail: the route map pinch-zooms too', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.history');
    await tester.tap(find.byKey(const Key('trips.history.0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('trips.detail')), findsOneWidget);
    await expectPinchZoom(tester);
    c.dispose();
  });

  testWidgets(
      "trends: the trip's map pinch-zooms, one finger does not move it, and "
      'the fit button brings the whole trip back', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    final id = tester
        .widget<TimeSeriesChart>(find.byKey(const Key('trips.trends.volts')))
        .lines
        .single
        .points
        .last
        .id!;
    await tapDot(tester, 'volts', id);
    await expectPinchZoom(tester);
    c.dispose();
  });

  testWidgets(
      'trends beside the stage: a one-finger swipe on the trip map scrolls '
      'the list, not the map', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    c.registry.setFocus('builtin.trip', false);
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    final id = tester
        .widget<TimeSeriesChart>(find.byKey(const Key('trips.trends.volts')))
        .lines
        .single
        .points
        .last
        .id!;
    await tapDot(tester, 'volts', id);
    final map = find.byKey(const Key('trips.route'));
    double zoom() => MapCamera.of(tester.element(
            find.descendant(of: map, matching: find.byType(PolylineLayer))))
        .zoom;
    final fitted = zoom();
    final list = find
        .descendant(
            of: find.byType(TripTrendsView), matching: find.byType(Scrollable))
        .first;
    final pos = tester.state<ScrollableState>(list).position;
    expect(pos.pixels, 0);
    await tester.dragFrom(tester.getCenter(map), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(pos.pixels, greaterThan(0), reason: 'the list scrolled');
    expect(zoom(), fitted);
    expect(find.byKey(const Key('trips.route.fit')), findsNothing);
    c.dispose();
  });

  testWidgets(
      'trends: tapping a dot shows that trip on a map with the lowest-voltage '
      'pin, rings it on both charts, and opens it', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    TimeSeriesChart chart(String id) =>
        tester.widget<TimeSeriesChart>(find.byKey(Key('trips.trends.$id')));
    expect(find.byKey(const Key('trips.trends.hint')), findsOneWidget);
    expect(find.byKey(const Key('trips.trends.card')), findsNothing);
    final newest = chart('volts').lines.single.points.last.id!;
    await tapDot(tester, 'volts', newest);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    expect(find.byKey(const Key('trips.trends.card')), findsOneWidget);
    expect(find.byKey(const Key('trips.trends.hint')), findsNothing);
    expect(chart('volts').selectedId, newest);
    expect(chart('whmi').selectedId, newest, reason: 'same trip, both charts');
    final card = find.byKey(const Key('trips.trends.card'));
    expect(
        find.descendant(
            of: card, matching: find.byKey(const Key('trips.route'))),
        findsOneWidget);
    expect(
        find.descendant(
            of: card, matching: find.byKey(const Key('trips.route.pin'))),
        findsOneWidget,
        reason: 'GPS and load: the sag is pinned');
    expect(
        tester
            .widget<Text>(find.byKey(const Key('trips.trends.card.facts')))
            .data,
        allOf(contains('Wh/mi'), contains('lowest')));
    // The same dot again puts it away.
    await tapDot(tester, 'whmi', newest);
    expect(find.byKey(const Key('trips.trends.card')), findsNothing);
    // A tap away from every dot changes nothing.
    final f = find.byKey(const Key('trips.trends.volts'));
    await tester.tapAt(tester.getTopLeft(f) + const Offset(60, 10));
    await tester.pump();
    expect(find.byKey(const Key('trips.trends.card')), findsNothing);
    // Beside the stage (the pane is rebuilt, so pick again) the card fits
    // under the charts; Open trip goes to the detail.
    c.registry.setFocus('builtin.trip', false);
    await tester.pump();
    await tapDot(tester, 'volts', newest);
    expect(tester.takeException(), isNull, reason: 'no overflow beside');
    expect(find.byKey(const Key('trips.trends.card')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('trips.trends.card.open')));
    await tapKey(tester, 'trips.trends.card.open');
    expect(find.byKey(const Key('trips.detail')), findsOneWidget);
    c.dispose();
  });

  testWidgets('trends: a trip without GPS says so instead of a map',
      (tester) async {
    final store = MemoryLogStore();
    for (final d in [3, 2]) {
      final start = kNow.subtract(Duration(days: d));
      final s = store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: true,
          startedAt: start,
          startKnown: true,
          lastSeenAt: start.add(const Duration(minutes: 20)),
          endedAt: start.add(const Duration(minutes: 20)),
          endReason: EndReasons.keyOff));
      store.putMetrics(s.id!, {TripMetrics.minVLoad: 47.0 + d / 10},
          version: const TripAnalyzer().version);
    }
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    final t = tester
        .widget<TimeSeriesChart>(find.byKey(const Key('trips.trends.volts')))
        .lines
        .single
        .points
        .first
        .id!;
    await tapDot(tester, 'volts', t);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('trips.trends.card.nomap')), findsOneWidget);
    expect(find.byKey(const Key('trips.route.pin')), findsNothing);
    await tapKey(tester, 'trips.trends.card.close');
    expect(find.byKey(const Key('trips.trends.card')), findsNothing);
    c.dispose();
  });

  testWidgets(
      'trends: two trips with the same start time are told apart by id; '
      'the one without Wh/mi is still picked and opened', (tester) async {
    final store = MemoryLogStore();
    final start = kNow.subtract(const Duration(days: 1));
    final ids = <int>[];
    for (final (v, wh) in [(48.2, 210.0), (46.5, null)]) {
      final s = store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: true,
          startedAt: start,
          startKnown: true,
          lastSeenAt: start.add(const Duration(minutes: 20)),
          endedAt: start.add(const Duration(minutes: 20)),
          endReason: EndReasons.keyOff));
      ids.add(s.id!);
      store.putMetrics(
          s.id!,
          {
            TripMetrics.minVLoad: v,
            if (wh != null) TripMetrics.whPerMi: wh,
          },
          version: const TripAnalyzer().version);
    }
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    TimeSeriesChart chart(String id) =>
        tester.widget<TimeSeriesChart>(find.byKey(Key('trips.trends.$id')));
    // The second trip: the lower voltage, no Wh/mi dot.
    await tapDot(tester, 'volts', ids[1]);
    expect(tester.takeException(), isNull);
    expect(chart('volts').selectedId, ids[1]);
    expect(chart('whmi').lines.single.points.map((p) => p.id), [ids[0]],
        reason: 'only the first trip has a Wh/mi dot, and it is not ringed');
    expect(
        tester
            .widget<Text>(find.byKey(const Key('trips.trends.card.facts')))
            .data,
        'lowest 46.5 V');
    await tapKey(tester, 'trips.trends.card.open');
    expect(find.byKey(const Key('trips.detail')), findsOneWidget);
    expect(
        tester
            .widget<TripDetailView>(find.byType(TripDetailView))
            .entry
            .session
            .id,
        ids[1]);
    c.dispose();
  });

  testWidgets(
      'trends beside the stage, reduced motion: picking a trip after '
      'scrolling jumps to its card at the top', (tester) async {
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: sampleTripLog());
    c.registry.setFocus('builtin.trip', false);
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    final list = find.descendant(
        of: find.byType(TripTrendsView), matching: find.byType(Scrollable));
    await tester.drag(list.first, const Offset(0, -150));
    await tester.pump();
    final pos = tester.state<ScrollableState>(list.first).position;
    expect(pos.pixels, greaterThan(0));
    final f = find.byKey(const Key('trips.trends.volts'));
    final id = tester.widget<TimeSeriesChart>(f).lines.single.points.last.id!;
    final o = TimeSeriesChart.dotOffsetOf(
        tester.state<State<TimeSeriesChart>>(f), id)!;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    await tester.tapAt(tester.getTopLeft(f) + o);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(pos.pixels, 0);
    expect(find.byKey(const Key('trips.trends.card')), findsOneWidget);
    c.dispose();
  });

  testWidgets(
      "trends: a recording that can't be read says so, with Retry, not "
      '"no GPS"', (tester) async {
    final store = _FailingSamplesStore();
    for (final d in [3, 2]) {
      final start = kNow.subtract(Duration(days: d));
      final s = store.insertSession(SessionRecord(
          type: SessionTypes.trip,
          sim: true,
          startedAt: start,
          startKnown: true,
          lastSeenAt: start.add(const Duration(minutes: 20)),
          endedAt: start.add(const Duration(minutes: 20)),
          endReason: EndReasons.keyOff));
      store.putMetrics(s.id!, {TripMetrics.minVLoad: 47.0 + d / 10},
          version: const TripAnalyzer().version);
    }
    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    await pumpDash(tester, c);
    await tapKey(tester, 'trips.view.trends');
    final id = tester
        .widget<TimeSeriesChart>(find.byKey(const Key('trips.trends.volts')))
        .lines
        .single
        .points
        .first
        .id!;
    store.failSamples = true;
    await tapDot(tester, 'volts', id);
    expect(find.byKey(const Key('trips.trends.card.failed')), findsOneWidget);
    expect(find.byKey(const Key('trips.trends.card.nomap')), findsNothing);
    store.failSamples = false;
    await tapKey(tester, 'trips.trends.card.retry');
    expect(find.byKey(const Key('trips.trends.card.failed')), findsNothing);
    expect(find.byKey(const Key('trips.trends.card.nomap')), findsOneWidget);
    c.dispose();
  });

  group('lowestLoadSpot', () {
    const a = TripAnalyzer();
    final t0 = kNow;
    SamplePoint pt(int s, double v, {int part = 0}) =>
        SamplePoint(t0.add(Duration(seconds: s)), value: v, part: part);
    test('the fix at the sag', () {
      expect(
          lowestLoadSpot({
            Keys.batteryVoltage: [pt(0, 50), pt(10, 46)],
            Keys.batteryCurrent: [pt(0, -60), pt(10, -90)],
            Keys.gpsLat: [pt(0, 1), pt(10, 2)],
            Keys.gpsLon: [pt(0, 3), pt(10, 4)],
          }, a),
          const LatLng(2, 4));
    });
    test('GPS only in another part: no pin', () {
      expect(
          lowestLoadSpot({
            Keys.batteryVoltage: [pt(0, 46, part: 1)],
            Keys.batteryCurrent: [pt(0, -90, part: 1)],
            Keys.gpsLat: [pt(0, 2)],
            Keys.gpsLon: [pt(0, 4)],
          }, a),
          isNull);
    });
    test('staggered axes: only a latitude and longitude that stood together',
        () {
      // Low at 0 s. lat A at -5 s, then B at +6 s; lon X at -20 s, then Y
      // at +7 s. (A, Y) never stood together: A was gone when Y came.
      SamplePoint q(int s, double v) =>
          SamplePoint(t0.add(Duration(seconds: s)), value: v);
      expect(
          lowestLoadSpot({
            Keys.batteryVoltage: [q(0, 46)],
            Keys.batteryCurrent: [q(0, -90)],
            Keys.gpsLat: [q(-5, 1), q(6, 2)],
            Keys.gpsLon: [q(-20, 10), q(7, 20)],
          }, a),
          const LatLng(2, 20),
          reason: '(B, Y): both within 7 s, beats (A, X) and (B, X) at 20 s');
    });
    test('a fix updating both axes at once is one position', () {
      // Low at 0 s. lat 1 at -50 s, lon 10 at -1 s; both change at +1 s.
      SamplePoint q(int s, double v) =>
          SamplePoint(t0.add(Duration(seconds: s)), value: v);
      final volts = {
        Keys.batteryVoltage: [q(0, 46)],
        Keys.batteryCurrent: [q(0, -90)],
      };
      expect(
          lowestLoadSpot({
            ...volts,
            Keys.gpsLat: [q(-50, 1), q(1, 2)],
            Keys.gpsLon: [q(-1, 10), q(1, 20)],
          }, a),
          const LatLng(2, 20));
      // The same with the axes swapped.
      expect(
          lowestLoadSpot({
            ...volts,
            Keys.gpsLat: [q(-1, 1), q(1, 2)],
            Keys.gpsLon: [q(-50, 10), q(1, 20)],
          }, a),
          const LatLng(2, 20));
    });
    test('a stale latitude never pairs with a fresh longitude', () {
      expect(
          lowestLoadSpot({
            Keys.batteryVoltage: [pt(300, 46)],
            Keys.batteryCurrent: [pt(300, -90)],
            Keys.gpsLat: [pt(0, 2)],
            Keys.gpsLon: [pt(0, 4), pt(300, 5)],
          }, a),
          isNull);
    });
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

/// Fails every session-samples read while [failSamples] is set.
class _FailingSamplesStore extends MemoryLogStore {
  bool failSamples = false;

  @override
  SessionSamples sessionSamples(SessionRecord s, Iterable<String> keys) {
    if (failSamples) throw StateError('store busy');
    return super.sessionSamples(s, keys);
  }
}
