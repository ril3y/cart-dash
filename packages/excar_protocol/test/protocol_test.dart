import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_protocol/target.dart';
import 'package:test/test.dart';

Uint8List h(String s) => parseHex(s);

List<CaptureLine> capture(String name) => parseHexCapture(
    File('test/vectors/2026-10-17-$name.hex').readAsStringSync());

/// Expected reply data length for a captured host frame.
int expectedLen(HostFrame f) => switch (f.cmd) {
      cmdGetInfo => getInfoReplyLength,
      cmdReadMem || cmdReadMemEx => f.data[0],
      0xD1 || 0xE1 => 2, // READVAR16(_EX): the Python workbench's probe
      _ => throw StateError('unexpected ${f.cmd}'),
    };

void main() {
  group('whitelist', () {
    test('is exactly the shared JSON vector', () {
      final j =
          jsonDecode(File('assets/opcode_whitelist.json').readAsStringSync())
              as Map<String, dynamic>;
      final fromJson = {
        for (final e in (j['opcodes'] as Map<String, dynamic>).entries)
          int.parse(e.key.substring(2), radix: 16): e.value as String
      };
      expect(kReadOnlyOpcodes, equals(fromJson));
    });

    test('the Python TCP bridge whitelist is the same set', () {
      final f = File('../../tools/excar_tcp_bridge.py');
      expect(f.existsSync(), isTrue);
      final src = f.readAsStringSync();
      final block =
          RegExp(r'READ_ONLY_OPCODES = \{([^}]*)\}').firstMatch(src)!.group(1)!;
      final py = {
        for (final m in RegExp(r'0x([0-9A-Fa-f]{2}):\s*"([A-Z0-9_]+)"')
            .allMatches(block))
          int.parse(m.group(1)!, radix: 16): m.group(2)!
      };
      expect(py, equals(kReadOnlyOpcodes));
    });

    test('every opcode outside the whitelist is refused by the encoder', () {
      var refused = 0;
      for (var cmd = 0; cmd <= 0xFF; cmd++) {
        if (isReadOnlyOpcode(cmd)) continue;
        final data = isFastCommand(cmd)
            ? List.filled(fastPayloadLength(cmd), 0)
            : const <int>[];
        expect(() => encodeCommand(cmd, data),
            throwsA(isA<ForbiddenOpcodeException>()),
            reason: 'opcode 0x${cmd.toRadixString(16)}');
        refused++;
      }
      expect(refused, 256 - 3);
    });

    test('is exactly GETINFO, READMEM, READMEM_EX (spec 4.2)', () {
      expect(kReadOnlyOpcodes.keys.toSet(), {0xC0, 0x01, 0x04});
      // GETINFOBRIEF and every READVAR form are reads, but not approved.
      for (final cmd in [0xC8, 0xD0, 0xD1, 0xD2, 0xE0, 0xE1, 0xE2]) {
        expect(
            () => encodeCommand(cmd, List.filled(fastPayloadLength(cmd), 0)),
            throwsA(isA<ForbiddenOpcodeException>()),
            reason: '0x${cmd.toRadixString(16)}');
      }
    });

    test('known FreeMASTER write opcodes are refused', () {
      // WRITEMEM 02, WRITEMEM_EX 05, WRITEVAR8/16/32 E3/E4/F0, BREAK BF.
      for (final cmd in [0x02, 0x05, 0xE3, 0xE4, 0xF0, 0xBF, 0x03, 0x06]) {
        expect(() => encodeCommand(cmd, [1, 0, 0]),
            throwsA(isA<ForbiddenOpcodeException>()));
      }
      expect(() => encodeCommand(-1), throwsA(isA<ForbiddenOpcodeException>()));
      expect(
          () => encodeCommand(0x101), throwsA(isA<ForbiddenOpcodeException>()));
    });

    test('fast command payload length is enforced', () {
      expect(() => encodeCommand(cmdGetInfo, [0]), throwsArgumentError);
    });

    test('READMEM / READMEM_EX need exactly size+addr (3 / 5 data bytes)', () {
      // Oversize frames would overrun the controller's 43-byte buffer.
      expect(() => encodeCommand(cmdReadMemEx, List.filled(200, 0)),
          throwsArgumentError);
      expect(() => encodeCommand(cmdReadMemEx, List.filled(255, 0)),
          throwsArgumentError);
      expect(() => encodeCommand(cmdReadMemEx, [2, 0x7A, 0, 0]),
          throwsArgumentError);
      expect(() => encodeCommand(cmdReadMemEx, [2, 0x7A, 0, 0, 0, 0]),
          throwsArgumentError);
      expect(() => encodeCommand(cmdReadMem, [2, 0x7A, 0, 0, 0]),
          throwsArgumentError);
      expect(() => encodeCommand(cmdReadMem, const []), throwsArgumentError);
      expect(hexBytes(encodeCommand(cmdReadMemEx, [2, 0x7A, 0, 0, 0])),
          '2b 04 05 02 7a 00 00 00 7b');
      expect(hexBytes(encodeCommand(cmdReadMem, [2, 0x7A, 0])),
          '2b 01 03 02 7a 00 80');
    });
  });

  group('encoder vectors', () {
    final vectors = <String, Uint8List Function()>{
      '2b c0 40': () => buildGetInfo().frame,
      '2b 01 03 02 7a 00 80': () => buildReadMem(0x7A, 2).frame,
      '2b 04 05 02 7a 00 00 00 7b': () =>
          buildReadMem(0x7A, 2, extended: true).frame,
      '2b 01 03 12 7a 00 70': () => buildReadMem(0x7A, 18).frame,
      '2b 04 05 12 7a 00 00 00 6b': () =>
          buildReadMem(0x7A, 18, extended: true).frame,
      // CS is 0x2B and gets stuffed (faults.hex line 30).
      '2b 04 05 0c c0 00 00 00 2b 2b': () =>
          buildReadMem(0xC0, 12, extended: true).frame,
      '2b 01 03 20 00 10 cc': () => buildReadMem(0x1000, 32).frame,
      '2b 04 05 1c 02 00 00 00 d9': () =>
          buildReadMem(0x02, 28, extended: true).frame,
    };
    vectors.forEach((hex, build) {
      test(hex, () => expect(hexBytes(build()), hex));
    });

    test('big-endian address order', () {
      expect(
          hexBytes(
              buildReadMem(0x1234, 2, extended: true, bigEndian: true).frame),
          startsWith('2b 04 05 02 00 00 12 34'));
    });

    test('every tx frame in every real capture re-encodes byte-identically',
        () {
      var n = 0, probes = 0;
      for (final name in [
        'info',
        'info2',
        'readmem',
        'live',
        'faults',
        'faults2',
        'dump'
      ]) {
        for (final line
            in capture(name).where((l) => l.direction == CaptureDirection.tx)) {
          final bodies = iterFrames(line.bytes).toList();
          expect(bodies, hasLength(1));
          final f = parseHostBody(bodies.single)!;
          expect(f.checksumOk, isTrue);
          if (f.cmd == 0xD1 || f.cmd == 0xE1) {
            // The Python workbench probed READVAR16(_EX) once per session;
            // the Dart encoder refuses both.
            expect(() => encodeCommand(f.cmd, f.data),
                throwsA(isA<ForbiddenOpcodeException>()));
            probes++;
            continue;
          }
          expect(f.isReadOnly, isTrue);
          expect(hexBytes(encodeCommand(f.cmd, f.data)), hexBytes(line.bytes));
          n++;
        }
      }
      expect(n, 297);
      expect(probes, 12);
    });
  });

  group('reply state machine', () {
    test('GETINFO reply from the cart, including stuffed cmdBuffSize 0x2B', () {
      final rx =
          h('2b 00 03 00 01 02 00 2b 2b 24 10 64 80 43 4d 37 20 46 72 65 65 '
              '4d 41 53 54 45 52 00 00 00 00 00 00 00 00 00 00 00 82');
      final r = ResponseReader(getInfoReplyLength).feed(rx)!;
      expect(r.ok, isTrue);
      final info = BoardInfo.parse(r.data);
      expect(info.protVer, 3);
      expect(info.cfgFlags, 0);
      expect(info.dataBusWidth, 1);
      expect(info.globVerMajor, 2);
      expect(info.cmdBuffSize, 43);
      expect(info.recBuffSize, 4132);
      expect(info.recTimeBase, 0x8064);
      expect(info.description, 'CM7 FreeMASTER');
      expect(info.bigEndian, isFalse);
      expect(info.forceExtended, isFalse);
    });

    test('INVCMD reply', () {
      final r = ResponseReader(2).feed(h('2b 81 7f'))!;
      expect(r.status, stsInvCmd);
      expect(r.isInvCmd, isTrue);
      expect(r.data, isEmpty);
      expect(statusName(r.status), 'INVCMD');
    });

    test('identity block (READMEM_EX 18 @0x7A)', () {
      final r = ResponseReader(18).feed(
          h('2b 00 00 00 95 00 04 00 c9 00 13 00 02 00 03 00 01 00 01 00 84'))!;
      expect(r.ok, isTrue);
      final bd = ByteData.sublistView(r.data);
      final words = [
        for (var i = 0; i < 18; i += 2) bd.getUint16(i, Endian.little)
      ];
      expect(words, [0, 149, 4, 201, 19, 2, 3, 1, 1]);
    });

    test('byte-at-a-time feeding', () {
      final reader = ResponseReader(2);
      ExcarResponse? r;
      for (final b in h('2b 00 95 00 6b')) {
        expect(r, isNull);
        r = reader.feed([b]);
      }
      expect(r!.data, [0x95, 0x00]);
    });

    test('leading garbage and a broken frame start are skipped', () {
      final r = ResponseReader(2).feed(h('ff 00 13 2b 2b 77 2b 00 95 00 6b'))!;
      expect(r.data, [0x95, 0x00]);
    });

    test('a lone SOB inside a frame restarts it', () {
      final r = ResponseReader(2).feed(h('2b 00 95 2b 00 04 00 fc'))!;
      expect(r.data, [0x04, 0x00]);
    });

    test('echo of our own request is suppressed when enabled', () {
      final rx = h('2b 04 05 02 7c 00 00 00 79 2b 00 95 00 6b');
      expect(ResponseReader(2, suppressEchoOf: cmdReadMemEx).feed(rx)!.data,
          [0x95, 0x00]);
    });

    test('status bit 0x40 means a length byte follows', () {
      final frame = encodeResponse(0x40, [3, 0xAA, 0xBB, 0xCC]);
      final r = ResponseReader(99).feed(frame)!;
      expect(r.status, 0x40);
      expect(r.data, [0xAA, 0xBB, 0xCC]);
    });

    test('encodeResponse round-trips with stuffing', () {
      final frame = encodeResponse(0, [0x2B, 0x00, 0x2B]);
      expect(hexBytes(frame), contains('2b 2b 00 2b 2b'));
      expect(ResponseReader(3).feed(frame)!.data, [0x2B, 0x00, 0x2B]);
    });

    test('trailing bytes after a complete frame are ignored', () {
      expect(ResponseReader(2).feed(h('2b 00 95 00 6b 2b 81 7f'))!.data,
          [0x95, 0]);
    });
  });

  group('corrupted replies from the real line are rejected', () {
    // Single-bit 0->1 flips observed on the owner's cable.
    final bad = <String, int>{
      // info.hex: 01 -> 05 in dataBusWidth.
      '2b 00 03 00 05 02 00 2b 2b 24 10 64 80 43 4d 37 20 46 72 65 65 4d 41 53 54 45 52 00 00 00 00 00 00 00 00 00 00 00 82':
          getInfoReplyLength,
      // live.hex: cfgFlags 00 -> 02.
      '2b 00 03 02 01 02 00 2b 2b 24 10 64 80 43 4d 37 20 46 72 65 65 4d 41 53 54 45 52 00 00 00 00 00 00 00 00 00 00 00 82':
          getInfoReplyLength,
      // live.hex: VehSpeedKmh 00 -> 02.
      '2b 00 00 02 00': 2,
      '2b 00 00 00 02': 2,
      // live.hex: F1 block, one bit in the middle.
      '2b 00 9d 13 bb 13 22 00 00 00 3f 00 1b 00 00 00 00 00 01 00 00 00 00 20 3a 00 00 00 cb':
          26,
    };
    var k = 0;
    bad.forEach((hex, len) {
      test('flip ${k++}: ${hex.length > 30 ? hex.substring(0, 30) : hex}', () {
        expect(() => ResponseReader(len).feed(h(hex)),
            throwsA(isA<ChecksumException>()));
      });
    });

    test('flipped SOB (2b->6b, 2b->2f) yields no frame at all', () {
      const tail =
          '00 03 00 01 02 00 2b 2b 24 10 64 80 43 4d 37 20 46 72 65 65 '
          '4d 41 53 54 45 52 00 00 00 00 00 00 00 00 00 00 00 82';
      expect(ResponseReader(getInfoReplyLength).feed(h('6b $tail')), isNull);
      expect(ResponseReader(getInfoReplyLength).feed(h('2f $tail')), isNull);
    });

    test(
        'two compensating bit-7 flips pass the weak checksum (why plausibility gates exist)',
        () {
      // 0x00 -> 0x80 twice adds 256: sum unchanged.
      final r = ResponseReader(2).feed(h('2b 00 80 80 00'));
      expect(r, isNotNull);
      expect(r!.data, [0x80, 0x80]);
    });

    test('across all captures: rejected exactly when the client retried', () {
      var accepted = 0, rejected = 0;
      for (final name in [
        'info',
        'info2',
        'readmem',
        'live',
        'faults',
        'faults2',
        'dump'
      ]) {
        final lines = capture(name);
        for (var i = 0; i + 1 < lines.length; i++) {
          if (lines[i].direction != CaptureDirection.tx ||
              lines[i + 1].direction != CaptureDirection.rx) {
            continue;
          }
          final f = parseHostBody(iterFrames(lines[i].bytes).single)!;
          bool ok;
          try {
            ok =
                ResponseReader(expectedLen(f)).feed(lines[i + 1].bytes) != null;
          } on ChecksumException {
            ok = false;
          }
          final retried = i + 2 < lines.length &&
              hexBytes(lines[i + 2].bytes) == hexBytes(lines[i].bytes);
          expect(ok, !retried,
              reason: '$name line ${i + 2}: ${hexBytes(lines[i + 1].bytes)}');
          ok ? accepted++ : rejected++;
        }
      }
      expect(rejected, 13);
      expect(accepted, 296);
      // ignore: avoid_print
      print(
          'captures: $accepted replies accepted, $rejected corrupted replies rejected');
    });
  });

  group('capture parsing', () {
    test('parses timestamps, direction and bytes', () {
      final lines = capture('readmem');
      expect(lines, hasLength(6));
      expect(lines.first.direction, CaptureDirection.tx);
      expect(hexBytes(lines.first.bytes), '2b c0 40');
      expect(lines.first.format(), startsWith('1792253664.153000 tx 2b c0 40'));
    });
  });
}
