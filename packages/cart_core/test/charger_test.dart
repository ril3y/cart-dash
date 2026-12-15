import 'package:cart_core/cart_core.dart';
import 'package:cart_core/src/charger_source.dart';
import 'package:cart_core/src/charging_script.dart';
import 'package:cart_core/src/lester_history.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';

ChargerStatus status(int phase, {int? post}) => ChargerStatus(
    chargePhase: phase,
    stateOfCharge: const StateOfCharge(50, true),
    minutesRemaining: 0,
    ampHoursInCharge: 0,
    acVoltage: null,
    batteryTempC: null,
    activeProfileNumber: null,
    minutesSinceLastCharge: null,
    postChargeState: post,
    at: DateTime.utc(2026));

void main() {
  group('chargerStage', () {
    test('phases and post-charge state', () {
      expect(chargerStage(status(-1)), 'idle');
      expect(chargerStage(status(0)), 'bulk');
      expect(chargerStage(status(1)), 'absorb');
      expect(chargerStage(status(2)), 'finish');
      expect(chargerStage(status(3)), 'phase 4');
      expect(chargerStage(status(2, post: 1)), 'equalize');
      expect(chargerStage(status(-1, post: 2)), 'balance');
    });
  });

  group('ChargingScript (pure frames)', () {
    final script = ChargingScript(SimulatedCharger());

    test('bulk -> absorb -> equalize -> done, SOC never falls', () {
      final stages = <ChargeStage>[];
      var lastSoc = 0;
      for (var i = 0; i <= 124; i++) {
        final f = script.at(i / 100);
        if (stages.isEmpty || stages.last != f.stage) stages.add(f.stage);
        expect(f.soc, greaterThanOrEqualTo(lastSoc), reason: 'at ${i / 100}');
        lastSoc = f.soc;
      }
      expect(stages, [
        ChargeStage.bulk,
        ChargeStage.absorb,
        ChargeStage.equalize,
        ChargeStage.done,
      ]);
      expect(script.at(0).soc, 35);
      expect(script.at(0.99).soc, 100);
    });

    test('values per stage', () {
      final bulk = script.at(0.2);
      expect((bulk.phase, bulk.amps, bulk.postChargeState), (0, 18.0, 0));
      final absorb = script.at(0.6);
      expect(absorb.phase, 1);
      expect(absorb.volts, inInclusiveRange(57.6, 58.8));
      expect(absorb.amps, lessThan(18));
      final eq = script.at(0.9);
      expect((eq.phase, eq.postChargeState, eq.volts), (2, 1, 62.4));
      final done = script.at(1.1);
      expect((done.phase, done.amps, done.soc), (-1, 0.0, 100));
      expect(script.at(1.3).stage, ChargeStage.bulk, reason: 'loops');
      expect(script.at(0.5).minutesRemaining, 240);
    });
  });

  group('ChargerBusSource on the simulator', () {
    late SimulatedCharger sim;
    late VehicleBus bus;
    late ChargerBusSource src;
    late ChargingScript script;
    var elapsed = Duration.zero;

    setUp(() async {
      sim = SimulatedCharger(
          responseDelay: const Duration(milliseconds: 1),
          heartbeatInterval: const Duration(milliseconds: 20));
      elapsed = Duration.zero;
      script = ChargingScript(sim,
          length: const Duration(seconds: 100), elapsed: () => elapsed)
        ..apply();
      bus = VehicleBus();
      src = ChargerBusSource(
          transport: sim,
          writer: bus.claimWriter(),
          mode: SourceMode.sim,
          pollInterval: const Duration(seconds: 30));
      src.start();
      await waitFor(() => bus.text(Keys.chargerLink) == 'ready',
          what: 'charger ready');
    });

    tearDown(() async {
      await src.dispose();
      await sim.dispose();
    });

    Future<void> at(double fraction) async {
      elapsed = Duration(milliseconds: (100000 * fraction).round());
      script.apply();
      // Retry while the session's own first poll is still in flight.
      for (var i = 0; i < 100 && await src.refresh() == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('charge reaches the bus through the protocol: stages and SOC',
        () async {
      final socs = <double>[];
      for (final (f, stage) in [
        (0.1, 'bulk'),
        (0.3, 'bulk'),
        (0.6, 'absorb'),
        (0.9, 'equalize'),
        (1.1, 'idle'),
      ]) {
        await at(f);
        expect(bus.text(Keys.chargerStage), stage, reason: 'at $f');
        socs.add(bus.number(Keys.chargerSocPct)!);
      }
      for (var i = 1; i < socs.length; i++) {
        expect(socs[i], greaterThanOrEqualTo(socs[i - 1]));
      }
      expect(socs.first, lessThan(60));
      expect(socs.last, 100);
      expect(bus.value(Keys.chargerCharging), isFalse);
      expect(bus.latest(Keys.chargerStage)!.quality, SignalQuality.sim);
      expect(bus.latest(Keys.chargerStage)!.source, 'charger.sim');
    });

    test('heartbeats carry live volts and amps (equalize at 62.4 V)', () async {
      await at(0.9);
      await waitFor(() => bus.number(Keys.chargerVolts) == 62.4,
          what: 'equalize voltage');
      expect(bus.number(Keys.chargerAmps), closeTo(2.7, 0.5));
      expect(bus.value(Keys.chargerAcPresent), isTrue);
      expect(bus.number(Keys.chargerMinutesLeft), 48);
      expect(bus.value(Keys.chargerCharging), isTrue);
    });

    test('release drops the link (values stale), reclaim takes it back',
        () async {
      await at(0.2);
      expect(bus.latest(Keys.chargerSocPct)!.isFresh, isTrue);
      await src.release();
      expect(src.released, isTrue);
      expect(bus.text(Keys.chargerLink), 'released');
      expect(bus.value(Keys.chargerReleased), isTrue);
      expect(sim.linkState, LinkState.disconnected);
      expect(bus.latest(Keys.chargerSocPct)!.isStale, isTrue);
      expect(bus.number(Keys.chargerSocPct), isNotNull,
          reason: 'last known value kept');
      src.reclaim();
      await waitFor(() => bus.text(Keys.chargerLink) == 'ready',
          what: 'ready again');
      expect(bus.value(Keys.chargerReleased), isFalse);
      await at(0.25);
      expect(bus.latest(Keys.chargerSocPct)!.isFresh, isTrue);
    });

    test(
        "history link: charging only from this connection's status, a "
        'charge ending counts, history read without writing', () async {
      await at(0.5);
      expect(src.charging, isTrue);
      final ended = src.chargesEnded;
      await at(1.1);
      expect(src.charging, isFalse);
      expect(src.chargesEnded, ended + 1);
      final h = LesterChargeHistory(src);
      expect(h.ready, isTrue);
      final base = await h.read(null);
      expect(base.coverage, HistoryCoverage.baseline);
      expect(base.nextCursor, contains('"n":12'));
      expect(sim.clock, isNull, reason: 'read only');

      await src.release();
      expect(src.charging, isNull);
      expect(h.ready, isFalse);
      src.reclaim();
      await waitFor(() => bus.text(Keys.chargerLink) == 'ready',
          what: 'ready again');
      await at(0.2);
      expect(src.charging, isTrue);
    });

    test('the session never sets the clock or sends a command', () async {
      await at(0.5);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(sim.clock, isNull, reason: 'no clock set on connect');
      expect(sim.totalChargeCycles, 12, reason: 'no stop command');
      expect(sim.profileSwitchingReads, 0);
    });
  });
}
