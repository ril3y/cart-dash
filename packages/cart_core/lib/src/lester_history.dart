import 'dart:convert';

import 'package:charger_health/charger_health.dart'
    show ClassifiedRecord, RecordClass, classifyHistory;
import 'package:lester_protocol/lester_protocol.dart'
    show HistoryRecord, TerminationReason;
import 'package:vehicle_bus/vehicle_bus.dart';

/// What [LesterChargeHistory] needs from a live Lester link (the dash's
/// charger session implements it; tests use a fake).
abstract interface class LesterHistoryLink {
  /// Connected and identified, not released to another app.
  bool get ready;

  /// Changes when a new connection becomes ready, even for the same serial.
  int get connectionGeneration;

  /// The charger's serial number; null until identified.
  String? get serial;

  /// The last status says a charge is running (its record may not be
  /// final yet); null until a status read on the current connection.
  bool? get charging;

  /// Charges seen ending (charging -> not) on this link so far.
  int get chargesEnded;

  /// The charger's rated current, for the Ah plausibility check.
  double? get maxChargeAmps;

  /// The charger's running count of charge cycles (status field).
  Future<int> totalCycles();

  /// History record [index]: 0 is the newest cycle.
  Future<HistoryRecord> record(int index);

  /// Minutes since the charger's last charge cycle ended, by its own
  /// count (no clock involved); null when its firmware cannot say.
  Future<int?> minutesSinceLastCharge();
}

/// A Lester charger's own history of charges, as a [ChargeHistorySource]:
/// the only place that reads Lester history records.
///
/// - **Cursor**: `{e: epoch, n: cycle number, id: charge id}` of the last
///   record handled. The cycle count (`totalChargeCycles`) numbers records
///   (index 0 is cycle `total`); the 16-bit charge id checks it.
/// - **Gaps**: the count going backwards (a reset: a new epoch, so record
///   ids never collide), more new cycles than the ring keeps
///   ([ringSize]), or the record at the cursor no longer being the one
///   handled -> the batch says [HistoryCoverage.gap].
/// - **Held back**: while the charger reports charging, its newest record
///   may be the running charge, so it waits for the next read.
/// - **Not charges**: plug-in blips and empty (0 min) records, by
///   charger_health's classifier (counted in [HistoryBatch.ignored]),
///   unless they carry a fault.
/// - **Outcome** (review 2026-12-14): a recorded fault or thermal ending
///   -> fault; unplugged or manual stop -> interrupted; Progressive dV/dt
///   alone (this charger's normal end) -> complete; anything else,
///   including limits or a mix with them -> unknown. The raw bits are kept.
/// - **Clock check** (charger clock design, 2026-12-14): while idle, the
///   newest record's end (the charger's clock) is paired with "minutes
///   since the last charge" (its own count) taken on a dash clock that is
///   known to be right ([trustedNow]), all within one stable snapshot.
///   That pairing goes out as [HistoryBatch.clockCheck]; records keep the
///   charger's own times.
class LesterChargeHistory implements CutoverHistorySource {
  LesterChargeHistory(this._link,
      {DateTime? Function()? trustedNow, this.pack = mainPack})
      : _trustedNow = trustedNow ?? _never;

  final LesterHistoryLink _link;

  /// The real time, or null while the dash's clock is not verified (then
  /// no clock check is taken).
  final DateTime? Function() _trustedNow;
  static DateTime? _never() => null;

  /// The device's minute stamps and the minute count, both truncated.
  static const clockCheckResolution = Duration(minutes: 2);

  /// More than this between the reference clock and the stopwatch over one
  /// read: the reference clock was set, so no check.
  static const _clockJump = Duration(seconds: 2);

  static String _era(int epoch) => 'e$epoch';

  /// The status field is 16 bits; its top value means "longer ago".
  static const _minutesMax = 0xFFFF;

  /// The charger keeps its newest records only (as charger-kit reads it).
  static const ringSize = 220;

  @override
  final String pack;

  @override
  bool get simulated => false;

  @override
  String? get device {
    final s = _link.serial;
    return s == null || s.isEmpty ? null : 'lester:$s';
  }

  /// Ready once the charger is identified and its first status is in (to
  /// know whether its newest record may still be running).
  @override
  bool get ready => _link.ready && device != null && _link.charging != null;

  /// Bumps when a charge the link watched ends: its record may now be
  /// final (it was held back while running).
  @override
  int get revision => _link.chargesEnded;

