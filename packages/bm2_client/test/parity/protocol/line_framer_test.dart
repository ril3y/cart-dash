// Parity fixture from BattleMesh 2.0 (BM2): battlemesh2/app/test/protocol/line_framer_test.dart
// at commit c63d0f1. Kept as close to the original as the port allows, so
// drift from BM2 shows up as a failing test here.
/// LineFramer tests (plan §11 row 1): torn mid-line / mid-`\r\n` / mid-UTF8;
/// bare `\r`; prompt as tail; prompt split `">"`+`" "`; prompt at stream
/// start; overlong flush; reset() — plus the seeded re-chunking fuzz.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:bm2_client/protocol/line_framer.dart';
import 'package:bm2_client/protocol/models.dart';
import 'package:test/test.dart';

import 'fuzz_helpers.dart';

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  group('LineFramer line splitting', () {
    test('single \\r\\n-terminated line', () {
      final framer = LineFramer();
      expect(framer.push(b('hello\r\n')), [const LineOut('hello')]);
    });

    test('single \\n-terminated line (real wire mixes both)', () {
      final framer = LineFramer();
      expect(framer.push(b('CPU frequency: 240 MHz\n')), [
        const LineOut('CPU frequency: 240 MHz'),
      ]);
    });

    test('bare \\r accepted as terminator', () {
      final framer = LineFramer();
      expect(framer.push(b('a\rb\r')), [
        const LineOut('a'),
        const LineOut('b'),
      ]);
    });

    test('torn mid-line reassembles', () {
      final framer = LineFramer();
      expect(framer.push(b('hel')), isEmpty);
      expect(framer.push(b('lo\r\n')), [const LineOut('hello')]);
    });

    test('torn mid-\\r\\n emits exactly one line, no empty ghost', () {
      final framer = LineFramer();
      expect(framer.push(b('hello\r')), [const LineOut('hello')]);
      expect(framer.push(b('\n')), isEmpty);
      expect(framer.push(b('next\r\n')), [const LineOut('next')]);
    });

    test(
      '\\r\\n\\n emits an empty line for the lone \\n (cold_boot shape)',
      () {
        final framer = LineFramer();
        expect(framer.push(b('found!\r\n\n=== x\r\n')), [
          const LineOut('found!'),
          const LineOut(''),
          const LineOut('=== x'),
        ]);
      },
    );

    test('trailing \\r stripped, interior content untouched', () {
      final framer = LineFramer();
      expect(framer.push(b('a b\tc\r\n')), [const LineOut('a b\tc')]);
    });
  });

  group('LineFramer UTF-8', () {
    test('multibyte char torn across chunks reassembles', () {
      final bytes = utf8.encode('café ☂\r\n');
      // Tear inside the 2-byte 'é' and inside the 3-byte '☂'.
      final framer = LineFramer();
      final events = <FramerEvent>[
        ...framer.push(Uint8List.fromList(bytes.sublist(0, 4))),
        ...framer.push(Uint8List.fromList(bytes.sublist(4, 7))),
        ...framer.push(Uint8List.fromList(bytes.sublist(7))),
      ];
      expect(events, [const LineOut('café ☂')]);
    });

    test('genuinely malformed UTF-8 decodes with replacement, no crash', () {
      final framer = LineFramer();
      final events = framer.push(
        Uint8List.fromList([0x61, 0xFF, 0x62, 0x0D, 0x0A]),
      );
      expect(events, hasLength(1));
      final line = (events.single as LineOut).line;
      expect(line, contains('a'));
      expect(line, contains('b'));
      expect(line, contains('�'));
    });
  });

  group('LineFramer prompt detection', () {
    test('prompt as tail after a line', () {
      final framer = LineFramer();
      expect(framer.push(b('ok\r\n> ')), [
        const LineOut('ok'),
        const PromptSeen(),
      ]);
    });

    test('prompt split ">" + " " across chunks', () {
      final framer = LineFramer();
      expect(framer.push(b('>')), isEmpty);
      expect(framer.push(b(' ')), [const PromptSeen()]);
    });

    test('prompt at stream start', () {
      final framer = LineFramer();
      expect(framer.push(b('> ')), [const PromptSeen()]);
    });

    test('"score> " inside data never false-fires; line held then emitted', () {
      final framer = LineFramer();
      expect(framer.push(b('score> ')), isEmpty);
      expect(framer.push(b('rest\r\n')), [const LineOut('score> rest')]);
    });

    test(
      '"x" + "> " torn chunks still no false fire (leading content held)',
      () {
        final framer = LineFramer();
        expect(framer.push(b('x')), isEmpty);
        expect(framer.push(b('> more\r\n')), [const LineOut('x> more')]);
      },
    );

    test(
      'prompt glued to async output in one chunk (interleave.bin shape)',
      () {
        final framer = LineFramer();
        expect(framer.push(b('> [DBG][RADIO] Loop 1000, ISR count: 6\r\n')), [
          const PromptSeen(),
          const LineOut('[DBG][RADIO] Loop 1000, ISR count: 6'),
        ]);
      },
    );

    test('"\\r> " residue: line out then prompt', () {
      final framer = LineFramer();
      expect(framer.push(b('done\r> ')), [
        const LineOut('done'),
        const PromptSeen(),
      ]);
    });

    test('prompt after \\r\\n then immediate echo continues on fresh line', () {
      final framer = LineFramer();
      expect(framer.push(b('{"sent":true}\r\n> peers\r\n')), [
        const LineOut('{"sent":true}'),
        const PromptSeen(),
        const LineOut('peers'),
      ]);
    });
  });

  group('LineFramer overlong-tail guard', () {
    test('tail reaching 1 KiB without newline flushes as OverlongLine', () {
      final framer = LineFramer();
      final events = framer.push(b('A' * 1500));
      expect(events, hasLength(1));
      final flushed = events.single;
      expect(flushed, isA<OverlongLine>());
      expect((flushed as OverlongLine).line.length, LineFramer.maxTailBytes);
      // Remainder is still framed normally.
      expect(framer.push(b('B\r\n')), [LineOut('${'A' * 476}B')]);
    });

    test('framing keeps going across multiple overlong flushes', () {
      final framer = LineFramer();
      final events = framer.push(b('C' * 2100));
      expect(events.whereType<OverlongLine>(), hasLength(2));
      expect(framer.push(b('\r\n')), [LineOut('C' * (2100 - 2048))]);
    });
  });

  group('LineFramer reset', () {
    test('reset drops held tail', () {
      final framer = LineFramer();
      expect(framer.push(b('abc')), isEmpty);
      framer.reset();
      expect(framer.push(b('def\r\n')), [const LineOut('def')]);
    });

    test('reset drops pending \\r\\n pair state', () {
      final framer = LineFramer();
      framer.push(b('x\r'));
      framer.reset();
      // The dangling \n after reset terminates an (empty) fresh line rather
      // than being swallowed as the pair of a forgotten \r.
      expect(framer.push(b('\n')), [const LineOut('')]);
    });
  });

  group('LineFramer re-chunking fuzz (plan §10 S3 exit gate)', () {
    final transcript =
        '=================================\r\n'
        ' BattleMesh 2.0\r\n'
        'Log level: INFO\n'
        '> json on\r\n'
        '{"mode":"json","status":"enabled"}\r\n'
        '> [DBG][RADIO] Loop 500, ISR count: 3\r\n'
        '[EVT] BEACON.RX type=AUTHORITY rssi=-37 snr=8 src=89E23971C06E3B42\r\n'
        '[DM] From 89E23971C06E3B42: café ☂ über-ässig\r\n'
        'score> not a prompt\r\n'
        'x\rbare-cr\r'
        '${'D' * 1300}\r\n'
        '> ';

    test('50 seeds, identical event stream regardless of tearing', () {
      final bytes = utf8.encode(transcript);
      for (var seed = 0; seed < 50; seed++) {
        final mismatch = rechunkMismatch(bytes, seed, maxChunk: 13);
        expect(mismatch, isNull, reason: mismatch ?? '');
      }
    });

    test('byte-at-a-time equals single push', () {
      final bytes = utf8.encode(transcript);
      final oneByOne = frameChunks([
        for (final byte in bytes) [byte],
      ]);
      expect(oneByOne, frameWhole(bytes));
    });
  });
}
