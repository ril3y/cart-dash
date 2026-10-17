import 'dart:typed_data';
import 'dart:ui' as ui;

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

    testWidgets('limit chip is hidden without a reason', (tester) async {
      await tester.pumpWidget(host(const LimitChip(reason: null)));
      expect(find.byType(StatusChip), findsNothing);
      await tester.pumpWidget(host(const LimitChip(reason: 'Speed cap 25')));
      expect(find.text('Speed cap 25'), findsOneWidget);
      expect(find.byIcon(Icons.speed_rounded), findsOneWidget);
    });

    test('limit icons', () {
      expect(LimitChip.iconFor('Battery sag'), Icons.battery_alert_rounded);
      expect(LimitChip.iconFor('Thermal'), Icons.device_thermostat_rounded);
      expect(LimitChip.iconFor('Power limited'), Icons.bolt_rounded);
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
  tester.view.physicalSize = const Size(900, 620);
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
                Text('42', style: context.type.numberXL),
                const SizedBox(width: 24),
                const ValueText('50.4', unit: 'V'),
                const SizedBox(width: 24),
                const ValueText('49.9', unit: 'V', stale: true),
                const Spacer(),
                const SourceBadge(label: 'SIM'),
              ]),
              const SizedBox(height: 16),
              const Row(children: [
                LimitChip(reason: 'Speed cap 25'),
                SizedBox(width: 12),
                StatusChip(
                    label: 'Charging', icon: Icons.bolt, tone: ChipTone.charge),
                SizedBox(width: 12),
                StatusChip(
                    label: 'Fault', icon: Icons.error, tone: ChipTone.fault),
                SizedBox(width: 12),
                GearSelector(gear: 'F'),
              ]),
              const SizedBox(height: 20),
              const PowerBar(kw: 6.2),
              const SizedBox(height: 12),
              const PowerBar(kw: -2.4),
              const SizedBox(height: 20),
              const PhaseTrack(
                  steps: ['Bulk', 'Absorb', 'Finish', 'Equalize'], active: 1),
              const SizedBox(height: 20),
              Row(children: [
                const SizedBox(
                    width: 240, height: 56, child: PackSlab(soc: 72)),
                const SizedBox(width: 24),
                const Expanded(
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
