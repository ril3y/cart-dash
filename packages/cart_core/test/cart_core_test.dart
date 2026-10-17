import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:lester_protocol/lester_protocol.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late CartAssets assets;
  setUpAll(() async => assets = await loadPackageAssets());

  test('drive scenario end to end: both sims feed the bus', () async {
    final sim =
        SimulatedCharger(responseDelay: const Duration(milliseconds: 1));
    final core = CartCore.create(
        config: const SourceConfig(),
        assets: assets,
        simCharger: sim,
        // Start mid-launch so the chip has something to say.
        simElapsed: () => const Duration(seconds: 5));
    core.start();
    final bus = core.bus;
    await waitFor(() => bus.text(Keys.ctrlLink) == 'connected',
        what: 'controller');
    await waitFor(() => bus.text(Keys.chargerLink) == 'ready', what: 'charger');
    await waitFor(() => bus.text(Keys.ctrlLimitReason) == 'Power limited',
        what: 'limit chip');
    expect(bus.number(Keys.speedMph), closeTo(12.8, 0.1));
    expect(bus.text(Keys.gear), 'F');
    expect(bus.latest(Keys.speedMph)!.quality, SignalQuality.sim);
    await waitFor(() => bus.text(Keys.chargerStage) == 'idle',
        what: 'charger idle');
    expect(bus.value(Keys.chargerAcPresent), anyOf(isNull, isFalse));
    expect(bus.value(Keys.bodyLights), isFalse);
    core.simLights!.toggle();
    expect(bus.value(Keys.bodyLights), isTrue);

    // Moving: charger commands are refused.
    expect(core.chargerCommands.blockedReason(ChargerCommand.start),
        'cart is moving');
    await core.stop();
  });

  test('charging scenario: commands are logged, never sent; release / reclaim',
      () async {
    final sim =
        SimulatedCharger(responseDelay: const Duration(milliseconds: 1));
    final core = CartCore.create(
        config: const SourceConfig(scenario: SimScenario.charging),
        assets: assets,
        simCharger: sim,
        simChargeLength: const Duration(seconds: 100),
        simElapsed: () => const Duration(seconds: 60)); // absorb
    core.start();
    final bus = core.bus;
    await waitFor(() => bus.text(Keys.chargerStage) == 'absorb',
        what: 'absorb');
    await waitFor(() => bus.text(Keys.ctrlLink) == 'connected',
        what: 'controller');
    await waitFor(() => bus.number(Keys.speedMph) == 0, what: 'parked');
    expect(bus.number(Keys.chargerSocPct), inInclusiveRange(80, 97));
    expect(bus.text(Keys.gear), 'N');

    final cyclesBefore = sim.totalChargeCycles;
    for (final c in ChargerCommand.values) {
      expect(core.chargerCommands.blockedReason(c), isNull);
      await core.chargerCommands.execute(
          core.intentIssuer.confirm(c, heldFor: const Duration(seconds: 2)));
    }
    expect(core.chargerCommands.log, hasLength(3));
    expect(sim.totalChargeCycles, cyclesBefore, reason: 'stop never sent');
    expect(sim.clock, isNull, reason: 'clock never set');
    expect(sim.chargePhase, 1, reason: 'still in absorb');

    await core.releaseCharger();
    expect(core.chargerReleased, isTrue);
    expect(bus.text(Keys.chargerLink), 'released');
    expect(sim.linkState, LinkState.disconnected);
    expect(core.chargerCommands.blockedReason(ChargerCommand.stop),
        'charger released to the phone');
    core.reclaimCharger();
    await waitFor(() => bus.text(Keys.chargerLink) == 'ready',
        what: 'reclaimed');
    expect(bus.value(Keys.chargerReleased), isFalse);
    await core.stop();
  });

  test('modes that are not wired yet fail at create time', () {
    expect(
        () => CartCore.create(
            config: const SourceConfig(excar: SourceMode.live), assets: assets),
        throwsUnsupportedError);
    expect(
        () => CartCore.create(
            config: const SourceConfig(charger: SourceMode.replay),
            assets: assets),
        throwsUnsupportedError);
    expect(
        () => CartCore.create(
            config: const SourceConfig(excar: SourceMode.bridge),
            assets: assets),
        throwsArgumentError,
        reason: 'bridge needs a connector');
    expect(
        () => CartCore.create(
            config: const SourceConfig(charger: SourceMode.live),
            assets: assets),
        throwsArgumentError,
        reason: 'live charger needs a transport');
  });

  test('the bus writer is already claimed by the core', () {
    final core = CartCore.create(config: const SourceConfig(), assets: assets);
    expect(core.bus.claimWriter, throwsStateError);
  });
}
