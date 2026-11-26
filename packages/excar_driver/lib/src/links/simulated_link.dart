import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:excar_protocol/tuning_write.dart';
import 'package:excar_tables/excar_tables.dart';

import '../controller.dart' show TuningWriteLink;
import '../serial_link.dart';
import 'drive_scenario.dart';
import 'sim_target.dart';

/// Line-noise model of the owner's cable: single 0->1 bit flips (observed:
/// 2b->6b, 2b->2f, 03->07, 00->10, 10->12, 64->6c) and, rarely, a lost reply.
class LineNoise {
  const LineNoise({this.flipPerByte = 0, this.dropReply = 0, this.seed = 1});

  /// Probability that a reply byte gets one 0 bit set to 1.
  final double flipPerByte;

  /// Probability that a whole reply never arrives.
  final double dropReply;
  final int seed;

  static const none = LineNoise();

  /// Roughly what the 2026-10-17 captures show (~8 % of frames corrupted).
  static const owner2026 = LineNoise(flipPerByte: 0.004, dropReply: 0.005);
}

/// A [SerialLink] backed by a [SimTarget] (seeded from the owner's full
/// dump), answering like the CM7 firmware, with optional bit-flip noise and an
/// optional scripted drive.
class SimulatedExcarLink implements SerialLink, TuningWriteLink {
  SimulatedExcarLink(this.target,
      {this.noise = LineNoise.none,
      this.scenario,
      Duration Function()? elapsed})
      : _rand = math.Random(noise.seed),
        _elapsed = elapsed ?? (Stopwatch()..start()).elapsedFunction;

  /// Seeded from `assets/sim/cm7-2026-10-17.seed.json`.
  factory SimulatedExcarLink.fromSeed(String seedJson,
      {LineNoise noise = LineNoise.none,
      SimFirmware firmware = SimFirmware.cm7,
      VarTable? scenarioTable,
      Duration Function()? elapsed}) {
    final t = SimTarget.fromSeed(seedJson, firmware: firmware);
    return SimulatedExcarLink(t,
        noise: noise,
        scenario:
            scenarioTable == null ? null : ScenarioDriver(t, scenarioTable),
        elapsed: elapsed);
  }

  final SimTarget target;
  final LineNoise noise;
  final ScenarioDriver? scenario;
  final math.Random _rand;
  final Duration Function() _elapsed;
  final _rx = RxBuffer();
  bool _closed = false;
  int flippedBytes = 0;
  int droppedReplies = 0;

  /// Seconds of scenario time (from the injected clock).
  double get scenarioTime => _elapsed().inMicroseconds / 1e6;

  @override
  Future<void> write(Uint8List data) async {
    if (_closed) throw StateError('link closed');
    scenario?.apply(scenarioTime);
    final reply = target.handle(data);
    if (noise.dropReply > 0 && _rand.nextDouble() < noise.dropReply) {
      droppedReplies++;
      return;
    }
    if (noise.flipPerByte > 0) {
      for (var i = 0; i < reply.length; i++) {
        if (_rand.nextDouble() < noise.flipPerByte) {
          final zeros = [
            for (var b = 0; b < 8; b++)
              if (reply[i] & (1 << b) == 0) b
          ];
          if (zeros.isNotEmpty) {
            reply[i] |= 1 << zeros[_rand.nextInt(zeros.length)];
            flippedBytes++;
          }
        }
      }
    }
    _rx.add(reply);
  }

  /// The simulator carries the tuning write; whether the target accepts it
  /// is [SimTarget.acceptTuningWrites] (off by default: INVCMD).
  @override
  Future<void> writeTuning(TuningWriteFrame f) {
    assertTuningWriteFrame(f.bytes);
    return write(f.bytes);
  }

  @override
  Future<Uint8List> read({required Duration timeout, int maxBytes = 512}) {
    if (_closed) throw StateError('link closed');
    return _rx.read(timeout, maxBytes);
  }

  @override
  Future<void> flush() async => _rx.clear();

  @override
  Future<void> close() async => _closed = true;
}

extension on Stopwatch {
  Duration Function() get elapsedFunction => () => elapsed;
}
