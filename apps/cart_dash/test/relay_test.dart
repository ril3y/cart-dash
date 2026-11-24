// The relay box in the app (docs/specs/relay-box-and-mesh-integration.md
// §4.2, §8): Lighting's accessory grid and every tile state, the Home
// widget, the claim-once ports and where they are handed, Settings ›
// Relay box, the Data sources row, the status-bar glyph, notices and the
// relay store.
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/lighting_app.dart' show LightingPane;
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/control/control_tiles.dart';
import 'package:cart_dash/src/control/notice_center.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/lighting/sensing.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/relay/relay_store.dart';
import 'package:cart_dash/src/relay/relay_ui.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// A ready sim box, parked, all off, unless [values] says otherwise.
FakeBackend relayBackend(
    {Map<String, Object?> values = const {}, RelayStatus? status}) {
  final b = FakeBackend(
      config: const SourceConfig(relay: RelayMode.sim),
      values: {...parked(), ...relayReady(), ...values});
  b.admin.setStatus(status ?? readyRelay());
  return b;
}

Finder tile(String id) => find.byKey(Key('lighting.tile.$id'));

/// Opens [role]'s editor in Settings › Relay box.
Future<void> openChannel(WidgetTester tester, String role) async {
  await reveal(tester, 'relay.channel.$role');
  await tester.tap(find.descendant(
      of: find.byKey(Key('relay.channel.$role')),
      matching: find.text(role.replaceFirst('RELAY_', 'CH '))));
  await tester.pump();
}

/// Scrolls Settings › Relay box until [key] is built, then to the middle
/// of the list.
Future<void> reveal(WidgetTester tester, String key, {bool up = false}) async {
  final f = find.byKey(Key(key));
  await tester.scrollUntilVisible(f, up ? -200 : 200,
      scrollable: find
          .descendant(
              of: find.byKey(const Key('relay.list')),
              matching: find.byType(Scrollable))
          .first);
  await tester.runAsync(
      () => Scrollable.ensureVisible(tester.element(f), alignment: 0.5));
  await tester.pump();
}

String status(WidgetTester t, String id) =>
    t.widget<Text>(find.byKey(Key('lighting.status.$id'))).data!;

