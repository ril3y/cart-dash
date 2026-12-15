/// Charges a device kept its own record of (a charger's or a BMS's
/// history), whatever the device: the contract between a device's
/// history reader (in its adapter) and the dash's log, which stores and
/// shows them. Most charging happens with the key off, while the dash
/// sleeps; a device that keeps a log can say what happened then.
///
/// Display only, for now: imported charges do not move the SOC estimate or
/// reset the trip meter (review 2026-12-14: a record does not say where it
/// falls relative to driving after wake-up, nor that the pack was full).
library;

/// How far a record's end time can be trusted.
enum HistoryTime {
  /// The device's clock, consistent with the dash's and its neighbours.
  device,

  /// A valid date that disagrees with the dash's clock (in the future) or
  /// with the device's own order (before the previous record's end).
  disagrees,

  /// The device kept no usable date (clock never set, fields out of
  /// range): shown as "time unknown", in device order.
  unknown,
}

/// How long a [DeviceClockCheck] is trusted for records around it (by the
/// device's own time): device clocks drift and get reset, so one check
/// never speaks for records far from it.
const kClockCheckSpan = Duration(days: 14);

/// How far a device clock is assumed to drift per day away from a check
/// (a conservative bound for an uncompensated RTC crystal, which is
/// typically within 5 s/day).
const kClockDriftPerDay = Duration(minutes: 1);

/// A correction less certain than this is not used (the time stays
/// unverified).
const kMaxClockUncertainty = Duration(minutes: 10);

/// Evidence of how a device's own clock relates to real time: the same
/// instant on both clocks. Taken from something the device counts itself
/// or an end the dash saw happen, on a dash clock known to be right;
/// never inferred from a candidate match.
class DeviceClockCheck {
  const DeviceClockCheck({
    required this.deviceAt,
    required this.realAt,
    required this.uncertainty,
    required this.basis,
    this.era,
  });

  /// The device's era the check was taken in ([PastCharge.era]).
  final String? era;

  /// The instant on the device's clock (as its records would stamp it).
  final DateTime deviceAt;

  /// The same instant in real time.
  final DateTime realAt;

  /// Plus or minus: how well the pairing is known (minute-resolution
  /// device times, poll intervals).
  final Duration uncertainty;

  /// What it came from: `elapsed` (the device's own count of time since an
  /// event) or `witnessed` (the dash saw the event happen).
  final String basis;

  /// Device time minus real time (positive: the device clock is ahead).
  Duration get offset => deviceAt.difference(realAt);

  /// It speaks for a record the device stamped at [deviceTime].
  bool covers(DateTime deviceTime) =>
      deviceTime.difference(deviceAt).abs() <= kClockCheckSpan;

  /// The real time for [deviceTime] by this check.
  DateTime realFor(DateTime deviceTime) => deviceTime.subtract(offset);

  /// The two disagree beyond their uncertainties (the clock jumped).
  bool disagreesWith(DeviceClockCheck o) =>
      (offset - o.offset).abs() > uncertainty + o.uncertainty;

  Map<String, Object?> toJson() => {
        'deviceAt': deviceAt.toIso8601String(),
        'realAt': realAt.toUtc().toIso8601String(),
        'uncertaintyS': uncertainty.inSeconds,
        'basis': basis,
        if (era != null) 'era': era,
      };

  static DeviceClockCheck? fromJson(Object? j) {
    if (j is! Map) return null;
    final d = DateTime.tryParse(j['deviceAt'] as String? ?? '');
    final r = DateTime.tryParse(j['realAt'] as String? ?? '');
    final u = j['uncertaintyS'];
    final b = j['basis'];
    if (d == null || r == null || u is! int || b is! String) return null;
    return DeviceClockCheck(
        deviceAt: d,
        realAt: r,
        uncertainty: Duration(seconds: u),
        basis: b,
        era: j['era'] as String?);
  }

  @override
  String toString() => 'DeviceClockCheck($basis offset ${offset.inSeconds} s '
      '±${uncertainty.inSeconds} s at ${realAt.toIso8601String()})';
}

/// A device time's correction to real time: what a set of
/// [DeviceClockCheck]s says for one record.
class ClockCorrection {
  const ClockCorrection(this.offset, this.uncertainty);

  /// Device time minus real time.
  final Duration offset;

  /// Plus or minus, including drift away from the checks.
  final Duration uncertainty;

  DateTime realFor(DateTime deviceTime) => deviceTime.subtract(offset);
}

/// Where a record's Ah came from.
enum HistoryAh { measured, derived, unknown }

