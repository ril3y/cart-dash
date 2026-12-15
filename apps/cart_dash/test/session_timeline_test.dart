import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/charge_views.dart';
import 'package:cart_dash/src/format.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_log/cart_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Review 2026-12-15 (Codex): a trip the clock went back during. Its
/// second run's wall times overlap the first; the trip screen shows both
/// runs, its chart ends after the last reading, and its duration is the
/// summary's (never the raw wall-clock difference).
void main() {
  testWidgets(
      'a trip across a clock set back: both runs charted, duration '
      'as summarized', (tester) async {
    final store = MemoryLogStore();
    final t = kNow.subtract(const Duration(days: 1));
    DateTime at(int s) => t.add(Duration(seconds: s));
    final trip = store.insertSession(SessionRecord(
        type: SessionTypes.trip,
        sim: true,
        startedAt: t,
        startKnown: true,
        lastSeenAt: at(900),
        endedAt: at(900),
        endReason: EndReasons.keyOff));
    List<SampleRow> run(int from, int to, double volts, double km0) => [
          for (var s = from; s <= to; s += 10) ...[
            SampleRow(Keys.batteryVoltage, at(s),
                value: volts, sessions: [trip.id!]),
            SampleRow(Keys.batteryCurrent, at(s),
                value: -30, sessions: [trip.id!]),
            SampleRow(Keys.speedMph, at(s), value: 10, sessions: [trip.id!]),
            SampleRow(Keys.ctrlOdometerKm, at(s),
                value: km0 + (s - from) * 0.0045, sessions: [trip.id!]),
          ]
        ];
    // Run 1: 0..20 min. Run 2, after the clock went back: 5..15 min.
    store.addSamples(run(0, 1200, 50, 1000), acquiredAt: at(1200));
    store.addSamples(run(300, 900, 40, 1010), acquiredAt: at(100));
    const a = TripAnalyzer();
    final series = store.sessionSamples(trip, a.inputs);
    final m = a.summarize(series.align(trip), series.byKey);
    store.putMetrics(trip.id!, m, version: a.version);
    expect(m[TripMetrics.durationS], closeTo(1800, 1),
        reason: '20 min, then 10 min (the raw wall times say 15)');

    final c = controllerFor(FakeBackend(values: parked()),
        app: 'builtin.trip', sessionLog: SessionLog(store, clock: () => kNow));
    await pumpDash(tester, c);
    await tester.tap(find.byKey(const Key('trips.view.history')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('trips.history.0')));
    await tester.pump();
    expect(find.byKey(const Key('trips.detail')), findsOneWidget);
    expect(
        tester.widget<Text>(find.byKey(const Key('trips.fact.Duration'))).data,
        durationText(m[TripMetrics.durationS]! / 60));
    final chart = tester.widget<SessionChart>(find.byType(SessionChart));
    final volts = chart.samples[Keys.batteryVoltage]!;
    expect(volts.map((p) => p.value).toSet(), {50.0, 40.0},
        reason: 'both runs');
    expect(chart.end.isBefore(volts.last.at), isFalse,
        reason: 'the axis reaches the last reading');
    for (var i = 1; i < volts.length; i++) {
      expect(volts[i].at.isBefore(volts[i - 1].at), isFalse);
    }
    c.dispose();
  });
}