  @override
  Future<HistoryBaseline> baselineAfterCutover() async {
    final dev = device;
    final connection = _link.connectionGeneration;
    final ended = _link.chargesEnded;
    bool stillCurrent() =>
        dev != null &&
        _link.ready &&
        device == dev &&
        _link.connectionGeneration == connection &&
        _link.charging == false &&
        _link.chargesEnded == ended;
    if (!stillCurrent()) _moved();

    // Exclude the raw head. A record already running at cutover belongs
    // before the boundary, so only take it once the link is stably idle.
    final total = await _link.totalCycles();
    if (total < 0) throw FormatException('cycle count $total');
    final id = total == 0 ? null : (await _link.record(0)).chargeId;
    if (id != null && id != (total & 0xFFFF)) _moved();
    final cursor = _Cursor(0, total, id);
    final clockCheck = await _clockCheck(cursor);
    if (await _link.totalCycles() != total || !stillCurrent()) _moved();
    return (
      batch: HistoryBatch(
          records: const [],
          nextCursor: cursor.encode(),
          coverage: HistoryCoverage.baseline,
          clockCheck: clockCheck),
      stillCurrent: stillCurrent,
    );
  }

  @override
  Future<HistoryBatch> read(String? cursor, {int max = 50}) async {
    final batch = await _read(cursor, max: max);
    final at = _Cursor.parse(batch.nextCursor);
    final check = at == null ? null : await _clockCheck(at);
    if (check == null) return batch;
    return HistoryBatch(
        records: batch.records,
        nextCursor: batch.nextCursor,
        coverage: batch.coverage,
        ignored: batch.ignored,
        more: batch.more,
        clockCheck: check);
  }

  /// The charger clock against real time, or null when it can't be taken
  /// now (dash clock unverified, charging, old firmware, no dated record,
  /// or the snapshot moved). Never fails the read.
  Future<DeviceClockCheck?> _clockCheck(_Cursor at) async {
    final charging = _link.charging;
    final ended = _link.chargesEnded;
    if (!_link.ready || (charging ?? true)) return null;
    if (_trustedNow() == null) return null;
    try {
      final total = await _link.totalCycles();
      // A reset the read has not seen: the check would cross eras.
      if (total <= 0 || total < at.cycle) return null;
      final newest = await _link.record(0);
      if (newest.chargeId != total & 0xFFFF) return null;
      final deviceEnd = endedAt(newest);
      if (deviceEnd == null) return null;
      final before = _trustedNow();
      final sw = Stopwatch()..start();
      final minutes = await _link.minutesSinceLastCharge();
      final real = _trustedNow();
      sw.stop();
      if (minutes == null || minutes < 0 || minutes >= _minutesMax) {
        return null;
      }
      if (before == null || real == null) return null;
      // The reference clock must have run with the stopwatch: a clock set
      // during the read (network time, a resume) makes the pairing wrong.
      if ((real.difference(before) - sw.elapsed).abs() > _clockJump) {
        return null;
      }
      // The same charge must still be the newest, and still idle.
      if (await _link.totalCycles() != total ||
          (_link.charging ?? true) ||
          _link.chargesEnded != ended) {
        return null;
      }
      return DeviceClockCheck(
          deviceAt: deviceEnd,
          realAt: real.subtract(Duration(minutes: minutes)),
          uncertainty: clockCheckResolution + sw.elapsed,
          basis: 'elapsed',
          era: _era(at.epoch));
    } on Object {
      return null;
    }
  }

