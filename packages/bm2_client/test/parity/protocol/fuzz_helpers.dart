// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/fuzz_helpers.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// Re-chunking fuzz helpers (plan §10 S3 exit gate, §11 "fuzz smoke"):
/// split any byte fixture at seeded-random boundaries and assert the framer
/// emits an identical event stream regardless of tearing.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:bm2_client/protocol/line_framer.dart';
import 'package:bm2_client/protocol/models.dart';

/// Splits [bytes] into chunks of random size 1..[maxChunk] using [rng].
/// Every boundary is legal — mid-line, mid-`\r\n`, mid-UTF8, mid-prompt.
List<Uint8List> randomChunks(List<int> bytes, Random rng, {int maxChunk = 40}) {
  final chunks = <Uint8List>[];
  var off = 0;
  while (off < bytes.length) {
    final size = 1 + rng.nextInt(maxChunk);
    final end = (off + size < bytes.length) ? off + size : bytes.length;
    chunks.add(Uint8List.fromList(bytes.sublist(off, end)));
    off = end;
  }
  return chunks;
}

/// Runs [chunks] through a fresh [LineFramer], concatenating the events.
List<FramerEvent> frameChunks(Iterable<List<int>> chunks) {
  final framer = LineFramer();
  final events = <FramerEvent>[];
  for (final chunk in chunks) {
    events.addAll(framer.push(Uint8List.fromList(chunk)));
  }
  return events;
}

/// Frames [bytes] as one single push — the re-chunking reference stream.
List<FramerEvent> frameWhole(List<int> bytes) => frameChunks([bytes]);

/// Asserts (by returning a mismatch description, null when identical) that
/// framing [bytes] re-chunked with [seed] equals the single-push stream.
String? rechunkMismatch(List<int> bytes, int seed, {int maxChunk = 40}) {
  final reference = frameWhole(bytes);
  final fuzzed = frameChunks(
    randomChunks(bytes, Random(seed), maxChunk: maxChunk),
  );
  if (reference.length != fuzzed.length) {
    return 'seed $seed: ${reference.length} events vs ${fuzzed.length}';
  }
  for (var i = 0; i < reference.length; i++) {
    if (reference[i] != fuzzed[i]) {
      return 'seed $seed: event $i: ${reference[i]} vs ${fuzzed[i]}';
    }
  }
  return null;
}
