import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  testWidgets(
      'Data sources distinguishes absent hardware from unsupported hardware',
      (tester) async {
    DashDevice device(
            DashDeviceRole role, String kind, DashDeviceState state) =>
        (
          role: role,
          kind: kind,
          label: kind,
          packId: null,
          supported: false,
          state: state
        );
    final dash = await pumpDash(
        tester,
        controllerFor(
            FakeBackend(
              values: parked(),
              devices: [
                device(DashDeviceRole.charger, 'external',
                    DashDeviceState.unsupported),
                device(
                    DashDeviceRole.controller, 'none', DashDeviceState.absent),
                device(DashDeviceRole.relay, 'none', DashDeviceState.absent),
              ],
            ),
            app: 'builtin.settings',
            page: 'sources'));

    expect(find.text('Not on this cart'), findsNWidgets(2));
    expect(find.text('Not in this build'), findsOneWidget);
    for (final key in ['settings.excar', 'settings.charger']) {
      expect(
          tester
              .widget<SegmentedButton<SourceMode>>(find.byKey(Key(key)))
              .onSelectionChanged,
          isNull);
    }
    expect(
        tester
            .widget<SegmentedButton<RelayMode>>(
                find.byKey(const Key('settings.relay')))
            .onSelectionChanged,
        isNull);
    expect(
        tester
            .widget<SegmentedButton<SimScenario>>(
                find.byKey(const Key('settings.scenario')))
            .onSelectionChanged,
        isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
    dash.dispose();
  });
}
