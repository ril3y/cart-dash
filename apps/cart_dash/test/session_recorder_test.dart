// Session recorder: CSV header, poll rows, faults, markers, quoting; and
// the store's fast mode (partial reads merged into the last full one).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart';
import 'package:cart_dash/src/apps/recorder_page.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:cart_dash/src/controller/controller_store.dart';
import 'package:cart_dash/src/controller/session_recorder.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

final t0 = DateTime(2026, 10, 26, 14);

ControllerReadout readout(int ms, {int ai = 54, int brake = 1}) =>
    ControllerReadout(
        readAt: t0.add(Duration(milliseconds: ms)),
        table: 'TFW-P0301',
        values: [
          ControllerValue(
              name: 'BrakeAI1',
              label: 'Brake AI1',
              group: 'Raw Signal',
              text: '$ai',
              value: ai,
              raw: ai),
          ControllerValue(
              name: 'BrakeDI',
              label: 'Brake DI',
              group: 'State Monitor',
              text: brake == 1 ? 'On' : 'Off',
              raw: brake),
          const ControllerValue(
              name: 'DCVoltage',
              label: 'Battery Voltage, pack',
              group: 'Motor',
              text: '49.30',
              value: 49.3,
              unit: 'V',
              raw: 4930),
        ]);

void main() {
  group('CSV', () {
    test('header, poll rows, faults, markers', () {
      final out = StringBuffer();
      final r = SessionRecorder(
          append: out.write,
          startedAt: t0,
          table: 'TFW-P0301',
          firmware: 'fw 1/2',
          pollNote: 'fast');
      r.poll(readout(250),
          full: true,
          took: const Duration(milliseconds: 891),
          alarmCodes: const [40, 43]);
      r.marker('Pedal down', t0.add(const Duration(milliseconds: 400)));
      r.poll(readout(700, ai: 410, brake: 0), full: false);
      final lines = out.toString().trimRight().split('\n');
      expect(lines[0], '# Cart Dash controller recording');
      expect(lines[1],
          '# started=2026-10-26T14:00:00.000, table=TFW-P0301, firmware=fw 1/2');
      expect(lines[2], '# poll=fast');
      expect(lines[3], SessionRecorder.header);
      expect(lines.sublist(4, 11), [
        '250,1,poll,full,,891,',
        '250,1,v,BrakeAI1,54,54,54',
        '250,1,v,BrakeDI,1,,On',
        '250,1,v,DCVoltage,4930,49.3,49.30',
        '250,1,faults,fault_codes,,,',
        '250,1,faults,alarm_codes,,,40;43',
        '400,1,marker,Pedal down,,,Pedal down',
      ]);
      expect(lines[11], '700,2,poll,partial,,,');
      expect(lines[12], '700,2,v,BrakeAI1,410,410,410');
      expect(lines[13], '700,2,v,BrakeDI,0,,Off');
      expect(r.polls, 2);
      expect(r.markers, 1);
      // 2 polls × (1 poll + 3 values + 2 faults) + 1 marker.
      expect(r.rows, 13);
      expect(lines, hasLength(4 + 13));
    });

    test('quoting', () {
      expect(csvField('plain'), 'plain');
      expect(csvField('a,b'), '"a,b"');
      expect(csvField('say "hi"'), '"say ""hi"""');
      final out = StringBuffer();
      SessionRecorder(append: out.write, startedAt: t0)
          .marker('Neutral, then Fwd', t0);
      expect(out.toString().trimRight().split('\n').last,
          '0,0,marker,"Neutral, then Fwd",,,"Neutral, then Fwd"');
    });

    test('file name', () {
      expect(recordingFileName(DateTime(2026, 1, 2, 3, 4, 5)),
          '20260102-030405.csv');
    });
  });

  group('store fast mode', () {
    testWidgets('partial reads merge into the last full readout',
        (tester) async {
      const live =
          SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);
      final b = FakeBackend(config: live, values: parked())
        ..liveReadout = readout(0);
      final bus = BusModel(b.bus);
      final s = ControllerStore.memory()..attach(b, bus);
      s.watchLive(fast: true);
      await tester.pump(); // first read: full
      expect(s.lastReadFull, isTrue);
      expect(s.live!.values, hasLength(3));

      b.liveReadout = readout(300, ai: 410);
      await tester.pump(ControllerStore.fastPeriod);
      await tester.pump();
      // A partial read: only the fast groups came back...
      expect(s.lastReadFull, isFalse);
      expect([for (final v in s.lastRead!.values) v.name],
          ['BrakeAI1', 'BrakeDI']);
      // ...merged into the full readout, in its order.
      expect([for (final v in s.live!.values) v.name],
          ['BrakeAI1', 'BrakeDI', 'DCVoltage']);
      expect(s.live!['BrakeAI1']!.text, '410');

      // Every fullEvery-th poll reads everything again.
      for (var i = 0; i < ControllerStore.fullEvery; i++) {
        await tester.pump(ControllerStore.fastPeriod);
        await tester.pump();
        if (s.lastReadFull) break;
      }
      expect(s.lastReadFull, isTrue);
      expect(s.lastLiveReadTime, isNotNull);
      expect(s.lastPartialReadTime, isNotNull);

      s.unwatchLive(fast: true);
      s.dispose();
      await tester.pump(const Duration(seconds: 3));
    });
  });

  testWidgets('recorder page on the head unit: every marker on screen',
      (tester) async {
    // The Controller pane on the 1280x720 head unit: ~512 px wide, and
    // short once the status bar and the tool header are drawn.
    const live =
        SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);
    final b = FakeBackend(config: live, values: parked())
      ..liveReadout = readout(0);
    final c = controllerFor(b, app: 'builtin.controller');
    final out = StringBuffer();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const area = Rect.fromLTWH(0, 0, 512, 380);
    await tester.pumpWidget(DashScope(
      controller: c,
      child: BusScope(
        model: c.bus,
        child: CartTheme(
          palette: CartPalette.night,
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: area.width,
                  height: area.height,
                  child: RecorderPage(
                    onClose: () {},
                    opener: (name) async =>
                        RecordingSink('/sdcard/rec/$name', out.write, () {}),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const Key('recorder.record')));
    await tester.pump();
    await tester.pump();
    for (final m in [...kRecorderMarkers, 'Mark']) {
      final r = tester.getRect(find.byKey(Key('recorder.marker.$m')));
      expect(
          area.contains(r.topLeft) &&
              area.contains(r.bottomRight - const Offset(1, 1)),
          isTrue,
          reason: '$m at $r is outside the pane');
      expect(r.height, greaterThanOrEqualTo(48), reason: '$m: touch target');
    }
    expect(tester.takeException(), isNull, reason: 'no overflow');
    await tester.tap(find.byKey(const Key('recorder.marker.Reverse')));
    await tester.pump();
    expect(find.textContaining('Marked: Reverse'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recorder.stop')));
    await tester.pump();
    expect(out.toString(), contains(',marker,Reverse,'));
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('recorder page: record, polls, markers, stop (pane width)',
      (tester) async {
    const live =
        SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);
    final b = FakeBackend(config: live, values: parked())
      ..liveReadout = readout(0);
    final c = controllerFor(b, app: 'builtin.controller');
    final out = StringBuffer();
    var closed = false;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DashScope(
      controller: c,
      child: BusScope(
        model: c.bus,
        child: CartTheme(
          palette: CartPalette.night,
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 512,
                  height: 600,
                  child: RecorderPage(
                    onClose: () {},
                    opener: (name) async => RecordingSink(
                        '/sdcard/rec/$name', out.write, () => closed = true),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    // Markers do nothing until recording.
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const Key('recorder.marker.Pedal down')))
            .onPressed,
        isNull);
    await tester.tap(find.byKey(const Key('recorder.record')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('recorder.stop')), findsOneWidget);
    expect(find.textContaining('/sdcard/rec/'), findsOneWidget);
    for (var i = 1; i <= 4; i++) {
      b.liveReadout = readout(300 * i, ai: 50 + i);
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.tap(find.byKey(const Key('recorder.marker.Pedal down')));
    await tester.tap(find.byKey(const Key('recorder.marker.Mark')));
    await tester.pump();
    expect(find.textContaining('Marked: Mark 1 · Pedal down'), findsOneWidget);
    await tester.tap(find.byKey(const Key('recorder.stop')));
    await tester.pump();
    expect(closed, isTrue);
    final csv = out.toString();
    expect(csv, contains(SessionRecorder.header));
    expect(csv, contains(',marker,Pedal down,'));
    expect(csv, contains(',marker,Mark 1,'));
    expect(RegExp(r',poll,(full|partial),').allMatches(csv).length,
        greaterThanOrEqualTo(3));
    expect(find.byKey(const Key('recorder.record')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('Changes: Record opens the recorder', (tester) async {
    const live =
        SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);
    final b = FakeBackend(config: live, values: parked())
      ..liveReadout = readout(0);
    final c = controllerFor(b, app: 'builtin.controller');
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DashScope(
      controller: c,
      child: BusScope(
        model: c.bus,
        child: CartTheme(
          palette: CartPalette.day,
          child: const MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                    width: 512,
                    child: ControllerPane(initialTab: ControllerTab.changes)),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const Key('controller.changes.recorder')));
    await tester.pump();
    expect(find.byKey(const Key('recorder.record')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });
}
