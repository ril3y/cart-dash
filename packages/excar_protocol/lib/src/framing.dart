import 'dart:typed_data';

import 'errors.dart';
import 'opcodes.dart';

/// Start-of-block byte (`+`). Inside a frame every 0x2B is sent twice.
const int sob = 0x2B;

/// Two's-complement checksum over everything after the SOB (CMD/STATUS..DATA):
/// the sum of all bytes after SOB *including* CS is 0 mod 256.
int checksum(Iterable<int> body) {
  var s = 0;
  for (final b in body) {
    s += b;
  }
  return (-s) & 0xFF;
}

/// True when the de-stuffed [body] (CMD/STATUS..CS) sums to 0 mod 256.
bool checksumOk(Iterable<int> body) {
  var s = 0;
  for (final b in body) {
    s += b;
  }
  return s & 0xFF == 0;
}

/// Doubles every SOB byte (the receiver drops the duplicate).
Uint8List stuff(List<int> body) {
  final out = BytesBuilder(copy: false);
  for (final b in body) {
    out.addByte(b);
    if (b == sob) out.addByte(sob);
  }
  return out.toBytes();
}

/// Encodes a host->target command frame.
///
/// Throws [ForbiddenOpcodeException] for any [cmd] outside
/// [kReadOnlyOpcodes] - this is the one gate every outgoing byte passes.
/// Throws [ArgumentError] when [data] has the wrong length for a fast command
/// or is longer than 255 bytes.
Uint8List encodeCommand(int cmd, [List<int> data = const []]) {
  if (cmd < 0 || cmd > 0xFF || !isReadOnlyOpcode(cmd)) {
    throw ForbiddenOpcodeException(cmd & 0xFF);
  }
  final body = <int>[];
  if (isFastCommand(cmd)) {
    if (data.length != fastPayloadLength(cmd)) {
      throw ArgumentError('fast cmd 0x${cmd.toRadixString(16)} needs '
          '${fastPayloadLength(cmd)} data bytes, got ${data.length}');
    }
    body
      ..add(cmd)
      ..addAll(data);
  } else {
    if (data.length > 0xFF) throw ArgumentError('payload too long');
    body
      ..add(cmd)
      ..add(data.length)
      ..addAll(data);
  }
  for (final b in data) {
    if (b < 0 || b > 0xFF) throw ArgumentError('data byte out of range: $b');
  }
  body.add(checksum(body));
  return Uint8List.fromList([sob, ...stuff(body)]);
}

/// A de-stuffed host->target frame as seen by a target, simulator or bridge.
class HostFrame {
  const HostFrame(this.cmd, this.data, this.checksumOk);
  final int cmd;
  final Uint8List data;
  final bool checksumOk;
  bool get isReadOnly => isReadOnlyOpcode(cmd);
  @override
  String toString() => 'HostFrame(${opcodeName(cmd)}, ${data.length} B'
      '${checksumOk ? '' : ', BAD CS'})';
}

/// Parses one de-stuffed host frame body (CMD [LEN] DATA CS), as yielded by
/// [iterFrames]. Returns null when the body is too short for its own header.
/// Unknown opcodes are parsed too (a target must be able to refuse them).
HostFrame? parseHostBody(List<int> body) {
  if (body.length < 2) return null;
  final cmd = body[0];
  if (isFastCommand(cmd)) {
    final n = fastPayloadLength(cmd);
    if (body.length != 1 + n + 1) return null;
    return HostFrame(
        cmd, Uint8List.fromList(body.sublist(1, 1 + n)), checksumOk(body));
  }
  if (body.length < 3) return null;
  final n = body[1];
  if (body.length != 2 + n + 1) return null;
  return HostFrame(
      cmd, Uint8List.fromList(body.sublist(2, 2 + n)), checksumOk(body));
}

/// Splits a raw byte stream into de-stuffed frame bodies (bytes starting at
/// CMD/STATUS, ending with CS). Boundaries are the next unescaped SOB, which is
/// how a passive capture has to be segmented (replies carry no length).
Iterable<Uint8List> iterFrames(List<int> stream) sync* {
  var cur = <int>[];
  var inFrame = false;
  var lastSob = false;
  for (final b in stream) {
    if (b == sob) {
      if (lastSob) {
        lastSob = false;
        if (inFrame) cur.add(sob);
        continue;
      }
      lastSob = true;
      continue;
    }
    if (lastSob) {
      lastSob = false;
      if (inFrame && cur.isNotEmpty) yield Uint8List.fromList(cur);
      cur = <int>[];
      inFrame = true;
    }
    if (inFrame) cur.add(b);
  }
  if (inFrame && cur.isNotEmpty) yield Uint8List.fromList(cur);
}

/// Hex helper used in logs and tests: `2b c0 40`.
String hexBytes(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');

/// Parses `2b c0 40` / `2bc040` into bytes.
Uint8List parseHex(String hex) {
  final s = hex.replaceAll(RegExp(r'\s+'), '');
  if (s.length.isOdd) throw FormatException('odd hex length', hex);
  return Uint8List.fromList([
    for (var i = 0; i < s.length; i += 2)
      int.parse(s.substring(i, i + 2), radix: 16)
  ]);
}