void main() {
  group('Lighting with a relay box', () {
    testWidgets('a 2 x 3 grid, headlights first; a tap writes and reads back',
        (tester) async {
      final b = relayBackend();
      final c = await pumpDash(tester,
          controllerFor(b, app: kLightingAppId, theme: ThemeChoice.day));
      final ids = kSix.accessories.map((a) => a.id).toList();
      for (final id in ids) {
        expect(tile(id), findsOneWidget, reason: id);
      }
      final first = tester.getTopLeft(tile('light.low_beam'));
      for (final id in ids) {
        final o = tester.getTopLeft(tile(id));
        expect(o.dy >= first.dy && o.dx >= first.dx, isTrue,
            reason: 'headlights first, then $id');
      }
      expect(tester.getSize(tile('light.low_beam')).height,
          greaterThanOrEqualTo(120));
      expect(b.accessories.watchers, 1, reason: 'Lighting polls fast');
      expect(status(tester, 'light.high_beam'), 'Off');
      await tester.tap(tile('light.high_beam'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(b.accessories.calls, ['set light.high_beam true']);
      expect(status(tester, 'light.high_beam'), 'On');
      expect(b.bus.latest(Keys.accessory('light.high_beam'))?.asBool, isTrue);
      c.dispose();
    });

    testWidgets("Pending, then Didn't switch; never retried by itself",
        (tester) async {
      final b = relayBackend();
      b.accessories.pending = Completer<void>();
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      await tester.tap(tile('light.rope'));
      await tester.pump();
      expect(
          find.byKey(const Key('lighting.pending.light.rope')), findsOneWidget);
      expect(status(tester, 'light.rope'), 'Switching…');
      b.accessories.outcome = AccessoryOutcome.notConfirmed;
      b.accessories.pending!.complete();
      await tester.pump();
      expect(status(tester, 'light.rope'), "Didn't switch, tap to retry");
      await tester.pump(const Duration(seconds: 5));
      expect(b.accessories.calls, ['set light.rope true']);
      c.dispose();
    });

    testWidgets('the horn sounds while held (press, release)', (tester) async {
      final b = relayBackend();
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(status(tester, 'horn'), 'Hold to sound');
      final g = await tester.startGesture(tester.getCenter(tile('horn')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(b.accessories.calls, ['press horn']);
      await g.up();
      await tester.pump();
      expect(b.accessories.calls, ['press horn', 'release horn']);
      c.dispose();
    });

    testWidgets('headlights off while moving needs a hold; a tap only says so',
        (tester) async {
      final b = relayBackend(values: relayReady(on: {'light.low_beam': true}));
      b.accessories.moving = true;
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      await tester.tap(tile('light.low_beam'));
      await tester.pump();
      expect(b.accessories.calls, isEmpty);
      expect(
          status(tester, 'light.low_beam'), 'Hold to turn off while driving');
      final g =
          await tester.startGesture(tester.getCenter(tile('light.low_beam')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await g.up();
      await tester.pump();
      expect(b.accessories.calls, ['hold light.low_beam false']);
      expect(b.bus.latest(Keys.accessory('light.low_beam'))?.asBool, isFalse);
      // All lights off works moving too, as a hold.
      expect(
          tester
              .widget<Text>(find.byKey(const Key('lighting.allOff.label')))
              .data,
          'Hold: all lights off');
      c.dispose();
    });

    testWidgets(
        'All lights off: a tap parked, lights only, then each light '
        'is free again', (tester) async {
      final b = relayBackend(
          values: relayReady(on: {
        'light.low_beam': true,
        'light.rope': true,
      }));
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(
          tester
              .widget<Text>(find.byKey(const Key('lighting.allOff.label')))
              .data,
          'All lights off');
      await tester.tap(find.byKey(const Key('lighting.allOff')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(b.accessories.calls, ['allOff']);
      expect(b.bus.latest(Keys.accessory('light.rope'))?.asBool, isFalse);
      expect(
          tester.widget<Text>(find.byKey(const Key('lighting.headline'))).data,
          'Lights off');
      await tester.tap(tile('light.rope'));
      await tester.pump();
      expect(b.accessories.calls.last, 'set light.rope true',
          reason: 'nothing stays locked');
      c.dispose();
    });

    testWidgets('All lights off while moving: a hold; the dash switch hint',
        (tester) async {
      final b = relayBackend(values: {
        Keys.bodyLights: true,
        ...relayReady(on: {'light.low_beam': true})
      });
      b.accessories
        ..moving = true
        ..illStillOn = true;
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      await tester.tap(find.byKey(const Key('lighting.allOff')));
      await tester.pump();
      expect(b.accessories.calls, isEmpty, reason: 'a tap is not a hold');
      final g = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('lighting.allOff'))));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await g.up();
      await tester.pump();
      await tester.pump();
      expect(b.accessories.calls, ['hold lights.all_off false']);
      expect(
          tester.widget<Text>(find.byKey(const Key('lighting.headline'))).data,
          kDashSwitchHint);
      expect(c.notices.notices.first.title, kDashSwitchHint);
      c.dispose();
    });

    testWidgets('All lights off in the Control Center', (tester) async {
      final b = relayBackend(values: relayReady(on: {'light.running': true}));
      final c = await pumpDash(tester, controllerFor(b));
      final tiles = controlTiles(dash: c, bus: c.bus);
      final t = tiles.firstWhere((t) => t.id == 'lightsoff');
      expect(
          (t.label, t.state, t.whileMoving), ('All lights off', 'Tap', true));
      t.onTap!();
      await tester.pump();
      expect(b.accessories.calls, ['allOff']);
      expect(c.lightsOff.lastMessage, 'Lights off');
      b.accessories.moving = true;
      final m = controlTiles(dash: c, bus: c.bus)
          .firstWhere((t) => t.id == 'lightsoff');
      expect((m.onTap, m.state), (null, 'Lights off'));
      m.onHoldStart!();
      await tester.pump(const Duration(seconds: 1));
      m.onHoldEnd!(cancelled: false);
      await tester.pump();
      expect(b.accessories.calls.last, 'hold lights.all_off false');
      c.dispose();
    });

    testWidgets('no relay box: no Control Center tile', (tester) async {
      final c =
          await pumpDash(tester, controllerFor(FakeBackend(values: parked())));
      expect(controlTiles(dash: c, bus: c.bus).map((t) => t.id),
          isNot(contains('lightsoff')));
      c.dispose();
    });

    testWidgets('offline: every tile stale (hatched, with age), header says so',
        (tester) async {
      final b = relayBackend(values: {Keys.relayLink: 'offline'});
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(
          tester.widget<Text>(find.byKey(const Key('lighting.headline'))).data,
          'Relay box not connected');
      for (final a in kSix.accessories) {
        expect(find.byKey(Key('lighting.stale.${a.id}')), findsOneWidget);
      }
      expect(
          status(tester, 'light.high_beam'), startsWith('Offline\nwas off '));
      await tester.tap(tile('light.high_beam'));
      await tester.pump();
      expect(b.accessories.calls, isEmpty);
      c.dispose();
    });

    testWidgets(
        'READY but no fresh readback: says the box is not answering; '
        'one light is a full-width row', (tester) async {
      final b = relayBackend();
      b.accessories.map = AccessoryMap([
        AccessoryCatalog.config('light.running', const RelayChannel('RELAY_6'))
      ]);
      b.put({Keys.accessory('light.running'): true},
          stale: {Keys.accessory('light.running')});
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      await tester.pump();
      expect(status(tester, 'light.running'),
          startsWith('No answer from the relay box · was on '));
      final pane = tester.getSize(find.byType(LightingPane));
      expect(tester.getSize(tile('light.running')).width,
          greaterThan(pane.width * .9),
          reason: 'the name and the reason read in full');
      await tester.tap(tile('light.running'));
      await tester.pump();
      expect(b.accessories.calls, isEmpty);
      c.dispose();
    });

    testWidgets('unavailable, chips, Restore', (tester) async {
      final b = relayBackend(values: {
        Keys.bodyLights: true, // the ILL wire, live
        ...relayReady(on: {'light.low_beam': true}),
      });
      b.accessories
        ..unavailable['light.overhead'] = 'RELAY_6 is not on this box'
        ..chips['light.running'] = 'Changed remotely'
        ..restorableIds = ['light.high_beam'];
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(status(tester, 'light.overhead'), 'RELAY_6 is not on this box');
      expect(
          find.byKey(const Key('lighting.chip.light.running')), findsOneWidget);
      expect(find.text('Changed remotely'), findsOneWidget);
      await tester.tap(find.byKey(const Key('lighting.restore')));
      await tester.pump();
      expect(b.accessories.calls, ['restore']);
      expect(b.bus.latest(Keys.accessory('light.high_beam'))?.asBool, isTrue);
      c.dispose();
    });

    testWidgets('relay off: the ILL-only Lighting stays', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(find.byKey(const Key('lighting.tile')), findsOneWidget);
      expect(tile('light.low_beam'), findsNothing);
      c.dispose();
    });
  });

  testWidgets(
      'the shipped map: no Low beams tile; sensed headlights are the '
      'telltale only', (tester) async {
    final b =
        FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
      ...parked(lights: true),
      Keys.relayLink: 'ready',
      Keys.accessory('light.running'): true,
      Keys.accessory('light.rope'): false,
    });
    b.accessories.map = AccessoryMap.defaults;
    b.admin.setStatus(readyRelay());
    final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
    expect(tile('light.low_beam'), findsNothing);
    expect(find.text('Low beams'), findsNothing);
    expect(find.text('Not sensed yet'), findsNothing);
    expect(find.text('From the dash switch'), findsNothing);
    expect(
        tester
            .widget<HeadlampIcon>(find.byKey(const Key('status.headlights')))
            .color,
        kLampGreen);
    b.put({Keys.bodyLights: false});
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('status.headlights')), findsNothing);
    // Not sensed: body.lights unknown, no telltale.
    b.put({Keys.bodyLights: null});
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('status.headlights')), findsNothing);
    c.dispose();
  });

  group('ports', () {
    testWidgets(
        'claimed once; accessory port only in Lighting (and its widget), '
        'admin only in Settings', (tester) async {
      final b = relayBackend();
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(b.claimAccessoryCommands, throwsStateError);
      expect(b.claimMeshMessages, throwsStateError);
      expect(b.claimBoxAdmin, throwsStateError);
      // An element deep inside the open pane (below the host's scopes).
      Element inside() {
        late Element leaf;
        void dive(Element e) {
          leaf = e;
          e.visitChildElements(dive);
        }

        dive(tester.element(find.byType(AppHost)));
        return leaf;
      }

      expect(AccessoryCommandScope.of(inside()), same(b.accessories));
      for (final k in ['status.clock', 'rail.builtin.home']) {
        final e = tester.element(find.byKey(Key(k)));
        expect(AccessoryCommandScope.of(e), isNull, reason: k);
        expect(BoxAdminScope.of(e), isNull, reason: k);
        expect(MeshMessageScope.of(e), isNull, reason: k);
      }
      for (final id in c.registry.enabled.map((a) => a.id)) {
        c.open(id);
        await tester.pump();
        final e = inside();
        expect(AccessoryCommandScope.of(e) != null, id == kLightingAppId,
            reason: id);
        expect(BoxAdminScope.of(e) != null, id == kSettingsAppId, reason: id);
        expect(MeshMessageScope.of(e) != null, id == kMessagesAppId,
            reason: id);
      }
      c.dispose();
    });

    testWidgets("a source switch claims the new backend's ports",
        (tester) async {
      final first = relayBackend();
      final second = relayBackend();
      final dash = DashController(
          backend: first,
          settings: DashSettings.memory(),
          registry: AppRegistry.memory(builtInApps()),
          profile: loadProfile(),
          clock: () => kNow,
          backendFactory: (_) => second);
      await tester.runAsync(
          () => dash.applySources(const SourceConfig(relay: RelayMode.sim)));
      expect(second.claimAccessoryCommands, throwsStateError);
      expect(second.claimBoxAdmin, throwsStateError);
      dash.dispose();
    });

    test('the Home widget port marks every command as the widget', () async {
      final b = relayBackend();
      final port = HomeWidgetAccessoryPort(b.accessories);
      expect((await port.press('horn')).outcome, AccessoryOutcome.refused);
      await port.set('light.high_beam', on: true);
      expect(b.accessories.calls,
          ['press horn', 'set light.high_beam true widget']);
      expect(() => port.beginHold('horn', on: true), throwsStateError);
      expect(port.restorable, isEmpty);
    });
  });

  group('Lighting Home widget: every size (owner, 2026-10-30)', () {
    // Six comfort toggles marked for Home (one momentary), and the horn,
    // guarded (never on the widget even when marked).
    final map = AccessoryMap([
      for (final (id, role) in const [
        ('light.running', 'RELAY_1'),
        ('light.rope', 'RELAY_2'),
        ('light.overhead', 'RELAY_3'),
        ('light.underglow', 'RELAY_4'),
        ('aux.fan', 'RELAY_5'),
        ('horn', 'RELAY_6'),
      ])
        AccessoryCatalog.config(id, RelayChannel(role)).copyWith(
            activeLow: false,
            showOnHome: true,
            // The fan as a momentary comfort item: on the widget too.
            kind: id == 'aux.fan' ? AccessoryKind.momentary : null),
      AccessoryCatalog.config('aux.1', const MeshRemoteNode('N1', 'RELAY_1'))
          .copyWith(showOnHome: true),
    ]);

    /// The span's size on Home: 250 x 180 cells, 12 apart.
    Size sizeOf(GridSpan s) => Size(
        s.cols * 250.0 + (s.cols - 1) * 12, s.rows * 180.0 + (s.rows - 1) * 12);

    Future<(List<String>, String?)> shownAt(
        WidgetTester tester, GridSpan span, AccessoryMap m) async {
      final spec = builtInApps()
          .expand((a) => a.widgets)
          .firstWhere((w) => w.id == 'builtin.lighting.toggles');
      expect(spec.spans, contains(span));
      final size = sizeOf(span);
      final host = AppEntry(
        id: 'test.host',
        label: 'Host',
        icon: Icons.crop_square,
        pane: (context) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
              width: size.width,
              height: size.height,
              child: CartTile(child: spec.builder(context, span))),
        ),
      );
      final b = relayBackend();
      b.accessories.map = m;
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: 'test.host',
              registry: AppRegistry.memory([...builtInApps(), host])));
      final shown = [
        for (final a in m.accessories)
          if (find.byKey(Key('widget.lighting.${a.id}')).evaluate().isNotEmpty)
            a.id
      ];
      final more = find.byKey(const Key('widget.lighting.more'));
      final moreText = more.evaluate().isEmpty
          ? null
          : tester
              .widget<Text>(
                  find.descendant(of: more, matching: find.byType(Text)))
              .data;
      c.dispose();
      return (shown, moreText);
    }

    for (final (span, n, more) in const [
      (GridSpan.small, 2, '+4 more'),
      (GridSpan.wide, 3, '+3 more'),
      (GridSpan.tall, 4, '+2 more'),
      (GridSpan.large, 6, null),
      (GridSpan(1, 3), 6, null),
      (GridSpan.full, 6, null),
    ]) {
      testWidgets('${span.cols}x${span.rows}: $n shown, ${more ?? 'all fit'}',
          (tester) async {
        final (shown, moreText) = await shownAt(tester, span, map);
        expect(shown.length, n);
        expect(moreText, more);
        expect(shown, isNot(contains('horn')), reason: 'guarded: needs a hold');
        if (more == null) {
          expect(shown, contains('aux.fan'), reason: 'momentary comfort');
        }
      });
    }

    testWidgets('one cell with two toggles shows both, no "+N more"',
        (tester) async {
      final two = AccessoryMap([
        for (final a in map.accessories)
          if (a.id == 'light.running' || a.id == 'light.rope') a
      ]);
      final (shown, more) = await shownAt(tester, GridSpan.small, two);
      expect(shown, ['light.running', 'light.rope']);
      expect(more, isNull);
    });

    testWidgets('"+N more" opens Lighting', (tester) async {
      final spec = builtInApps()
          .expand((a) => a.widgets)
          .firstWhere((w) => w.id == 'builtin.lighting.toggles');
      final size = sizeOf(GridSpan.small);
      final host = AppEntry(
        id: 'test.host',
        label: 'Host',
        icon: Icons.crop_square,
        pane: (context) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
              width: size.width,
              height: size.height,
              child: CartTile(child: spec.builder(context, GridSpan.small))),
        ),
      );
      final b = relayBackend();
      b.accessories.map = map;
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: 'test.host',
              registry: AppRegistry.memory([...builtInApps(), host])));
      await tester.tap(find.byKey(const Key('widget.lighting.more')));
      await tester.pump();
      expect(c.currentApp, kLightingAppId);
      c.dispose();
    });

    testWidgets('the Relay box toggle decides what the widget offers',
        (tester) async {
      final b = relayBackend();
      expect(b.accessories.map['light.low_beam']!.showOnHome, isFalse);
      final c = await pumpDash(
          tester, controllerFor(b, app: kSettingsAppId, page: kRelayBoxPage));
      await openChannel(tester, 'RELAY_1');
      await reveal(tester, 'relay.edit.home');
      await tester.tap(find.descendant(
          of: find.byKey(const Key('relay.edit.home')),
          matching: find.byType(Switch)));
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const Key('relay.changes'))).data,
          '1 change');
      await tester.tap(find.byKey(const Key('relay.save')));
      await tester.pump();
      expect(b.accessories.map['light.low_beam']!.showOnHome, isTrue);
      await tester.pump(const Duration(seconds: 5));
      c.dispose();
    });
  });

  testWidgets('Lighting Home widget: comfort toggles marked for Home, a dot',
      (tester) async {
    final spec = builtInApps()
        .expand((a) => a.widgets)
        .firstWhere((w) => w.id == 'builtin.lighting.toggles');
    final host = AppEntry(
      id: 'test.host',
      label: 'Host',
      icon: Icons.crop_square,
      pane: (context) => Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
            width: 512,
            height: 180,
            child: CartTile(child: spec.builder(context, GridSpan.wide))),
      ),
    );
    final b = relayBackend();
    final c = await pumpDash(
        tester,
        controllerFor(b,
            app: 'test.host',
            registry: AppRegistry.memory([...builtInApps(), host])));
    final shown = [
      for (final a in kSix.accessories)
        if (find.byKey(Key('widget.lighting.${a.id}')).evaluate().isNotEmpty)
          a.id
    ];
    expect(shown, ['light.running', 'light.rope', 'light.overhead']);
    expect(find.byKey(const Key('widget.lighting.dot')), findsOneWidget);
    await tester.tap(find.byKey(const Key('widget.lighting.light.running')));
    await tester.pump();
    expect(b.accessories.calls, ['set light.running true widget']);
    c.dispose();
  });

  group('Settings › Relay box', () {
    testWidgets('status card, click test, console', (tester) async {
      final b = relayBackend(status: readyRelay(ble: BlePosture.open));
      b.admin.log = [ConsoleLogLine(kNow, 'identity', outbound: true)];
      final c = await pumpDash(
          tester, controllerFor(b, app: kSettingsAppId, page: kRelayBoxPage));
      expect(
          tester.widget<Text>(find.byKey(const Key('relay.status.link'))).data,
          'Connected');
      expect(
          tester.widget<Text>(find.byKey(const Key('relay.status.bound'))).data,
          'CA27DA5B0C5E0001');
      expect(
          tester.widget<Text>(find.byKey(const Key('relay.status.ble'))).data,
          'Open without a PIN');
      await reveal(tester, 'relay.click.RELAY_2');
      await tester.tap(find.byKey(const Key('relay.click.RELAY_2')));
      await tester.pump();
      await tester.pump();
      expect(b.admin.calls, ['click RELAY_2']);
      expect(find.byKey(const Key('relay.note')), findsOneWidget);
      await reveal(tester, 'relay.showLog');
      await tester.tap(find.byKey(const Key('relay.showLog')));
      await tester.pump();
      expect(find.byKey(const Key('relay.console')), findsOneWidget);
      c.dispose();
    });

    testWidgets('a different box: "Use this box" is a tap', (tester) async {
      final b = relayBackend(
          values: {Keys.relayLink: 'wrong_box'},
          status: RelayStatus(
              mode: 'live',
              link: 'wrong_box',
              transport: 'usb',
              binding: readyRelay().binding,
              boxNodeId: 'AC276EBC33D40001',
              boxFingerprint: '12345678'));
      final c = await pumpDash(
          tester, controllerFor(b, app: kSettingsAppId, page: kRelayBoxPage));
      expect(tester.widget<Text>(find.byKey(const Key('relay.other'))).data,
          'Different relay box');
      await tester.tap(find.byKey(const Key('relay.bind')));
      await tester.pump();
      expect(b.admin.calls, ['bind']);
      c.dispose();
    });

    testWidgets('connected: just the node; Forget is a tap and a confirm',
        (tester) async {
      final b = relayBackend(
          status: RelayStatus(
              mode: 'live',
              link: 'ready',
              transport: 'usb',
              binding: BoxBinding(
                  nodeId: '731DC481527571B5',
                  publicKey: '9F' * 32,
                  automatic: true),
              boxNodeId: '731DC481527571B5',
              boxFingerprint: '9F9F9F9F'));
      final c = await pumpDash(
          tester, controllerFor(b, app: kSettingsAppId, page: kRelayBoxPage));
      expect(
          tester.widget<Text>(find.byKey(const Key('relay.status.bound'))).data,
          '731DC481527571B5',
          reason: 'just Connected, the node a detail; no binding talk');
      expect(find.textContaining('automatic'), findsNothing);
      expect(find.byKey(const Key('relay.bind')), findsNothing);
      await tester.tap(find.byKey(const Key('relay.forget')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('relay.forget.cancel')));
      await tester.pumpAndSettle();
      expect(b.admin.calls, isEmpty);
      await tester.tap(find.byKey(const Key('relay.forget')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('relay.forget.confirm')));
      await tester.pumpAndSettle();
      expect(b.admin.calls, ['forget']);
      c.dispose();
    });

    testWidgets('the accessory editor edits the draft; Save saves it',
        (tester) async {
      final b = relayBackend();
      final c = await pumpDash(
          tester, controllerFor(b, app: kSettingsAppId, page: kRelayBoxPage));
      await openChannel(tester, 'RELAY_5');
      await tester.enterText(
          find.byKey(const Key('relay.edit.label')), 'Cooler');
      await tester.pump();
      expect(b.admin.calls, isEmpty, reason: 'only the draft changed');
      expect(find.byKey(const Key('relay.edited.RELAY_5')), findsOneWidget);
      expect(find.byKey(const Key('relay.edit.save')), findsNothing,
          reason: 'no Save per channel any more');
      await tester.tap(find.byKey(const Key('relay.save')));
      await tester.pump();
      expect(b.admin.calls, ['map']);
      expect(b.accessories.map['light.rope']!.label, 'Cooler');
      expect(b.accessories.map['light.rope']!.role, 'RELAY_5');
      await tester.pump(const Duration(seconds: 5));
      c.dispose();
    });

    testWidgets('Data sources has a Relay box row', (tester) async {
      final b = FakeBackend(values: parked());
      final c = await pumpDash(
          tester, controllerFor(b, app: kSettingsAppId, page: 'sources'));
      expect(find.byKey(const Key('settings.relay')), findsOneWidget);
      expect(find.text('Relay box'), findsOneWidget);
      c.dispose();
    });
  });

  group('light functions as signals', () {
    testWidgets(
        'telltales from the readback: running and low green, high blue; '
        'only bound, fresh and on; shown with Lighting open too',
        (tester) async {
      final b = relayBackend(
          values: relayReady(on: {
        'light.low_beam': true,
        'light.high_beam': true,
        'light.running': true,
      }));
      final c = await pumpDash(tester, controllerFor(b));
      for (final k in [
        'status.low_beam',
        'status.high_beam',
        'status.running'
      ]) {
        expect(find.byKey(Key(k)), findsOneWidget, reason: k);
      }
      expect(
          tester
              .widget<HighBeamIcon>(find.byKey(const Key('status.high_beam')))
              .color,
          isNull,
          reason: 'the default high-beam blue');
      // The ILL icon gives way to the low-beam relay.
      expect(find.byKey(const Key('status.headlights')), findsNothing);
      b.put({Keys.accessory('light.high_beam'): false});
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('status.high_beam')), findsNothing);
      b.put({Keys.accessory('light.running'): true},
          stale: {Keys.accessory('light.running')});
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('status.running')), findsNothing,
          reason: 'stale readback is not on');
      c.open(kLightingAppId);
      await tester.pump();
      expect(find.byKey(const Key('status.low_beam')), findsOneWidget,
          reason: 'shown on every screen, like the parking brake');
      c.dispose();
    });

    testWidgets('unbound functions show nothing; ILL headlights stay',
        (tester) async {
      final b = FakeBackend(values: {...parked(lights: true)});
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.headlights')), findsOneWidget);
      for (final k in [
        'status.low_beam',
        'status.high_beam',
        'status.running'
      ]) {
        expect(find.byKey(Key(k)), findsNothing, reason: k);
      }
      c.dispose();
    });

    testWidgets('the cart art draws each function from its key',
        (tester) async {
      final b = relayBackend(
          values: relayReady(on: {
        'light.high_beam': true,
        'light.running': true,
        'light.rope': true,
        'light.overhead': true,
      }));
      final c = await pumpDash(tester, controllerFor(b));
      final accents = tester
          .widget<CartAccentLights>(find.byKey(const Key('stage.accents')));
      expect((accents.running, accents.high, accents.overhead),
          (true, true, true));
      final ground =
          tester.widget<CartGroundGlow>(find.byKey(const Key('stage.ground')));
      expect((ground.rope, ground.underglow), (true, false));
      c.dispose();
    });

    testWidgets('No USB host: the Lighting header says so', (tester) async {
      final b = relayBackend(
          values: {Keys.relayLink: 'offline'},
          status: const RelayStatus(
              mode: 'live',
              link: 'offline',
              transport: 'usb',
              detail: "No USB host: the head unit's USB port lists no devices "
                  '(is it in device mode?)'));
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(
          tester.widget<Text>(find.byKey(const Key('lighting.headline'))).data,
          startsWith('No USB host'));
      expect(c.notices.notices.first.title, 'No USB host');
      c.dispose();
    });

    testWidgets(
        'head unit USB stuck: the Lighting header and a sticky notice say to '
        'restart the head unit', (tester) async {
      final b = relayBackend(
          values: {Keys.relayLink: 'offline'},
          status: const RelayStatus(
              mode: 'live',
              link: 'offline',
              transport: 'usb',
              usbResets: 2,
              detail: 'Head unit USB stuck: the relay box is connected but '
                  'nothing comes back, even after 2 USB resets. Restart the '
                  'head unit (the relays hold meanwhile); if that does not '
                  'help, turn the cart off and on'));
      final c = await pumpDash(tester, controllerFor(b, app: kLightingAppId));
      expect(
          tester.widget<Text>(find.byKey(const Key('lighting.headline'))).data,
          'Head unit USB stuck · Restart the head unit');
      final n = c.notices.notices
          .firstWhere((n) => n.title == RelayStatus.headUnitUsbStuck);
      expect(n.body, contains('Restart the head unit'));
      expect(n.sticky, isTrue);
      c.dispose();
    });
  });

  group('status-bar glyph', () {
    test('tones', () {
      final now = kNow;
      Signal link(String v, {Duration ago = Duration.zero}) => Signal(
          key: Keys.relayLink,
          value: v,
          quality: SignalQuality.live,
          timestamp: now.subtract(ago),
          source: 't');
      expect(
          relayGlyphTone(readyRelay(), link('ready'), now), RelayGlyphTone.ok);
      expect(relayGlyphTone(readyRelay(), link('yielded'), now),
          RelayGlyphTone.wait);
      expect(
          relayGlyphTone(readyRelay(),
              link('offline', ago: const Duration(seconds: 3)), now),
          RelayGlyphTone.wait);
      expect(
          relayGlyphTone(readyRelay(),
              link('offline', ago: const Duration(seconds: 11)), now),
          RelayGlyphTone.alarm);
      expect(relayGlyphTone(readyRelay(), link('wrong_box'), now),
          RelayGlyphTone.alarm);
      expect(
          relayGlyphTone(readyRelay(ble: BlePosture.open), link('ready'), now),
          RelayGlyphTone.alarm);
      // Only once a box is bound.
      expect(
          relayGlyphTone(
              const RelayStatus(mode: 'sim', link: 'unbound', transport: 'usb'),
              link('unbound'),
              now),
          isNull);
    });

    testWidgets('green when ready; tap opens Settings › Relay box',
        (tester) async {
      final b = relayBackend();
      final c = await pumpDash(tester, controllerFor(b));
      expect(find.byKey(const Key('status.relay.ok')), findsOneWidget);
      await tester.tap(find.byKey(const Key('status.relay.tap')));
      await tester.pump();
      expect(c.currentApp, kSettingsAppId);
      expect(c.settingsPage, kRelayBoxPage);
      c.dispose();
    });
  });

  testWidgets(
      'notices: offline after ready (sticky), back; BLE open; unknown '
      'controller', (tester) async {
    final b = relayBackend();
    final c = await pumpDash(tester, controllerFor(b));
    Iterable<String> titles() => c.notices.notices.map((n) => n.title);
    b.put({Keys.relayLink: 'offline'});
    await tester.pump(const Duration(milliseconds: 600));
    final off = c.notices.notices.first;
    expect(off.title, 'Relay box offline');
    expect(off.sticky, isTrue);
    b.put({Keys.relayLink: 'ready'});
    await tester.pump(const Duration(milliseconds: 600));
    expect(titles(), contains('Relay box back'));
    expect(titles(), isNot(contains('Relay box offline')));
    b.admin.setStatus(readyRelay(ble: BlePosture.open));
    await tester.pump();
    await tester.pump();
    expect(c.notices.notices.first.title, 'Relay box BLE is open');
    expect(c.notices.notices.first.severity, NoticeSeverity.safety);
    expect(find.byKey(const Key('status.relay.alarm')), findsOneWidget);
    b.admin.setStatus(RelayStatus(
        mode: 'live',
        link: 'ready',
        transport: 'usb',
        binding: readyRelay().binding,
        controllers: const [
          BoxController(
              id: '1122334455667788',
              fingerprint: 'AABBCCDD',
              mask: 2,
              enabled: true,
              ours: false)
        ]));
    await tester.pump();
    expect(c.notices.notices.first.title,
        'Unknown remote controller on the relay box');
    c.dispose();
  });

  test('relay store: saved and read back', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    final a = await PrefsRelayStore.load(prefs);
    expect(a.accessoryMap.accessories, AccessoryMap.defaults.accessories);
    a
      ..setBinding(BoxBinding(nodeId: 'AC276EBC33D40001', publicKey: 'AB' * 32))
      ..setAccessoryMap(AccessoryMap.defaults.replace(AccessoryMap
          .defaults['light.rope']!
          .copyWith(restore: RestorePolicy.afterBoxRestart)))
      ..setLastOn({'light.rope'})
      ..unknownSpeedIsParked = true;
    await Future<void>.delayed(Duration.zero);
    final b = await PrefsRelayStore.load(prefs);
    expect(b.binding, a.binding);
    expect(
        b.accessoryMap['light.rope']!.restore, RestorePolicy.afterBoxRestart);
    expect(b.lastOn, {'light.rope'});
    expect(b.unknownSpeedIsParked, isTrue);
  });

  test('saved sources keep the relay mode', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final prefs = SharedPreferencesAsync();
    final a = await DashSettings.load(prefs, defaultColor: Colors.white);
    a.sources = const SourceConfig(relay: RelayMode.sim);
    await Future<void>.delayed(Duration.zero);
    final b = await DashSettings.load(prefs, defaultColor: Colors.white);
    expect(b.sources?.relay, RelayMode.sim);
  });

  group('Settings › Relay box: one draft, one Save (owner, 2026-10-30)', () {
    Future<DashController> page(WidgetTester tester, FakeBackend b) => pumpDash(
        tester, controllerFor(b, app: kSettingsAppId, page: kRelayBoxPage));

    Future<void> pick(WidgetTester tester, String id) async {
      await reveal(tester, 'relay.edit.id');
      await tester.tap(find.byKey(const Key('relay.edit.id')));
      await tester.pumpAndSettle();
      // The menu builds only the items near the selected one.
      final item = find.byKey(Key('relay.edit.id.$id'));
      if (item.evaluate().isEmpty) {
        await tester.scrollUntilVisible(item, -80,
            scrollable: find.byType(Scrollable).last);
      }
      await tester.tap(item.last);
      await tester.pumpAndSettle();
    }

    String text(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(Key(key))).data!;

    testWidgets(
        'sensed lights are never offered: the low beams while Lighting '
        'senses them, an old sensed entry always', (tester) async {
      final b = relayBackend();
      b.accessories.map = AccessoryMap([
        ...kSix.accessories.where((a) => a.id != 'light.overhead'),
        AccessoryCatalog.config('light.underglow', const SensedInput('ill')),
      ]);
      final sensed = SensedLights(
          settings: SensingSettings.memory(), headUnitIll: SimLightsToggle());
      final c = await pumpDash(
          tester,
          controllerFor(b,
              app: kSettingsAppId, page: kRelayBoxPage, sensedLights: sensed));
      List<String?> offered() => [
            for (final i in tester
                .widget<DropdownButton<String?>>(
                    find.byKey(const Key('relay.edit.id')))
                .items!)
              i.value
          ];
      sensed.settings.headlights = HeadlightSource.headUnitIll;
      await tester.pump();
      await openChannel(tester, 'RELAY_1');
      expect(offered(), contains('light.low_beam'),
          reason: 'already on this channel: kept so it can be changed');
      await openChannel(tester, 'RELAY_6');
      expect(offered(), isNot(contains('light.low_beam')));
      expect(offered(), isNot(contains('light.underglow')));
      expect(find.textContaining('dash switch'), findsNothing);
      sensed.settings.headlights = HeadlightSource.none;
      await tester.pump();
      expect(offered(), contains('light.low_beam'), reason: 'not sensed');
      expect(offered(), isNot(contains('light.underglow')));
      c.dispose();
    });

    testWidgets(
        'a function on another channel shows where; Move takes it (with '
        'its settings) and leaves the old channel with nothing',
        (tester) async {
      final b = relayBackend();
      final c = await page(tester, b);
      // Running lights (CH 3) get a label first: it must move with them.
      await openChannel(tester, 'RELAY_3');
      await tester.enterText(find.byKey(const Key('relay.edit.label')), 'DRL');
      await tester.pump();
      await openChannel(tester, 'RELAY_6');
      final items = tester
          .widget<DropdownButton<String?>>(
              find.byKey(const Key('relay.edit.id')))
          .items!;
      String option(String id) =>
          (items.firstWhere((i) => i.value == id).child as Text).data!;
      expect(option('light.running'), 'Running lights — on CH 3');
      expect(option('aux.fan'), 'Fan', reason: 'free: just its name');
      await pick(tester, 'light.running');
      expect(find.text('DRL is on CH 3'), findsOneWidget);
      await tester.tap(find.byKey(const Key('relay.move.cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('relay.edited.RELAY_6')), findsNothing);

      await pick(tester, 'light.running');
      await tester.tap(find.byKey(const Key('relay.move.confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('relay.edited.RELAY_6')), findsOneWidget);
      await reveal(tester, 'relay.channel.RELAY_3', up: true);
      expect(find.byKey(const Key('relay.edited.RELAY_3')), findsOneWidget);
      expect(text(tester, 'relay.changes'), '2 changes');
      expect(
          find.descendant(
              of: find.byKey(const Key('relay.channel.RELAY_3')),
              matching: find.text('Nothing wired')),
          findsOneWidget);
      expect(b.admin.calls, isEmpty);

      await tester.tap(find.byKey(const Key('relay.save')));
      await tester.pump();
      final running = b.accessories.map['light.running']!;
      expect(running.role, 'RELAY_6');
      expect(running.label, 'DRL');
      expect(b.accessories.map.byRole('RELAY_3'), isNull);
      expect(b.accessories.map['light.overhead'], isNull,
          reason: 'CH 6 had the overhead lights; they made way');
      await tester.pump(const Duration(seconds: 5));
      c.dispose();
    });

    testWidgets('Discard drops every change', (tester) async {
      final b = relayBackend();
      final before = b.accessories.map.toJson().toString();
      final c = await page(tester, b);
      await openChannel(tester, 'RELAY_5');
      await pick(tester, 'aux.fan');
      expect(find.byKey(const Key('relay.saveBar')), findsOneWidget);
      await tester.tap(find.byKey(const Key('relay.discard')));
      await tester.pump();
      expect(find.byKey(const Key('relay.saveBar')), findsNothing);
      expect(find.byKey(const Key('relay.edited.RELAY_5')), findsNothing);
      expect(b.accessories.map.toJson().toString(), before);
      expect(b.admin.calls, isEmpty);
      c.dispose();
    });

    testWidgets('Save: a spinner, then "Saved ✓" for a few seconds',
        (tester) async {
      final b = relayBackend();
      final gate = b.admin.mapGate = Completer<void>();
      final c = await page(tester, b);
      await openChannel(tester, 'RELAY_5');
      await pick(tester, 'aux.fan');
      await tester.tap(find.byKey(const Key('relay.save')));
      await tester.pump();
      expect(find.byKey(const Key('relay.saving')), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('relay.save')))
              .onPressed,
          isNull,
          reason: 'one save at a time');
      gate.complete();
      await tester.pump();
      expect(text(tester, 'relay.saved'), 'Saved ✓ · relay box updated');
      expect(find.byKey(const Key('relay.edited.RELAY_5')), findsNothing);
      expect(b.accessories.map.byRole('RELAY_5')!.id, 'aux.fan');
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const Key('relay.saved')), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.byKey(const Key('relay.saveBar')), findsNothing);
      c.dispose();
    });

    testWidgets('a failed save says so and keeps the draft', (tester) async {
      final b = relayBackend();
      b.admin.mapError = Exception('store unavailable');
      final c = await page(tester, b);
      await openChannel(tester, 'RELAY_5');
      await pick(tester, 'aux.fan');
      await tester.tap(find.byKey(const Key('relay.save')));
      await tester.pump();
      expect(text(tester, 'relay.saveError'), contains('Not saved'));
      expect(find.byKey(const Key('relay.edited.RELAY_5')), findsOneWidget);
      expect(b.accessories.map['light.rope']!.role, 'RELAY_5');
      // Fixed: the same draft saves.
      b.admin.mapError = null;
      await tester.tap(find.byKey(const Key('relay.save')));
      await tester.pump();
      expect(find.byKey(const Key('relay.saved')), findsOneWidget);
      expect(b.accessories.map.byRole('RELAY_5')!.id, 'aux.fan');
      await tester.pump(const Duration(seconds: 5));
      c.dispose();
    });

    testWidgets(
        'leaving with unsaved changes asks: Keep editing, Discard, Save',
        (tester) async {
      final b = relayBackend();
      final c = await page(tester, b);
      await openChannel(tester, 'RELAY_5');
      await pick(tester, 'aux.fan');

      // Back: Keep editing stays.
      await tester.tap(find.byKey(const Key('pane.back')));
      await tester.pumpAndSettle();
      expect(find.text('Save changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('relay.leave.keep')));
      await tester.pumpAndSettle();
      expect(c.settingsPage, kRelayBoxPage);
      expect(find.byKey(const Key('relay.edited.RELAY_5')), findsOneWidget);

      // Another app: Save, then go.
      await tester.tap(find.byKey(const Key('rail.builtin.home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('relay.leave.save')));
      await tester.pumpAndSettle();
      expect(c.currentApp, kHomeAppId);
      expect(b.accessories.map.byRole('RELAY_5')!.id, 'aux.fan');
      expect(c.leaveGuard, isNull, reason: 'the page let go');

      // Back again, change, Discard: goes without saving.
      c.openSettings(kRelayBoxPage);
      await tester.pumpAndSettle();
      await openChannel(tester, 'RELAY_5');
      await pick(tester, 'light.underglow');
      await tester.tap(find.byKey(const Key('pane.back')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('relay.leave.discard')));
      await tester.pumpAndSettle();
      expect(c.settingsPage, isNull);
      expect(b.accessories.map.byRole('RELAY_5')!.id, 'aux.fan');
      expect(b.admin.calls, ['map']);
      c.dispose();
    });

    testWidgets('no changes: leaving asks nothing', (tester) async {
      final b = relayBackend();
      final c = await page(tester, b);
      await tester.tap(find.byKey(const Key('pane.back')));
      await tester.pumpAndSettle();
      expect(find.text('Save changes?'), findsNothing);
      expect(c.settingsPage, isNull);
      c.dispose();
    });

    testWidgets('the click test says why it is off, never "Click (parked)"',
        (tester) async {
      final b = relayBackend();
      b.admin.clickBlocked = 'Only while stopped: no speed reading';
      final c = await page(tester, b);
      await reveal(tester, 'relay.click.RELAY_1');
      expect(find.text('Click (parked)'), findsNothing);
      final button = tester
          .widget<TextButton>(find.byKey(const Key('relay.click.RELAY_1')));
      expect(button.onPressed, isNull);
      expect(text(tester, 'relay.click.RELAY_1.why'),
          'Only while stopped: no speed reading');
      c.dispose();
    });
  });
}
