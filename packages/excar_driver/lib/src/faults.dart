import 'dart:typed_data';

import 'package:excar_tables/excar_tables.dart';

/// Layouts from `bintelli-excar/python/excar/faults.py`:
///
/// - Active status (at *StatusPointer): two LE u32 words -> 64-bit mask; bit n
///   set => the fault (FaultIndex) / alarm (AlarmIndex) n is active.
/// - History (at *HistoryPointer, 256 B): 9 records x 28 B, then u16
///   last_index @252, u16 crc16 @254.
/// - Counters (at *CountersPointer, 128 B): 60 x u16, total @120, crc @122.
const int kHistorySize = 256;
const int kHistoryRecords = 9;
const int kHistoryRecordSize = 28;
const int kCountersSize = 128;
const int kCounterSlots = 60;

/// One active fault/alarm bit, resolved against the fault table.
class ActiveFault {
  const ActiveFault(this.bit, this.def);
  final int bit;

  /// Null when neither the table nor its fallback defines this bit.
  final FaultDef? def;

  int get code => def?.code ?? -1;
  String get name {
    final d = def;
    if (d == null) return 'unknown_bit_$bit';
    return d.fromFallback ? '${d.name} (per fallback table)' : d.name;
  }

  @override
  String toString() => 'ActiveFault(bit $bit: $name)';
}

/// Python `decode_active`.
List<ActiveFault> decodeActive(int maskLo, int maskHi, FaultTable table,
    {required bool alarms}) {
  final out = <ActiveFault>[];
  for (var b = 0; b < 64; b++) {
    final word = b < 32 ? maskLo : maskHi;
    if ((word >> (b % 32)) & 1 == 1) {
      out.add(ActiveFault(b, table.forBit(b, alarms: alarms)));
    }
  }
  return out;
}

/// The controller's snapshot stored with a history record: what the motor
/// and the pack were doing when the fault or alarm was set.
///
/// Same offsets and scales as the vendor tool's history table
/// (ExCarLIVE `InfoProcess.cs` / `DataAccess.cs`). Checked against a known
/// event on 2026-10-18: the UnderVoltageCutback on a bridge climb at
/// 85:09:23 reads 38.97 V at 179.8 A pack current, 1674 rpm, 212.5 A motor
/// current, which matches the climb. (The 0.87 V @ 157.5 A UnderVoltage at
/// 74:52:39 that looked "impossible" on 10-17 was compared with the cart
/// parked at READ time; the snapshot is from the moment of the fault.)
class HistorySnapshot {
  const HistorySnapshot({
    required this.motorRpm,
    required this.motorCurrentA,
    required this.motorUCurrentA,
    required this.motorWCurrentA,
    required this.dcCurrentA,
    required this.motorTempC,
    required this.dcVoltageV,
    required this.igbtTempC,
  });

  final double motorRpm;
  final double motorCurrentA;
  final double motorUCurrentA;
  final double motorWCurrentA;

  /// Pack (DC bus) current; positive = drawing from the pack.
  final double dcCurrentA;
  final int motorTempC;

  /// Pack (DC bus) voltage at the controller.
  final double dcVoltageV;
  final int igbtTempC;

  Map<String, Object> toJson() => {
        'motor_rpm': motorRpm,
        'motor_current_a': motorCurrentA,
        'motor_u_current_a': motorUCurrentA,
        'motor_w_current_a': motorWCurrentA,
        'dc_current_a': dcCurrentA,
        'motor_temp_c': motorTempC,
        'dc_voltage_v': dcVoltageV,
        'igbt_temp_c': igbtTempC,
      };
}

class HistoryRecord {
  const HistoryRecord({
    required this.slot,
    required this.rawCode,
    required this.subcode,
    required this.timeS,
    required this.mcState,
    required this.raw,
    required this.analog,
  });

  final int slot;

  /// Stored code (BCD on SW ID 1/2; see [normalizeCode]).
  final int rawCode;
  final int subcode;

  /// Controller runtime in seconds when recorded. Approximate: unsaved
  /// seconds are lost at key-off, so order by ring slot, not by time.
  final int timeS;
  final int mcState;

  /// The untouched 28-byte record.
  final Uint8List raw;
  final HistorySnapshot analog;

  bool get isEmpty => rawCode == 0;