  Future<HistoryBatch> _read(String? cursor, {required int max}) async {
    final dev = device;
    final charging = _link.charging;
    final ended = _link.chargesEnded;
    if (!_link.ready || dev == null || charging == null) {
      throw StateError('charger not ready');
    }
    final total = await _link.totalCycles();
    if (total < 0) throw FormatException('cycle count $total');
    // While charging, index 0 may be the running charge: start at 1.
    final skip = charging && total > 0 ? 1 : 0;
    final head = total - skip; // the newest cycle considered
    final kept = total < ringSize ? total : ringSize; // readable records
    final at = _Cursor.parse(cursor);

    if (at == null) {
      // First read: note the head, import nothing.
      if (head <= 0 || skip >= kept) {
        return HistoryBatch(
            records: const [],
            nextCursor: _Cursor(0, head < 0 ? 0 : head, null).encode(),
            coverage: HistoryCoverage.baseline);
      }
      final r = await _link.record(skip);
      if (r.chargeId != head & 0xFFFF) _moved();
      await _same(total, charging, ended);
      return HistoryBatch(
          records: const [],
          nextCursor: _Cursor(0, head, r.chargeId).encode(),
          coverage: HistoryCoverage.baseline);
    }

    var epoch = at.epoch;
    var from = at.cycle; // the last cycle handled
    var gap = false;
    // A reset only when the charger's own count went back: the newest
    // record held back while charging (head one behind) is not one.
    if (total < from) {
      // The count went back: the charger's log was reset.
      epoch++;
      from = 0;
      gap = true;
    }
    final fresh = head - from; // new cycles since the cursor
    // Records readable past the held-back one.
    final readable = kept - skip;
    final available = fresh < readable ? fresh : readable;
    if (available < fresh) gap = true; // overwritten before we read them
    if (available <= 0) {
      return HistoryBatch(
          records: const [],
          nextCursor: _Cursor(epoch, head < from ? from : head, at.id).encode(),
          coverage: gap ? HistoryCoverage.gap : HistoryCoverage.contiguous);
    }
    final take = available < max ? available : max;
    // Oldest first: indices skip+available-1 down to skip+available-take.
    final oldest = skip + available - 1;
    final newest = skip + available - take;
    final raws = <int, HistoryRecord>{};
    for (var i = oldest; i >= newest; i--) {
      raws[i] = await _link.record(i);
    }
    // The record before the oldest: the cursor's (continuity) and the
    // running total for a derived Ah.
    HistoryRecord? before;
    if (oldest + 1 < kept) {
      before = await _link.record(oldest + 1);
      if (!gap &&
          at.id != null &&
          from == at.cycle &&
          available == fresh &&
          before.chargeId != at.id) {
        gap = true; // not the record we handled last: overwritten
      }
    }
    // Each record's id must follow from its cycle number, and the count
    // must not have moved while reading: else the ring shifted under the
    // read (a charge ended meanwhile), so nothing is kept from it.
    for (final e in raws.entries) {
      final cycle = head - (e.key - skip);
      if (e.value.chargeId != cycle & 0xFFFF) _moved();
    }
    await _same(total, charging, ended);

    // Classified in cycle order (16-bit ids wrap: a running-total Ah needs
    // the real neighbour), keyed by cycle.
    final beforeCycle = head - (oldest + 1 - skip);
    final classified = {
      for (final c in classifyHistory([
        if (before != null) _withId(before, beforeCycle),
        for (final e in raws.entries) _withId(e.value, head - (e.key - skip)),
      ], maxChargeAmps: _link.maxChargeAmps))
        c.record.chargeId: c,
    };
    final out = <PastCharge>[];
    var ignored = 0;
    var prevEnd = before == null ? null : endedAt(before);
    for (var i = oldest; i >= newest; i--) {
      final r = raws[i]!;
      final cycle = head - (i - skip);
      final c = classified[cycle];
      final outcome = outcomeOf(r);
      final notCharge = c != null &&
          (c.recordClass == RecordClass.blip ||
              c.recordClass == RecordClass.noCharge);
      if (notCharge && outcome != 'fault') {
        ignored++;
        prevEnd = endedAt(r) ?? prevEnd;
        continue;
      }
      out.add(_charge(dev, epoch, cycle, r, c, outcome, prevEnd));
      prevEnd = endedAt(r) ?? prevEnd;
    }
    final last = raws[newest]!;
    return HistoryBatch(
      records: out,
      nextCursor:
          _Cursor(epoch, head - (newest - skip), last.chargeId).encode(),
      coverage: gap ? HistoryCoverage.gap : HistoryCoverage.contiguous,
      ignored: ignored,
      more: take < available,
    );
  }

  Never _moved() =>
      throw StateError('charge history moved during the read: retry');

  /// The cycle count is still [total], the charging status still
  /// [charging] and no charge ended since ([ended]): the snapshot held. A
  /// charge starting mid-read would make the newest record a running one
  /// read as if finished; one that also ended (idle, charging, idle) shows
  /// only in the ended count.
  Future<void> _same(int total, bool charging, int ended) async {
    if (await _link.totalCycles() != total) _moved();
    if (_link.charging != charging || _link.chargesEnded != ended) _moved();
  }

