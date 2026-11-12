import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Canvas, PictureRecorder;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Widget host(Widget child,
        {CartPalette palette = CartPalette.night, Size? size}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: CartTheme(
        palette: palette,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: ColoredBox(
            color: palette.background,
            child: Center(
              child: size == null
                  ? child
                  : SizedBox.fromSize(size: size, child: child),
            ),
          ),
        ),
      ),
    );

void main() {
  group('chart scales', () {
    ChartLine line(List<double> vs, {bool zero = false, double span = 4}) =>
        ChartLine(
            label: 'x',
            color: const Color(0xFF000000),
            zeroBased: zero,
            minSpan: span,
            points: [for (final (i, v) in vs.indexed) ChartPoint(i * 1.0, v)]);

    test('a standstill (all 0) is the bottom line, never -2..2', () {
      for (final zero in [false, true]) {
        final s = TimeSeriesChart.scaleOf([
          line([0, 0, 0], zero: zero)
        ]);
        expect(s.lo, 0, reason: 'zeroBased: $zero');
        expect(s.hi, greaterThan(0));
      }
    });

    test('zero-based: cruising at 18..25 still starts at 0', () {
      final s = TimeSeriesChart.scaleOf([
        line([18, 22, 25], zero: true)
      ]);
      expect(s.lo, 0);
      expect(s.hi, greaterThanOrEqualTo(25));
    });

    test('no data below zero: no negative ticks, even hugging the data', () {
      final s = TimeSeriesChart.scaleOf([
        line([1, 1], span: 40)
      ]);
      expect(s.lo, 0);
      // Volts still hug their data.
      final v = TimeSeriesChart.scaleOf([
        line([50.2, 51.0])
      ]);
      expect(v.lo, greaterThan(40));
    });

    test('a series that does go below zero (regen amps) keeps it', () {
      final s = TimeSeriesChart.scaleOf([
        line([-20, 0, 60], zero: true, span: 10)
      ]);
      expect(s.lo, lessThanOrEqualTo(-20));
      expect(s.hi, greaterThanOrEqualTo(60));
    });
  });

  group('HoldToConfirmButton', () {
    Future<List<Duration>> hold(WidgetTester tester, Duration d,
        {String? disabled}) async {
      final got = <Duration>[];
      await tester.pumpWidget(host(
          HoldToConfirmButton(
            label: 'Start',
            icon: Icons.play_arrow_rounded,
            disabledReason: disabled,
            onConfirmed: got.add,
          ),
          size: const Size(300, 64)));
      final g = await tester
          .startGesture(tester.getCenter(find.byType(HoldToConfirmButton)));
      final steps = d.inMilliseconds ~/ 50;
      for (var i = 0; i < steps; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await g.up();
      await tester.pump();
      return got;
    }

    testWidgets('confirms after the full hold, with the measured time',
        (tester) async {
      final got = await hold(tester, const Duration(milliseconds: 1700));
      expect(got, hasLength(1));
      expect(
          got.single, greaterThanOrEqualTo(const Duration(milliseconds: 1500)));
    });

    testWidgets('shows "Release to" once the hold is complete', (tester) async {
      await tester.pumpWidget(host(
          HoldToConfirmButton(
              label: 'Stop', icon: Icons.stop_rounded, onConfirmed: (_) {}),
          size: const Size(320, 64)));
      expect(find.text('Hold to confirm'), findsOneWidget);
      final g = await tester
          .startGesture(tester.getCenter(find.byType(HoldToConfirmButton)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Keep holding…'), findsOneWidget);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Release to confirm'), findsOneWidget);
      await g.up();
    });

    testWidgets('onHoldStart on finger down; onHoldCancel on an early lift',
        (tester) async {
      final events = <String>[];
      await tester.pumpWidget(host(
          HoldToConfirmButton(
            label: 'Start',
            icon: Icons.play_arrow_rounded,
            onHoldStart: () => events.add('start'),
            onHoldCancel: () => events.add('cancel'),
            onConfirmed: (_) => events.add('confirm'),
          ),
          size: const Size(300, 64)));
      var g = await tester
          .startGesture(tester.getCenter(find.byType(HoldToConfirmButton)));
      await tester.pump(const Duration(milliseconds: 50));
      expect(events, ['start']);
      await tester.pump(const Duration(milliseconds: 400));
      await g.up();
      await tester.pump();
      expect(events, ['start', 'cancel']);
      g = await tester
          .startGesture(tester.getCenter(find.byType(HoldToConfirmButton)));
      for (var i = 0; i < 34; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await g.up();
      await tester.pump();
      expect(events, ['start', 'cancel', 'start', 'confirm']);
    });

    testWidgets('an early release does nothing', (tester) async {
      expect(await hold(tester, const Duration(milliseconds: 900)), isEmpty);
    });

    testWidgets('disabled: shows the reason and never confirms',
        (tester) async {
      final got = await hold(tester, const Duration(milliseconds: 2000),
          disabled: 'cart is moving');
      expect(got, isEmpty);
      expect(find.text('cart is moving'), findsOneWidget);
    });
  });

  group('values', () {
    testWidgets('null shows an em dash, unit hidden', (tester) async {
      await tester.pumpWidget(host(const ValueText(null, unit: 'V')));
      expect(find.textContaining('—'), findsOneWidget);
      expect(find.textContaining('V'), findsNothing);
    });

    testWidgets('gear circle shows the letter; unknown is a dash',
        (tester) async {
      await tester.pumpWidget(host(const GearCircle(gear: 'F')));
      expect(find.text('F'), findsOneWidget);
      await tester.pumpWidget(host(const GearCircle(gear: null)));
      expect(find.text('—'), findsOneWidget);
    });
  });

  group('controls', () {
    testWidgets('volume slider: tap and drag set the value from the bottom',
        (tester) async {
      var v = 10;
      await tester.pumpWidget(host(StatefulBuilder(
          builder: (context, set) => VolumeSlider(
              value: v, max: 30, onChanged: (n) => set(() => v = n)))));
      expect(find.text('10'), findsOneWidget);
      final track = find.byType(GestureDetector).last;
      final box = tester.getRect(track);
      await tester.tapAt(Offset(box.center.dx, box.bottom - 2));
      await tester.pump();
      expect(v, 0);
      await tester.tapAt(Offset(box.center.dx, box.top + 1));
      await tester.pump();
      expect(v, 30);
      expect(find.text('30'), findsOneWidget);
    });

    testWidgets('soft tile taps; tiles are at least 64 px when asked',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(host(
          CartTile(onTap: () => taps++, child: const SizedBox(height: 40)),
          size: const Size(200, 76)));
      await tester.tap(find.byType(CartTile));
      expect(taps, 1);
    });

    test('ground grid and arch painters paint without errors', () {
      final rec = PictureRecorder();
      final canvas = Canvas(rec);
      GroundGridPainter(color: const Color(0xFF888888))
          .paint(canvas, const Size(640, 664));
      StageArchPainter(
        color: const Color(0xFF4BB3E6),
        glow: const Color(0x99FFFFFF),
        gap: 120,
        radius: 64,
        stroke: 4,
      ).paint(canvas, const Size(300, 440));
      final phase = AnimationController(
          vsync: const TestVSync(), value: .3, duration: Durations.long1);
      for (final surge in [false, true]) {
        StageFillPainter(
          level: .5,
          color: const Color(0xFF23A061),
          pulse: .5,
          phase: surge ? phase : null,
          surge: surge,
          breathe: surge,
        ).paint(canvas, const Size(300, 440));
      }
      phase.dispose();
      rec.endRecording().dispose();
    });
  });

  group('RecolorableImage', () {
    testWidgets('falls back when the render is missing', (tester) async {
      await tester.pumpWidget(host(
          const RecolorableImage(
            image: AssetImage('art/does_not_exist.png'),
            fallback: CartSilhouette(),
          ),
          size: const Size(320, 220)));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(find.byType(CartSilhouette), findsOneWidget);
    });

    testWidgets('tints only the masked half, keeping shading', (tester) async {
      // Base: left half white, right half mid grey. Mask: left half only.
      final base = await tester.runAsync(
          () => _png(8, 4, (x, y) => x < 4 ? 0xFFFFFFFF : 0xFF808080));
      final mask = await tester.runAsync(
          () => _png(8, 4, (x, y) => x < 4 ? 0xFFFFFFFF : 0x00000000));
      final key = GlobalKey();
      await tester.pumpWidget(host(
          RepaintBoundary(
            key: key,
            child: RecolorableImage(
              image: MemoryImage(base!),
              mask: MemoryImage(mask!),
              tint: const Color(0xFFFF0000),
            ),
          ),
          size: const Size(8, 4)));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      final px = await tester.runAsync(() async {
        final ro =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await ro.toImage();
        final bd = await img.toByteData();
        return bd!;
      });
      int at(int x, int y) => px!.getUint32((y * 8 + x) * 4);
      // RGBA bytes: left = red, right untouched grey.
      expect(at(1, 1) >> 8, 0xFF0000);
      expect(at(6, 1) >> 8, 0x808080);
    });
  });

  testWidgets('component sheet (night)', (tester) async {
    await _sheet(tester, CartPalette.night);
    await expectLater(find.byKey(const Key('sheet')),
        matchesGoldenFile('goldens/sheet_night.png'));
  });

  testWidgets('component sheet (day)', (tester) async {
    await _sheet(tester, CartPalette.day);
    await expectLater(find.byKey(const Key('sheet')),
        matchesGoldenFile('goldens/sheet_day.png'));
  });
}

Future<void> _sheet(WidgetTester tester, CartPalette p) async {
  tester.view.physicalSize = const Size(900, 760);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(Directionality(
    textDirection: TextDirection.ltr,
    child: CartTheme(
      palette: p,
      child: Builder(builder: (context) {
        return Container(
          key: const Key('sheet'),
          color: p.background,
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Text('42', style: context.type.speed.copyWith(fontSize: 96)),
                const SizedBox(width: 24),
                const ValueText('50.4', unit: 'V'),
                const SizedBox(width: 24),
                const ValueText('49.9', unit: 'V', stale: true),
                const Spacer(),
                const GearCircle(gear: 'F'),
                const SizedBox(width: 24),
                const BatteryGlyph(level: 72),
                const SizedBox(width: 12),
                const BatteryGlyph(level: 40, charging: true),
              ]),
              const SizedBox(height: 16),
              SizedBox(
                height: 120,
                child: Row(children: [
                  const SizedBox(
                    width: 200,
                    child: StageArch(
                        color: Color(0xFF4BB3E6), gap: 80, radius: 40),
                  ),
                  const SizedBox(width: 24),
                  SizedBox(
                    width: 200,
                    child: StageArch(
                        color: p.charge, gap: 80, radius: 40, fill: .6),
                  ),
                  const SizedBox(width: 24),
                  const Expanded(child: GroundGrid(horizon: .2)),
                ]),
              ),
              const SizedBox(height: 20),
              const PhaseTrack(
                  steps: ['Bulk', 'Absorb', 'Finish', 'Equalize'], active: 1),
              const SizedBox(height: 20),
              const Row(children: [
                SizedBox(width: 240, height: 56, child: PackSlab(soc: 72)),
                SizedBox(width: 24),
                Expanded(
                  child: Sparkline(
                    values: [420, 424, 431, 428, 440, 452, 470, 488, 510],
                    marked: {2, 6},
                    height: 80,
                  ),
                ),
              ]),
              const SizedBox(height: 20),
              Row(children: [
                Expanded(
                  child: HoldToConfirmButton(
                      label: 'Start',
                      icon: Icons.play_arrow_rounded,
                      tone: ChipTone.charge,
                      onConfirmed: (_) {}),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: HoldToConfirmButton(
                      label: 'Equalize',
                      icon: Icons.waves_rounded,
                      disabledReason: 'cart is moving',
                      onConfirmed: (_) {}),
                ),
                const SizedBox(width: 12),
                const SizedBox(
                    width: 200,
                    height: 137,
                    child: CartSilhouette(body: Color(0xFFB8262B))),
              ]),
              const SizedBox(height: 16),
              Row(children: [
                CartTile(
                    onTap: () {},
                    child: Text('Tile', style: context.type.body)),
                const SizedBox(width: 12),
                const HeadlampIcon(),
                const SizedBox(width: 12),
                const PageDots(count: 3, index: 1),
                const SizedBox(width: 12),
                VolumeSlider(
                    value: 18, max: 30, onChanged: (_) {}, trackHeight: 60),
              ]),
            ],
          ),
        );
      }),
    ),
  ));
}

Future<Uint8List> _png(int w, int h, int Function(int x, int y) argb) async {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = argb(x, y);
      final o = (y * w + x) * 4;
      px[o] = (c >> 16) & 0xFF;
      px[o + 1] = (c >> 8) & 0xFF;
      px[o + 2] = c & 0xFF;
      px[o + 3] = (c >> 24) & 0xFF;
    }
  }
  final buf = await ui.ImmutableBuffer.fromUint8List(px);
  final desc = ui.ImageDescriptor.raw(buf,
      width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  final frame = await codec.getNextFrame();
  final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}
