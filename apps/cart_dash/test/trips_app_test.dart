// Trips › Now / History / Trends in the real pane (~1136 px full width, ~608 px beside the stage),
// the trip detail, what a controller without some keys gets, and the
// minimum-length setting.
import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/charge_views.dart';
import 'package:cart_dash/src/apps/settings_app.dart' show SettingsPane;
import 'package:cart_dash/src/apps/trips_app.dart';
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
    final chart =
        tester.widget<TimeSeriesChart>(find.byKey(const Key('trips.trends')));
    expect([for (final l in chart.lines) l.points.length], [6, 6]);
    // Each day sagged lower: the newest trip has the lowest voltage.
    final v = chart.lines[1].points;
    expect(v.last.v, lessThan(v.first.v));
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
}
