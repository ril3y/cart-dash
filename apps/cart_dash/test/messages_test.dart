// The Messages app in the shell (docs/specs/2026-10-27-messages-app.md):
// conversations and threads, sending and its states, the dash keyboard and
// quick replies, the alert policy (banner, chime, wake, notices, Hear), the
// rail entry and its badge, the Home widget, and that moving changes
// nothing (owner decision 1).
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/control/control_center.dart';
import 'package:cart_dash/src/control/notice_center.dart';
import 'package:cart_dash/src/control/notice_route.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/messages/message_alerts.dart';
import 'package:cart_dash/src/messages/message_settings.dart';
import 'package:cart_dash/src/messages/message_speech.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/shell/driving_hud.dart';
import 'package:cart_dash/src/widgets/home_layout.dart';
import 'package:cart_dash/src/widgets/widget_spec.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';
import 'messages_helpers.dart';
import 'weather_helpers.dart';

final dmMaria = dmConversation(maria);

Future<DashController> open(WidgetTester tester, FakeBackend b,
    {String app = kMessagesAppId,
    FakeSpeech? speech,
    MessageSettings? settings,
    InfoSide side = InfoSide.left,
    AppRegistry? registry}) async {
  final c = controllerFor(b,
      app: app,
      settings: DashSettings.memory(theme: ThemeChoice.day, infoSide: side),
      registry: registry,
      speech: speech ?? FakeSpeech(),
      messageSettings: settings ?? MessageSettings.memory());
  return pumpDash(tester, c);
}

Future<void> arrive(WidgetTester tester, FakeBackend b, String conv,
    String from, String body) async {
  b.mesh.receive(conv, from, body);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> tapK(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)).first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> type(WidgetTester tester, String text) async {
  for (final ch in text.split('')) {
    await tester.tap(find
        .byKey(Key(ch == ' ' ? 'kb.space' : 'kb.${ch.toLowerCase()}'))
        .first);
    await tester.pump();
  }
}

Future<void> done(WidgetTester tester, DashController c) async {
  await tester.pumpWidget(const SizedBox());
  c.dispose();
}

