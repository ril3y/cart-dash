// Committing a cart setup change, and the writer leases that make a change
// final: the log file is the one commit point for the setup, the pack
// epoch it implies and the state carried across it (cart setup slice 3).
//
// cart_log does not know the setup's shape: the caller passes the setup as
// JSON and a classifier that says, for the committed setup and the
// candidate, what the change does. The classification runs inside the
// commit transaction, against what is committed at that moment.
import 'dart:convert';

/// What the request means. The first commit is always [initialize]: it
/// records the setup the log already ran with (no epoch), and is refused
/// once one is recorded, as an [edit] is before. A replacement is only
/// ever asked for, never inferred from the settings (an identical pack is
/// still a new pack).
enum SetupCommitKind { initialize, edit, replacePack }

class SetupRequest {
  const SetupRequest({
    required this.opId,
    required this.kind,
    required this.baseRev,
    required this.setup,
    this.calibration,
    this.explicitFields = const {},
    this.profileDefault = false,
    this.wallAt,
    this.wallTrusted = false,
  });

  /// Chosen by the caller once per user action; a retry reuses it.
  final String opId;
  final SetupCommitKind kind;

  /// The setup revision the edit started from (0: none committed yet).
  final int baseRev;

  /// The candidate setup (portable JSON).
  final Map<String, Object?> setup;

  /// The candidate's pack calibration (chemistry, nominalV, seriesCells,
  /// ratedAh, usableFraction, currentSign), recorded on a new epoch.
  final Map<String, Object?>? calibration;

  /// Fields the owner selected or imported even if the value stayed the same.
  /// This intent stays local to the receipt and is never exported with a setup.
  final Set<String> explicitFields;

  /// An automatic profile default leaves the owner’s edit history unchanged.
  final bool profileDefault;

  /// When, by the dash clock: display only.
  final DateTime? wallAt;
  final bool wallTrusted;

  /// The request as compared on a retry: kind, base and payload, keys
  /// sorted (the op id identifies it; this says whether it is the same).
  String get canonical => _canonical({
        'kind': kind.name,
        'baseRev': baseRev,
        'setup': setup,
        'calibration': calibration,
        if (explicitFields.isNotEmpty)
          'explicitFields': explicitFields.toList()..sort(),
        if (profileDefault) 'profileDefault': true,
      });
}

/// What a change does, from the classifier.
class SetupEffect {
  const SetupEffect({
    this.changes = const [],
    this.recalibrates = false,
    this.rebinds = false,
    this.reprojects = false,
    this.signChanged = false,
    this.carry = const {},
    this.transformCartState,
  });

  /// The change names, for the record (`SetupChange` names).
  final List<String> changes;

  /// Capacity, chemistry or current sign: a new calibration revision.
  final bool recalibrates;

  /// The charger's target changed: a new binding (and history key).
  final bool rebinds;

  /// Pack-scoped saved state no longer reads the same (reserve, and
  /// anything that starts an epoch): a new projection generation.
  final bool reprojects;

  /// The current sign changed (no trip may span it).
  final bool signChanged;

  /// `pack_state` names copied into the new generation (e.g. learned
  /// Wh/mi on a replacement): the classifier decides, knowing the kind.
  final Set<String> carry;

  /// When a projection changes, returns the cart-wide fields to replace.
  /// The log archives each old value under the outgoing projection and
  /// writes the replacements in the setup transaction.
  final Map<String, String?> Function(Map<String, String?> saved)?
      transformCartState;

  bool get startsEpoch => recalibrates || rebinds;
}

/// The caller of a commit flushes its writers first, in the same
/// synchronous step (a recorder's buffered samples belong to the lease the
/// commit ends). A trip the commit closes is summarized by the next
/// recorder ([Recorder.finishPending]).
typedef SetupClassifier = SetupEffect Function(SetupCommitKind kind,
    Map<String, Object?>? committed, Map<String, Object?> candidate);

/// What a commit did (the same receipt again on a retry of its op id).
class SetupReceipt {
  const SetupReceipt({
    required this.rev,
    required this.epochSeq,
    required this.projection,
    required this.changes,
    this.replayed = false,
  });

  final int rev;
  final int epochSeq;
  final String projection;
  final List<String> changes;

  /// True when this op id had already been committed: nothing was done.
  final bool replayed;
}

/// The committed setup now.
class CommittedSetup {
  const CommittedSetup(this.rev, this.setup, this.projection, this.epochSeq,
      {this.kind = SetupCommitKind.edit});
  final SetupCommitKind kind;
  final int rev;
  final Map<String, Object?> setup;
  final String projection;
  final int epochSeq;
}

/// The base revision is not the committed one: someone committed since.
class SetupConflict implements Exception {
  const SetupConflict(this.baseRev, this.currentRev);
  final int baseRev;
  final int currentRev;

  @override
  String toString() =>
      'Setup changed meanwhile (edited from $baseRev, now $currentRev)';
}

/// The op id was committed with a different request.
class OpIdReused implements Exception {
  const OpIdReused(this.opId);
  final String opId;

  @override
  String toString() => 'Operation $opId was already used for another change';
}

/// The change cannot be committed now (a charge is open, the log is not
/// available).
class SetupBlocked implements Exception {
  const SetupBlocked(this.reason);
  final String reason;

  @override
  String toString() => 'Setup not committed: $reason';
}

/// A writer's right to write. A setup commit that starts an epoch or a
/// new projection, and every new lease, ends all earlier ones: a writer
/// left over from before (a detector, a recorder, a history reader) can
/// no longer append to what replaced it.
class LogLease {
  const LogLease(this.gen, this.epochSeq, this.projection);
  final int gen;
  final int epochSeq;
  final String? projection;

  @override
  String toString() => 'LogLease($gen, epoch $epochSeq)';
}

/// A write through a lease that has ended. Terminal for its writer.
class StaleLease implements Exception {
  const StaleLease(this.lease, this.currentGen);
  final LogLease lease;
  final int currentGen;

  @override
  String toString() => 'Lease ${lease.gen} ended (now $currentGen)';
}

String _canonical(Object? v) => jsonEncode(_sorted(v));

Object? _sorted(Object? v) => switch (v) {
      final Map<String, Object?> m => {
          for (final k in (m.keys.toList()..sort())) k: _sorted(m[k])
        },
      final List<Object?> l => [for (final e in l) _sorted(e)],
      _ => v,
    };
