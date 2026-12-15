import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/controller/launch_capture_file.dart';
import 'package:cart_dash/src/controller/pedal_test.dart';
import 'package:cart_dash/src/controller/pedal_test_page.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// A launch capture record: fresh readings (updated 50 ms before it).
Map<String, Object?> rec(int ms, double v, double o,
        {int fwd = 0,
        int rev = 0,
        double rpm = 0,
        int fault = 0,
        bool park = true}) =>
    {
      't': ms,
      'm': ms,
      'c': ms ~/ 100,
      'dms': 10,
      'v': <String, Object?>{
        'Thro1Signal': [v, 0, 50, 10],
        'ThroOpening': [o, 0, 50, 10],
        'FwdDI': [fwd, fwd, 50, 10],
        'RevDI': [rev, rev, 50, 10],
        'MotorSpeed': [rpm, 0, 50, 10],
        'ActiveFault': [fault, fault, 50, 10],
      },
      'in': {
        'park_brake': [park, park ? 0x002d : 0x402d, 50],
      },
    };

PedalSample s(int ms, double v, double o,
        {int fwd = 0, double rpm = 0, int fault = 0, bool park = true}) =>
    PedalSample.fromRecord(
        rec(ms, v, o, fwd: fwd, rpm: rpm, fault: fault, park: park))!;

const quick = PedalTestConfig(
  targets: [(1.50, 'below half'), (1.90, 'half')],
  reps: 1,
  holdFor: Duration(seconds: 2),
  footOffFor: Duration(milliseconds: 500),
);

/// Feeds samples every 100 ms from [t] until [until] holds (or 100 steps).
int feed(PedalTestRun run, int t, double v, double o, bool Function() until) {
  for (var i = 0; i < 100 && !until(); i++) {
    run.add(s(t += 100, v, o));
  }
  return t;
}

