// Fixtures for the Messages tests and goldens
// (docs/specs/2026-10-27-messages-app.md).
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/messages/message_settings.dart';
import 'package:cart_dash/src/messages/message_speech.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:flutter/foundation.dart';

import 'helpers.dart';

const maria = '89E23971AB44CC01';
const garage = '0A7710FF3C2D9E11';
const stranger = '5B20C4D1E0F98A77';
const ferry = '3E11A0C27D6B5F02';

/// A speech fake: records what it says and how often it chimed.
class FakeSpeech implements MessageSpeech {
  FakeSpeech({bool available = true}) : _available = ValueNotifier(available);
  final ValueNotifier<bool> _available;
  final spoken = <String>[];
  Future<bool> Function(String)? playback;
  int chimes = 0;
  @override
  ValueListenable<bool> get available => _available;
  @override
  Future<void> load() async {}
  @override
  Future<bool> speak(String line) async {
    spoken.add(line);
    return await playback?.call(line) ?? true;
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> chime() async => chimes++;
}

/// A bound, ready box and a Messages-ready backend (no history yet).
FakeBackend messagesBackend(
    {Map<String, Object?> values = const {},
    String link = 'ready',
    bool moving = false,
    bool night = false}) {
  final b =
      FakeBackend(config: const SourceConfig(relay: RelayMode.sim), values: {
    ...(moving ? cruising(lights: night) : parked(lights: night)),
    ...relayReady(),
    ...values,
  });
  b.admin.setStatus(readyRelay());
  b.mesh.link = link;
  if (link != 'ready' && link != 'sim') {
    b.mesh.blocked = link == 'yielded'
        ? 'Another device has the relay box'
        : 'Relay box offline, not sent';
  }
  return b;
}

DateTime ago(int minutes) => kNow.subtract(Duration(minutes: minutes));

MeshMessage out(String conv, String body, DateTime at, SendState state,
        {String? peer}) =>
    MeshMessage(
        conv: conv,
        dir: MessageDir.outbound,
        peer: peer,
        body: body,
        at: at,
        state: state);

MeshMessage inb(String conv, String from, String body, DateTime at,
        {int? rec}) =>
    MeshMessage(
        conv: conv,
        dir: MessageDir.inbound,
        peer: from,
        body: body,
        at: at,
        box: 'CA27DA5B0C5E0001',
        rec: rec);

/// The mockup's history (spec §2.1): Maria and the Garage named, a node
/// with no name, a busy Everyone; two unread from Maria, five broadcasts.
void seedHistory(MemoryMessageStore s) {
  s.setPetname(const Petname(maria, 'Maria', starred: true));
  s.setPetname(const Petname(garage, 'Garage'));
  final dm = dmConversation(maria);
  final yesterday = kNow.subtract(const Duration(days: 1));
  s.add(inb(dm, maria, 'Are you taking the cart to the beach later?',
      yesterday.subtract(const Duration(hours: 2))));
  s.add(out(dm, 'Probably around 2',
      yesterday.subtract(const Duration(hours: 1)), SendState.read,
      peer: maria));
  s.add(inb(dm, maria, 'Heading to the dock?', ago(9)));
  s.add(out(dm, 'On my way', ago(8), SendState.delivered, peer: maria));
  s.setLastRead(dm, ago(8));
  s.add(inb(dm, maria, 'Bring the cooler pls', ago(3)));
  s.add(inb(dm, maria, 'and ice', ago(3)));
  final g = dmConversation(garage);
  s.add(out(
      g, 'Door is shut', kNow.subtract(const Duration(days: 2)), SendState.sent,
      peer: garage));
  final x = dmConversation(stranger);
  s.add(inb(
      x, stranger, 'ok see you there', kNow.subtract(const Duration(days: 3))));
  s.setLastRead(x, kNow);
  s.setLastRead(g, kNow);
  for (var i = 0; i < 5; i++) {
    s.add(inb(
        kEveryone,
        i.isEven ? ferry : garage,
        i == 4 ? 'Ferry runs late today, last boat 6:40' : 'Radio check $i',
        ago(30 - i * 6)));
  }
}

/// Every send state in one thread (goldens).
void seedStates(MemoryMessageStore s) {
  s.setPetname(const Petname(maria, 'Maria'));
  final dm = dmConversation(maria);
  s.add(inb(dm, maria, 'Can you grab bait on the way?', ago(20)));
  var i = 19;
  for (final st in SendState.values) {
    s.add(out(dm, 'A message that is ${st.name}', ago(i--), st, peer: maria));
  }
  s.setLastRead(dm, kNow);
}

/// A controller on [b] with Messages open (full width by default).
DashController messagesController(FakeBackend b,
        {bool night = false,
        FakeSpeech? speech,
        MessageSettings? settings,
        DashSettings? dash}) =>
    controllerFor(b,
        app: kMessagesAppId,
        theme: night ? ThemeChoice.auto : ThemeChoice.day,
        settings: dash,
        speech: speech ?? FakeSpeech(),
        messageSettings: settings ?? MessageSettings.memory());

/// Lets broadcast streams deliver.
Future<void> flush() => Future<void>.delayed(Duration.zero);
