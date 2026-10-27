// Messages goldens at 1280x720, ratio 1.0, day and night
// (docs/specs/2026-10-27-messages-app.md §11): full width (info side left
// and right), composing on the dash keyboard, beside the stage (list and
// thread), every send state, Everyone with sender runs, an unknown sender, a
// gap and estimated times, key exchange running and stalled, each §9 state,
// the side views, the banners and the Home widget at four spans. Moving
// looks the same as parked (owner decision 1), so the moving shots only add
// the HUD's speed.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'messages_helpers.dart';

typedef Setup = Future<void> Function(
    WidgetTester tester, FakeBackend b, DashController c);

class MShot {
  const MShot(this.name,
      {this.seed,
      this.side = InfoSide.left,
      this.link = 'ready',
      this.moving = false,
      this.focus = true,
      this.app = kMessagesAppId,
      this.speech = true,
      this.home,
      this.setup});
  final String name;
  final void Function(MemoryMessageStore s)? seed;
  final InfoSide side;
  final String link;
  final bool moving;
  final bool focus;
  final String app;
  final bool speech;
  final List<Placement>? home;
  final Setup? setup;
}

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void seedEveryone(MemoryMessageStore s) {
  s.setPetname(const Petname(garage, 'Garage'));
  final now = kNow;
  // Yesterday, then a gap the box reported, then today's run with
  // estimated times from a catch-up drain.
  s.add(inb(kEveryone, ferry, 'Ferry back on schedule tomorrow',
      now.subtract(const Duration(days: 1, hours: 3))));
  s.add(MeshMessage(
      conv: kEveryone,
      dir: MessageDir.gap,
      body: 'Up to 4 messages may be missing here (the relay box keeps only '
          'its last 32)',
      at: ago(40)));
  for (final (from, body, m) in [
    (garage, 'Gate is open till 6', 38),
    (stranger, 'Anyone heading to the marina?', 30),
  ]) {
    s.add(MeshMessage(
        conv: kEveryone,
        dir: MessageDir.inbound,
        peer: from,
        body: body,
        at: ago(m),
        atApprox: true));
  }
  s.add(out(kEveryone, 'We are, in 10', ago(29), SendState.sent));
  s.setLastRead(kEveryone, kNow);
}

void seedQueued(MemoryMessageStore s, {required int minutes}) {
  final dm = dmConversation(stranger);
  s.add(out(dm, 'Hi, is this the dock office?',
      kNow.subtract(Duration(seconds: minutes)), SendState.queued,
      peer: stranger));
}

