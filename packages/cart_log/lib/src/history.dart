import 'dart:math' as math;

import 'package:vehicle_bus/vehicle_bus.dart';

import 'charge_summary.dart';
import 'model.dart';
import 'store.dart';

/// Cursors, replay identities and evidence are local to one device and pack.
typedef HistoryScope = ({String device, String pack, bool simulated});

/// A reader still holds a binding the cart has since replaced.
class RetiredHistoryBinding implements Exception {
  const RetiredHistoryBinding(this.key);
  final String key;
  @override
  String toString() => 'Charge history binding $key has ended';
}

enum HistoryDisposition { missed, linked, partial, pending, unresolved }

class StoredCharge {
  const StoredCharge({
    required this.scope,
    required this.charge,
    required this.importedAt,
    required this.coverage,
    required this.disposition,
    this.sessionId,
  });

  final HistoryScope scope;
  final PastCharge charge;
  final DateTime importedAt;
  final HistoryCoverage coverage;
  final HistoryDisposition disposition;
  final int? sessionId;

  StoredCharge classified(HistoryDisposition disposition, [int? sessionId]) =>
      StoredCharge(
          scope: scope,
          charge: charge,
          importedAt: importedAt,
          coverage: coverage,
          disposition: disposition,
          sessionId: sessionId);
}

class HistoryGap {
  const HistoryGap(
      {required this.scope,
      required this.detectedAt,
      required this.afterCursor,
      this.afterRecordId});

  final HistoryScope scope;
  final DateTime detectedAt;
  final String? afterCursor;
  final String? afterRecordId;
}

/// Undated records sort by discovery, retaining the provider's device order
/// inside the batch. Discovery time is never exposed as a charge end time.
List<StoredCharge> sortedHistory(Iterable<StoredCharge> newestInsertedFirst) {
  DateTime sortTime(StoredCharge row) => row.charge.time == HistoryTime.device
      ? row.charge.endedAt ?? row.importedAt
      : row.importedAt;
  // Batches arrive oldest first, even for devices with no numeric order or
  // with an order that wraps. Opaque record IDs are not sequence numbers.
  final indexed = newestInsertedFirst.indexed.toList();
  indexed.sort((a, b) {
    final byTime = sortTime(b.$2).compareTo(sortTime(a.$2));
    return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
  });
  return [for (final (_, row) in indexed) row];
}

const _clockSlack = Duration(minutes: 2);

/// Most clock checks kept per device history (oldest dropped first).
const kMaxClockChecks = 400;

/// A new check that agrees with the last one this soon after it adds
/// nothing.
const kClockCheckRepeat = Duration(hours: 6);

/// What the device's clock checks say for a record it stamped [deviceTime]
/// in [era], or null: the time is unverified (never matched, never called
/// missed).
///
/// - Only checks of the same era, within [kClockCheckSpan], count.
/// - The nearest check on each side counts, with every check tied with it.
///   If any of those disagree (the clock was set between them, or two
///   checks contradict), there is no correction, whatever their order.
/// - Bracketed by agreeing checks: their larger uncertainty plus how far
///   apart they are. One side only: its uncertainty plus
///   [kClockDriftPerDay] for each day away, up to [kMaxClockUncertainty].
ClockCorrection? clockCorrectionFor(
    DateTime deviceTime, String? era, Iterable<DeviceClockCheck> checks) {
  final before = <DeviceClockCheck>[], after = <DeviceClockCheck>[];
  for (final c in checks) {
    if (c.era != era || !c.covers(deviceTime)) continue;
    final side = c.deviceAt.isAfter(deviceTime) ? after : before;
    if (side.isEmpty) {
      side.add(c);
      continue;
    }
    final d = c.deviceAt.difference(side.first.deviceAt);
    final nearer =
        identical(side, before) ? d > Duration.zero : d < Duration.zero;
    if (nearer) {
      side
        ..clear()
        ..add(c);
    } else if (d == Duration.zero) {
      side.add(c);
    }
  }
  final all = [...before, ...after];
  if (all.isEmpty) return null;
  for (var i = 0; i < all.length; i++) {
    for (var j = i + 1; j < all.length; j++) {
      if (all[i].disagreesWith(all[j])) return null;
    }
  }
  // Order-independent: each side's checks (tied at one device time) as the
  // midpoint of their offsets, uncertain by the largest uncertainty plus
  // half their spread.
  ClockCorrection combine(List<DeviceClockCheck> l) {
    var lo = l.first.offset, hi = lo, u = l.first.uncertainty;
    for (final c in l.skip(1)) {
      if (c.offset < lo) lo = c.offset;
      if (c.offset > hi) hi = c.offset;
      if (c.uncertainty > u) u = c.uncertainty;
    }
    final half = Duration(microseconds: (hi - lo).inMicroseconds ~/ 2);
    return ClockCorrection(lo + half, u + half);
  }

  ClockCorrection? bounded(Duration offset, Duration u) =>
      u > kMaxClockUncertainty ? null : ClockCorrection(offset, u);
  if (before.isNotEmpty && after.isNotEmpty) {
    final b = combine(before), a = combine(after);
    final nearBefore = deviceTime.difference(before.first.deviceAt) <=
        after.first.deviceAt.difference(deviceTime);
    final near = nearBefore ? b : a;
    final u = (b.uncertainty > a.uncertainty ? b.uncertainty : a.uncertainty) +
        (b.offset - a.offset).abs();
    return bounded(near.offset, u);
  }
  final side = before.isNotEmpty ? before : after;
  final c = combine(side);
  final days =
      deviceTime.difference(side.first.deviceAt).abs().inSeconds / 86400;
  final drift =
      Duration(microseconds: (kClockDriftPerDay.inMicroseconds * days).round());
  return bounded(c.offset, c.uncertainty + drift);
}

