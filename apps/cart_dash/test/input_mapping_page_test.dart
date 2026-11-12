// Input mapping wizard UI: opened from the Changes tab, a baseline, one
// step that flips a digital input, and the export.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/controller_app.dart';
import 'package:cart_dash/src/apps/input_mapping_page.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/controller/input_mapping.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const _live = SourceConfig(excar: SourceMode.bridge, charger: SourceMode.live);

int _n = 0;
ControllerReadout _readout({int brake = 0, int ai = 50}) {
  _n++;
  return ControllerReadout(
      readAt: kNow.add(Duration(milliseconds: 300 * _n)),
      table: 'TFW-P0301',
      values: [
        ControllerValue(
            name: 'BrakeDI',
            label: 'Brake DI',
            group: 'Monitor',
            text: brake == 1 ? 'On' : 'Off',
            raw: brake),
        ControllerValue(
            name: 'BrakeAI1',
            label: 'Brake AI1',
            group: kRawSignalGroup,
            text: '${ai + _n % 3}',
            value: ai + _n % 3,
            raw: ai + _n % 3),
      ]);
}

/// Mounts [child] at the head unit's Controller pane width (~512 px).
Future<void> _mount(WidgetTester tester, DashController c, Widget child,
    {double width = 512}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(DashScope(
    controller: c,
    child: BusScope(
      model: c.bus,
      child: CartTheme(
        palette: CartPalette.day,
        child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
                body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(width: width, child: child)))),
      ),
    ),
  ));
}

/// Advances fake time in poll-sized slices, giving each poll a fresh
/// readout from [next].
Future<void> _run(WidgetTester tester, FakeBackend b, Duration total,
    ControllerReadout Function() next) async {
  const slice = Duration(milliseconds: 250);
  for (var t = Duration.zero; t < total; t += slice) {
    b.liveReadout = next();
    await tester.pump(slice);
  }
}

void main() {
  setUp(() => _n = 0);

  testWidgets('Changes: Input mapping opens the wizard, back closes it',
      (tester) async {
    final b = FakeBackend(config: _live, values: parked())
      ..liveReadout = _readout();
    final c = controllerFor(b, app: 'builtin.controller');
    await _mount(
        tester, c, const ControllerPane(initialTab: ControllerTab.changes));
    await tester.pump();
    await tester.tap(find.byKey(const Key('controller.changes.mapping')));
    await tester.pump();
    expect(find.byKey(const Key('mapping.start')), findsOneWidget);
    expect(find.text('Baseline: leave the cart alone'), findsOneWidget);
    await tester.tap(find.byKey(const Key('mapping.close')));
    await tester.pump();
    expect(find.byKey(const Key('controller.changes.mapping')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('baseline, a brake step that flips BrakeDI, and the export',
      (tester) async {
    final b = FakeBackend(config: _live, values: parked())
      ..liveReadout = _readout();
    final c = controllerFor(b, app: 'builtin.controller');
    final written = <String, String>{};
    String? clip;
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clip = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    await _mount(
      tester,
      c,
      InputMappingPage(
        onClose: () {},
        steps: const [
          MappingStep(
              id: 'brake_on',
              title: 'Brake pedal held',
              instruction: 'Hold the brake.'),
        ],
        writer: (name, text) async {
          written[name] = text;
          return '/sdcard/Android/data/x/files/$name';
        },
      ),
    );
    await tester.pump();

    // Baseline: 10 s at rest.
    await tester.tap(find.byKey(const Key('mapping.start')));
    await tester.pump();
    expect(find.byKey(const Key('mapping.countdown')), findsOneWidget);
    await _run(tester, b, const Duration(seconds: 11), _readout);
    expect(find.byKey(const Key('mapping.countdown')), findsNothing);
    // BrakeAI1 jittered 50–52 at rest: listed as noise.
    expect(find.byKey(const Key('mapping.noise.BrakeAI1')), findsOneWidget);
    expect(find.byKey(const Key('mapping.noise.BrakeDI')), findsNothing);

    // Step 1: the brake flips BrakeDI; the AI stays in its band.
    await tester.tap(find.byKey(const Key('mapping.next')));
    await tester.pump();
    expect(find.text('Brake pedal held'), findsWidgets);
    await tester.tap(find.byKey(const Key('mapping.start')));
    await tester.pump();
    await _run(tester, b, const Duration(seconds: 9), () => _readout(brake: 1));
    expect(find.byKey(const Key('mapping.finding.BrakeDI')), findsOneWidget);
    expect(find.byKey(const Key('mapping.finding.BrakeAI1')), findsNothing);

    // Report + export.
    await tester.tap(find.byKey(const Key('mapping.next')));
    await tester.pump();
    expect(find.byKey(const Key('mapping.report.brake_on.BrakeDI')),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('mapping.export')));
    await tester.pump();
    await tester.pump();
    expect(written, hasLength(1));
    expect(written.values.single, contains('BrakeDI: Off → On'));
    expect(clip, written.values.single);
    expect(find.byKey(const Key('mapping.savedTo')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
    await tester.pump(const Duration(seconds: 3));
  });
}
