import 'dart:convert';
import 'dart:typed_data';

import 'package:excar_protocol/excar_protocol.dart';
import 'package:excar_protocol/target.dart';
import 'package:excar_protocol/tuning_write.dart';

/// How the fake target reacts to the read commands.
enum SimFirmware {
  /// Like the owner's CM7 controller: READMEM -> INVCMD, only READMEM_EX
  /// answers (verified on hardware 2026-10-17).
  cm7,

  /// Answers READMEM and READMEM_EX (generic FreeMASTER v3 target).
  permissive,
}

/// In-memory FreeMASTER v3 target (port of `simulator.py` FakeTarget):
/// byte-addressed little-endian RAM answering the read commands. Anything
/// that is not a whitelisted read is answered INVCMD and recorded in
/// [forbiddenSeen] (tests assert it stays empty).
class SimTarget {
  SimTarget({
    Uint8List? ram,
    this.firmware = SimFirmware.cm7,
    this.cmdBuffSize = 43,
    this.description = 'CM7 FreeMASTER',
    this.cfgFlags = 0,
    this.dataBusWidth = 1,
  }) : ram = ram ?? Uint8List(0x10000);

  /// RAM image rebuilt from a seed (see `tool/build_sim_seed.dart`).
  factory SimTarget.fromSeed(String seedJson,
      {SimFirmware firmware = SimFirmware.cm7}) {
    final j = jsonDecode(seedJson) as Map<String, dynamic>;
    final ram = Uint8List(0x10000);
    for (final s in (j['segments'] as List).cast<Map<String, dynamic>>()) {
      ram.setAll(s['a'] as int, parseHex(s['hex'] as String));
    }
    final b = j['board'] as Map<String, dynamic>;
    return SimTarget(
      ram: ram,
      firmware: firmware,
      cmdBuffSize: b['cmd_buff_size'] as int,
      description: b['description'] as String,
      cfgFlags: b['cfg_flags'] as int,
      dataBusWidth: b['data_bus_width'] as int,
    );
  }

  final Uint8List ram;

  /// Mutable so tests can change behaviour mid-session.
  SimFirmware firmware;
  final int cmdBuffSize;
  final String description;
  final int cfgFlags;
  final int dataBusWidth;

  /// Every command byte received, in order.
  final List<int> commandsSeen = [];

  /// Non-whitelisted commands received (must stay empty).
  final List<int> forbiddenSeen = [];

  /// Test-only: accept the narrow tuning write (WRITEMEM_EX to one of the
  /// four TFW-P0301 targets, checked with assertTuningWriteFrame) and apply
  /// it to RAM. Off by default: every write is then INVCMD and lands in
  /// [forbiddenSeen], as on a read-only target.
  bool acceptTuningWrites = false;

  /// Tuning writes received and accepted, in order.
  final List<TuningWriteFrame> tuningWritesSeen = [];

  /// Test-only: what is stored for an accepted write (default: the value
  /// written), to simulate a controller that clamps or ignores a value.
  int Function(TuningWriteFrame f)? storeTuning;

  /// Test-only: answer the next accepted tuning write with nothing (after
  /// applying it), as when the reply is lost.
  bool dropNextTuningReply = false;
  int requests = 0;

  ByteData get _bd => ByteData.sublistView(ram);
  int u16(int addr) => _bd.getUint16(addr, Endian.little);
  int u32(int addr) => _bd.getUint32(addr, Endian.little);
  void setU16(int addr, int v) =>
      _bd.setUint16(addr, v & 0xFFFF, Endian.little);
  void setI16(int addr, int v) =>
      _bd.setInt16(addr, v.clamp(-32768, 32767), Endian.little);
  void setU32(int addr, int v) =>
      _bd.setUint32(addr, v & 0xFFFFFFFF, Endian.little);

  /// GETINFO data exactly as the owner's controller sends it.
  Uint8List getInfoData() {
    final d = Uint8List(getInfoReplyLength);
    d.setAll(0, [3, cfgFlags, dataBusWidth, 2, 0, cmdBuffSize]);
    ByteData.sublistView(d)
      ..setUint16(6, 4132, Endian.little)
      ..setUint16(8, 0x8064, Endian.little);
    final name = ascii.encode(description);
    d.setAll(10, name.take(getInfoDescrSize - 1));
    return d;
  }

  /// Answers every frame in [bytes] (a host->target stream).
  Uint8List handle(List<int> bytes) {
    final out = BytesBuilder(copy: false);
    for (final body in iterFrames(bytes)) {
      out.add(_answer(body));
    }
    return out.toBytes();
  }

  Uint8List _answer(List<int> body) {
    requests++;
    final f = parseHostBody(body);
    if (f == null) return encodeResponse(stsCmdTooLong);
    commandsSeen.add(f.cmd);
    if (!f.checksumOk) return encodeResponse(stsCmdCsErr);
    if (acceptTuningWrites && f.cmd == cmdWriteMemEx) {
      try {
        final w = assertTuningWriteFrame([sob, ...stuff(body)]);
        tuningWritesSeen.add(w);
        setI16(w.target.addr, storeTuning?.call(w) ?? w.raw);
        if (dropNextTuningReply) {
          dropNextTuningReply = false;
          return Uint8List(0);
        }
        return encodeResponse(stsOk);
      } on TuningWriteRefused {
        forbiddenSeen.add(f.cmd);
        return encodeResponse(stsInvCmd);
      }
    }
    if (!f.isReadOnly) {
      forbiddenSeen.add(f.cmd);
      return encodeResponse(stsInvCmd);
    }
    final bd = ByteData.sublistView(f.data);
    final cm7 = firmware == SimFirmware.cm7;
    switch (f.cmd) {
      case cmdGetInfo:
        return encodeResponse(stsOk, getInfoData());
      case cmdReadMem:
        if (cm7) return encodeResponse(stsInvCmd);
        return _readMem(f.data[0], bd.getUint16(1, Endian.little));
      case cmdReadMemEx:
        return _readMem(f.data[0], bd.getUint32(1, Endian.little));
      default:
        // Unreachable while the whitelist is {C0, 01, 04}.
        return encodeResponse(stsInvCmd);
    }
  }

  Uint8List _readMem(int n, int addr) {
    if (n > cmdBuffSize - 1) return encodeResponse(stsRspBuffOvf);
    return _mem(addr, n);
  }

  Uint8List _mem(int addr, int n) {
    if (addr + n > ram.length) return encodeResponse(stsEAccess);
    return encodeResponse(stsOk, ram.sublist(addr, addr + n));
  }
}