  String get timeHms {
    final h = timeS ~/ 3600, m = timeS % 3600 ~/ 60, s = timeS % 60;
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

class FaultHistory {
  const FaultHistory(this.records, this.lastIndex, this.crc16);
  final List<HistoryRecord> records;
  final int lastIndex;
  final int crc16;

  /// Oldest -> newest: start after last_index, wrap, skip empty slots
  /// (last_index > 8 is treated as 0, like the vendor tool).
  List<HistoryRecord> get chronological {
    final last = lastIndex > kHistoryRecords - 1 ? 0 : lastIndex;
    final start = (last + 1) % kHistoryRecords;
    return [
      for (var k = 0; k < kHistoryRecords; k++)
        records[(start + k) % kHistoryRecords]
    ].where((r) => !r.isEmpty).toList();
  }
}

/// Python `decode_history`; analog fields divided by the live scales.
FaultHistory decodeHistory(Uint8List block,
    {num voltageScale = 1, num currentScale = 1, num rpmScale = 1}) {
  if (block.length < kHistorySize) {
    throw ArgumentError('history block must be $kHistorySize bytes');
  }
  final bd = ByteData.sublistView(block);
  const le = Endian.little;
  final recs = <HistoryRecord>[];
  for (var i = 0; i < kHistoryRecords; i++) {
    final o = i * kHistoryRecordSize;
    recs.add(HistoryRecord(
      slot: i,
      rawCode: bd.getUint16(o, le),
      subcode: bd.getUint16(o + 2, le),
      timeS: bd.getUint32(o + 4, le),
      mcState: bd.getUint16(o + 8, le),
      raw: Uint8List.fromList(block.sublist(o, o + kHistoryRecordSize)),
      analog: HistorySnapshot(
        motorRpm: bd.getInt16(o + 10, le) / rpmScale,
        motorCurrentA: bd.getUint16(o + 12, le) / currentScale,
        motorUCurrentA: bd.getInt16(o + 14, le) / currentScale,
        motorWCurrentA: bd.getInt16(o + 16, le) / currentScale,
        dcCurrentA: bd.getInt16(o + 18, le) / currentScale,
        motorTempC: bd.getInt16(o + 20, le),
        dcVoltageV: bd.getUint16(o + 22, le) / voltageScale,
        igbtTempC: bd.getInt16(o + 24, le),
      ),
    ));
  }
  return FaultHistory(recs, bd.getUint16(252, le), bd.getUint16(254, le));
}

/// Stored history code -> fault-table code. SW ID 1/2 store BCD
/// (0x17 -> fault 17), others store the code as-is.
int normalizeCode(int code, int? swId) {
  if (swId == 1 || swId == 2) {
    return int.tryParse(code.toRadixString(16)) ?? -code;
  }
  return code;
}

class FaultCounters {
  const FaultCounters(this.counts, this.total, this.crc16);
  final List<int> counts;
  final int total;
  final int crc16;
}

FaultCounters decodeCounters(Uint8List block) {
  if (block.length < kCountersSize) {
    throw ArgumentError('counters block must be $kCountersSize bytes');
  }
  final bd = ByteData.sublistView(block);
  return FaultCounters(
    [
      for (var i = 0; i < kCounterSlots; i++) bd.getUint16(i * 2, Endian.little)
    ],
    bd.getUint16(120, Endian.little),
    bd.getUint16(122, Endian.little),
  );
}

/// Faults or alarms, fully decoded.
class FaultSet {
  const FaultSet({
    required this.alarms,
    required this.maskLo,
    required this.maskHi,
    required this.active,
    required this.history,
    required this.counters,
    required this.table,
    required this.swId,
  });

  final bool alarms;
  final int maskLo;
  final int maskHi;
  final List<ActiveFault> active;
  final FaultHistory history;
  final FaultCounters counters;
  final FaultTable table;
  final int? swId;

  /// Fault definition for a history record (after BCD normalisation).
  FaultDef? defFor(HistoryRecord r) =>
      table.byCode[normalizeCode(r.rawCode, swId)];

  /// Non-zero counters with their definitions (index = Fault/AlarmIndex).
  List<(int index, int count, FaultDef? def)> get nonZeroCounters => [
        for (var i = 0; i < counters.counts.length; i++)
          if (counters.counts[i] != 0)
            (i, counters.counts[i], table.forBit(i, alarms: alarms))
      ];
}

class ExcarFaults {
  const ExcarFaults(this.faults, this.alarms);
  final FaultSet faults;
  final FaultSet alarms;
}
