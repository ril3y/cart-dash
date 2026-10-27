// Live charger commands: the gate's live rules (Charger Link's), the send
// through the session's ChargerClient, and the effect check on the bus.
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/src/charger_command_link.dart';
import 'package:cart_core/src/charger_source.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A link that records sends; [onSend] / [onPoll] can publish the effect.
class FakeLink implements ChargerCommandLink {
  @override
  bool ready = true;
  final sent = <ChargerCommand>[];
  Object? sendError;
  void Function(ChargerCommand c)? onSend;
  void Function()? onPoll;
  int polls = 0;

  @override
  Future<void> send(ChargerCommand c) async {
    // Rethrows whatever the test injects, Errors and Exceptions alike.
    // ignore: only_throw_errors
    if (sendError != null) throw sendError!;
    sent.add(c);
    onSend?.call(c);
  }

  @override
  Future<void> poll() async {
    polls++;
    onPoll?.call();
  }
}

void main() {
  late FakeClock clock;
  late VehicleBus bus;
  late BusWriter writer;
  late FakeLink link;
  var released = false;
  var accepted = true;

  setUp(() {
    clock = FakeClock();
    bus = VehicleBus();
    writer = bus.claimWriter();
    link = FakeLink();
    released = false;
    accepted = true;
  });

  void put(String key, Object? v, {bool stale = false}) => writer.put(key, v,
      quality: stale ? SignalQuality.stale : SignalQuality.live,
      source: 'charger.live',
      at: clock.now());

  /// A charger on AC with a battery, [charging] or idle.
  void charger({required bool charging}) {
    put(Keys.chargerCharging, charging);
    put(Keys.chargerAcPresent, true);
    put(Keys.chargerVolts, 50.4);
    put(Keys.chargerLedFault, null);
  }

  ChargerCommandGate gate(
          {Duration verify = const Duration(milliseconds: 300)}) =>
      ChargerCommandGate(
          mode: SourceMode.live,
          bus: bus,
          chargerReleased: () => released,
          noticeAccepted: () => accepted,
          link: link,
          verifyTimeout: verify,
          clock: clock.now);

  ConfirmedIntent held(ChargerCommandGate g, ChargerCommand c) {
    final t = g.issuer.beginHold(c);
    clock.advance(const Duration(seconds: 2));
    return g.issuer.release(t);
  }

  group('live blockedReason (Charger Link rules)', () {
    test('ready charger: Start when idle, Stop when charging', () {
      final g = gate();
      charger(charging: false);
      expect(g.blockedReason(ChargerCommand.start), isNull);
      expect(g.blockedReason(ChargerCommand.stop), 'not charging');
      charger(charging: true);
      expect(g.blockedReason(ChargerCommand.start), 'already charging');
      expect(g.blockedReason(ChargerCommand.stop), isNull);
    });

    test('moving, released, notice and link come first, in that order', () {
      final g = gate();
      charger(charging: true);
      link.ready = false;
      accepted = false;
      released = true;
      put(Keys.speedMph, -0.5);
      expect(g.blockedReason(ChargerCommand.stop), 'cart is moving');
      put(Keys.speedMph, 0.0);
      expect(g.blockedReason(ChargerCommand.stop),
          'charger released to the phone');
      released = false;
      expect(g.blockedReason(ChargerCommand.stop),
          'accept the charger command notice first');
      expect(ChargerCommandGate.noticeReason,
          'accept the charger command notice first');
      accepted = true;
      expect(g.blockedReason(ChargerCommand.stop), 'charger link not ready');
      link.ready = true;
      expect(g.blockedReason(ChargerCommand.stop), isNull);
    });

    test('no fresh charger state: waiting', () {
      final g = gate();
      expect(g.blockedReason(ChargerCommand.start), 'waiting for the charger…');
      put(Keys.chargerCharging, true, stale: true);
      expect(g.blockedReason(ChargerCommand.stop), 'waiting for the charger…');
    });

    test('Start: needs AC, no fault (short ignored), a battery', () {
      final g = gate();
      charger(charging: false);
      put(Keys.chargerAcPresent, false);
      expect(
          g.blockedReason(ChargerCommand.start), 'the charger has no AC power');
      put(Keys.chargerAcPresent, true, stale: true);
      expect(
          g.blockedReason(ChargerCommand.start), 'the charger has no AC power');
      put(Keys.chargerAcPresent, true);
      put(Keys.chargerLedFault, 'batteryOverTemperature');
      expect(g.blockedReason(ChargerCommand.start),
          'the charger reports a fault: battery over temperature');
      put(Keys.chargerLedFault, 'short');
      expect(g.blockedReason(ChargerCommand.start), isNull);
      put(Keys.chargerVolts, 3.0);
      expect(g.blockedReason(ChargerCommand.start), 'no battery detected');
      put(Keys.chargerVolts, null);
      expect(g.blockedReason(ChargerCommand.start), 'waiting for the charger…');
    });
  });

  group('live execute', () {
    test('Stop: sent through the link, confirmed when charging ends', () async {
      final g = gate();
      charger(charging: true);
      link.onPoll = () => put(Keys.chargerCharging, false);
      final e = await g.execute(held(g, ChargerCommand.stop));
      expect(link.sent, [ChargerCommand.stop]);
      expect(link.polls, 1);
      expect(e.outcome, CommandOutcome.confirmed);
      expect(e.note, startsWith('confirmed: charging stopped'));
      expect(g.log.map((e) => e.outcome),
          [CommandOutcome.sent, CommandOutcome.confirmed]);
      expect(g.log.every((e) => e.mode == SourceMode.live), isTrue);
      expect(g.log.first.at, clock.now());
    });

    test('Start: confirmed when charging starts', () async {
      final g = gate();
      charger(charging: false);
      link.onSend = (_) => Timer(const Duration(milliseconds: 50),
          () => put(Keys.chargerCharging, true));
      final e = await g.execute(held(g, ChargerCommand.start));
      expect(link.sent, [ChargerCommand.start]);
      expect(e.outcome, CommandOutcome.confirmed);
      expect(e.note, startsWith('confirmed: charging started'));
    });

    test('no effect within the timeout: not confirmed, surfaced and logged',
        () async {
      final g = gate(verify: const Duration(milliseconds: 150));
      charger(charging: true);
      // A stale "false" (link dropping) does not count as the effect.
      link.onPoll = () => put(Keys.chargerCharging, false, stale: true);
      final f = g.execute(held(g, ChargerCommand.stop));
      expect(
          g.blockedReason(ChargerCommand.stop), 'checking the last command…');
      await expectLater(
          f,
          throwsA(isA<ChargerCommandFailed>()
              .having((e) => e.reason, 'reason', contains('not confirmed'))));
      expect(g.log.map((e) => e.outcome),
          [CommandOutcome.sent, CommandOutcome.notConfirmed]);
      expect(g.log.last.note, contains('charging stopped'));
      charger(charging: true);
      expect(g.blockedReason(ChargerCommand.stop), isNull,
          reason: 'a new try is allowed after the check ends');
    });

    test('a failed send is logged as failed and surfaced', () async {
      final g = gate();
      charger(charging: true);
      link.sendError = StateError('charger not connected');
      await expectLater(
          g.execute(held(g, ChargerCommand.stop)),
          throwsA(isA<ChargerCommandFailed>().having(
              (e) => e.reason, 'reason', 'not sent: charger not connected')));
      expect(g.log.single.outcome, CommandOutcome.failed);
      expect(link.sent, isEmpty);
    });

    test('blocked state refuses before anything is sent', () async {
      final g = gate();
      charger(charging: false);
      await expectLater(g.execute(held(g, ChargerCommand.stop)),
          throwsA(isA<IntentRejected>()));
      accepted = false;
      charger(charging: true);
      await expectLater(
          g.execute(held(g, ChargerCommand.stop)),
          throwsA(isA<IntentRejected>().having(
              (e) => e.reason, 'reason', ChargerCommandGate.noticeReason)));
      expect(link.sent, isEmpty);
      expect(g.log, isEmpty);
    });
  });

  group('live, end to end over SimulatedCharger', () {
    test('Stop then Start reach the charger and are confirmed on the bus',
        () async {
      final sim = SimulatedCharger(
          responseDelay: const Duration(milliseconds: 2),
          heartbeatInterval: const Duration(milliseconds: 50));
      final source = ChargerBusSource(
          transport: sim,
          writer: writer,
          mode: SourceMode.live,
          pollInterval: const Duration(seconds: 30));
      final g = ChargerCommandGate(
          mode: SourceMode.live,
          bus: bus,
          chargerReleased: () => source.released,
          noticeAccepted: () => true,
          link: source,
          verifyTimeout: const Duration(seconds: 5));
      source.start();
      await waitFor(
          () =>
              source.ready &&
              bus.value(Keys.chargerCharging) == true &&
              bus.value(Keys.chargerVolts) != null,
          what: 'charger ready and charging');
      expect(g.blockedReason(ChargerCommand.start), 'already charging');

      // The gate's clock is real here: wait out the hold.
      Future<ConfirmedIntent> realHold(ChargerCommand c) async {
        final t = g.issuer.beginHold(c);
        await Future<void>.delayed(IntentIssuer.minHold);
        return g.issuer.release(t);
      }

      final stop = await g.execute(await realHold(ChargerCommand.stop));
      expect(stop.outcome, CommandOutcome.confirmed);
      expect(sim.chargePhase, -1);
      expect(bus.value(Keys.chargerCharging), isFalse);

      await waitFor(() => g.blockedReason(ChargerCommand.start) == null,
          what: 'start allowed');
      final start = await g.execute(await realHold(ChargerCommand.start));
      expect(start.outcome, CommandOutcome.confirmed);
      expect(sim.chargePhase, greaterThanOrEqualTo(0));
      expect(g.log.map((e) => (e.command, e.outcome)), [
        (ChargerCommand.stop, CommandOutcome.sent),
        (ChargerCommand.stop, CommandOutcome.confirmed),
        (ChargerCommand.start, CommandOutcome.sent),
        (ChargerCommand.start, CommandOutcome.confirmed),
      ]);
      await source.dispose();
      await sim.dispose();
      await g.dispose();
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('sim mode never sends, even with a link', () async {
      final g = ChargerCommandGate(
          mode: SourceMode.sim,
          bus: bus,
          chargerReleased: () => false,
          link: link,
          clock: clock.now);
      final e = await g.execute(held(g, ChargerCommand.stop));
      expect(e.outcome, CommandOutcome.logged);
      expect(link.sent, isEmpty);
    });
  });
}
