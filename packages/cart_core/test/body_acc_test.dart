import 'dart:async';
import 'dart:io';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart' show bundledAssetSources;
import 'package:cart_log/cart_log.dart'
    show EndReasons, MemoryLogStore, TripDetector;
import 'package:cart_setup/cart_setup.dart';
import 'package:test/test.dart';

class _Wire implements AccInput {
  final events = StreamController<bool?>.broadcast(sync: true);
  @override
  bool? current = false;
  @override
  Stream<bool?> get changes => events.stream;
  @override
  String get source => 'headunit.test.acc';
  @override
  SignalQuality get quality => SignalQuality.live;

  void set(bool? next) {
    current = next;
    events.add(next);
  }
}

class _Broken extends _Wire {
  @override
  Stream<bool?> get changes => throw StateError('receiver unavailable');
}

class _DuringSeed extends _Wire {
  @override
  bool? get current {
    events.add(true);
    return false;
  }
}

void main() {
  const pack = PackSetup(
      chemistry: Chemistry.flooded,
      nominalV: 48,
      ratedAh: 200,
      usableFraction: 0.5,
      defaultWhPerMile: 200);
  late CartAssets assets;
  setUpAll(() async {
    final files = await bundledAssetSources();
    assets = await CartAssets.fromReader(
        (path) => File(files[path]!).readAsString());
  });
  CartCore build(AccWiring wiring, AccInput? wire, DateTime Function() clock) =>
      CartCore.create(
          setup: CartSetup(pack: pack, accWiring: wiring),
          assets: assets,
          config: const SourceConfig(),
          clock: clock,
          acc: wire);

  test('the head-unit key alone starts and ends a real trip', () async {
    var now = DateTime.utc(2026, 12, 15);
    final wire = _Wire();
    final core = build(AccWiring.followsKey, wire, () => now);
    final store = MemoryLogStore();
    final trips = TripDetector(store, keepMeters: 0);
    core.start();
    addTearDown(() async {
      await core.stop();
      await wire.events.close();
    });
    void tick() => trips.update(core.bus.latest, now);
    expect(core.bus.latest(Keys.ctrlKsiVoltage), isNull);
    expect(core.bus.latest(Keys.ctrlLink), isNull);
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isFalse);
    tick();
    wire.set(true);
    final signal = core.bus.latest(Keys.bodyAcc)!;
    expect(signal.source, wire.source);
    expect(signal.quality, SignalQuality.live);
    tick();
    final trip = trips.current!;
    expect(trip.sim, isFalse);
    expect(trip.startKnown, isTrue);
    now = now.add(const Duration(minutes: 2));
    tick();
    wire.set(false);
    tick();
    now = now.add(const Duration(seconds: 5));
    tick();
    expect(trips.current, isNull);
    expect(store.session(trip.id!)!.endReason, EndReasons.keyOff);
  });

  test('a running simulated controller or charger excludes the physical key',
      () async {
    for (final setup in [
      CartSetup(
          pack: pack,
          controller: ControllerSetup.excar(pack: 'main'),
          accWiring: AccWiring.followsKey),
      const CartSetup(
          pack: pack,
          charger: ChargerSetup(kind: ChargerKind.lester, pack: 'main'),
          accWiring: AccWiring.followsKey),
    ]) {
      final wire = _Wire()..current = true;
      final core = CartCore.create(
          setup: setup, assets: assets, config: const SourceConfig(), acc: wire)
        ..start();
      try {
        expect(core.controllerActive || core.chargerActive, isTrue);
        expect(wire.events.hasListener, isFalse);
        wire.set(true);
        expect(core.bus.latest(Keys.bodyAcc), isNull);
        expect(core.compositionIssues, isEmpty);
      } finally {
        await core.stop();
        await wire.events.close();
      }
    }
  });

  test('unknown and constant wiring never subscribe or publish ACC', () async {
    for (final wiring in [AccWiring.unknown, AccWiring.constant]) {
      final wire = _Wire();
      final core = build(wiring, wire, DateTime.now)..start();
      try {
        expect(wire.events.hasListener, isFalse);
        wire.set(true);
        expect(core.bus.latest(Keys.bodyAcc), isNull);
        expect(core.compositionIssues, isEmpty);
      } finally {
        await core.stop();
        await wire.events.close();
      }
    }
  });

  test('lost, disconnected and stopped inputs withdraw their last reading',
      () async {
    final wire = _Wire()..current = true;
    final core = build(AccWiring.followsKey, wire, DateTime.now)..start();
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isTrue);
    wire.events.addError(StateError('receiver lost'));
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isNull);
    expect(core.compositionIssues, contains('Head unit ACC input unavailable'));
    wire.set(false);
    wire.set(null);
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isNull);
    wire.set(true);
    await core.stop();
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isNull);
    expect(wire.events.hasListener, isFalse);
    wire.set(false);
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isNull);
    await wire.events.close();
  });

  test('a pending initial ACC seed is silent, a delivered null reports loss',
      () async {
    final wire = _Wire()..current = null;
    final core = build(AccWiring.followsKey, wire, DateTime.now)..start();
    expect(core.compositionIssues, isEmpty);
    expect(core.bus.latest(Keys.bodyAcc), isNull);
    wire.set(null);
    expect(core.compositionIssues, contains('Head unit ACC input unavailable'));
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isNull);
    wire.set(false);
    expect(core.compositionIssues, isEmpty);
    await wire.events.close();
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isNull);
    expect(core.compositionIssues, contains('Head unit ACC input unavailable'));
    await core.stop();
  });

  test('an observation arriving during the seed wins', () async {
    final wire = _DuringSeed();
    final core = build(AccWiring.followsKey, wire, DateTime.now)..start();
    expect(core.bus.latest(Keys.bodyAcc)!.asBool, isTrue);
    await core.stop();
    await wire.events.close();
  });

  test('missing or broken input is reported and startup continues', () async {
    final broken = _Broken();
    for (final wire in [null, broken]) {
      final core = build(AccWiring.followsKey, wire, DateTime.now)..start();
      expect(
          core.compositionIssues, contains('Head unit ACC input unavailable'));
      expect(core.bus.latest(Keys.bodyAcc)?.asBool, isNull);
      await core.stop();
    }
    await broken.events.close();
  });
}
