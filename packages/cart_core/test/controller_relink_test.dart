// The controller link recovers on its own, whatever broke it (K706,
// 2026-10-31: "Lost" with the key on until the cable was replugged). Each
// scenario runs the real reconnect loop against a fake cable.
import 'dart:typed_data';

import 'package:cart_core/cart_core.dart';
import 'package:cart_core/io.dart';
import 'package:cart_core/src/link_log.dart';
import 'package:excar_driver/excar_driver.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const _fast = ExcarControllerConfig(responseTimeout: Duration(milliseconds: 5));

/// The bench: the cart's key and what the cable does.
class _Bench {
  bool keyOn = true;

  /// Opens refused (no USB permission, or the port busy) before one works.
  int refuseOpens = 0;

  /// Links whose writes fail (the FTDI stopped taking data) once
  /// [wedgeAfter] writes have gone through.
  int wedgedLinks = 0;
  int wedgeAfter = 0;

  int opens = 0;
  final sw = Stopwatch()..start();
}

class _OpenRefused implements Exception {
  @override
  String toString() => 'USB permission denied or port busy';
}

class _CableStopped implements Exception {
  @override
  String toString() => 'controller cable stopped taking data';
}

class _BenchLink implements SerialLink {
  _BenchLink(this.inner, this.bench, {required this.wedged});
  final SerialLink inner;
  final _Bench bench;
  final bool wedged;
  int _writes = 0;
  bool _closed = false;

  @override
  Future<void> write(Uint8List data) async {
    if (_closed) throw _CableStopped();
    if (wedged && _writes++ >= bench.wedgeAfter) {
      _closed = true;
      throw _CableStopped();
    }
    await inner.write(data);
  }

  @override
  Future<Uint8List> read(
      {required Duration timeout, int maxBytes = 512}) async {
    if (!bench.keyOn) {
      await inner.flush();
      await Future<void>.delayed(timeout);
      return Uint8List(0);
    }
    return inner.read(timeout: timeout, maxBytes: maxBytes);
  }

  @override
  Future<void> flush() => inner.flush();
  @override
  Future<void> close() async {
    _closed = true;
    await inner.close();
  }
}

void main() {
  group('LinkLog', () {
    late List<String> lines;
    late DateTime now;
    late LinkLog log;
    setUp(() {
      lines = [];
      now = DateTime.utc(2026, 10, 31, 3, 13);
      log = LinkLog(lines.add, clock: () => now);
    });

    test('a change at once; the same outcome only once a minute', () {
      log.note('lost', 'USB permission denied');
      for (var i = 0; i < 20; i++) {
        now = now.add(const Duration(seconds: 2));
        log.note('lost', 'USB permission denied');
      }
      expect(lines, ['lost: USB permission denied']);
      now = now.add(const Duration(seconds: 20));
      log.note('lost', 'USB permission denied');
      expect(
          lines.last,
          'still lost for 1 min (22 attempts): '
          'USB permission denied');
      log.note('connected', 'TFW-P0301');
      expect(lines.last, 'connected: TFW-P0301 (after 22 attempts lost)');
      expect(lines, hasLength(3));
    });

    test('key off and no cable: every ten minutes', () {
      log.note('off', 'no reply to GETINFO (key off)');
      for (var i = 0; i < 100; i++) {
        now = now.add(const Duration(seconds: 5));
        log.note('off', 'no reply to GETINFO (key off)');
      }
      expect(lines, hasLength(1), reason: '8 min 20 s');
      now = now.add(const Duration(minutes: 2));
      log.note('off', 'no reply to GETINFO (key off)');
      expect(lines, hasLength(2));
      expect(lines.last, startsWith('still off for 10 min'));
    });
  });

  group('reconnects with no replug', () {
    late CartAssets assets;
    setUpAll(() async => assets = await loadPackageAssets());

    late _Bench bench;
    late List<String> log;
    late CartCore core;

    setUp(() {
      bench = _Bench();
      log = [];
      core = CartCore.create(
          config: const SourceConfig(excar: SourceMode.live),
          assets: assets,
          serialConnector: SerialConnector(() async {
            bench.opens++;
            if (bench.refuseOpens > 0) {
              bench.refuseOpens--;
              throw _OpenRefused();
            }
            final wedged = bench.wedgedLinks > 0;
            if (wedged) bench.wedgedLinks--;
            return _BenchLink(
                SimulatedExcarLink.fromSeed(assets.simSeedJson!,
                    elapsed: () => bench.sw.elapsed),
                bench,
                wedged: wedged);
          }),
          controllerConfig: _fast,
          reconnectDelay: const Duration(milliseconds: 20),
          silentRetryDelay: const Duration(milliseconds: 40),
          log: log.add);
    });
    tearDown(() => core.stop());

    ControllerState state() => controllerState(core.bus.latest);
    Future<void> live(String what) =>
        waitFor(() => state() == ControllerState.live, what: what);

    test('opens refused at boot (permission never answered), then granted',
        () async {
      bench.refuseOpens = 5;
      core.start();
      await waitFor(() => core.bus.text(Keys.ctrlLink) == 'lost', what: 'lost');
      await live('live once an open works');
      expect(bench.opens, 6);
      expect(log.first, 'lost: USB permission denied or port busy');
      expect(log.last, startsWith('connected: '));
      expect(log.last, contains('(after 5 attempts lost)'));
    });

    test('the FTDI stops taking data mid-session: a fresh open recovers',
        () async {
      // The first link identifies the controller and polls for a while,
      // then every write fails.
      bench
        ..wedgedLinks = 1
        ..wedgeAfter = 120;
      core.start();
      await waitFor(
          () => log.contains('lost: controller cable stopped '
              'taking data'),
          what: 'the wedged link lost',
          timeout: const Duration(seconds: 15));
      await live('live on the next open');
      expect(bench.opens, 2);
      expect(log.first, startsWith('connected: '));
      expect(log.last, startsWith('connected: '));
    });

    test('several wedged opens in a row, then a good one', () async {
      bench
        ..wedgedLinks = 4
        ..wedgeAfter = 0;
      core.start();
      await live('live after four dead opens');
      expect(bench.opens, 5);
      expect(log.first, 'lost: controller cable stopped taking data');
    });

    test('key cycled mid-session: off, then connected, no churn', () async {
      core.start();
      await live('live');
      bench.keyOn = false;
      await waitFor(() => state() == ControllerState.cartOff, what: 'off');
      final opens = bench.opens;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // Silent retries are spaced out (40 ms here, 4 s on the cart) and
      // logged once.
      expect(bench.opens - opens, lessThan(10));
      expect(log.where((l) => l.startsWith('off: ')), hasLength(1));
      expect(log.where((l) => l.startsWith('still off')), isEmpty);
      bench.keyOn = true;
      await live('live again');
    });

    test('the controller powers up after the cable is open', () async {
      bench.keyOn = false;
      core.start();
      await waitFor(() => state() == ControllerState.cartOff, what: 'off');
      bench.keyOn = true;
      await live('live once it answers');
      expect(log.last, startsWith('connected: '));
    });
  });
}
