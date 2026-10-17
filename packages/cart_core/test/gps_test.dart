import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:fake_async/fake_async.dart';
import 'package:lester_protocol/lester_protocol.dart' show SimulatedCharger;
import 'package:test/test.dart';

import 'helpers.dart';

/// A receiver the test drives by hand.
class FakeReceiver implements LocationSource {
  final _c = StreamController<LocationFix?>.broadcast(sync: true);
  bool started = false, stopped = false;
  @override
  LocationFix? current;
  @override
  Stream<LocationFix?> get fixes => _c.stream;
  @override
  String get source => 'gps.fake';
  @override
  bool simulated = false;
  @override
  void start() => started = true;
  @override
  Future<void> stop() async {
    stopped = true;
    await _c.close();
  }

  void emit(LocationFix? f) => _c.add(current = f);
}

void main() {
  group('GpsBusSource', () {
    test('mirrors fixes onto gps.*; gps.fix only on change', () {
      fakeAsync((async) {
        final clock = async.getClock(DateTime(2026, 10, 17, 14));
        final bus = VehicleBus();
        final rx = FakeReceiver();
        final src = GpsBusSource(rx, bus.claimWriter(), clock: clock.now);
        src.start();
        expect(rx.started, isTrue);
        expect(bus.value(Keys.gpsFix), isFalse);
        final lostAt = bus.latest(Keys.gpsFix)!.timestamp;

        async.elapse(const Duration(seconds: 2));
        rx.emit(LocationFix(
            lat: 33.4,
            lon: -84.6,
            headingDeg: 90,
            speedMps: 4.4704,
            accuracyM: 5,
            at: clock.now()));
        expect(bus.value(Keys.gpsFix), isTrue);
        expect(bus.latest(Keys.gpsFix)!.timestamp.isAfter(lostAt), isTrue);
        expect(bus.value(Keys.gpsLat), 33.4);
        expect(bus.value(Keys.gpsLon), -84.6);
        expect(bus.value(Keys.gpsHeadingDeg), 90);
        expect(bus.number(Keys.gpsSpeedMph), closeTo(10, 1e-9));
        expect(bus.value(Keys.gpsAccuracyM), 5);
        expect(bus.latest(Keys.gpsLat)!.quality, SignalQuality.live);
        expect(bus.latest(Keys.gpsLat)!.source, 'gps.fake');
        expect(bus.latest(Keys.gpsLat)!.unit, '°');

        // A second fix does not re-stamp gps.fix.
        final fixAt = bus.latest(Keys.gpsFix)!.timestamp;
        async.elapse(const Duration(seconds: 1));
        rx.emit(LocationFix(lat: 33.41, lon: -84.6, at: clock.now()));
        expect(bus.latest(Keys.gpsFix)!.timestamp, fixAt);
        expect(bus.value(Keys.gpsHeadingDeg), isNull);

        // The receiver says it lost the fix: last position stays.
        rx.emit(null);
        expect(bus.value(Keys.gpsFix), isFalse);
        expect(bus.value(Keys.gpsLat), 33.41);
      });
    });

    test('silence for 5 s is a loss; the position then ages out to stale', () {
      fakeAsync((async) {
        final clock = async.getClock(DateTime(2026, 10, 17, 14));
        final bus = VehicleBus();
        final w = bus.claimWriter();
        final rx = FakeReceiver()..simulated = true;
        GpsBusSource(rx, w, clock: clock.now).start();
        rx.emit(LocationFix(lat: 1, lon: 2, at: clock.now()));
        expect(bus.latest(Keys.gpsLat)!.quality, SignalQuality.sim);
        async.elapse(const Duration(seconds: 4));
        w.sweepStale(clock.now());
        expect(bus.value(Keys.gpsFix), isTrue);
        expect(bus.latest(Keys.gpsLat)!.isStale, isFalse);
        async.elapse(const Duration(seconds: 2));
        w.sweepStale(clock.now());
        expect(bus.value(Keys.gpsFix), isFalse);
        expect(bus.latest(Keys.gpsLat)!.isStale, isTrue);
        expect(bus.latest(Keys.gpsLon)!.isStale, isTrue);
        // gps.fix itself is event-driven: never swept.
        expect(bus.latest(Keys.gpsFix)!.isStale, isFalse);
      });
    });

    test('stop stops the receiver', () async {
      final rx = FakeReceiver();
      final src = GpsBusSource(rx, VehicleBus().claimWriter())..start();
      await src.stop();
      expect(rx.stopped, isTrue);
    });
  });

  group('CartCore', () {
    late CartAssets assets;
    setUpAll(() async => assets = await loadPackageAssets());

    test('the sim loop runs at drive.speed_mph so map and speed agree',
        () async {
      final core = CartCore.create(
          config: const SourceConfig(),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          // Mid-scenario: moving.
          simElapsed: () => const Duration(seconds: 20));
      core.start();
      final bus = core.bus;
      await waitFor(() =>
          bus.value(Keys.gpsFix) == true &&
          (bus.number(Keys.speedMph) ?? 0) > 1 &&
          (bus.number(Keys.gpsSpeedMph) ?? 0) > 1);
      expect(bus.latest(Keys.gpsLat)!.source, 'gps.sim');
      expect(bus.number(Keys.gpsSpeedMph),
          closeTo(bus.number(Keys.speedMph)!.abs(), 3));
      await core.stop();
    });

    test('an injected receiver replaces the sim and is stopped with the core',
        () async {
      final rx = FakeReceiver();
      final core = CartCore.create(
          config: const SourceConfig(),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          location: () => rx);
      core.start();
      expect(rx.started, isTrue);
      rx.emit(LocationFix(lat: 10, lon: 20, at: DateTime.now()));
      expect(core.bus.value(Keys.gpsLat), 10);
      await core.stop();
      expect(rx.stopped, isTrue);
    });
  });
}
