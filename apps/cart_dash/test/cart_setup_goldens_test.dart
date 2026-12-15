// Full Settings screens at the K706 resolution, with synthetic devices and
// a fixed cart clock. The chooser enumerates a fake USB host without opening it.

import 'package:cart_dash/src/setup/cart_setup_page.dart';
import 'package:cart_dash/src/setup/controller_cable_picker.dart';
import 'package:cart_usb/cart_usb.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'setup_page_fixture.dart';

void _mockUsb() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const host = MethodChannel('cartdash/usb');
  const events = MethodChannel('cartdash/usb/events');
  messenger.setMockMethodCallHandler(events, (_) async => null);
  messenger.setMockMethodCallHandler(host, (call) async {
    if (call.method != 'devices') {
      throw StateError('Unexpected cable picker USB call: ${call.method}');
    }
    return [
      {'id': 1, 'vid': 0x0403, 'pid': 0x6001, 'product': 'Controller cable'},
      {'id': 2, 'vid': 0x303a, 'pid': 0x1001, 'product': 'Relay box'},
      {'id': 3, 'vid': 0x10c4, 'pid': 0xea60, 'product': 'Bench adapter'},
    ];
  });
  addTearDown(() async {
    await CartUsb.instance.dispose();
    messenger.setMockMethodCallHandler(host, null);
    messenger.setMockMethodCallHandler(events, null);
  });
}

Future<void> _tap(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 200,
        scrollable: find.byType(Scrollable).last);
  }
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Checks the full rectangle as well as the hit target: a clipped button
/// can still be hittable at its center and appear in the widget tree.
Rect _visibleControl(WidgetTester tester, Finder target, String label) {
  expect(target, findsOneWidget, reason: label);
  final rect = tester.getRect(target);
  var viewport = tester.getRect(find.byType(CartSetupPage));
  for (final ancestor in find
      .ancestor(of: target, matching: find.byType(Scrollable))
      .evaluate()) {
    final box = ancestor.renderObject! as RenderBox;
    viewport = viewport.intersect(box.localToGlobal(Offset.zero) & box.size);
  }
  expect(rect.intersect(viewport), rect,
      reason: '$label is clipped by $viewport');
  expect(target.hitTestable(), findsOneWidget, reason: '$label is obscured');
  return rect;
}

void _checkSummary(WidgetTester tester) {
  final controls = <String, Rect>{};
  for (final role in [
    'pack',
    'charger',
    'controller',
    'monitor',
    'relay',
    'acc'
  ]) {
    final target = find.byKey(Key('setup.tile.$role'));
    final rect = _visibleControl(tester, target, role);
    expect(rect.height, greaterThanOrEqualTo(96), reason: '$role tile height');
    controls[role] = rect;
  }
  for (final action in ['export', 'import']) {
    controls[action] =
        _visibleControl(tester, find.byKey(Key('setup.$action')), action);
  }
  for (final (i, a) in controls.entries.indexed) {
    for (final b in controls.entries.skip(i + 1)) {
      expect(a.value.overlaps(b.value), isFalse,
          reason: '${a.key} overlaps ${b.key}');
    }
  }
}

void main() {
  for (final night in [false, true]) {
    final mode = night ? 'night' : 'day';
    for (final (view, steps) in [
      ('summary', <String>[]),
      ('pack', ['setup.tile.pack']),
      ('charger', ['setup.tile.charger']),
      ('cable', ['setup.tile.controller', 'setup.cable']),
      ('replace', ['setup.tile.pack', 'setup.replace']),
    ]) {
      testWidgets('cart setup $view ($mode)', (tester) async {
        if (view == 'cable') _mockUsb();
        final dash = setupPageController(night: night);
        try {
          await pumpDash(tester, dash);
          expect(find.byKey(const Key('setup.tile.pack')), findsOneWidget);
          for (final key in steps) {
            await _tap(tester, key);
          }
          if (view == 'summary') _checkSummary(tester);
          if (view == 'pack') {
            final save = _visibleControl(
                tester, find.byKey(const Key('setup.apply')), 'Save');
            final replace = _visibleControl(
                tester, find.byKey(const Key('setup.replace')), 'Replace');
            expect(replace.height, greaterThanOrEqualTo(72));
            expect(replace.top - save.bottom, greaterThanOrEqualTo(8),
                reason: 'Separate Replace from Save');
          }
          if (view == 'cable') {
            expect(find.byType(ControllerCablePicker), findsOneWidget);
            expect(find.text('Controller cable', findRichText: true),
                findsWidgets);
            expect(find.text('Bench adapter'), findsOneWidget);
          }
          await expectLater(find.byType(MaterialApp),
              matchesGoldenFile('goldens/cart_setup_${view}_$mode.png'));
        } finally {
          await tester.pumpWidget(const SizedBox());
          dash.dispose();
          await tester.pump();
        }
      });
    }
  }
}
