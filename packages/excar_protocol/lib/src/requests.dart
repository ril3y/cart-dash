import 'dart:typed_data';

import 'framing.dart';
import 'opcodes.dart';

/// Number of data bytes in a GETINFO reply (after the status byte).
const int getInfoDescrSize = 25;
const int getInfoReplyLength = 6 + 2 + 2 + getInfoDescrSize;

/// A ready-to-send read request plus the reply length it expects.
class ReadRequest {
  ReadRequest._(this.cmd, this.frame, this.expectedLength);

  /// Builds a request through [encodeCommand], so the whitelist applies.
  factory ReadRequest(int cmd, List<int> data, int expectedLength) =>
      ReadRequest._(cmd, encodeCommand(cmd, data), expectedLength);

  final int cmd;

  /// Complete stuffed frame, SOB included.
  final Uint8List frame;

  /// Data bytes a successful reply carries (error replies carry none).
  final int expectedLength;

  @override
  String toString() =>
      'ReadRequest(${opcodeName(cmd)}, ${hexBytes(frame)}, expect $expectedLength)';
}

/// Little/big-endian address bytes: 2 bytes (16-bit form) or 4 (`_EX` form).
Uint8List addressBytes(int addr,
    {required bool extended, bool bigEndian = false}) {
  final n = extended ? 4 : 2;
  if (addr < 0 || (!extended && addr > 0xFFFF) || addr > 0xFFFFFFFF) {
    throw ArgumentError(
        'address 0x${addr.toRadixString(16)} does not fit $n bytes');
  }
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final shift = 8 * (bigEndian ? n - 1 - i : i);
    out[i] = (addr >> shift) & 0xFF;
  }
  return out;
}

/// GETINFO `2B C0 40`.
ReadRequest buildGetInfo() =>
    ReadRequest(cmdGetInfo, const [], getInfoReplyLength);

/// READVAR8/16/32 (16-bit address) or READVAR*_EX (32-bit address).
ReadRequest buildReadVar(int addr, int size,
    {bool extended = false, bool bigEndian = false}) {
  final base = switch (size) {
    1 => cmdReadVar8,
    2 => cmdReadVar16,
    4 => cmdReadVar32,
    _ => throw ArgumentError('READVAR size must be 1, 2 or 4, got $size'),
  };
  final cmd = base + (extended ? 0x10 : 0);
  return ReadRequest(
      cmd, addressBytes(addr, extended: extended, bigEndian: bigEndian), size);
}

/// READMEM `01 03 size addr16` or READMEM_EX `04 05 size addr32`.
ReadRequest buildReadMem(int addr, int size,
    {bool extended = false, bool bigEndian = false}) {
  if (size < 1 || size > 0xFF) {
    throw ArgumentError('READMEM size must be 1..255, got $size');
  }
  final cmd = extended ? cmdReadMemEx : cmdReadMem;
  return ReadRequest(
      cmd,
      [size, ...addressBytes(addr, extended: extended, bigEndian: bigEndian)],
      size);
}
