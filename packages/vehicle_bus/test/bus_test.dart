import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

final t0 = DateTime.utc(2026, 10, 17, 12);

Signal sig(String key, Object? value,
        {SignalQuality q = SignalQuality.sim, DateTime? at}) =>
    Signal(
        key: key,
        value: value,
        unit: Keys.spec(key)?.unit,
        quality: q,
        timestamp: at ?? t0,
        source: 'test');

void main() {
  group('Signal', () {
    test('typed getters, stale copy, list values are frozen', () {
      final s = sig(Keys.speedMph, 12.5);
      expect(s.asDouble, 12.5);
      expect(s.asInt, 13);
      expect(s.asBool, isNull);
      expect(s.isFresh, isTrue);
      expect(s.unit, 'mph');
      final st = s.toStale();
      expect(st.quality, SignalQuality.stale);
      expect(st.timestamp, s.timestamp);
      expect(st.value, 12.5);
      final l = sig(Keys.alarmCodes, [23]);
      expect(() => l.asList!.add(1), throwsUnsupportedError);
      expect(l.sameReading(sig(Keys.alarmCodes, [23])), isTrue);
      expect(l.sameReading(sig(Keys.alarmCodes, [23, 22])), isFalse);
    });

    test('qualities', () {
      expect(SignalQuality.values.map((q) => q.name),
          ['live', 'stale', 'sim', 'replay']);
      expect(SignalQuality.stale.isFresh, isFalse);
      expect(SignalQuality.replay.isFresh, isTrue);
    });
  });

  group('Keys', () {
    test('every key is in a known namespace and unique', () {
      final seen = <String>{};
      for (final s in Keys.specs) {
        expect(Namespace.of(s.key), isNotNull, reason: s.key);
        expect(seen.add(s.key), isTrue, reason: 'duplicate ${s.key}');
      }
      for (final ns in Namespace.values) {
        expect(Keys.specs.any((s) => s.namespace == ns), isTrue,
            reason: 'no key in ${ns.name}');
      }
      expect(Namespace.of('thermal.x'), isNull);
      expect(Namespace.of('drive'), isNull);
    });

    test('the keys the dash needs exist', () {
      for (final k in [
        'drive.speed_mph',
        'pack.voltage',
        'pack.soc_pct',
        'charger.stage',
        'charger.soc_pct',
        'ctrl.limit_reason',
        'body.lights',
        'fault.alarm_names',
        'gps.lat',
        'gps.lon',
        'gps.fix',
      ]) {
        expect(Keys.spec(k), isNotNull, reason: k);
      }
    });

    test('pattern matching', () {
      expect(Keys.matching('body.*'), ['body.lights', 'body.acc']);
      expect(Keys.matching('drive.speed_mph'), ['drive.speed_mph']);
      expect(Keys.matching('drive.nope'), isEmpty);
      expect(Keys.matches('charger.*', 'charger.volts'), isTrue);
      expect(Keys.matches('charger.*', 'ctrl.link'), isFalse);
    });
  });

  group('scopes', () {
    test('manifest ids parse; unknown ones are rejected', () {
      final s = ScopeSet.parse(['vehicle.drive.read', 'charger.status.read']);
      expect(s.ids, ['charger.status.read', 'vehicle.drive.read']);
      expect(() => ScopeSet.parse(['vehicle.drive.write']),
          throwsA(isA<UnknownScopeException>()));
      expect(() => Scope.parse('raw.serial'),
          throwsA(isA<UnknownScopeException>()));
    });

    test('no scope id implies writing anything', () {
      for (final s in Scope.values) {
        expect(s.id, endsWith('.read'));
      }
    });

    test('grants and rate caps', () {
      final drive = ScopeSet([Scope.driveRead]);
      expect(drive.allows(Keys.speedMph), isTrue);
      expect(drive.allows(Keys.packVoltage), isFalse);
      expect(drive.rateCapFor(Keys.speedMph), 10);
      expect(drive.rateCapFor(Keys.packVoltage), 0);
      final faults = ScopeSet([Scope.faultsRead]);
      expect(faults.allows(Keys.ctrlLimitReason), isTrue);
      expect(faults.allows(Keys.ctrlIgbtTempC), isFalse);
      expect(faults.resolve('fault.*'), hasLength(4));
      final location = ScopeSet([Scope.locationRead]);
      expect(location.resolve('gps.*'), hasLength(6));
      expect(location.rateCapFor(Keys.gpsLat), 5);
      expect(location.allows(Keys.speedMph), isFalse);
      expect(() => faults.resolve('ctrl.*'), throwsA(isA<ScopeViolation>()));
      expect(() => faults.resolve('ctrl.nope'), throwsArgumentError);
      final thermal = ScopeSet([Scope.thermalRead]);
      expect(thermal.allows(Keys.ctrlMotorTempC), isTrue);
      expect(thermal.allows(Keys.ctrlLink), isFalse);
      // Two scopes granting the same key: the higher cap counts.
      expect(
          ScopeSet([Scope.thermalRead, Scope.ctrlRead])
              .rateCapFor(Keys.ctrlMotorTempC),
          5);
    });
  });

  group('accessory, relay and mesh keys', () {
    test('every catalog id has a readback and a source key', () {
      for (final id in Keys.accessoryIds) {
        expect(Keys.spec(Keys.accessory(id))?.kind, ValueKind.boolean);
        expect(Keys.spec(Keys.accessorySource(id))?.kind, ValueKind.text);
        expect(
            Keys.spec(Keys.accessory(id))?.maxAge, const Duration(seconds: 15));
      }
      expect(Keys.accessory('light.high_beam'), 'accessory.light.high_beam');
    });

    test('the read scopes grant state and summary, never bodies', () {
      final acc = ScopeSet([Scope.accessoryRead]);
      expect(
          acc.resolve('accessory.*'), hasLength(2 * Keys.accessoryIds.length));
      expect(acc.allows(Keys.relayLink), isTrue);
      expect(acc.allows(Keys.meshUnread), isFalse);
      expect(acc.rateCapFor(Keys.accessory('horn')), 2);
      final mesh = ScopeSet.parse(['mesh.summary.read']);
      expect(mesh.resolve('mesh.*'), [
        Keys.meshLink,
        Keys.meshUnread,
        Keys.meshUnreadBroadcast,
        Keys.meshLastSender,
        Keys.meshPeers,
      ]);
      expect(mesh.allows(Keys.accessory('horn')), isFalse);
      // A summary only: nothing that could carry a message body.
      for (final k in Keys.matching('mesh.*')) {
        expect(k, isNot(matches(RegExp('body|text|message'))));
      }
    });
  });

  group('VehicleBus', () {
    test('one writer only', () {
      final bus = VehicleBus();
      bus.claimWriter();
      expect(bus.claimWriter, throwsStateError);
    });

    test('unknown keys and wrong types are refused', () {
      final w = VehicleBus().claimWriter();
      expect(() => w.publish(sig('drive.warp_factor', 9)), throwsArgumentError);
      expect(() => w.publish(sig(Keys.speedMph, 'fast')), throwsArgumentError);
      expect(() => w.publish(sig(Keys.bodyLights, 1)), throwsArgumentError);
      w.publish(sig(Keys.ctrlLimitReason, null)); // null = nothing limits
    });

    test('latest and scoped snapshot', () {
      final bus = VehicleBus();
      final w = bus.claimWriter();
      w.put(Keys.speedMph, 10.0,
          quality: SignalQuality.sim, source: 'excar.sim', at: t0);
      w.put(Keys.chargerVolts, 51.0,
          quality: SignalQuality.sim, source: 'charger.sim', at: t0);
      expect(bus.latest(Keys.speedMph)!.asDouble, 10.0);
      expect(bus.latest(Keys.speedMph)!.unit, 'mph');
      expect(bus.snapshot().keys, hasLength(2));
      expect(bus.snapshot(scopes: ScopeSet([Scope.chargerRead])).keys,
          [Keys.chargerVolts]);
    });

    test('subscribing outside the granted scopes throws', () {
      final bus = VehicleBus();
      expect(
          () => bus.subscribe(['pack.*'], scopes: ScopeSet([Scope.driveRead])),
          throwsA(isA<ScopeViolation>()));
      expect(() => bus.subscribe(['drive.*'], maxHz: 0), throwsArgumentError);
    });

    test('rate is min(requested, scope caps, 10 Hz)', () {
      final bus = VehicleBus();
      expect(bus.subscribe(['drive.*'], maxHz: 50).effectiveHz, 10);
      expect(bus.subscribe(['drive.*'], maxHz: 4).effectiveHz, 4);
      expect(
          bus.subscribe(['drive.speed_mph', 'charger.volts'],
              scopes:
                  ScopeSet([Scope.driveRead, Scope.chargerRead])).effectiveHz,
          2);
      expect(bus.subscribe(['drive.*'], maxHz: 4).period,
          const Duration(milliseconds: 250));
    });

    test('throttles to <= 10 Hz and coalesces (newest wins)', () {
      fakeAsync((fa) {
        final bus = VehicleBus();
        final w = bus.claimWriter();
        final batches = <SignalBatch>[];
        bus.subscribe(['drive.*']).batches.listen(batches.add);
        // Publish at 100 Hz for 1 s.
        for (var i = 0; i < 100; i++) {
          w.put(Keys.speedMph, i.toDouble(),
              quality: SignalQuality.sim,
              source: 't',
              at: t0.add(Duration(milliseconds: 10 * i)));
          fa.elapse(const Duration(milliseconds: 10));
        }
        fa.elapse(const Duration(milliseconds: 200));
        expect(batches.length, inInclusiveRange(10, 11));
        expect(batches.first[Keys.speedMph]!.asDouble, 0,
            reason: 'leading edge delivers at once');
        expect(batches.last[Keys.speedMph]!.asDouble, 99,
            reason: 'newest value is never lost');
      });
    });

    test('per-subscriber rates are independent', () {
      fakeAsync((fa) {
        final bus = VehicleBus();
        final w = bus.claimWriter();
        var fast = 0, slow = 0;
        bus.subscribe(['drive.speed_mph']).batches.listen((_) => fast++);
        bus
            .subscribe(['drive.speed_mph'], maxHz: 2)
            .batches
            .listen((_) => slow++);
        for (var i = 0; i < 200; i++) {
          w.put(Keys.speedMph, i.toDouble(),
              quality: SignalQuality.sim, source: 't', at: t0);
          fa.elapse(const Duration(milliseconds: 10));
        }
        fa.elapse(const Duration(seconds: 1));
        expect(fast, inInclusiveRange(20, 21));
        expect(slow, inInclusiveRange(4, 5));
      });
    });

    test('unchanged values do not wake subscribers; replayLatest', () {
      fakeAsync((fa) {
        final bus = VehicleBus();
        final w = bus.claimWriter();
        w.put(Keys.bodyLights, false,
            quality: SignalQuality.sim, source: 't', at: t0);
        final got = <SignalBatch>[];
        bus.subscribe(['body.*']).batches.listen(got.add);
        fa.flushMicrotasks();
        expect(got.single[Keys.bodyLights]!.asBool, isFalse);
        for (var i = 0; i < 5; i++) {
          w.put(Keys.bodyLights, false,
              quality: SignalQuality.sim, source: 't', at: t0);
          fa.elapse(const Duration(seconds: 1));
        }
        expect(got, hasLength(1));
        w.put(Keys.bodyLights, true,
            quality: SignalQuality.sim, source: 't', at: t0);
        fa.elapse(const Duration(seconds: 1));
        expect(got, hasLength(2));
        final quiet = <SignalBatch>[];
        bus
            .subscribe(['body.*'], replayLatest: false)
            .batches
            .listen(quiet.add);
        fa.elapse(const Duration(seconds: 1));
        expect(quiet, isEmpty);
      });
    });

    test('subscribers only see their keys', () {
      fakeAsync((fa) {
        final bus = VehicleBus();
        final w = bus.claimWriter();
        final got = <String>[];
        bus.subscribe(['charger.*']).signals.listen((s) => got.add(s.key));
        w.put(Keys.speedMph, 3.0,
            quality: SignalQuality.sim, source: 't', at: t0);
        w.put(Keys.chargerAmps, 18.0,
            quality: SignalQuality.sim, source: 't', at: t0);
        fa.elapse(const Duration(seconds: 1));
        expect(got, [Keys.chargerAmps]);
      });
    });

    test('cancel stops delivery and frees the subscriber', () {
      fakeAsync((fa) {
        final bus = VehicleBus();
        final w = bus.claimWriter();
        final got = <SignalBatch>[];
        final sub = bus.subscribe(['drive.*']);
        sub.batches.listen(got.add);
        expect(bus.subscriberCount, 1);
        unawaited(sub.cancel());
        w.put(Keys.speedMph, 1.0,
            quality: SignalQuality.sim, source: 't', at: t0);
        fa.elapse(const Duration(seconds: 1));
        expect(got, isEmpty);
        expect(bus.subscriberCount, 0);
      });
    });

    test('sweepStale ages values out by key (fast 1 s, slow 5 s, events never)',
        () {
      final bus = VehicleBus();
      final w = bus.claimWriter();
      for (final (k, v) in [
        (Keys.speedMph, 10.0),
        (Keys.packSocPct, 80.0),
        (Keys.bodyLights, true),
      ]) {
        w.put(k, v, quality: SignalQuality.live, source: 't', at: t0);
      }
      expect(w.sweepStale(t0.add(const Duration(milliseconds: 900))), 0);
      expect(w.sweepStale(t0.add(const Duration(seconds: 2))), 1);
      expect(bus.latest(Keys.speedMph)!.quality, SignalQuality.stale);
      expect(bus.latest(Keys.speedMph)!.asDouble, 10.0,
          reason: 'stale keeps the last good value');
      expect(bus.latest(Keys.packSocPct)!.isFresh, isTrue);
      expect(w.sweepStale(t0.add(const Duration(seconds: 6))), 1);
      expect(w.sweepStale(t0.add(const Duration(days: 1))), 0);
      expect(bus.latest(Keys.bodyLights)!.isFresh, isTrue);
    });

    test('markStale by source or namespace', () {
      final bus = VehicleBus();
      final w = bus.claimWriter();
      w.put(Keys.speedMph, 1.0,
          quality: SignalQuality.sim, source: 'excar.sim', at: t0);
      w.put(Keys.chargerAmps, 1.0,
          quality: SignalQuality.sim, source: 'charger.sim', at: t0);
      expect(w.markStale(source: 'charger.sim'), 1);
      expect(bus.latest(Keys.chargerAmps)!.isStale, isTrue);
      expect(bus.latest(Keys.speedMph)!.isStale, isFalse);
      expect(w.markStale(namespace: Namespace.drive), 1);
      expect(bus.latest(Keys.speedMph)!.isStale, isTrue);
    });
  });
}