void main() {
  test('reads a launch capture record', () {
    final x = s(100, 1.62, 27);
    expect(x.signal, 1.62);
    expect(x.opening, 27);
    expect(x.neutral, isTrue);
    expect(x.motorRpm, 0);
    expect(x.activeFault, 0);
    expect(x.parkBrake, isTrue);
    expect(x.safe, isTrue);
    expect(PedalSample.fromRecord({'header': {}}), isNull);
  });

  test('stale, rejected, old or odd readings read as missing, never retained',
      () {
    final r = rec(100, 1.62, 27);
    final v = r['v']! as Map<String, Object?>;
    v['Thro1Signal'] = [1.62, 0, 50, 10, 'stale', null, 1.62, 900];
    v['FwdDI'] = [0, 0, 900, 10]; // updated 900 ms ago (limit 600)
    v['RevDI'] = [2, 2, 50, 10]; // not 0 or 1
    v['MotorSpeed'] = [0, 0, null, null];
    v['ActiveFault'] = [double.nan, 0, 50, 10];
    (r['in']! as Map)['park_brake'] = [true, 0x2d, 5000];
    final x = PedalSample.fromRecord(r)!;
    expect(x.signal, isNull);
    expect(x.forward, isNull);
    expect(x.reverse, isNull);
    expect(x.motorRpm, isNull);
    expect(x.activeFault, isNull);
    expect(x.parkBrake, isNull);
    expect(x.neutral, isFalse);
    expect(x.safe, isFalse);
  });

  test('a run: steady holds in band advance; moving or off target does not',
      () {
    final run = PedalTestRun(config: quick);
    expect(run.steps.map((e) => e.name), ['below half', 'half', 'foot off']);
    var t = 0;
    for (var i = 0; i < 40; i++) {
      run.add(s(t += 100, 1.20, 15)); // off target
    }
    for (var i = 0; i < 40; i++) {
      run.add(s(t += 100, i.isEven ? 1.47 : 1.53, 24)); // wobbling
    }
    expect(run.stepIndex, 0);
    expect(run.holds, isEmpty);
    t = feed(run, t, 1.51, 24, () => run.stepIndex == 1);
    t = feed(run, t, 1.90, 33, () => run.stepIndex == 2);
    feed(run, t, 0.15, 0, () => run.status != PedalRunStatus.running);
    expect(run.status, PedalRunStatus.done);
    final st = run.stats();
    expect(st.keys, [1.50, 1.90]);
    expect(st[1.90]!.holds, 1);
    expect(st[1.90]!.meanOpening, 33);
    expect(st[1.90]!.meanSignal, closeTo(1.90, 1e-9));
  });

  test('a hold cut short leaves no readings', () {
    final run = PedalTestRun(config: quick);
    var t = 0;
    for (var i = 0; i < 18; i++) {
      run.add(s(t += 100, 1.51, 24)); // steady, not yet 2 s
    }
    run.add(s(t += 100, 1.20, 15)); // leaves the band
    expect(run.holds, isEmpty);
    run.stop('cancelled');
    expect(run.stats(), isEmpty);
  });

  for (final (name, sample, why) in [
    ('forward', s(100, 1.5, 24, fwd: 1), 'not neutral'),
    ('motor turning', s(100, 1.5, 24, rpm: 12), 'motor turned'),
    ('a fault', s(100, 1.5, 24, fault: 7), 'fault 7'),
    ('park brake off', s(100, 1.5, 24, park: false), 'park brake is off'),
    (
      'safety readings missing',
      const PedalSample(
          monoMs: 100,
          signal: 1.5,
          opening: 24,
          forward: null,
          reverse: null,
          motorRpm: null,
          activeFault: null,
          parkBrake: null),
      'unknown'
    ),
  ]) {
    test('stops on $name', () {
      final run = PedalTestRun(config: quick)..add(sample);
      expect(run.status, PedalRunStatus.stopped);
      expect(run.stopReason, contains(why));
      run.add(s(200, 1.5, 24));
      expect(run.status, PedalRunStatus.stopped, reason: 'never resumes');
    });
  }

  test('readings as old as measured on the cart (367 ms) still count', () {
    final r = rec(100, 1.62, 27)..['dms'] = 79;
    for (final k in ['FwdDI', 'RevDI', 'MotorSpeed']) {
      ((r['v']! as Map)[k] as List)[2] = 367;
    }
    expect(PedalSample.fromRecord(r)!.safe, isTrue);
    final run = PedalTestRun(config: quick)
      ..add(s(0, 0.15, 0))
      ..add(s(369, 0.15, 0));
    expect(run.status, PedalRunStatus.running, reason: 'a 369 ms gap');
  });

  test('a late record (snapshot-to-delivery over the limit) has no readings',
      () {
    final r = rec(100, 1.62, 27)..['dms'] = 700;
    final x = PedalSample.fromRecord(r)!;
    expect(x.delivered, isFalse);
    expect(x.signal, isNull);
    expect(x.safe, isFalse);
    // Age plus delivery over the limit, each alone under it.
    final y = PedalSample.fromRecord(rec(100, 1.62, 27)..['dms'] = 560)!;
    expect(y.delivered, isTrue);
    expect(y.signal, isNull, reason: '50 ms age + 560 ms delivery');
    final z = PedalSample.fromRecord(rec(100, 1.62, 27)..remove('dms'))!;
    expect(z.delivered, isFalse);
  });

  test('a missing pedal or opening reading stops the run (foot off)', () {
    final r = rec(100, 1.5, 24);
    (r['v']! as Map<String, Object?>)['Thro1Signal'] = [1.5, 0, 900, 10];
    final run = PedalTestRun(config: quick)..add(PedalSample.fromRecord(r)!);
    expect(run.status, PedalRunStatus.stopped);
    expect(run.stopReason, 'pedal reading missing');
  });

  test('a gap in the readings or a clock going back stops the run', () {
    final gap =
        PedalTestRun(config: const PedalTestConfig(targets: [], reps: 1))
          ..add(s(0, 0.15, 0))
          ..add(s(10000, 0.15, 0));
    expect(gap.status, PedalRunStatus.stopped);
    expect(gap.stopReason, contains('gap'));
    final back = PedalTestRun(config: quick)
      ..add(s(500, 1.5, 24))
      ..add(s(400, 1.5, 24));
    expect(back.stopReason, contains('backwards'));
  });

  test('results round-trip as JSON', () {
    final a = PedalRunResult(
        label: 'Standard (35 %)',
        at: DateTime(2026, 11, 26, 15),
        complete: true,
        capture: 'launch_capture-x.jsonl',
        session: 'abc-1',
        targets: statsOf([
          const PedalHold(1.90, 1, [(1.903, 33.0), (1.905, 33.0)])
        ]));
    final b = PedalRunResult.fromJson(a.toJson())!;
    expect(b.complete, isTrue);
    expect(b.session, 'abc-1');
    expect(b.targets[1.90]!.meanSignal, closeTo(1.904, 1e-9));
  });

  group('the page', () {
    late Directory dir;
    late LaunchCaptureFile cap;
    late Duration mono;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('pedal');
      cap = LaunchCaptureFile(dir.path);
      mono = Duration.zero;
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> open(WidgetTester tester, {DriveModeService? modes}) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(CartTheme(
          palette: CartPalette.day,
          child: MaterialApp(
              home: Scaffold(
                  body: PedalTestPage(
                      capture: cap,
                      config: quick,
                      monotonic: () => mono,
                      modes: modes)))));
    }

    FilledButton start(WidgetTester tester) =>
        tester.widget<FilledButton>(find.byKey(const Key('pedal.start')));

    testWidgets(
        'live readout, prompts, no write controls; a run stops when readings '
        'stop', (tester) async {
      await open(tester);
      expect(File('${dir.path}/launch_capture.on').existsSync(), isTrue,
          reason: 'opening the page asks for live readings');
      expect(cap.begin({'format': 1}), isTrue);
      cap.record(rec(50, 1.62, 27, fwd: 1));
      await tester.pump();
      expect(start(tester).onPressed, isNull,
          reason: 'not neutral: no run can start');
      cap.record(rec(100, 1.62, 27));
      await tester.pump();
      expect(find.textContaining('1.62', findRichText: true), findsOneWidget);
      expect(find.text('Neutral'), findsOneWidget);
      expect(find.text('Park brake on'), findsOneWidget);
      for (final w in ['Probe', 'Restore', 'Apply']) {
        expect(find.widgetWithText(FilledButton, w), findsNothing);
      }
      // No controller session in this test: no run can start either.
      expect(start(tester).onPressed, isNull);
      // Readings stop: nothing old is shown.
      mono += const Duration(seconds: 2);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('1.62', findRichText: true), findsNothing);
      expect(find.text('No live data'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(File('${dir.path}/launch_capture.stop').existsSync(), isTrue,
          reason: 'it started the capture, so it ends it');
      cap.end('test', {});
    });

    testWidgets('a capture it did not start is left running on close',
        (tester) async {
      cap.request(); // the operator's capture (as over adb)
      expect(cap.begin({'format': 1}), isTrue);
      await open(tester);
      expect(File('${dir.path}/launch_capture.on').existsSync(), isFalse);
      await tester.pumpWidget(const SizedBox());
      expect(File('${dir.path}/launch_capture.stop').existsSync(), isFalse);
      cap.end('test', {});
    });

    Future<DriveModeService> session() async {
      final svc = DriveModeService(
          GoldenTuningIo(), MemoryTuningBaselineStore(durable: true),
          probeTest: true);
      await svc.refresh();
      return svc;
    }

    testWidgets(
        'a started run: readings stop -> run stopped, foot off, never "press '
        'more"', (tester) async {
      final svc = await tester.runAsync(session);
      await open(tester, modes: svc);
      expect(cap.begin({'format': 1}), isTrue);
      var t = 0;
      void send(double v, double o) {
        cap.record(rec(t += 100, v, o));
        mono += const Duration(milliseconds: 100);
      }

      send(0.15, 0);
      await tester.pump();
      expect(start(tester).onPressed, isNotNull);
      await tester.tap(find.byKey(const Key('pedal.start')));
      await tester.pump();
      send(1.20, 15);
      await tester.pump();
      expect(find.text('press a little more'), findsOneWidget);
      // Silence for over a second (monotonic): the run stops.
      mono += const Duration(seconds: 2);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('live readings lost'), findsOneWidget);
      expect(find.text('press a little more'), findsNothing);
      // Readings come back: the stopped run does not resume.
      send(1.20, 15);
      await tester.pump();
      expect(find.textContaining('live readings lost'), findsOneWidget);
      expect(find.text('press a little more'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      cap.end('test', {});
    });

    testWidgets('a started run: the pedal reading drops out -> stopped',
        (tester) async {
      final svc = await tester.runAsync(session);
      await open(tester, modes: svc);
      expect(cap.begin({'format': 1}), isTrue);
      cap.record(rec(100, 0.15, 0));
      mono += const Duration(milliseconds: 100);
      await tester.pump();
      await tester.tap(find.byKey(const Key('pedal.start')));
      await tester.pump();
      final r = rec(200, 1.20, 15);
      (r['v']! as Map<String, Object?>)['Thro1Signal'] = [
        1.2,
        0,
        50,
        10,
        'stale',
        null,
        1.2,
        900
      ];
      cap.record(r);
      await tester.pump();
      expect(find.textContaining('pedal reading missing'), findsOneWidget);
      expect(find.text('press a little more'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      cap.end('test', {});
    });

    testWidgets(
        'ownership follows the capture: a replacement capture started by '
        'someone else is left running on close', (tester) async {
      await open(tester);
      expect(cap.begin({'format': 1}), isTrue); // the page's capture A
      cap.record(rec(100, 0.15, 0));
      await tester.pump();
      cap.end('time limit', {});
      cap.request(); // the operator's capture B
      expect(cap.begin({'format': 1}), isTrue);
      cap.record(rec(200, 0.15, 0));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      expect(File('${dir.path}/launch_capture.stop').existsSync(), isFalse);
      cap.end('test', {});
    });

    testWidgets('a late record neither shows nor makes the page live',
        (tester) async {
      await open(tester);
      expect(cap.begin({'format': 1}), isTrue);
      cap.record(rec(100, 1.62, 27)..['dms'] = 900);
      await tester.pump();
      expect(find.textContaining('1.62', findRichText: true), findsNothing);
      expect(find.text('No live data'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      cap.end('test', {});
    });
  });
}
