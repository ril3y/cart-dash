import 'dart:io';

import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/miniapps/loader.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Real file IO never completes inside testWidgets' fake-async zone, so the
/// scan runs under [WidgetTester.runAsync].
Future<AppRegistry> _registryWithSample(WidgetTester tester) async {
  final r = (await tester.runAsync(
      () => const MiniAppLoader().scan([Directory('sample_miniapps')])))!;
  expect(r.loaded, hasLength(1),
      reason: 'sample_miniapps/pack_peek must be compiled (ui.rfw present)');
  return AppRegistry.memory([...builtInApps(), ...r.entries]);
}

void main() {
  testWidgets('renders the sample mini-app .rfw with live pack values',
      (tester) async {
    final registry = await _registryWithSample(tester);
    final c = controllerFor(FakeBackend(values: parked()),
        registry: registry, app: 'mini.pack_peek');
    await pumpDash(tester, c);

    // Header + stats fed from the permitted pack.* keys (parked() values).
    expect(find.text('Pack Peek'), findsWidgets);
    expect(find.text('PACK VOLTAGE'), findsOneWidget);
    // pack.voltage, formatted. The status bar shows the same figure under its
    // own key, so count only the mini-app's (unkeyed) one.
    expect(find.text('50.4 V').evaluate().where((e) => e.widget.key == null),
        hasLength(1));
    expect(find.text('Open Battery app'), findsOneWidget);

    // Catalog widgets resolve to OUR styled host widgets, not same-named
    // core.widgets ones: the mini-app's own "Pack Peek" Label uses the cart
    // title style (28 px), like the pane header.
    for (final e in find.text('Pack Peek').evaluate()) {
      expect((e.widget as Text).style?.fontSize, 28);
    }
    c.dispose();
  });

  testWidgets('a host-safe navigate event opens the target app',
      (tester) async {
    final registry = await _registryWithSample(tester);
    final c = controllerFor(FakeBackend(values: parked()),
        registry: registry, app: 'mini.pack_peek');
    await pumpDash(tester, c);

    await tester.tap(find.text('Open Battery app'));
    await tester.pump();
    expect(c.currentApp, 'builtin.battery');
    c.dispose();
  });

  testWidgets('the mini-app shows in the Apps grid alongside built-ins',
      (tester) async {
    final registry = await _registryWithSample(tester);
    final c = controllerFor(FakeBackend(values: parked()),
        registry: registry, app: 'builtin.apps');
    await pumpDash(tester, c);
    expect(find.byKey(const Key('apps.open.mini.pack_peek')), findsOneWidget);
    c.dispose();
  });

  testWidgets('the mini-app is user-toggleable (not locked)', (tester) async {
    final registry = await _registryWithSample(tester);
    final c = controllerFor(FakeBackend(values: parked()),
        registry: registry, app: 'builtin.apps');
    await pumpDash(tester, c);
    // Enter edit mode; the mini-app has an enable switch (built-ins that are
    // locked show "always on" instead).
    await tester.tap(find.byKey(const Key('apps.edit')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // The edit list is lazy and the mini-app sorts after the built-ins.
    final toggle = find.byKey(const Key('apps.mini.pack_peek.enabled'));
    await tester.scrollUntilVisible(toggle, 200,
        scrollable: find.byType(Scrollable).last);
    expect(toggle, findsOneWidget);
    expect(registry.isEnabled('mini.pack_peek'), isTrue);
    registry.setEnabled('mini.pack_peek', false);
    expect(registry.isEnabled('mini.pack_peek'), isFalse);
    c.dispose();
  });
}
