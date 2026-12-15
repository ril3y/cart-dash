import 'dart:math' as math;

import 'package:vehicle_bus/vehicle_bus.dart';

import 'charge_summary.dart';
import 'model.dart';
import 'store.dart';

/// Cursors, replay identities and evidence are local to one device and pack.
typedef HistoryScope = ({String device, String pack, bool simulated});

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

/// Reconsider the complete device batch together. A second page can reveal
/// that two records from the same device compete for the same live charge.
List<StoredCharge> planHistory(LogStore store, HistoryScope scope,
    List<StoredCharge> existing, List<StoredCharge> additions) {
  final all = [...existing, ...additions];
  // Live session rows currently refer to the cart's single configured pack.
  final sessions = scope.pack == mainPack
      ? store.sessions(SessionTypes.charge,
          sim: scope.simulated, limit: 2147483647)
      : const <SessionRecord>[];
  final candidates = <String, List<SessionRecord>>{};
  final contenders = <int, int>{};
  for (final row in all) {
    final record = row.charge;
    final end = record.endedAt;
    if (record.time != HistoryTime.device || end == null) continue;
    final start = end.subtract(record.duration ?? Duration.zero);
    final near = <SessionRecord>[];
    for (final s in sessions) {
      final observedEnd = s.endedAt;
      if (s.startedAt.isAfter(end.add(_clockSlack)) ||
          (observedEnd != null &&
              observedEnd.isBefore(start.subtract(_clockSlack)))) {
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
    if (near != null && near.isEmpty && scope.pack == mainPack) {
      disposition = HistoryDisposition.missed;
    } else if (near != null && near.any((s) => s.isOpen)) {
      disposition = HistoryDisposition.pending;
      if (near.length == 1) sessionId = near.single.id;
    } else if (near != null &&
        near.length == 1 &&
        contenders[near.single.id] == 1) {
      final s = near.single;
      disposition = _matchClosed(store, row.charge, s);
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

HistoryDisposition _matchClosed(
    LogStore store, PastCharge record, SessionRecord s) {
  final end = record.endedAt!;
  final duration = record.duration;
  final endAligned = end.difference(s.endedAt!).abs() <= _clockSlack;
  final startAligned = duration != null &&
      duration > Duration.zero &&
      s.startKnown &&
      end.subtract(duration).difference(s.startedAt).abs() <= _clockSlack;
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
          !s.endedAt!.isAfter(end.add(_clockSlack))) ||
      (endAligned && ahAligned)) {
    return HistoryDisposition.partial;
  }
  return HistoryDisposition.unresolved;
}