  /// [r] numbered by its cycle instead of its 16-bit id.
  static HistoryRecord _withId(HistoryRecord r, int cycle) => HistoryRecord(
        index: r.index,
        phase0: r.phase0,
        phase1: r.phase1,
        phase2: r.phase2,
        chargeId: cycle,
        chargeTimeMinutes: r.chargeTimeMinutes,
        ampHours: r.ampHours,
        beginVolts: r.beginVolts,
        endVolts: r.endVolts,
        powerCutback: r.powerCutback,
        error: r.error,
        warning: r.warning,
        fault1: r.fault1,
        fault2: r.fault2,
        termination: r.termination,
        flags: r.flags,
        temperature: r.temperature,
        profileNumber: r.profileNumber,
        timestampRaw: r.timestampRaw,
        raw: r.raw,
      );

  /// A record's end date, only when its packed fields are a real date
  /// (`DateTime` would roll 31 February into March).
  static DateTime? endedAt(HistoryRecord r) {
    final d = r.endedAt;
    if (d == null) return null;
    return d.month == r.month && d.day == r.day && d.hour == r.hour ? d : null;
  }

  PastCharge _charge(String dev, int epoch, int cycle, HistoryRecord r,
      ClassifiedRecord? c, String outcome, DateTime? prevEnd) {
    final end = endedAt(r);
    final HistoryTime time;
    if (end == null) {
      time = HistoryTime.unknown;
    } else if (prevEnd != null && end.isBefore(prevEnd)) {
      // Out of order with its neighbour. (A date ahead of the dash is not
      // wrong by itself: a fast clock is an offset clock checks explain.)
      time = HistoryTime.disagrees;
    } else {
      time = HistoryTime.device;
    }
    final ah = c?.ahEstimate;
    final reasons = [
      for (final t in TerminationReason.fromBits(r.termination)) t.label,
      if (r.error != 0) 'error ${r.error}',
      if (r.fault1 != 0 || r.fault2 != 0) 'fault ${r.fault1}/${r.fault2}',
    ];
    return PastCharge(
      device: dev,
      recordId: 'e$epoch-$cycle',
      order: cycle,
      outcome: outcome,
      endedAt: end,
      time: time,
      duration: Duration(minutes: r.chargeTimeMinutes),
      ampHours: ah,
      ah: ah == null
          ? HistoryAh.unknown
          : (c!.ahIsDerived ? HistoryAh.derived : HistoryAh.measured),
      startVolts: r.beginVolts,
      endVolts: r.endVolts,
      reason: reasons.isEmpty ? null : reasons.join(', '),
      era: _era(epoch),
      raw: {
        'chargeId': r.chargeId,
        'termination': r.termination,
        'flags': r.flags,
        'error': r.error,
        'warning': r.warning,
        'fault1': r.fault1,
        'fault2': r.fault2,
        'temperature': r.temperature,
        'profile': r.profileNumber,
        'timestampRaw': r.timestampRaw,
        'minutes': r.chargeTimeMinutes,
        'ampHours': r.ampHours,
        if (c != null) 'class': c.recordClass.name,
      },
    );
  }

  /// A record's outcome (see the class doc).
  static String outcomeOf(HistoryRecord r) {
    int bit(TerminationReason t) => t.bit;
    final term = r.termination;
    bool has(TerminationReason t) => term & bit(t) != 0;
    if (r.error != 0 ||
        r.fault1 != 0 ||
        r.fault2 != 0 ||
        has(TerminationReason.batteryOverTemp) ||
        has(TerminationReason.thermalRunaway)) {
      return 'fault';
    }
    if (has(TerminationReason.unplug) || has(TerminationReason.manualStop)) {
      return 'interrupted';
    }
    if (term == bit(TerminationReason.progressiveDvDt)) return 'complete';
    return 'unknown';
  }
}

class _Cursor {
  const _Cursor(this.epoch, this.cycle, this.id);

  final int epoch;

  /// The cycle number of the last record handled (0: none).
  final int cycle;

  /// Its 16-bit charge id (null: none read).
  final int? id;

  String encode() => jsonEncode({'v': 1, 'e': epoch, 'n': cycle, 'id': id});

  static _Cursor? parse(String? s) {
    if (s == null) return null;
    final m = jsonDecode(s);
    if (m is! Map || m['v'] != 1) throw FormatException('cursor $s');
    return _Cursor(m['e'] as int, m['n'] as int, m['id'] as int?);
  }
}
