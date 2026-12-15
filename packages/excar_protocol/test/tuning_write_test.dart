import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_protocol/tuning_write.dart';
import 'package:test/test.dart';

// The one narrow write: five TFW-P0301 targets (four tuning parameters and
// the throttle offset), RAM only. The
// read-only whitelist and encodeCommand are unchanged.
void main() {
  test('the read-only whitelist still refuses every write opcode', () {
    for (final cmd in [0x02, 0x03, 0x05, 0x06, 0xE3, 0xE4, 0xF0, 0xF1]) {
      expect(() => encodeCommand(cmd, const [2, 0, 0, 0, 0, 0, 0]),
          throwsA(isA<ForbiddenOpcodeException>()),
          reason: '0x${cmd.toRadixString(16)}');
    }
    expect(isReadOnlyOpcode(cmdWriteMemEx), isFalse);
  });

  test('exactly five targets, fixed addresses', () {
    expect(kTuningTargets.keys, [
      'ThroMap1',
      'ThroMap',
      'SpdRefLowAccTime',
      'FwdSpeedLimit',
      'ThroOffset',
    ]);
    expect(throOffset.addr, 0x08FA);
    expect(throOffset.maxRaw, 500, reason: 'the offset envelope: 0-5 %');
    expect(() => encodeTuningWrite(throOffset, 501),
        throwsA(isA<TuningWriteRefused>()));
    expect(() => encodeTuningWrite(throOffset, -1),
        throwsA(isA<TuningWriteRefused>()));
    expect(throMap1.addr, 0x08FC);
    expect(throMap.addr, 0x08FE);
    expect(spdRefLowAccTime.addr, 0x0A2C);
    expect(fwdSpeedLimit.addr, 0x0A1A);
    expect(fwdSpeedLimit.maxRaw, 6271, reason: 'the 30 mph ceiling');
  });

  test('frame: WRITEMEM_EX, size 2, LE address and value, checksum', () {
    final f = encodeTuningWrite(throMap1, 3000);
    // 2B 05 07 02 FC 08 00 00 B8 0B cs
    expect(f.bytes.sublist(0, 10),
        [0x2B, 0x05, 0x07, 0x02, 0xFC, 0x08, 0x00, 0x00, 0xB8, 0x0B]);
    // The checksum here is 0x2B itself, so it is stuffed (doubled) on the
    // wire: check the unstuffed body.
    expect(f.bytes.sublist(10), [0x2B, 0x2B]);
    expect(checksumOk(iterFrames(f.bytes).single), isTrue);
    expect(f.raw, 3000);
  });

  test('a 0x2B byte in the body is stuffed', () {
    final f = encodeTuningWrite(throMap1, 0x2B); // 43
    expect(f.bytes.where((b) => b == 0x2B).length, greaterThanOrEqualTo(3));
    expect(assertTuningWriteFrame(f.bytes).raw, 0x2B);
  });

  test('values outside a target envelope are refused', () {
    expect(() => encodeTuningWrite(throMap1, -1),
        throwsA(isA<TuningWriteRefused>()));
    expect(() => encodeTuningWrite(throMap, 10001),
        throwsA(isA<TuningWriteRefused>()));
    expect(() => encodeTuningWrite(fwdSpeedLimit, 6272),
        throwsA(isA<TuningWriteRefused>()));
    expect(() => encodeTuningWrite(spdRefLowAccTime, 499),
        throwsA(isA<TuningWriteRefused>()));
  });

  test('the link guard accepts only canonical frames for the five targets',
      () {
    final ok = encodeTuningWrite(fwdSpeedLimit, 6271);
    expect(assertTuningWriteFrame(ok.bytes).target, fwdSpeedLimit);

    // Another address (InterfaceParameterRetain 0x00BE, the EEPROM save).
    final eeprom = [...ok.bytes];
    eeprom[4] = 0xBE;
    eeprom[5] = 0x00;
    expect(() => assertTuningWriteFrame(eeprom),
        throwsA(isA<TuningWriteRefused>()));
    // Over the ceiling, with a fixed-up checksum.
    final over = encodeTuningWrite(fwdSpeedLimit, 6271).bytes.toList();
    over[8] = 0x80; // 6272 = 0x1880
    over[10] = checksum(over.sublist(1, 10));
    expect(() => assertTuningWriteFrame(over),
        throwsA(isA<TuningWriteRefused>()));
    // A read frame, trailing bytes, two frames.
    expect(() => assertTuningWriteFrame(encodeCommand(cmdGetInfo)),
        throwsA(isA<TuningWriteRefused>()));
    expect(() => assertTuningWriteFrame([...ok.bytes, 0x00]),
        throwsA(isA<TuningWriteRefused>()));
    expect(() => assertTuningWriteFrame([...ok.bytes, ...ok.bytes]),
        throwsA(isA<TuningWriteRefused>()));
  });

  test('the read-only frame check on the normal path still rejects it', () {
    final f = encodeTuningWrite(throMap, 6000);
    final body = iterFrames(f.bytes).single;
    expect(parseHostBody(body)!.isReadOnly, isFalse);
  });
}