void main() {
  group('conversations', () {
    testWidgets('Everyone pinned first, then DMs by activity; names + ids',
        (tester) async {
      final b = messagesBackend();
      seedHistory(b.mesh.store);
      final c = await open(tester, b);
      final rows = [
        kEveryone,
        dmMaria,
        dmConversation(garage),
        dmConversation(stranger)
      ];
      double y(String conv) =>
          tester.getTopLeft(find.byKey(Key('messages.row.$conv'))).dy;
      for (var i = 1; i < rows.length; i++) {
        expect(y(rows[i]), greaterThan(y(rows[i - 1])), reason: rows[i]);
      }
      // A petname always with its short id; no name: the short id alone.
      expect(find.textContaining('89E23971'), findsWidgets);
      expect(find.text('5B20C4D1'), findsOneWidget);
      // Opened on the newest unread DM: it is read on screen.
      expect(b.mesh.reads, contains(dmMaria));
      expect(b.mesh.store.unreadDms, 0);
      await done(tester, c);
    });

    testWidgets('the list sits on the HUD side, rows below the HUD',
        (tester) async {
      for (final side in InfoSide.values) {
        final b = messagesBackend();
        seedHistory(b.mesh.store);
        final c = await open(tester, b, side: side);
        final hud = tester.getRect(find.byType(DrivingHud));
        final row =
            tester.getRect(find.byKey(const Key('messages.row.$kEveryone')));
        expect(row.top, greaterThanOrEqualTo(hud.bottom), reason: side.name);
        final thread = tester.getRect(find.byKey(const Key('messages.thread')));
        expect(thread.overlaps(hud), isFalse, reason: side.name);
        await done(tester, c);
      }
    });

    testWidgets('no box and no history: the setup card', (tester) async {
      final b = messagesBackend(link: 'off');
      b.mesh.self = null;
      final c = await open(tester, b);
      expect(find.byKey(const Key('messages.setup')), findsOneWidget);
      await tapK(tester, 'messages.setup.open');
      expect(c.currentApp, kSettingsAppId);
      expect(c.settingsPage, kRelayBoxPage);
      await done(tester, c);
    });

    testWidgets('a new conversation from a typed id', (tester) async {
      final b = messagesBackend();
      final c = await open(tester, b);
      await tapK(tester, 'messages.newButton');
      for (final k in garage.split('')) {
        await tester.tap(find.byKey(Key('messages.hex.$k')));
        await tester.pump();
      }
      await tapK(tester, 'messages.hex.open');
      expect(find.byKey(const Key('messages.thread.empty')), findsOneWidget);
      expect(find.textContaining('sets up encryption'), findsOneWidget);
      await done(tester, c);
    });

    testWidgets('naming a node on the dash keyboard, with a star',
        (tester) async {
      final b = messagesBackend();
      b.mesh.store.add(inb(dmConversation(stranger), stranger, 'hi', ago(1)));
      final c = await open(tester, b);
      await tapK(tester, 'messages.row.dm:$stranger');
      await tapK(tester, 'messages.name');
      await type(tester, 'dock');
      await tapK(tester, 'messages.name.star');
      await tapK(tester, 'kb.send');
      expect(b.mesh.store.petname(stranger)?.name, 'Dock');
      expect(b.mesh.store.petname(stranger)?.starred, isTrue);
      await done(tester, c);
    });
  });

  group('sending', () {
    testWidgets('the dash keyboard types; Send goes out and clears the draft',
        (tester) async {
      final b = messagesBackend();
      seedHistory(b.mesh.store);
      final c = await open(tester, b);
      await tapK(tester, 'messages.field');
      expect(find.byKey(const Key('messages.keyboard')), findsOneWidget);
      await type(tester, 'be there');
      expect(
          b.mesh.store
              .conversations()
              .firstWhere((x) => x.conv == dmMaria)
              .draft,
          'Be there',
          reason: 'a draft is kept as it is typed');
      await tapK(tester, 'messages.send');
      expect(b.mesh.sent, ['$dmMaria Be there']);
      expect(find.byKey(const Key('messages.keyboard')), findsNothing);
      expect(
          b.mesh.store
              .conversations()
              .firstWhere((x) => x.conv == dmMaria)
              .draft,
          isNull);
      await done(tester, c);
    });

    testWidgets('a quick reply fills the field; the counter shows near 120',
        (tester) async {
      final b = messagesBackend();
      final c = await open(tester, b,
          settings:
              MessageSettings.memory(quickReplies: ['On my way', 'x' * 60]));
      await tapK(tester, 'messages.chip.On my way');
      expect(find.text('On my way'), findsWidgets);
      expect(find.byKey(const Key('messages.counter')), findsNothing);
      await tapK(tester, 'messages.chip.${'x' * 60}');
      await tapK(tester, 'messages.field');
      await type(tester, ' ${'y' * 35}');
      expect(find.text('96/120'), findsOneWidget);
      await done(tester, c);
    });

    testWidgets('offline: Send disabled with the reason, the draft kept',
        (tester) async {
      final b = messagesBackend(link: 'offline');
      seedHistory(b.mesh.store);
      final c = await open(tester, b);
      expect(find.byKey(const Key('messages.strip')), findsOneWidget);
      await tapK(tester, 'messages.chip.OK');
      await tapK(tester, 'messages.send');
      expect(b.mesh.sent, isEmpty);
      expect(find.text('Relay box offline, not sent'), findsOneWidget);
      await done(tester, c);
    });

    testWidgets('Not sent: a tap resends; Unknown: only after the hold',
        (tester) async {
      final b = messagesBackend();
      seedStates(b.mesh.store);
      final c = await open(tester, b);
      await tapK(tester, 'messages.row.$dmMaria');
      final notSent = b.mesh.store.outbound(state: SendState.notSent).single.id;
      await tapK(tester, 'bubble.$notSent');
      expect(b.mesh.sent, ['$dmMaria A message that is notSent']);
      final unknown = b.mesh.store.outbound(state: SendState.unknown).single.id;
      await tapK(tester, 'bubble.$unknown');
      expect(find.textContaining('may already have sent this'), findsOneWidget);
      final hold =
          tester.getCenter(find.byKey(const Key('messages.unknown.again')));
      final g = await tester.startGesture(hold);
      await tester.pump(const Duration(milliseconds: 300));
      await g.up();
      await tester.pump();
      expect(b.mesh.sent, hasLength(1), reason: 'a short press sends nothing');
      final g2 = await tester.startGesture(hold);
      for (var i = 0; i < 18; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await g2.up();
      await tester.pump();
      expect(b.mesh.sent.last, '$dmMaria A message that is unknown');
      await done(tester, c);
    });

    testWidgets('checks only for what was earned', (tester) async {
      final b = messagesBackend();
      final s = b.mesh.store;
      for (final (i, st) in [
        SendState.sending,
        SendState.queued,
        SendState.sent,
        SendState.delivered,
        SendState.read,
      ].indexed) {
        s.add(out(dmMaria, st.name, ago(10 - i), st, peer: maria));
      }
      final c = await open(tester, b);
      await tapK(tester, 'messages.row.$dmMaria');
      // sent: one check (our node's ack); delivered and read: two
      // (receipts); sending and queued: none, a pulse.
      expect(find.byKey(const Key('bubble.check1')), findsOneWidget);
      expect(find.byKey(const Key('bubble.check2')), findsNWidgets(2));
      expect(find.byKey(const Key('bubble.pulse')), findsWidgets);
      await done(tester, c);
    });

    testWidgets('beside the stage, typing takes the full width until sent',
        (tester) async {
      final b = messagesBackend();
      seedHistory(b.mesh.store);
      final registry = AppRegistry.memory(builtInApps())
        ..setFocus(kMessagesAppId, false);
      final c = await open(tester, b, registry: registry);
      expect(c.focusLayout, isFalse);
      await tapK(tester, 'messages.row.$dmMaria');
      await tapK(tester, 'messages.field');
      await tester.pump(const Duration(milliseconds: 400));
      expect(c.focusLayout, isTrue);
      expect(find.byKey(const Key('messages.keyboard')), findsOneWidget);
      await type(tester, 'ok');
      await tapK(tester, 'messages.send');
      await tester.pump(const Duration(milliseconds: 400));
      expect(b.mesh.sent, ['$dmMaria Ok']);
      expect(c.focusLayout, isFalse);
      await done(tester, c);
    });
  });

  group('moving changes nothing (owner decision 1)', () {
    testWidgets('keyboard, chips, and every text surface while moving',
        (tester) async {
      final b = messagesBackend(moving: true);
      seedHistory(b.mesh.store);
      final c = await open(tester, b);
      expect(c.bus.moving, isTrue);
      await tapK(tester, 'messages.field');
      expect(find.byKey(const Key('messages.keyboard')), findsOneWidget);
      await type(tester, 'ok');
      await tapK(tester, 'messages.send');
      expect(b.mesh.sent, ['$dmMaria Ok']);
      // The banner shows the text while moving too.
      c.open(kHomeAppId);
      await tester.pump();
      await arrive(tester, b, dmConversation(garage), garage, 'Door open');
      expect(find.byKey(const Key('messages.banner.body')), findsOneWidget);
      expect(find.text('Door open'), findsOneWidget);
      await done(tester, c);
    });
  });

  group('alerts', () {
    testWidgets('a DM: banner with text, chime, wake, notice; not read',
        (tester) async {
      final b = messagesBackend();
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      final wakes = <String>[];
      c.messageAlerts.wakes.listen(wakes.add);
      await arrive(tester, b, dmMaria, maria, 'Bring the cooler pls');
      expect(find.byKey(const Key('messages.banner')), findsOneWidget);
      expect(find.text('Bring the cooler pls'), findsOneWidget);
      expect(speech.chimes, 1);
      expect(wakes, ['message']);
      expect(c.notices.notices.single.title, contains('1 new message'));
      expect(c.notices.notices.single.body, isNull, reason: 'never the text');
      await tapK(tester, 'messages.banner.dismiss');
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      expect(b.mesh.store.unreadDms, 1, reason: 'dismissing is not reading');
      await done(tester, c);
    });

    testWidgets('broadcasts: badge only; a starred sender banners silently',
        (tester) async {
      final b = messagesBackend();
      b.mesh.store.setPetname(const Petname(garage, 'Garage', starred: true));
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      await arrive(tester, b, kEveryone, ferry, 'Radio check');
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      expect(c.notices.notices.single.title, startsWith('Everyone'));
      await tester.pump(const Duration(seconds: 6));
      await arrive(tester, b, kEveryone, garage, 'Gate open');
      expect(find.byKey(const Key('messages.banner')), findsOneWidget);
      expect(speech.chimes, 0);
      await done(tester, c);
    });

    testWidgets('rate limits: one banner updated in place; one chime',
        (tester) async {
      final b = messagesBackend();
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      await arrive(tester, b, dmMaria, maria, 'one');
      await arrive(tester, b, dmMaria, maria, 'two');
      expect(find.text('two'), findsOneWidget);
      expect(find.textContaining('2 new', findRichText: true), findsOneWidget);
      expect(speech.chimes, 1);
      await arrive(tester, b, dmConversation(garage), garage, 'three');
      expect(find.textContaining('2 conversations', findRichText: true),
          findsOneWidget);
      expect(speech.chimes, 1, reason: 'within 10 s');
      // The banner goes after its life; a later DM chimes again.
      await tester.pump(kBannerLife + const Duration(seconds: 1));
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      await tester.pump(const Duration(minutes: 1));
      await arrive(tester, b, dmMaria, maria, 'four');
      expect(speech.chimes, 2);
      await done(tester, c);
    });

    testWidgets('the conversation on screen: no banner, read at once',
        (tester) async {
      final b = messagesBackend();
      seedHistory(b.mesh.store);
      final speech = FakeSpeech();
      final c = await open(tester, b, speech: speech);
      await arrive(tester, b, dmMaria, maria, 'here now');
      await tester.pump();
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      expect(speech.chimes, 0);
      expect(b.mesh.store.unreadDms, 0);
      await done(tester, c);
    });

    testWidgets('Control Center open: no banner, the notice is listed',
        (tester) async {
      final b = messagesBackend();
      final c = await open(tester, b, app: kHomeAppId);
      final center = ControlCenterScope.maybeOf(
              tester.element(find.byKey(const Key('rail.builtin.home'))))!
          .center;
      center.open();
      await tester.pump(const Duration(milliseconds: 400));
      await arrive(tester, b, dmMaria, maria, 'hello');
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      expect(c.notices.notices.single.dedupeKey, 'msg:$dmMaria');
      await done(tester, c);
    });

    testWidgets('Reply opens the thread with the keyboard; Hear speaks, reads',
        (tester) async {
      final b = messagesBackend();
      b.mesh.store.setPetname(const Petname(maria, 'Maria'));
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      await arrive(tester, b, dmMaria, maria, 'Ice too');
      await tapK(tester, 'messages.banner.hear');
      expect(speech.spoken, ['Maria says: Ice too']);
      expect(b.mesh.store.unreadDms, 0);
      await arrive(tester, b, dmMaria, maria, 'And cups');
      await tester.pump(const Duration(seconds: 6));
      await arrive(tester, b, dmMaria, maria, 'Thanks');
      await tapK(tester, 'messages.banner.reply');
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.currentApp, kMessagesAppId);
      expect(find.byKey(const Key('messages.keyboard')), findsOneWidget);
      expect(find.byKey(const Key('messages.thread.title')), findsOneWidget);
      await done(tester, c);
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) Hear plays the oldest five '
        'and keeps the interrupted second utterance unread', (tester) async {
      final b = messagesBackend();
      b.mesh.store.setPetname(const Petname(maria, 'Maria'));
      for (var i = 1; i <= 7; i++) {
        b.mesh.store.add(inb(dmMaria, maria, 'message $i', ago(8 - i)));
      }
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      expect(await c.messageAlerts.hear(dmMaria), 5);
      expect(speech.spoken,
          [for (var i = 1; i <= 5; i++) 'Maria says: message $i']);
      expect(b.mesh.store.unreadDms, 2);
      speech.playback = (line) async => !line.endsWith('7');
      expect(await c.messageAlerts.hear(dmMaria), 1);
      expect(b.mesh.store.unreadDms, 1);
      speech.playback = null;
      expect(await c.messageAlerts.hear(dmMaria), 1);
      expect(speech.spoken.last, 'Maria says: message 7');
      expect(b.mesh.store.unreadDms, 0);
      await done(tester, c);
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) Android Hear waits for the '
        'native utterance result and retains failed speech', (tester) async {
      const channel = MethodChannel('cartdash/speech');
      final messenger = tester.binding.defaultBinaryMessenger;
      final callback = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'available') return true;
        if ((call.arguments as Map<Object?, Object?>)['line'] == 'first') {
          return callback.future;
        }
        throw PlatformException(code: 'engine');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final speech = AndroidMessageSpeech();
      await speech.load();
      bool? played;
      final pending = speech.speak('first').then((result) => played = result);
      await tester.pump();
      expect(played, isNull);
      callback.complete(false);
      expect(await pending, isFalse);
      expect(await speech.speak('failed'), isFalse);
    });

    testWidgets(
        'review 2026-12-14 (Codex probe) Hear acknowledges one '
        'named broadcast among tied unread rows', (tester) async {
      final b = messagesBackend();
      final store = b.mesh.store;
      store.setPetname(const Petname(maria, 'Maria'));
      store.add(inb(kEveryone, stranger, 'unknown', ago(1)));
      store.add(inb(kEveryone, maria, 'named', ago(1)));
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      expect(await c.messageAlerts.hear(kEveryone), 1);
      expect(store.unreadBroadcast, 1);
      expect(speech.spoken, ['Maria says: named']);
      expect(await c.messageAlerts.hear(kEveryone), 0);
      expect(speech.spoken.length, 1);
      await done(tester, c);
    });

    testWidgets('Hear never reads an unknown broadcaster', (tester) async {
      final b = messagesBackend();
      final speech = FakeSpeech();
      final c = await open(tester, b, speech: speech);
      b.mesh.store.add(inb(kEveryone, ferry, 'who am I', ago(1)));
      expect(await c.messageAlerts.hear(kEveryone), 0);
      expect(speech.spoken, isEmpty);
      await done(tester, c);
    });

    testWidgets('no speech engine: no Hear anywhere', (tester) async {
      final b = messagesBackend();
      seedHistory(b.mesh.store);
      final c = await open(tester, b, speech: FakeSpeech(available: false));
      expect(find.byKey(const Key('messages.hear')), findsNothing);
      c.open(kHomeAppId);
      await tester.pump();
      await arrive(tester, b, dmMaria, maria, 'x');
      expect(find.byKey(const Key('messages.banner')), findsOneWidget);
      expect(find.byKey(const Key('messages.banner.hear')), findsNothing);
      await done(tester, c);
    });

    testWidgets('a notice opens its conversation', (tester) async {
      final b = messagesBackend();
      seedHistory(b.mesh.store);
      final c = await open(tester, b, app: kHomeAppId);
      final n =
          c.notices.notices.firstWhere((n) => n.dedupeKey == 'msg:$dmMaria');
      expect(NoticeRoute.open(c, n.route!), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.currentApp, kMessagesAppId);
      expect(b.mesh.reads, contains(dmMaria));
      await done(tester, c);
    });

    testWidgets(
        'Messages turned off: a DM alerts nothing and its notice is hidden; '
        'turned on again, the notice is back', (tester) async {
      final b = messagesBackend();
      final speech = FakeSpeech();
      final c = await open(tester, b, app: kHomeAppId, speech: speech);
      final wakes = <String>[];
      c.messageAlerts.wakes.listen(wakes.add);
      c.registry.setEnabled(kMessagesAppId, false);
      await tester.pump();
      await arrive(tester, b, dmMaria, maria, 'Bring the cooler pls');
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      expect(speech.chimes, 0);
      expect(wakes, isEmpty);
      expect(await c.messageAlerts.hear(dmMaria), 0, reason: 'no speech');
      expect(c.notices.shown, isEmpty);
      expect(c.notices.badge, NoticeBadge.none);
      expect(b.mesh.store.unreadDms, 1, reason: 'still kept, still unread');
      // Opening the Control Center and Clear all leave it alone.
      c.notices.markAllSeen();
      c.notices.clearAll();
      c.registry.setEnabled(kMessagesAppId, true);
      await tester.pump();
      expect(c.notices.shown.single.title, contains('1 new message'));
      expect(c.notices.badge, NoticeBadge.unseen);
      await done(tester, c);
    });

    testWidgets(
        'turned off while reading aloud: the message it was speaking stays '
        'unread, also when turned on again before speech ends', (tester) async {
      for (final reEnable in [false, true]) {
        final b = messagesBackend();
        final speech = FakeSpeech();
        final c = await open(tester, b, app: kHomeAppId, speech: speech);
        await arrive(tester, b, dmMaria, maria, 'Bring the cooler pls');
        final spoken = Completer<bool>();
        speech.playback = (_) => spoken.future;
        final heard = c.messageAlerts.hear(dmMaria);
        await tester.pump();
        expect(speech.spoken, hasLength(1));
        c.registry.setEnabled(kMessagesAppId, false);
        if (reEnable) c.registry.setEnabled(kMessagesAppId, true);
        spoken.complete(true);
        expect(await heard, 0, reason: 'reEnable: $reEnable');
        expect(b.mesh.store.unreadDms, 1, reason: 'reEnable: $reEnable');
        await done(tester, c);
      }
    });

    testWidgets('turning Messages off clears a banner on screen',
        (tester) async {
      final b = messagesBackend();
      final c = await open(tester, b, app: kHomeAppId);
      await arrive(tester, b, dmMaria, maria, 'hi');
      expect(find.byKey(const Key('messages.banner')), findsOneWidget);
      c.registry.setEnabled(kMessagesAppId, false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      await done(tester, c);
    });

    testWidgets('settings: chime and wake off', (tester) async {
      final b = messagesBackend();
      final speech = FakeSpeech();
      final c = await open(tester, b,
          app: kHomeAppId,
          speech: speech,
          settings: MessageSettings.memory(chime: false, wake: false));
      final wakes = <String>[];
      c.messageAlerts.wakes.listen(wakes.add);
      await arrive(tester, b, dmMaria, maria, 'quiet');
      expect(speech.chimes, 0);
      expect(wakes, isEmpty);
      expect(find.byKey(const Key('messages.banner')), findsOneWidget);
      await done(tester, c);
    });
  });

  group('the banner and the HUD', () {
    testWidgets('over a full-width app it never touches the HUD',
        (tester) async {
      for (final side in InfoSide.values) {
        final b = messagesBackend(moving: true);
        final c = await open(tester, b, app: 'builtin.map', side: side);
        await arrive(tester, b, dmMaria, maria, 'On the left or right?');
        final banner = tester.getRect(find.byKey(const Key('messages.banner')));
        final hud = tester.getRect(find.byType(DrivingHud));
        expect(banner.overlaps(hud), isFalse, reason: side.name);
        expect(find.text('On the left or right?'), findsOneWidget);
        await done(tester, c);
      }
    });

    testWidgets('a weather warning outranks it; it waits, then shows',
        (tester) async {
      final w = await tester.runAsync(
          () => readyWeather(alerts: [wxAlert('Tornado Warning', id: 't')]));
      final b = messagesBackend();
      final c = await pumpDash(tester,
          controllerFor(b, app: kHomeAppId, weather: w, speech: FakeSpeech()));
      expect(find.byKey(const Key('weather.takeover')), findsOneWidget);
      await arrive(tester, b, dmMaria, maria, 'later');
      expect(c.messageAlerts.banner, isNotNull);
      expect(find.byKey(const Key('messages.banner')), findsNothing);
      await tester.tap(find.byKey(const Key('weather.takeover.dismiss')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('messages.banner')), findsOneWidget);
      await done(tester, c);
    });
  });

  group('rail and widget', () {
    testWidgets('on the rail only once a box is bound; the unread badge',
        (tester) async {
      final unbound = FakeBackend(values: {...parked()});
      var c = await open(tester, unbound, app: kHomeAppId);
      expect(find.byKey(const Key('rail.builtin.messages')), findsNothing);
      await done(tester, c);
      final b = messagesBackend(values: {
        Keys.meshUnread: 3,
        Keys.meshUnreadBroadcast: 2,
      });
      c = await open(tester, b, app: kHomeAppId);
      expect(find.byKey(const Key('rail.builtin.messages')), findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const Key('rail.messages.badge')),
              matching: find.text('3')),
          findsOneWidget);
      b.put({Keys.meshUnread: 0});
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('rail.messages.badge')), findsNothing);
      expect(find.byKey(const Key('rail.messages.dot')), findsOneWidget);
      await done(tester, c);
    });

    testWidgets('the Home widget: the count, the text, Hear', (tester) async {
      final b = messagesBackend(moving: true);
      seedHistory(b.mesh.store);
      final speech = FakeSpeech();
      final registry = AppRegistry.memory(builtInApps());
      final c = controllerFor(b,
          app: kHomeAppId,
          registry: registry,
          homeLayout: HomeLayout.memory(registry, const [
            Placement('builtin.messages.summary', span: GridSpan.large),
          ]),
          speech: speech);
      await pumpDash(tester, c);
      expect(find.text('2 new'), findsOneWidget);
      // Text shown while moving too (owner decision 12).
      expect(find.byKey(Key('widget.messages.text.$dmMaria')), findsOneWidget);
      expect(find.text('and ice'), findsOneWidget);
      await tapK(tester, 'widget.messages.hear');
      expect(speech.spoken,
          ['Maria says: Bring the cooler pls', 'Maria says: and ice']);
      expect(b.mesh.store.unreadDms, 0);
      await done(tester, c);
    });
  });
}
