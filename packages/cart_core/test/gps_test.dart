import 'dart:async';
import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:cart_core/serial_link.dart' show SerialLinkSetupFailed;
import 'package:excar_driver/excar_driver.dart'
    show ExcarControllerConfig, SerialLink;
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
    test(
        'review 2026-12-14: a fix 4.2 s old when delivered is stamped that '
        'old and lost 0.8 s later; the receiver clock is never used', () {
      fakeAsync((async) {
        final clock = async.getClock(DateTime(2026, 12, 7, 14));
        final bus = VehicleBus();
        final rx = FakeReceiver();
        GpsBusSource(rx, bus.claimWriter(), clock: clock.now).start();
        // The receiver's time is real (GPS) time, a week ahead of the
        // dash's stopped clock.
        rx.emit(LocationFix(
            lat: 33.4,
            lon: -84.6,
            at: DateTime(2026, 12, 14, 14),
            ageAtReceipt: const Duration(milliseconds: 4200)));
        expect(bus.value(Keys.gpsFix), isTrue);
        expect(bus.latest(Keys.gpsLat)!.timestamp,
            clock.now().subtract(const Duration(milliseconds: 4200)));
        async.elapse(const Duration(milliseconds: 700));
        expect(bus.value(Keys.gpsFix), isTrue);
        async.elapse(const Duration(milliseconds: 200));
        expect(bus.value(Keys.gpsFix), isFalse);
      });
    });

    test('review 2026-12-14: a fix older than lostAfter on delivery is no fix',
        () {
      fakeAsync((async) {
        final clock = async.getClock(DateTime(2026, 12, 14, 14));
        final bus = VehicleBus();
        final rx = FakeReceiver();
        GpsBusSource(rx, bus.claimWriter(), clock: clock.now).start();
        rx.emit(LocationFix(
            lat: 33.4,
            lon: -84.6,
            at: clock.now(),
            ageAtReceipt: const Duration(seconds: 6)));
        expect(bus.value(Keys.gpsFix), isFalse);
        expect(bus.latest(Keys.gpsLat), isNull);
      });
    });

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

    test(
        'review 2026-12-14 (Codex probe): a link that opens during stop and '
        'fails to close keeps the stop from succeeding until it closes',
        () async {
      final opening = Completer<SerialLink>();
      final link = _StubbornLink();
      var connecting = false;
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.live),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          serialConnector: SerialConnector(() {
            connecting = true;
            return opening.future;
          }));
      core.start();
      await pumpEventQueue();
      expect(connecting, isTrue, reason: 'the open is under way');
      final stopping = core.stop();
      // The connector answers after stop began.
      opening.complete(link);
      await expectLater(stopping, throwsA(isA<StateError>()),
          reason: 'the port may still be held');
      expect(link.closed, isFalse);
      await expectLater(core.stop(), throwsA(isA<StateError>()),
          reason: 'still held: a retry fails too');
      link.busy = false;
      await core.stop(); // now it closes
      expect(link.closed, isTrue);
      final n = link.closes;
      await core.stop();
      expect(link.closes, n, reason: 'finished: no further closes');
    });

    test(
        'review 2026-12-14 (Codex probe): no reconnect while an old link '
        'may still hold the port; it resumes once that one closes', () async {
      final first = _StubbornLink();
      var opens = 0;
      var openedBeforeClose = false;
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.live),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          reconnectDelay: const Duration(milliseconds: 5),
          silentRetryDelay: const Duration(milliseconds: 5),
          controllerConfig: const ExcarControllerConfig(
              responseTimeout: Duration(milliseconds: 5)),
          serialConnector: SerialConnector(() async {
            if (++opens == 1) return first;
            if (!first.closed) openedBeforeClose = true;
            return _StubbornLink()..busy = false;
          }));
      addTearDown(() async {
        first.busy = false;
        await core.stop();
      });
      core.start();
      // Keep the port busy across several actual reconnect opportunities.
      // An early second open is a failure even if retries then stop.
      await waitFor(() => first.closes >= 4 || opens > 1,
          timeout: const Duration(seconds: 10),
          what: 'repeated attempts to release the busy port');
      expect(opens, 1, reason: 'held: no second open');
      expect(first.closed, isFalse);

      first.busy = false;
      await waitFor(() => opens > 1,
          timeout: const Duration(seconds: 10),
          what: 'reconnect after the port becomes available');
      expect(first.closed, isTrue);
      expect(openedBeforeClose, isFalse, reason: 'release precedes reopen');
    });

    test(
        'review 2026-12-14 (Codex probe): a port that failed setup and '
        'release is kept: no other open, stop fails until it closes', () async {
      final held = _StubbornLink();
      var opens = 0;
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.live),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          reconnectDelay: const Duration(milliseconds: 5),
          serialConnector: SerialConnector(() async {
            opens++;
            if (opens == 1) {
              throw SerialLinkSetupFailed(held, StateError('line setup'));
            }
            return _StubbornLink()..busy = false;
          }));
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(opens, 1, reason: 'held: no second open');
      expect(held.closes, greaterThan(0));
      await expectLater(core.stop(), throwsA(isA<StateError>()),
          reason: 'shutdown reports the unresolved release');
      held.busy = false;
      await core.stop();
      expect(held.closed, isTrue);
      expect(opens, 1);
    });

    test(
        'review 2026-12-14 (Codex probe): a stop during a successful close '
        'retry opens nothing new', () async {
      final gate = Completer<void>();
      final links = <_StubbornLink>[];
      var opens = 0;
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.live),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          reconnectDelay: const Duration(milliseconds: 5),
          serialConnector: SerialConnector(() async {
            opens++;
            if (links.isNotEmpty) {
              return _StubbornLink()..busy = false;
            }
            final l = _StubbornLink()..gate = gate.future;
            links.add(l);
            throw SerialLinkSetupFailed(l, StateError('line setup'));
          }));
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // The loop is now waiting on the old link's close retry.
      final l = links.single..busy = false;
      final stopping = core.stop();
      gate.complete();
      await stopping;
      expect(l.closed, isTrue);
      await pumpEventQueue();
      expect(opens, 1, reason: 'stop landed: no new open');
    });

    test(
        'review 2026-12-14 (Codex round 4): stop runs the connector release '
        'check and fails until it passes', () async {
      var held = true;
      var checks = 0;
      final core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.live),
          assets: assets,
          simCharger:
              SimulatedCharger(responseDelay: const Duration(milliseconds: 1)),
          reconnectDelay: const Duration(milliseconds: 5),
          serialConnector:
              SerialConnector(() async => throw StateError('open timed out'),
                  release: () async {
            checks++;
            if (held) throw StateError('late port still held');
          }));
      core.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await expectLater(core.stop(), throwsA(isA<StateError>()));
      held = false;
      await core.stop();
      expect(checks, 2);
      await core.stop();
      expect(checks, 2, reason: 'finished: not checked again');
    });

    test('a part that fails to stop: the rest still stop, a retry finishes',
        () async {
      final rx = _FailingStop();
      final sim =
          SimulatedCharger(responseDelay: const Duration(milliseconds: 1));
      final core = CartCore.create(
          config: const SourceConfig(),
          assets: assets,
          simCharger: sim,
          location: () => rx);
      core.start();
      // Two callers at once share the one stop.
      final a = core.stop(), b = core.stop();
      await expectLater(a, throwsA(isA<StateError>()));
      await expectLater(b, throwsA(isA<StateError>()));
      expect(rx.stops, 1);
      // The parts after GPS were not skipped by its failure (the last one,
      // the sim lights, is closed).
      expect(() => core.simLights!.toggle(), throwsStateError);
      // A second call retries only what did not stop, and then succeeds.
      await core.stop();
      expect(rx.stops, 2);
      await core.stop();
      expect(rx.stops, 2, reason: 'finished: nothing left to stop');
    });
  });
}

/// A receiver whose first stop fails.
class _FailingStop extends FakeReceiver {
  int stops = 0;
  @override
  Future<void> stop() async {
    stops++;
    if (stops == 1) throw StateError('receiver busy');
    await super.stop();
  }
}

/// A controller link whose close fails while [busy] (the handle may
/// still be open), as a USB port can.
class _StubbornLink implements SerialLink {
  bool busy = true;
  int closes = 0;
  bool closed = false;

  /// When set, a close waits for it before answering.
  Future<void>? gate;
  @override
  Future<void> close() async {
    closes++;
    final g = gate;
    if (g != null && !closed) await g;
    if (busy) throw StateError('port busy');
    closed = true;
  }

  @override
  Future<void> flush() async {}
  @override
  Future<Uint8List> read(
          {required Duration timeout, int maxBytes = 512}) async =>
      Uint8List(0);
  @override
  Future<void> write(Uint8List data) async {}
}