/// One charge from a device's own history.
class PastCharge {
  const PastCharge({
    required this.device,
    required this.recordId,
    required this.outcome,
    this.order,
    this.endedAt,
    this.time = HistoryTime.unknown,
    this.duration,
    this.ampHours,
    this.ah = HistoryAh.unknown,
    this.startVolts,
    this.endVolts,
    this.reason,
    this.raw = const {},
    this.era,
  });

  /// The device's continuity marker for its clock and numbering (the
  /// Lester: its history epoch, `e<n>`, which changes when its log is
  /// reset). A [DeviceClockCheck] speaks only for records of its own era.
  final String? era;

  /// The device that kept it (stable across reconnects, e.g.
  /// `lester:<serial>`).
  final String device;

  /// Unique per [device] for this record, so a replay is recognised
  /// (the Lester: its charge number with the ring's epoch).
  final String recordId;

  /// The device's own order (charge number), for undated records.
  final int? order;

  /// complete | interrupted | fault | unknown (`battery.charge_outcome`'s
  /// words), by the device adapter's rules.
  final String outcome;

  /// As the device reported it; see [time] for how far to trust it.
  final DateTime? endedAt;
  final HistoryTime time;
  final Duration? duration;
  final double? ampHours;
  final HistoryAh ah;
  final double? startVolts;
  final double? endVolts;

  /// The device's own words for how it ended (display only).
  final String? reason;

  /// The device's fields as read, kept for reinterpretation later.
  final Map<String, Object?> raw;

  @override
  String toString() => 'PastCharge($device $recordId $outcome '
      '${endedAt?.toIso8601String() ?? 'time unknown'} ${time.name})';
}

/// What a read covered.
enum HistoryCoverage {
  /// First read of this device: its head is noted, nothing imported (the
  /// log only gains charges from here on).
  baseline,

  /// Everything since the cursor, with no gap.
  contiguous,

  /// Records were lost before this batch (the device's log was reset,
  /// wrapped or overwritten past the cursor): earlier charges are missing.
  gap,
}

/// One bounded read of a device's history.
class HistoryBatch {
  const HistoryBatch({
    required this.records,
    required this.nextCursor,
    required this.coverage,
    this.ignored = 0,
    this.more = false,
    this.clockCheck,
  });

  /// New charges, oldest first.
  final List<PastCharge> records;

  /// Where the next read starts (opaque to everything but the source).
  /// Store it with [records], in one step.
  final String nextCursor;
  final HistoryCoverage coverage;

  /// Records read but not charges (plug-in blips, empty records).
  final int ignored;

  /// More records are waiting past this batch: read again.
  final bool more;

  /// Evidence of the device's clock taken during this read, if any (store
  /// it with the batch; it applies to records near it, read now or before).
  final DeviceClockCheck? clockCheck;
}

/// The cart's one pack, until cart setup can describe more (same id as
/// cart_core's `PackReading.mainPack`).
const mainPack = 'main';

/// A device that keeps a history of charges (a capability: a cart has one
/// per such device, or none).
abstract interface class ChargeHistorySource {
  /// The device's stable identity; null until it is known (connected).
  String? get device;

  /// The pack its charges went into. One pack per cart for now
  /// ([mainPack]); a pack replacement or a second pack gets its own id once
  /// cart setup describes packs, so histories never mix across packs.
  String get pack;

  /// A simulated device (demo data): kept apart from live history and never
  /// reconciled with live sessions.
  bool get simulated;

  /// Can be read now (link up, not released to another app).
  bool get ready;

  /// Changes when the device may have new records on the same connection
  /// (a charge it was running ended): read again then, not only on
  /// reconnect. Any value; only a change matters.
  int get revision;

  /// The charges after [cursor] (null: never read, a baseline), at most
  /// [max] of them. Throws when the read fails: a failed read is never
  /// an empty one.
  Future<HistoryBatch> read(String? cursor, {int max = 50});
}

/// An empty baseline and a final synchronous check that the source still
/// owns the same idle snapshot. Check immediately before committing its
/// cursor: the link can change while the result is being delivered.
typedef HistoryBaseline = ({HistoryBatch batch, bool Function() stillCurrent});

/// Optional capability for a device whose retained records can be fenced
/// off when the pack or charger binding changes. Ordinary first discovery
/// still uses [ChargeHistorySource.read] with a null cursor.
abstract interface class CutoverHistorySource implements ChargeHistorySource {
  /// Exclude all records through a stable boundary. A successful batch has
  /// baseline coverage, no records and no more pages. If the source cannot
  /// establish the boundary now, throw so the same binding retries later.
  Future<HistoryBaseline> baselineAfterCutover();
}