final shots = [
  const MShot('messages_full', seed: seedHistory),
  const MShot('messages_full_right', seed: seedHistory, side: InfoSide.right),
  const MShot('messages_moving', seed: seedHistory, moving: true),
  MShot('messages_compose', seed: seedHistory, side: InfoSide.right,
      setup: (t, b, c) async {
    await tapKey(t, 'messages.field');
    for (final k in 'got it, on the way'.split('')) {
      await t.tap(find.byKey(Key(k == ' ' ? 'kb.space' : 'kb.$k')).first);
    }
    await t.pump();
  }),
  const MShot('messages_narrow_list', seed: seedHistory, focus: false),
  MShot('messages_narrow_thread',
      seed: seedHistory,
      focus: false,
      setup: (t, b, c) => tapKey(t, 'messages.row.dm:$maria')),
  MShot('messages_states',
      seed: seedStates,
      setup: (t, b, c) => tapKey(t, 'messages.row.dm:$maria')),
  MShot('messages_everyone', seed: seedEveryone, setup: (t, b, c) async {
    await tapKey(t, 'messages.row.$kEveryone');
  }),
  MShot('messages_keyx',
      seed: (s) => seedQueued(s, minutes: 12),
      setup: (t, b, c) => tapKey(t, 'messages.row.dm:$stranger')),
  MShot('messages_keyx_stalled',
      seed: (s) => seedQueued(s, minutes: 70),
      setup: (t, b, c) => tapKey(t, 'messages.row.dm:$stranger')),
  const MShot('messages_setup', link: 'off'),
  const MShot('messages_empty'),
  MShot('messages_empty_dm', setup: (t, b, c) async {
    await tapKey(t, 'messages.newButton');
    for (final k in maria.split('')) {
      await t.tap(find.byKey(Key('messages.hex.$k')));
      await t.pump();
    }
    await tapKey(t, 'messages.hex.open');
  }),
  const MShot('messages_offline', seed: seedHistory, link: 'offline'),
  const MShot('messages_yielded', seed: seedHistory, link: 'yielded'),
  const MShot('messages_wrong_box', seed: seedHistory, link: 'wrong_box'),
  MShot('messages_new',
      seed: seedHistory, setup: (t, b, c) => tapKey(t, 'messages.newButton')),
  MShot('messages_identity',
      seed: seedHistory, setup: (t, b, c) => tapKey(t, 'messages.self')),
  MShot('messages_name',
      seed: seedHistory, setup: (t, b, c) => tapKey(t, 'messages.name')),
  MShot('messages_settings',
      seed: seedHistory,
      setup: (t, b, c) => tapKey(t, 'messages.settingsButton')),
  MShot('messages_quick_replies', seed: seedHistory, setup: (t, b, c) async {
    await tapKey(t, 'messages.chip.edit');
  }),
  MShot('messages_unknown', seed: seedStates, setup: (t, b, c) async {
    await tapKey(t, 'messages.row.dm:$maria');
    final id = b.mesh.store.outbound(state: SendState.unknown).single.id;
    await tapKey(t, 'bubble.$id');
  }),
  MShot('messages_banner_home', seed: seedHistory, app: kHomeAppId,
      setup: (t, b, c) async {
    b.mesh.receive(dmConversation(maria), maria,
        'Grab two bags of ice from the marina store, the big ones please');
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }),
  MShot('messages_banner_map',
      seed: seedHistory,
      app: 'builtin.map',
      moving: true,
      side: InfoSide.right, setup: (t, b, c) async {
    b.mesh.receive(dmConversation(maria), maria, 'Bring the cooler pls');
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }),
  MShot('messages_banner_map_left',
      seed: seedHistory,
      app: 'builtin.map',
      moving: true, setup: (t, b, c) async {
    b.mesh.receive(dmConversation(stranger), stranger, 'Is the gate open?');
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }),
  const MShot('messages_widgets', seed: seedHistory, app: kHomeAppId, home: [
    Placement('builtin.messages.summary', span: GridSpan.wide),
    Placement('builtin.messages.summary', span: GridSpan.small, row: 1),
  ]),
  const MShot('messages_widget_tall',
      seed: seedHistory,
      app: kHomeAppId,
      home: [
        Placement('builtin.messages.summary', span: GridSpan.tall),
      ]),
  const MShot('messages_widget_large',
      seed: seedHistory,
      app: kHomeAppId,
      home: [
        Placement('builtin.messages.summary', span: GridSpan.large),
      ]),
  const MShot('messages_widget_small',
      seed: seedHistory,
      app: kHomeAppId,
      home: [
        Placement('builtin.messages.summary', span: GridSpan.small),
      ]),
  const MShot('messages_widget_offline',
      seed: seedHistory,
      app: kHomeAppId,
      link: 'offline',
      home: [
        Placement('builtin.messages.summary', span: GridSpan.wide),
      ]),
  const MShot('messages_widget_setup', app: kHomeAppId, link: 'off', home: [
    Placement('builtin.messages.summary', span: GridSpan.wide),
  ]),
];

void main() {
  for (final night in [false, true]) {
    for (final s in shots) {
      final name = '${s.name}_${night ? 'night' : 'day'}';
      testWidgets(name, (tester) async {
        final b = messagesBackend(
            link: s.link,
            moving: s.moving,
            night: night,
            values: {
              Keys.meshUnread: 0,
              Keys.meshUnreadBroadcast: 0,
            });
        if (s.link == 'off') {
          b.mesh.self = null;
          b.admin.setStatus(
              const RelayStatus(mode: 'off', link: 'off', transport: 'none'));
        }
        s.seed?.call(b.mesh.store);
        b.put({
          Keys.meshUnread: b.mesh.store.unreadDms,
          Keys.meshUnreadBroadcast: b.mesh.store.unreadBroadcast,
        });
        final registry = AppRegistry.memory(builtInApps());
        if (!s.focus) registry.setFocus(kMessagesAppId, false);
        final settings = DashSettings.memory(
            theme: night ? ThemeChoice.auto : ThemeChoice.day,
            infoSide: s.side);
        final c = controllerFor(b,
            app: s.app,
            settings: settings,
            registry: registry,
            homeLayout:
                s.home == null ? null : HomeLayout.memory(registry, s.home!),
            speech: FakeSpeech(available: s.speech));
        await pumpDash(tester, c);
        await s.setup?.call(tester, b, c);
        await tester.pump();
        await expectLater(
            find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      });
    }
  }
}