/// Whether [check] adds anything after [last] (the newest stored).
bool clockCheckIsNew(DeviceClockCheck? last, DeviceClockCheck check) =>
    last == null ||
    last.era != check.era ||
    last.disagreesWith(check) ||
    check.realAt.difference(last.realAt).abs() >= kClockCheckRepeat;

/// Reconsider the complete device batch together. A second page can reveal
/// that two records from the same device compete for the same live charge.
List<StoredCharge> planHistory(LogStore store, HistoryScope scope,
    List<StoredCharge> existing, List<StoredCharge> additions) {
  final all = [...existing, ...additions];
  // The key belongs to a physical installation and charger binding.
  // Calibration epochs keep that key; simulated data has its own scope.
  final epochs = store.packEpochs();
  final owner = epochs.where((e) => e.historyKey == scope.pack).firstOrNull;
  final knownPack = scope.simulated ? scope.pack == mainPack : owner != null;
  final sessions = knownPack ? store.historySessions(scope) : <SessionRecord>[];
  final successor = owner == null || scope.simulated
      ? null
      : epochs
          .where((e) => e.seq > owner.seq && e.owner != owner.owner)
          .firstOrNull;
  // A verified cutover can disprove a device date. Unverified wall time
  // never establishes ownership: the cursor barrier and session epochs do.
  final lower =
      !scope.simulated && (owner?.wallTrusted ?? false) ? owner?.wallAt : null;
  final upper = (successor?.wallTrusted ?? false) ? successor?.wallAt : null;
  final checks = store.clockChecks(scope);
  // The newest real time a check of each era has seen.
  final newestReal = <String?, DateTime>{};
  for (final c in checks) {
    final t = newestReal[c.era];
    if (t == null || c.realAt.isAfter(t)) newestReal[c.era] = c.realAt;
  }
  // Only sessions recorded on a confirmed dash clock have comparable
  // times. Insertion order is real order, and a frozen clock only runs
  // behind, so an unconfirmed session can only be a record's charge if no
  // confirmed session lies between them.
  final confirmed = [
    for (final s in sessions)
      if (s.clockConfirmed ?? false) s
  ];
  final unconfirmedIds = [
    for (final s in sessions)
      if (!(s.clockConfirmed ?? false)) s.id!
  ];
  bool unconfirmedMayBe(DateTime start, DateTime end, Duration slack) {
    int? lo, hi;
    for (final s in confirmed) {
      // Boundaries are reliably dated endpoints: a closed session's end (an
      // open one's last-seen time is not its end), or any start.
      final ended = s.endedAt;
      if (ended != null && ended.isBefore(start.subtract(slack))) {
        if (lo == null || s.id! > lo) lo = s.id;
      } else if (s.startedAt.isAfter(end.add(slack))) {
        if (hi == null || s.id! < hi) hi = s.id;
      }
    }
    return unconfirmedIds
        .any((id) => (lo == null || id > lo) && (hi == null || id < hi));
  }

  final blocked = <String>{};
  final candidates = <String, List<SessionRecord>>{};
  final realTimes = <String, (DateTime, Duration)>{};
  final contenders = <int, int>{};
  for (final row in all) {
    final record = row.charge;
    final deviceEnd = record.endedAt;
    if (record.time != HistoryTime.device || deviceEnd == null) continue;
    // The device's clock, corrected by checks near it; without them the
    // time is unverified and the record stays unresolved.
    final fix = clockCorrectionFor(deviceEnd, record.era, checks);
    if (fix == null) continue;
    final end = fix.realFor(deviceEnd);
    final slack = _clockSlack + fix.uncertainty;
    // Later than any real time a check has seen: not explained by them.
    final seen = newestReal[record.era];
    if (seen == null || end.isAfter(seen.add(slack))) continue;
    realTimes[record.recordId] = (end, slack);
    final start = end.subtract(record.duration ?? Duration.zero);
    if ((lower != null && start.subtract(fix.uncertainty).isBefore(lower)) ||
        (upper != null && !end.add(fix.uncertainty).isBefore(upper))) {
      continue;
    }
    if (unconfirmedMayBe(start, end, slack)) blocked.add(record.recordId);
    final near = <SessionRecord>[];
    for (final s in confirmed) {
      final observedEnd = s.endedAt;
      if (s.startedAt.isAfter(end.add(slack)) ||
          (observedEnd != null &&
              observedEnd.isBefore(start.subtract(slack)))) {
        continue;
      }
      near.add(s);
      contenders.update(s.id!, (n) => n + 1, ifAbsent: () => 1);
    }
    candidates[record.recordId] = near;
  }

  final newIds = {for (final r in additions) r.charge.recordId};
  final changes = <StoredCharge>[];
  for (final row in all) {
    final near = candidates[row.charge.recordId];
    var disposition = HistoryDisposition.unresolved;
    int? sessionId;
    if (blocked.contains(row.charge.recordId)) {
      // An unconfirmed session could be this charge: neither missed nor
      // linked to another.
    } else if (near != null && near.isEmpty && knownPack) {
      disposition = HistoryDisposition.missed;
    } else if (near != null && near.any((s) => s.isOpen)) {
      disposition = HistoryDisposition.pending;
      if (near.length == 1) sessionId = near.single.id;
    } else if (near != null &&
        near.length == 1 &&
        contenders[near.single.id] == 1) {
      final s = near.single;
      final (end, slack) = realTimes[row.charge.recordId]!;
      disposition = _matchClosed(store, row.charge, s, end, slack);
      if (disposition != HistoryDisposition.unresolved) sessionId = s.id;
    }
    if (newIds.contains(row.charge.recordId) ||
        row.disposition != disposition ||
        row.sessionId != sessionId) {
      changes.add(row.classified(disposition, sessionId));
    }
  }
  return changes;
}

