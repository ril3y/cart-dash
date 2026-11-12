// Messages end to end on the scripted relay box (docs/specs/2026-10-27-
// messages-app.md §11): the real CartCore in `relay=sim` (MeshService over
// a FakeNode, through the console guard), the app's SQLite store, the shell
// and the Messages pane. The box is driven through the sim-only
// SimMeshKnobs seam (the app may not import bm2_client).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/main.dart' show makeBackend;
import 'package:cart_dash/src/app.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/messages/message_settings.dart';
import 'package:cart_dash/src/messages/sqlite_message_store.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'messages_helpers.dart';

Future<CartAssets> bundled() =>
    CartAssets.fromReader((p) => rootBundle.loadString('assets/excar/$p'));

/// Waits (real time) until [ok], or fails with [what].
Future<void> until(bool Function() ok, String what,
    {Duration timeout = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets(
      'a DM arrives, banners, badges the rail, is read in the thread; a reply '
      'goes out, earns its receipt; a restart fails what was queued',
      (tester) async {
    final assets = (await tester.runAsync(bundled))!;
    final store = SqliteMessageStore.memory();
    late CoreBackend backend;
    late SimMeshKnobs box;
    await tester.runAsync(() async {
      backend = makeBackend(const SourceConfig(relay: RelayMode.sim), assets,
          cartInputs: loadProfile().inputs, messages: store) as CoreBackend
        ..start();
      box = backend.simMesh!;
      await until(() => backend.bus.latest(Keys.meshLink)?.value == 'ready',
          'the sim box ready');
    });
    store.setPetname(const Petname(maria, 'Maria'));
    final speech = FakeSpeech();
    final c = DashController(
      backend: backend,
      settings: DashSettings.memory(theme: ThemeChoice.day),
      registry: AppRegistry.memory(builtInApps()),
      profile: loadProfile(),
      clock: DateTime.now,
      mapTiles: const MapTiles.grid(),
      speech: speech,
      messageSettings: MessageSettings.memory(),
    );
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DashApp(controller: c));
    await tester.pump();

    // On the rail: the sim box counts as bound.
    expect(find.byKey(const Key('rail.builtin.messages')), findsOneWidget);

    // A DM arrives on Home: banner with its text, chime, notice, badge.
    await tester.runAsync(() async {
      box.receive(maria, 'Bring the cooler pls', dm: true);
      await until(() => store.unreadDms == 1, 'the DM drained');
      await until(
          () => backend.bus.latest(Keys.meshUnread)?.value == 1, 'mesh.unread');
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('messages.banner')), findsOneWidget);
    expect(find.text('Bring the cooler pls'), findsOneWidget);
    expect(speech.chimes, 1);
    expect(find.byKey(const Key('rail.messages.badge')), findsOneWidget);
    expect(c.notices.notices.where((n) => n.dedupeKey == 'msg:dm:$maria'),
        hasLength(1));

    // Reply: the thread with the keyboard up; it is read on screen.
    await tester.tap(find.byKey(const Key('messages.banner.reply')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(c.currentApp, kMessagesAppId);
    expect(find.byKey(const Key('messages.keyboard')), findsOneWidget);
    await tester.runAsync(() async {
      await until(() => store.unreadDms == 0, 'read on screen');
      await until(
          () => backend.bus.latest(Keys.meshUnread)?.value == 0, 'unread 0');
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('rail.messages.badge')), findsNothing);
    expect(c.notices.notices.where((n) => n.kind == 'message'), isEmpty);

    // Type and send on the dash keyboard.
    for (final k in 'on it'.split('')) {
      await tester.tap(find.byKey(Key(k == ' ' ? 'kb.space' : 'kb.$k')).first);
      await tester.pump();
    }
    await tester.tap(find.byKey(const Key('messages.send')));
    // The send started in the test's fake time: drive both clocks.
    await settleBoth(
        tester, () => store.outbound(state: SendState.sent).isNotEmpty, 'sent');
    final sent = store.outbound(state: SendState.sent).single;
    expect(sent.body, 'On it', reason: 'shift starts on: a capital first');
    expect(find.byKey(Key('bubble.state.${sent.id}')), findsOneWidget);
    expect(find.text('Sent'), findsOneWidget);

    // The peer's node confirms: two checks, earned.
    await tester.runAsync(() async {
      box.receipt(maria, sent.seq!);
      await until(() => store.message(sent.id)?.state == SendState.delivered,
          'delivered');
    });
    await tester.pump();
    expect(find.text('Delivered'), findsOneWidget);

    // A DM to a node with no session queues for a key exchange; the box
    // restarts before it goes: Not sent, with the reason.
    const peer = stranger;
    await tester.runAsync(() async {
      box.queueFor(peer);
      final id = await _send(dmConversation(peer), 'hello?');
      await until(() => store.message(id)?.state == SendState.queued, 'queued');
      box.restart();
      await until(() => store.message(id)?.state == SendState.notSent,
          'not sent after the restart',
          timeout: const Duration(seconds: 15));
      expect(store.message(id)?.hint, 'relay box restarted');
    });

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await store.close();
    });
  });
}

/// Pumps fake time and lets real time pass until [ok].
Future<void> settleBoth(
    WidgetTester tester, bool Function() ok, String what) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  if (!ok()) fail('timed out: $what');
  await tester.pump();
}

/// Sends through the port the Messages pane holds (the controller hands it
/// only there; the test reaches it the same way the pane does).
Future<int> _send(String conv, String text) =>
    MeshMessageScope.of(_paneElement!)!.send(conv, text);

Element? get _paneElement {
  Element? found;
  void visit(Element e) {
    if (found != null) return;
    if (e.widget is MeshMessageScope) {
      e.visitChildElements((child) => found ??= child);
      return;
    }
    e.visitChildElements(visit);
  }

  WidgetsBinding.instance.rootElement?.visitChildElements(visit);
  return found;
}
