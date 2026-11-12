// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/transcript_replay_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
// ignore_for_file: omit_local_variable_types -- verbatim BM2 test.
/// Golden transcript replay (plan §11 "golden transcript replays" +
/// "fuzz smoke", S3 slice): every `test/fixtures/transcripts/*.bin` runs
/// through framer + classifier three ways —
///  1. at the REAL OS-delivery chunk boundaries (the `.jsonl` sidecar),
///  2. as one single push,
///  3. seeded-random re-chunked —
/// asserting the event streams are identical (chunk-boundary invariance),
/// that classification never crashes, and reporting the orphan-candidate
/// (rule-7 ResponseLine) count per fixture.
///
/// NEVER-REGENERATE RULE: these fixtures are a measurement of the wire
/// contract (fixtures README). A failure here means the parser regressed or
/// the firmware drifted — find out which; do not re-record to green.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bm2_client/protocol/line_classifier.dart';
import 'package:bm2_client/protocol/models.dart';
import 'package:test/test.dart';

import 'fuzz_helpers.dart';

Uint8List _hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

/// Real read-chunk boundaries from the `.jsonl` sidecar, or null when the
/// sidecar is missing.
List<Uint8List>? _realChunks(File jsonl) {
  if (!jsonl.existsSync()) return null;
  final chunks = <Uint8List>[];
  for (final line in jsonl.readAsLinesSync()) {
    if (line.trim().isEmpty) continue;
    final record = jsonDecode(line) as Map<String, dynamic>;
    final hex = record['hex'];
    if (record.containsKey('rx') && hex is String) {
      chunks.add(_hexToBytes(hex));
    }
  }
  return chunks;
}

void main() {
  final dir = Directory('test/fixtures/transcripts');
  final bins = dir.existsSync()
      ? (dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.bin'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path)))
      : <File>[];

  test('fixtures are present (S2 delivered them)', () {
    expect(
      bins,
      isNotEmpty,
      reason: 'no *.bin under test/fixtures/transcripts',
    );
  });

  for (final bin in bins) {
    final name = bin.uri.pathSegments.last;

    group(name, () {
      late final Uint8List bytes = bin.readAsBytesSync();
      late final List<FramerEvent> reference = frameWhole(bytes);

      test('replays at REAL OS chunk boundaries identically', () {
        final chunks = _realChunks(File(bin.path.replaceAll('.bin', '.jsonl')));
        if (chunks == null) {
          markTestSkipped('no .jsonl sidecar for $name');
          return;
        }
        // Sidecar integrity: the bin IS the concatenation of the rx chunks.
        final concat = chunks.expand<int>((c) => c).toList();
        expect(
          concat,
          bytes,
          reason: '$name: .jsonl rx chunks do not reassemble to .bin',
        );
        expect(frameChunks(chunks), reference);
      });

      test('seeded re-chunking fuzz: identical event stream (5 seeds)', () {
        for (final seed in [1, 7, 42, 1337, 90210]) {
          final mismatch = rechunkMismatch(bytes, seed, maxChunk: 61);
          expect(mismatch, isNull, reason: '$name $mismatch');
        }
      });

      test('classifies every line without crashing; orphan count reported', () {
        final classifier = LineClassifier();
        final counts = <String, int>{};
        var prompts = 0;
        var overlong = 0;
        for (final event in reference) {
          switch (event) {
            case PromptSeen():
              prompts++;
            case OverlongLine():
              overlong++;
            case LineOut(:final line):
              final c = classifier.classify(line);
              counts[c.runtimeType.toString()] =
                  (counts[c.runtimeType.toString()] ?? 0) + 1;
              expect(c, isNot(isA<OrphanLine>()));
          }
        }
        final lines = counts.values.fold(0, (a, b) => a + b);
        final orphanCandidates = counts['ResponseLine'] ?? 0;
        // The report the task asks for — orphan-line count per fixture.
        // ignore: avoid_print
        print(
          '[$name] $lines lines, $prompts prompts, '
          '$overlong overlong, per-type $counts, '
          'orphan-candidate ResponseLines: $orphanCandidates',
        );
        expect(
          overlong,
          0,
          reason: 'real captures should never trip the overlong guard',
        );
        expect(lines, greaterThan(0));
        // Every capture starts with a CP2102 reset — the banner must be seen.
        expect(
          counts['BootBanner'] ?? 0,
          greaterThan(0),
          reason:
              'every capture begins with a reset banner (fixtures '
              'README)',
        );
      });
    });
  }
}
