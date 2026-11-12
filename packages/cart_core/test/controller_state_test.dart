import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:excar_driver/excar_driver.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const _fast = ExcarControllerConfig(responseTimeout: Duration(milliseconds: 5));

/// The cart's key, shared by every link the core opens: while off, the
/// controller gets the frames but never answers (the cable stays on USB).
class _Key {
  bool on = true;
}

class _KeyedLink implements SerialLink {
  _KeyedLink(this.inner, this.key);
  final SerialLink inner;
  final _Key key;

  @override
  Future<void> write(Uint8List data) => inner.write(data);
  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    if (!key.on) {
      await inner.flush();
      await Future<void>.delayed(timeout);
      return Uint8List(0);
    }
    return inner.read(timeout: timeout, maxBytes: maxBytes);
  }

  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() => inner.close();
}

class _NoCable implements SerialLinkAbsentException {}

Signal _sig(String key, Object? v, {bool fresh = true}) => Signal(
    key: key,
    value: v,
    quality: fresh ? SignalQuality.live : SignalQuality.stale,
    timestamp: DateTime.utc(2026, 10, 28),
    source: 'test');

ControllerState _state(Map<String, Signal> m) => controllerState((k) => m[k]);

void main() {
  group('controllerState', () {
    test('no ctrl.link yet: unknown', () {
      expect(_state({}), ControllerState.unknown);
    });

    test('link words map to states', () {
      for (final (word, state) in [
        ('none', ControllerState.none),
        ('connecting', ControllerState.connecting),
        ('off', ControllerState.cartOff),
        ('lost', ControllerState.stale),
      ]) {
        expect(_state({Keys.ctrlLink: _sig(Keys.ctrlLink, word)}), state,
            reason: word);
      }
    });

    test('connected: live while a heartbeat key is fresh, else stale', () {
      final link = _sig(Keys.ctrlLink, 'connected');
      expect(
          _state({
            Keys.ctrlLink: link,
            Keys.packVoltage: _sig(Keys.packVoltage, 50.4),
          }),
          ControllerState.live);
      expect(
          _state({
            Keys.ctrlLink: link,
            Keys.packVoltage: _sig(Keys.packVoltage, 50.4, fresh: false),
            Keys.speedMph: _sig(Keys.speedMph, 0.0, fresh: false),
          }),
          ControllerState.stale);
      expect(_state({Keys.ctrlLink: link}), ControllerState.stale,
          reason: 'connected, nothing read yet');
    });

    test('only no cable and cart off blank the figures', () {
      expect([
        for (final s in ControllerState.values)
          if (s.blanksFigures) s
      ], [
        ControllerState.none,
        ControllerState.cartOff
      ]);
    });

    test('controller figures: readings yes, link bookkeeping no', () {
      for (final k in [
        Keys.speedMph,
        Keys.packVoltage,
        Keys.packSocPct,
        Keys.ctrlIgbtTempC,
        Keys.ctrlLimitReason,
        Keys.faultCodes,
      ]) {
        expect(isControllerFigure(k), isTrue, reason: k);
      }
      for (final k in [
        Keys.ctrlLink,
        Keys.ctrlInputMap,
        Keys.ctrlInputsVerified,
        Keys.batterySocPct,
        Keys.chargerSocPct,
        Keys.gpsSpeedMph,
      ]) {
        expect(isControllerFigure(k), isFalse, reason: k);
      }
    });
  });

  group('CartCore controller link', () {
    late CartAssets assets;
    setUpAll(() async => assets = await loadPackageAssets());

    CartCore core(SerialConnector c) => CartCore.create(
        config: const SourceConfig(excar: SourceMode.live),
        assets: assets,
        serialConnector: c,
        controllerConfig: _fast,
        reconnectDelay: const Duration(milliseconds: 20),
        silentRetryDelay: const Duration(milliseconds: 40));

    test('no cable: ctrl.link none, not lost', () async {
      var opens = 0;
      final c = core(SerialConnector(() async {
        opens++;
        throw _NoCable();
      }));
      c.start();
      await waitFor(() => opens >= 2, what: 'a retry');
      expect(c.bus.text(Keys.ctrlLink), 'none');
      expect(controllerState(c.bus.latest), ControllerState.none);
      await c.stop();
    });

    test('fresh -> stale -> cart off -> reconnect', () async {
      final key = _Key();
      final sw = Stopwatch()..start();
      final c = core(SerialConnector(() async => _KeyedLink(
          SimulatedExcarLink.fromSeed(assets.simSeedJson!,
              elapsed: () => sw.elapsed),
          key)));
      final seen = <String?>[];
      final sub = c.bus.subscribe([Keys.ctrlLink]);
      sub.signals.listen((s) => seen.add(s.asString));
      ControllerState state() => controllerState(c.bus.latest);
      c.start();

      // Key on: connected and fresh.
      await waitFor(() => state() == ControllerState.live, what: 'live');
      // (Speed: the pack voltage is held back for 3 s after a wake.)
      expect(c.bus.latest(Keys.speedMph)!.isFresh, isTrue);

      // Key off mid-session: the reads fail, the figures go stale.
      key.on = false;
      await waitFor(() => c.bus.latest(Keys.speedMph)!.isStale,
          what: 'stale speed');
      expect(state(), isNot(ControllerState.live));

      // The reconnect gets no GETINFO reply: the cart is off.
      await waitFor(() => state() == ControllerState.cartOff, what: 'off');
      expect(c.bus.latest(Keys.speedMph)!.isStale, isTrue);
      expect(c.bus.latest(Keys.packSocPct)!.isStale, isTrue);

      // Silent retries stay `off`: no connecting flicker.
      final at = seen.length;
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(seen.sublist(at), everyElement('off'));
      expect(state(), ControllerState.cartOff);

      // Key on again: connected and fresh.
      key.on = true;
      await waitFor(() => state() == ControllerState.live, what: 'live again');
      expect(seen.last, 'connected');
      await sub.cancel();
      await c.stop();
    });
  });
}
