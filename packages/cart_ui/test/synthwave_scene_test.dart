import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _picture = Key('synthwave.picture');

Widget scene({
  bool night = true,
  bool animate = true,
  bool reduced = false,
  bool tickers = true,
  double focusX = .5,
}) =>
    CartTheme(
      palette: night ? CartPalette.night : CartPalette.day,
      child: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: TickerMode(
          enabled: tickers,
          child: RepaintBoundary(
            key: _picture,
            child: SynthwaveScene(
                frame: SceneFrame(focusX: focusX), animate: animate),
          ),
        ),
      ),
    );

void main() {
  for (final night in [false, true]) {
    for (final centered in [false, true]) {
      final name =
          'synthwave_${night ? 'night' : 'day'}_${centered ? 'center' : 'left'}';
      testWidgets(name, (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 720);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(scene(
          night: night,
          animate: false,
          focusX: centered ? .5 : 272 / 1280,
        ));
        await expectLater(
            find.byKey(_picture), matchesGoldenFile('goldens/$name.png'));
      });
    }
  }

  for (final night in [false, true]) {
    testWidgets('stage readout contrast, night=$night', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.reset);
      final ink =
          night ? SynthwaveScene.nightColors.ink : SynthwaveScene.dayColors.ink;
      expect(ink, night ? const Color(0xfff8f0ff) : const Color(0xff1a0b2e));
      final text = ink.computeLuminance();
      final linear = List.generate(256, (v) {
        final c = v / 255;
        return c <= .04045
            ? c / 12.92
            : math.pow((c + .055) / 1.055, 2.4).toDouble();
      });
      for (final center in [272, 640]) {
        await tester.pumpWidget(scene(night: night, focusX: center / 1280));
        for (final advance in [
          Duration.zero,
          const Duration(milliseconds: 5040)
        ]) {
          await tester.pump(advance);
          final boundary =
              tester.renderObject<RenderRepaintBoundary>(find.byKey(_picture));
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            try {
              final rgba =
                  (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
              var worst = double.infinity;
              var worstX = 0, worstY = 0;
              for (var y = 108; y <= 648; y++) {
                for (var x = center - 220; x <= center + 220; x++) {
                  final i = 4 * (y * image.width + x);
                  final l = .2126 * linear[rgba.getUint8(i)] +
                      .7152 * linear[rgba.getUint8(i + 1)] +
                      .0722 * linear[rgba.getUint8(i + 2)];
                  final contrast =
                      (math.max(l, text) + .05) / (math.min(l, text) + .05);
                  if (contrast < worst) {
                    worst = contrast;
                    worstX = x;
                    worstY = y;
                  }
                }
              }
              expect(worst, greaterThanOrEqualTo(4.5),
                  reason: 'weakest pixel at ($worstX, $worstY)');
            } finally {
              image.dispose();
            }
          });
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('only the grid ticks, and only while motion is enabled',
      (tester) async {
    await tester.pumpWidget(scene());
    final bars = tester
        .widget<CustomPaint>(find.descendant(
            of: find.byType(SynthwaveScene),
            matching: find.byType(CustomPaint)))
        .painter!;
    final landscape =
        tester.widget<CachedPaint>(find.byType(CachedPaint)).painter;
    var ticks = 0;
    void count() => ticks++;
    bars.addListener(count);
    await tester.pump(const Duration(seconds: 1));
    expect(ticks, inInclusiveRange(1, 15));
    expect(tester.widget<CachedPaint>(find.byType(CachedPaint)).painter,
        same(landscape));

    Future<void> expectStill() async {
      final before = ticks;
      await tester.pump(const Duration(seconds: 1));
      expect(ticks, before);
      expect(tester.binding.hasScheduledFrame, isFalse);
    }

    await tester.pumpWidget(scene(reduced: true));
    await expectStill();
    await tester.pumpWidget(scene(tickers: false));
    await expectStill();
    await tester.pumpWidget(scene(animate: false));
    await expectStill();
    await tester.pumpWidget(scene());
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await expectStill();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final before = ticks;
    await tester.pump(const Duration(milliseconds: 160));
    expect(ticks, greaterThan(before));
    bars.removeListener(count);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });
}
