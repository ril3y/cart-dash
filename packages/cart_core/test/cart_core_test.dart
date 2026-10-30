import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:excar_driver/excar_driver.dart' show SerialLink;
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
    var now = DateTime.now();
    final sim =
        SimulatedCharger(responseDelay: const Duration(milliseconds: 1));
    final core = CartCore.create(
        config: const SourceConfig(scenario: SimScenario.charging),
        assets: assets,
        simCharger: sim,
        simChargeLength: const Duration(seconds: 100),
        clock: () => now,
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
      final hold = core.intentIssuer.beginHold(c);
      // Releasing at once is refused: the issuer times the hold itself.
      expect(() => core.intentIssuer.release(hold),
          throwsA(isA<IntentRejected>()));
    }
    for (final c in ChargerCommand.values) {
      final hold = core.intentIssuer.beginHold(c);
      now = now.add(IntentIssuer.minHold);
      await core.chargerCommands.execute(core.intentIssuer.release(hold));
    }
    expect(core.chargerCommands.log, hasLength(2));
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

  test('released before start: the new core never connects to the charger',
      () async {
    final sim =
        SimulatedCharger(responseDelay: const Duration(milliseconds: 1));
    final core = CartCore.create(
        config: const SourceConfig(), assets: assets, simCharger: sim);
    await core.releaseCharger();
    core.start();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(core.chargerReleased, isTrue);
    expect(core.bus.value(Keys.chargerReleased), isTrue);
    expect(core.bus.text(Keys.chargerLink), 'released');
    expect(sim.linkState, LinkState.disconnected);
    core.reclaimCharger();
    await waitFor(() => core.bus.text(Keys.chargerLink) == 'ready',
        what: 'reclaimed');
    await core.stop();
  });

  // EXCAR `live` used to be unwired (UnsupportedError); since the app's
  // USB-serial link (1c287d4) it is wired and, like bridge, needs the
  // app's connector. Charger replay is still not wired.
  test('unwired modes, and modes missing their connector, fail at create', () {
    expect(
        () => CartCore.create(
            config: const SourceConfig(excar: SourceMode.live), assets: assets),
        throwsA(isA<ArgumentError>()
            .having((e) => e.message, 'message', contains('serialConnector'))),
        reason: "live controller needs the app's serial connector");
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

  group('stop() while the controller link is opening or connecting', () {
    for (final ms in [0, 1, 5, 20, 60]) {
      test('sim: stop() $ms ms after start() returns and polling ends',
          () async {
        final core =
            CartCore.create(config: const SourceConfig(), assets: assets);
        core.start();
        if (ms > 0) await Future<void>.delayed(Duration(milliseconds: ms));
        await core.stop().timeout(const Duration(seconds: 3));
        final at = core.bus.latest(Keys.speedMph)?.timestamp;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(core.bus.latest(Keys.speedMph)?.timestamp, at,
            reason: 'no polling after stop');
        expect(core.bus.text(Keys.ctrlLink), anyOf(isNull, 'off'));
        // A stopped core does not come back.
        core.start();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(core.bus.latest(Keys.speedMph)?.timestamp, at);
      });
    }

    test('real controller: no simulated GPS or lights reach the bus', () async {
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.bridge),
          assets: assets,
          bridgeConnector: BridgeConnector((h, p) async => _ClosableLink()));
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(core.bus.latest(Keys.gpsFix)?.value, isFalse);
      expect(core.bus.latest(Keys.gpsFix)?.source, 'gps.none');
      expect(core.bus.latest(Keys.gpsLat), isNull);
      expect(core.bus.latest(Keys.bodyLights), isNull);
      expect(core.simLights, isNull);
      await core.stop();
    });

    test("the owner's headlight input: selected, switched off, back", () async {
      final ill = _FakeLights();
      final lights = SelectableLightsInput();
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.bridge),
          assets: assets,
          lights: lights,
          bridgeConnector: BridgeConnector((h, p) async => _ClosableLink()));
      core.start();
      expect(core.bus.latest(Keys.bodyLights), isNull, reason: 'not sensed');
      lights.select(ill);
      expect(core.bus.latest(Keys.bodyLights), isNull, reason: 'no reading');
      ill.emit(true);
      expect(core.bus.value(Keys.bodyLights), isTrue);
      expect(core.bus.latest(Keys.bodyLights)!.source, 'hu.ill');
      lights.select(null);
      expect(core.bus.latest(Keys.bodyLights)!.value, isNull,
          reason: 'Not sensed: unknown, so no telltale');
      ill.emit(false);
      expect(core.bus.latest(Keys.bodyLights)!.value, isNull);
      lights.select(ill);
      expect(core.bus.value(Keys.bodyLights), isFalse);
      expect(core.simLights, isNull);
      await core.stop();
    });

    test('simulated controller keeps the simulated GPS and lights', () async {
      final core =
          CartCore.create(config: const SourceConfig(), assets: assets);
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(core.bus.latest(Keys.gpsFix)?.source, 'gps.sim');
      expect(core.bus.latest(Keys.bodyLights)?.value, isFalse);
      expect(core.simLights, isNotNull);
      await core.stop();
    });

    test('bridge: stop() while the connect is still pending', () async {
      final pending = Completer<SerialLink>();
      var opened = 0;
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.bridge),
          assets: assets,
          bridgeConnector: BridgeConnector((h, p) {
            opened++;
            return pending.future;
          }));
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(opened, 1);
      final stopped = core.stop();
      // The connect completes only after stop() was called.
      final link = _ClosableLink();
      pending.complete(link);
      await stopped.timeout(const Duration(seconds: 3));
      expect(link.closed, isTrue, reason: 'late link closed, never polled');
      expect(link.writes, 0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(opened, 1, reason: 'no reconnect after stop');
    });

    test('bridge: stop() mid-connect closes the link so connect fails fast',
        () async {
      final link = _ClosableLink(silent: true);
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.bridge),
          assets: assets,
          bridgeConnector: BridgeConnector((h, p) async => link));
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(link.writes, greaterThan(0), reason: 'GETINFO in flight');
      await core.stop().timeout(const Duration(seconds: 2));
      expect(link.closed, isTrue);
    });
  });
}

/// A link that never answers; records writes and close.
class _ClosableLink implements SerialLink {
  _ClosableLink({this.silent = true});
  final bool silent;
  int writes = 0;
  bool closed = false;

  @override
  Future<void> write(Uint8List data) async {
    if (closed) throw StateError('link closed');
    writes++;
  }

  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    if (closed) throw StateError('link closed');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (closed) throw StateError('link closed');
    return Uint8List(0);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async => closed = true;
}

class _FakeLights implements LightsInput {
  final _c = StreamController<bool?>.broadcast(sync: true);
  bool? _on;
  void emit(bool on) => _c.add(_on = on);
  @override
  Stream<bool?> get changes => _c.stream;
  @override
  bool? get current => _on;
  @override
  String get source => 'hu.ill';
  @override
  SignalQuality get quality => SignalQuality.live;
}
