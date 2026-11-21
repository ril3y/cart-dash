// Charging › Now (live chart) and History, in the real pane (~960 px full
// width, ~608 px beside the stage), and the recorder running from the
// DashController.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/charging_app.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  testWidgets(
      'full screen (focus, stopped): the figures beside the live chart; beside the '
      'stage (focus off) the pane is about 608 px and the chart fills it',
      (tester) async {
    final b = FakeBackend(values: equalizing());
    final c = controllerFor(b,
        app: 'builtin.charging', sessionLog: sampleChargeLog());
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    expect(tester.takeException(), isNull, reason: 'no overflow');
    var pane = tester.getSize(find.byType(ChargingPane));
    expect(pane.width, inInclusiveRange(1220, 1240));
    final chart = find.byKey(const Key('charging.chart'));
    expect(chart, findsOneWidget);
    expect(tester.getSize(chart).width, greaterThan(pane.width * .6));
    expect(tester.getSize(chart).height, greaterThan(220));
    expect(
        tester.getTopLeft(chart).dx,
        greaterThan(
            tester.getTopRight(find.byKey(const Key('charging.amps'))).dx),
        reason: 'the figures stack left of the chart');
    c.registry.setFocus('builtin.charging', false);
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'no overflow');
    pane = tester.getSize(find.byType(ChargingPane));
    expect(pane.width, inInclusiveRange(590, 630));
    final size = tester.getSize(chart);
    expect(size.width, pane.width);
    expect(size.height, greaterThan(180));
    final w = tester.widget<TimeSeriesChart>(chart);
    expect(w.live, isTrue);
    expect([for (final l in w.lines) l.unit], ['V', 'A']);
    expect(w.lines.first.points.length, greaterThan(300));
    expect([for (final band in w.bands) band.label],
        ['Bulk', 'Absorb', 'Finish', 'Equalize']);
    // The big figures are the legend.
    expect(find.byKey(const Key('charging.amps')), findsOneWidget);
    expect(find.byKey(const Key('charging.volts')), findsOneWidget);
    c.dispose();
  });

  testWidgets('the live chart grows as the recorder writes', (tester) async {
    final b = FakeBackend(values: {
      ...parked(),
      Keys.chargerCharging: true,
      Keys.chargerAcPresent: true,
      Keys.chargerStage: 'bulk',
      Keys.chargerVolts: 50.0,
      Keys.chargerAmps: 18.0,
    });
    final log = SessionLog.memory(clock: () => kNow);
    final c = controllerFor(b, app: 'builtin.charging', sessionLog: log);
    await pumpDash(tester, c);
    TimeSeriesChart chart() =>
        tester.widget<TimeSeriesChart>(find.byKey(const Key('charging.chart')));
    expect(chart().live, isFalse, reason: 'no session yet');
    log.recorder.tick(kNow);
    await tester.pump();
    expect(log.currentCharge, isNotNull);
    expect(chart().live, isTrue);
    expect(chart().lines.first.points, hasLength(1));
    // Five seconds on, a new reading: one more point, written at the next
    // flush, and the chart follows without a pane rebuild.
    final t5 = kNow.add(const Duration(seconds: 5));
    b.put({Keys.chargerVolts: 50.4, Keys.chargerAmps: 17.9}, at: t5);
    log.recorder.tick(t5);
    await tester.pump();
    expect(chart().lines.first.points, hasLength(2));
    expect(chart().lines.first.points.last.v, 50.4);
    c.dispose();
  });

  group('chart window and zoom', () {
    testWidgets(
        'a window fills the width with that much of the charge; a charge '
        'shorter than the window fills it with all of itself', (tester) async {
      final b = FakeBackend(values: equalizing());
      final log = sampleChargeLog();
      final c = controllerFor(b, app: 'builtin.charging', sessionLog: log);
      c.sessionLog.recorder.tick(kNow);
      await pumpDash(tester, c);
      TimeSeriesChart chart() => tester
          .widget<TimeSeriesChart>(find.byKey(const Key('charging.chart')));
      double span() => chart().maxX - chart().minX;
      final whole = log.currentCharge!;
      final age = kNow.difference(whole.startedAt).inSeconds;
      expect(age, greaterThan(2 * 3600), reason: 'a long charge to window');
      for (final (key, minutes) in [
        ('charging.window.120', 120),
        ('charging.window.60', 60),
        ('charging.window.30', 30),
      ]) {
        await tester.tap(find.byKey(Key(key)));
        await tester.pump();
        expect(span(), minutes * 60, reason: key);
        expect(chart().maxX, kNow.millisecondsSinceEpoch / 1000,
            reason: 'ends at the newest reading');
      }
      await tester.tap(find.byKey(const Key('charging.window.all')));
      await tester.pump();
      expect(span(), age, reason: 'All: the whole charge');
      c.dispose();
    });

    testWidgets('a charge minutes old fills the chart, not a sliver',
        (tester) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: true,
        Keys.chargerAcPresent: true,
        Keys.chargerStage: 'bulk',
        Keys.chargerVolts: 50.0,
        Keys.chargerAmps: 18.0,
      });
      var now = kNow;
      final log = SessionLog.memory(clock: () => now);
      final c = controllerFor(b,
          app: 'builtin.charging', sessionLog: log, clock: () => now);
      await pumpDash(tester, c);
      log.recorder.tick(now);
      now = kNow.add(const Duration(minutes: 6));
      b.put({Keys.chargerVolts: 51.0}, at: now);
      log.recorder.tick(now);
      await tester.pump();
      TimeSeriesChart chart() => tester
          .widget<TimeSeriesChart>(find.byKey(const Key('charging.chart')));
      for (final key in [
        'charging.window.30',
        'charging.window.120',
        'charging.window.all'
      ]) {
        await tester.tap(find.byKey(Key(key)));
        await tester.pump();
        expect(chart().minX, kNow.millisecondsSinceEpoch / 1000, reason: key);
        expect(chart().maxX - chart().minX, 6 * 60, reason: key);
      }
      c.dispose();
    });

    Future<(DashController, Finder)> youngCharge(
        WidgetTester tester, Duration age) async {
      final b = FakeBackend(values: {
        ...parked(),
        Keys.chargerCharging: true,
        Keys.chargerAcPresent: true,
        Keys.chargerStage: 'bulk',
        Keys.chargerVolts: 50.0,
        Keys.chargerAmps: 18.0,
      });
      var now = kNow;
      final log = SessionLog.memory(clock: () => now);
      final c = controllerFor(b,
          app: 'builtin.charging', sessionLog: log, clock: () => now);
      await pumpDash(tester, c);
      for (var s = 0; s <= age.inSeconds; s += 5) {
        now = kNow.add(Duration(seconds: s));
        b.put({Keys.chargerVolts: 50.0 + s / 1000, Keys.chargerAmps: 18.0},
            at: now);
        log.recorder.tick(now);
      }
      await tester.pump();
      return (c, find.byKey(const Key('charging.chart')));
    }

    Future<void> pinchOut(WidgetTester tester, Finder chart) async {
      final centre = tester.getCenter(chart);
      final g1 =
          await tester.startGesture(centre - const Offset(50, 0), pointer: 21);
      final g2 =
          await tester.startGesture(centre + const Offset(50, 0), pointer: 22);
      for (var i = 1; i <= 10; i++) {
        await g1.moveTo(centre - Offset(50.0 + 10 * i, 0));
        await g2.moveTo(centre + Offset(50.0 + 10 * i, 0));
        await tester.pump();
      }
      await g1.up();
      await g2.up();
      // Let the double-tap timer run out.
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets(
        'a charge too young to zoom keeps its whole view (no zoom into the '
        'empty pad past the newest reading)', (tester) async {
      final (c, chart) = await youngCharge(tester, const Duration(minutes: 1));
      final w = tester.widget<TimeSeriesChart>(chart);
      expect(w.maxX, greaterThan(w.lines.first.points.last.t),
          reason: 'axis padded to 2 min');
      await pinchOut(tester, chart);
      expect(
          TimeSeriesChart.visibleRangeOf(
              tester.state<State<TimeSeriesChart>>(chart)),
          (w.minX, w.maxX));
      c.dispose();
    });

    testWidgets('zoom and pan stay on the readings', (tester) async {
      final (c, chart) = await youngCharge(tester, const Duration(minutes: 8));
      final w = tester.widget<TimeSeriesChart>(chart);
      final first = w.lines.first.points.first.t;
      final last = w.lines.first.points.last.t;
      await pinchOut(tester, chart);
      // Drag far past the newest reading.
      final r = tester.getRect(chart);
      await tester.dragFrom(
          Offset(r.right - 60, r.center.dy), Offset(-(r.width - 120), 0));
      await tester.dragFrom(
          Offset(r.right - 60, r.center.dy), Offset(-(r.width - 120), 0));
      await tester.pump(const Duration(milliseconds: 500));
      final (a, b) = TimeSeriesChart.visibleRangeOf(
          tester.state<State<TimeSeriesChart>>(chart));
      expect(a, greaterThanOrEqualTo(first));
      expect(b, lessThanOrEqualTo(last));
      expect(b, closeTo(last, 1), reason: 'stopped at the newest reading');
      c.dispose();
    });

    testWidgets('tapping the chosen window again drops the zoom',
        (tester) async {
      final (c, chart) = await youngCharge(tester, const Duration(minutes: 8));
      await tester.tap(find.byKey(const Key('charging.window.30')));
      await tester.pump();
      (double, double) view() => TimeSeriesChart.visibleRangeOf(
          tester.state<State<TimeSeriesChart>>(chart));
      final whole = view();
      await pinchOut(tester, chart);
      expect(view(), isNot(whole), reason: 'zoomed');
      await tester.tap(find.byKey(const Key('charging.window.30')));
      await tester.pump();
      final w = tester.widget<TimeSeriesChart>(chart);
      expect(view(), (w.minX, w.maxX), reason: 'the whole 30 m again');
      c.dispose();
    });

    testWidgets('pinch zooms the time axis, drag pans, double-tap resets',
        (tester) async {
      final b = FakeBackend(values: equalizing());
      final c = controllerFor(b,
          app: 'builtin.charging', sessionLog: sampleChargeLog());
      c.sessionLog.recorder.tick(kNow);
      await pumpDash(tester, c);
      final chart = find.byKey(const Key('charging.chart'));
      await tester.tap(find.byKey(const Key('charging.window.all')));
      await tester.pump();
      (double, double) view() => TimeSeriesChart.visibleRangeOf(
          tester.state<State<TimeSeriesChart>>(chart));
      final (a0, b0) = view();
      final full = b0 - a0;

      // Two fingers spread apart (100 px to 300 px; the pinch counts from
      // where the recognizer starts, a little after touch-down).
      final centre = tester.getCenter(chart);
      final g1 =
          await tester.startGesture(centre - const Offset(50, 0), pointer: 11);
      final g2 =
          await tester.startGesture(centre + const Offset(50, 0), pointer: 12);
      for (var i = 1; i <= 10; i++) {
        await g1.moveTo(centre - Offset(50.0 + 10 * i, 0));
        await g2.moveTo(centre + Offset(50.0 + 10 * i, 0));
        await tester.pump();
      }
      await g1.up();
      await g2.up();
      await tester.pump();
      final (a1, b1) = view();
      expect(b1 - a1, lessThan(full / 2), reason: 'zoomed in');
      expect(b1 - a1, greaterThan(full / 4));
      expect(a1, greaterThan(a0));
      expect(b1, lessThan(b0));

      // One finger drags the zoomed view back in time.
      await tester.dragFrom(centre, const Offset(200, 0));
      await tester.pump();
      final (a2, b2) = view();
      expect(b2 - a2, closeTo(b1 - a1, 1), reason: 'a drag keeps the zoom');
      expect(a2, lessThan(a1));

      // Double-tap: back to the whole window.
      await tester.tapAt(centre);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(centre);
      await tester.pump(const Duration(milliseconds: 400));
      expect(view(), (a0, b0));
      c.dispose();
    });
  });

  testWidgets('history: list of charges, then a charge with its curve',
      (tester) async {
    final b = FakeBackend(values: equalizing());
    final c = controllerFor(b,
        app: 'builtin.charging', sessionLog: sampleChargeLog());
    c.sessionLog.recorder.tick(kNow);
    await pumpDash(tester, c);
    await tester.tap(find.byKey(const Key('charging.view.history')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('charging.history')), findsOneWidget);
    expect(find.byKey(const Key('charging.history.3')), findsOneWidget);
    // Newest first; the running charge on top.
    expect(
        find.descendant(
            of: find.byKey(const Key('charging.history.0')),
            matching: find.textContaining('Charging now')),
        findsOneWidget);
    final row = find.byKey(const Key('charging.history.1'));
    expect(find.descendant(of: row, matching: find.text('7 h 32 m')),
        findsOneWidget);
    expect(find.descendant(of: row, matching: find.textContaining('Ah')),
        findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('ended 62.4 V')),
        findsOneWidget);
    await tester.tap(row);
    await tester.pump();
    expect(find.byKey(const Key('charging.detail')), findsOneWidget);
    final chart =
        tester.widget<TimeSeriesChart>(find.byKey(const Key('charging.chart')));
    expect(chart.live, isFalse);
    expect(chart.lines.first.points.length, greaterThan(400));
    expect(find.text('Put in'), findsOneWidget);
    expect(find.text('Time in each stage'.toUpperCase()), findsOneWidget);
    await tester.tap(find.byKey(const Key('pane.back')));
    await tester.pump();
    expect(find.byKey(const Key('charging.history')), findsOneWidget);
    c.dispose();
  });

  testWidgets('history is empty until a charge is recorded', (tester) async {
    final b = FakeBackend(values: parked());
    final c = controllerFor(b, app: 'builtin.charging');
    await pumpDash(tester, c);
    await tester.tap(find.byKey(const Key('charging.view.history')));
    await tester.pump();
    expect(find.byKey(const Key('charging.history.empty')), findsOneWidget);
    c.dispose();
  });

  testWidgets(
      'recording runs from the controller whatever screen is open, and '
      'simulated charges stay apart from real ones', (tester) async {
    final b = FakeBackend(values: {
      ...parked(),
      Keys.chargerCharging: true,
      Keys.chargerAcPresent: true,
      Keys.chargerVolts: 55.0,
      Keys.chargerAmps: 12.0,
    });
    final c = controllerFor(b, app: 'builtin.home');
    await pumpDash(tester, c);
    await tester.pump(const Duration(seconds: 2));
    final open = c.sessionLog.currentCharge;
    expect(open, isNotNull);
    expect(open!.sim, isTrue);
    final store = c.sessionLog.store;
    expect(
        store.samples([Keys.batteryVoltage], kNow, kNow)[Keys.batteryVoltage],
        isNotEmpty);
    expect(c.sessionLog.charges(sim: false), isEmpty);
    expect(c.sessionLog.charges(sim: true), hasLength(1));
    c.dispose();
  });
}
