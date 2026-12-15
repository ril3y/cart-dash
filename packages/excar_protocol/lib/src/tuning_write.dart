/// The ONLY write this package can encode: one 16-bit value to one of five
/// targets of firmware table TFW-P0301 (four throttle/speed tuning
/// parameters and the throttle offset), in controller RAM
/// (docs/specs/2026-11-26-drive-modes.md, sections 10 and 14).
///
/// - Separate from [encodeCommand], whose read-only whitelist is untouched:
///   the normal driver and every link still refuse anything but reads.
/// - Addresses and raw bounds are fixed here, not taken from a table at run
///   time; the writer checks the connected controller's table agrees before
///   it may use them.
/// - The frame is WRITEMEM_EX (0x05: size, addr32 LE, data), the write
///   counterpart of the only read this CM7 firmware accepts (READMEM_EX).
///   Whether the firmware accepts it is unverified: an INVCMD reply means
///   nothing was written.
/// - Never reachable: the EEPROM save (`InterfaceParameterRetain`), the
///   `DirtyFlag*` registers, every other control register, and any other
///   address or width.
library;

import 'dart:typed_data';

import 'framing.dart';


/// WRITEMEM_EX command code (only ever built by [encodeTuningWrite]).
const int cmdWriteMemEx = 0x05;

/// The firmware table these targets belong to.
const String kTuningTable = 'TFW-P0301';

/// One writable tuning parameter: name, RAM byte address, and the hard raw
/// envelope (signed Word16 in the table; the mode layer narrows this to
/// exact vectors).
class TuningTarget {
  const TuningTarget._(this.name, this.addr, this.minRaw, this.maxRaw);
  final String name;
  final int addr;
  final int minRaw;
  final int maxRaw;

  @override
  String toString() => 'TuningTarget($name @0x${addr.toRadixString(16)})';
}

/// Throttle map point near a quarter of the pedal; raw = % x 100.
const TuningTarget throMap1 = TuningTarget._('ThroMap1', 0x08FC, 0, 10000);

/// Throttle map point at half the pedal; raw = % x 100.
const TuningTarget throMap = TuningTarget._('ThroMap', 0x08FE, 0, 10000);

/// Speed-command ramp time ("Fwd Acc Partial"); raw = s x 1000 (0.5-10 s).
const TuningTarget spdRefLowAccTime =
    TuningTarget._('SpdRefLowAccTime', 0x0A2C, 500, 10000);

/// Forward speed limit; raw = rpm x RpmScale. Hard ceiling 6271 rpm (about
/// 30 mph on the owner's cart, the owner's decision); floor 1000 rpm.
const TuningTarget fwdSpeedLimit =
    TuningTarget._('FwdSpeedLimit', 0x0A1A, 1000, 6271);

/// Throttle offset: the output when the pedal first leaves the dead band;
/// raw = % x 100. Envelope 0-5 % only (the pedal-offset setting; the
/// service narrows it to exact values).
const TuningTarget throOffset = TuningTarget._('ThroOffset', 0x08FA, 0, 500);

/// Every writable target, by name. Nothing else can be written.
const Map<String, TuningTarget> kTuningTargets = {
  'ThroMap1': throMap1,
  'ThroMap': throMap,
  'SpdRefLowAccTime': spdRefLowAccTime,
  'FwdSpeedLimit': fwdSpeedLimit,
  'ThroOffset': throOffset,
};

/// Refused by [encodeTuningWrite] or [assertTuningWriteFrame].
class TuningWriteRefused implements Exception {
  TuningWriteRefused(this.message);
  final String message;
  @override
  String toString() => 'TuningWriteRefused: $message';
}

/// One encoded tuning write. Only [encodeTuningWrite] makes one.
class TuningWriteFrame {
  const TuningWriteFrame._(this.target, this.raw, this.bytes);
  final TuningTarget target;

  /// The signed 16-bit value written.
  final int raw;

  /// The exact bytes on the wire (SOB, body, checksum; stuffed).
  final Uint8List bytes;

  @override
  String toString() => 'TuningWriteFrame(${target.name} <- $raw)';
}

/// Encodes "write [raw] to [target]" for the CM7: WRITEMEM_EX, size 2,
/// little-endian address and value. [target] must be one of
/// [kTuningTargets] (the same constant) and [raw] inside its envelope.
TuningWriteFrame encodeTuningWrite(TuningTarget target, int raw) {
  if (!identical(kTuningTargets[target.name], target)) {
    throw TuningWriteRefused('not a tuning target: $target');
  }
  if (raw < target.minRaw || raw > target.maxRaw) {
    throw TuningWriteRefused('${target.name} raw $raw outside '
        '${target.minRaw}..${target.maxRaw}');
  }
  final v = raw & 0xFFFF;
  final a = target.addr;
  final data = [
    2, // size
    a & 0xFF, (a >> 8) & 0xFF, (a >> 16) & 0xFF, (a >> 24) & 0xFF,
    v & 0xFF, (v >> 8) & 0xFF,
  ];
  final body = [cmdWriteMemEx, data.length, ...data];
  body.add(checksum(body));
  return TuningWriteFrame._(
      target, raw, Uint8List.fromList([sob, ...stuff(body)]));
}

/// The link-side guard for writes: [frame] must be byte-for-byte what
/// [encodeTuningWrite] produces for one target and value. Returns them.
TuningWriteFrame assertTuningWriteFrame(List<int> frame) {
  final bodies = iterFrames(frame).toList();
  if (frame.isEmpty || frame[0] != sob || bodies.length != 1) {
    throw TuningWriteRefused('not exactly one frame');
  }
  final b = bodies.single;
  if (b.length != 10 || b[0] != cmdWriteMemEx || b[1] != 7 || b[2] != 2) {
    throw TuningWriteRefused('not a 2-byte WRITEMEM_EX');
  }
  final addr = b[3] | (b[4] << 8) | (b[5] << 16) | (b[6] << 24);
  final target = kTuningTargets.values.where((t) => t.addr == addr);
  if (target.isEmpty) {
    throw TuningWriteRefused('address 0x${addr.toRadixString(16)} is not '
        'a tuning target');
  }
  final u = b[7] | (b[8] << 8);
  final raw = u >= 0x8000 ? u - 0x10000 : u;
  final f = encodeTuningWrite(target.single, raw);
  if (!_same(f.bytes, frame)) {
    throw TuningWriteRefused('non-canonical frame');
  }
  return f;
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