/// [end] is the record's real end (its device time corrected), [slack]
/// the tolerance with the correction's uncertainty.
HistoryDisposition _matchClosed(LogStore store, PastCharge record,
    SessionRecord s, DateTime end, Duration slack) {
  final duration = record.duration;
  final endAligned = end.difference(s.endedAt!).abs() <= slack;
  final startAligned = duration != null &&
      duration > Duration.zero &&
      s.startKnown &&
      end.subtract(duration).difference(s.startedAt).abs() <= slack;
  // Distinct short charges can both fall inside the clock tolerance.
  // Require actual overlap before linking two known intervals.
  if (duration != null &&
      duration > Duration.zero &&
      (!s.endedAt!.isAfter(end.subtract(duration)) ||
          !s.startedAt.isBefore(end))) {
    return HistoryDisposition.unresolved;
  }
  final observedAh = chargeAhIn(store.metrics(s.id!));
  final ah = record.ampHours;
  final ahAligned = record.ah != HistoryAh.unknown &&
      ah != null &&
      ah > 0 &&
      observedAh != null &&
      observedAh > 0 &&
      (observedAh - ah).abs() <= math.max(0.2, ah * 0.1);
  final confirmed = s.outcomeAt != null ||
      const {
        EndReasons.complete,
        EndReasons.interrupted,
        EndReasons.fault,
        EndReasons.unplugged
      }.contains(s.endReason);
  if (confirmed) {
    final reason = s.endReason == EndReasons.unplugged
        ? EndReasons.interrupted
        : s.endReason;
    if (record.outcome != 'unknown' &&
        reason != EndReasons.stopped &&
        reason != record.outcome) {
      return HistoryDisposition.unresolved;
    }
    return endAligned && (startAligned || ahAligned)
        ? HistoryDisposition.linked
        : HistoryDisposition.unresolved;
  }
  // A partial trace can end long before the charger. Require independent
  // start evidence and real observed charging time, or a matching counter
  // and end. A bare overlap with a lost session is insufficient.
  if ((startAligned &&
          s.duration > Duration.zero &&
          !s.endedAt!.isAfter(end.add(slack))) ||
      (endAligned && ahAligned)) {
    return HistoryDisposition.partial;
  }
  return HistoryDisposition.unresolved;
}
