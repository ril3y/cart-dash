// Which physical pack is in the cart, under which calibration, read
// through which charger binding: the head unit's own record of it (never
// part of a portable cart setup). Kept in the log file (cart_log2.db), the
// one commit point for it.
//
// One row per change: a replacement starts a new installation, a
// calibration fix (capacity, chemistry, current sign) a new revision of
// the same one, a charger rebind a new binding (and history key). Every
// session records the epoch it was created in, so attribution never
// depends on the wall clock (this head unit's clock freezes while it
// sleeps).
import 'dart:convert';

import 'package:vehicle_bus/vehicle_bus.dart' show mainPack;

/// Why an epoch began.
enum PackEpochReason {
  /// Everything recorded before pack identities existed (and a fresh log).
  migrated,

  /// A different physical pack (an explicit request, never inferred).
  replaced,

  /// The same pack, recalibrated (capacity, chemistry or current sign).
  calibrated,

  /// The same pack and calibration, read through another charger.
  chargerRebound;

  static PackEpochReason parse(String s) =>
      values.firstWhere((r) => r.name == s);
}

class PackEpoch {
  const PackEpoch({
    required this.seq,
    required this.install,
    required this.rev,
    required this.binding,
    required this.historyKey,
    this.calibration,
    this.setupRev,
    required this.reason,
    this.wallAt,
    this.wallTrusted = false,
  });

  /// The first epoch: everything recorded before epochs, or a fresh log.
  static const first = PackEpoch(
      seq: 1,
      install: 1,
      rev: 0,
      binding: 1,
      historyKey: mainPack,
      reason: PackEpochReason.migrated);

  /// Order of commits (only ever grows).
  final int seq;

  /// The physical pack installation on this head unit: 1, 2, ...
  final int install;

  /// Calibration revision within [install].
  final int rev;

  /// Charger binding: 1, 2, ... (a new one on a rebind or a replacement).
  final int binding;

  /// `HistoryScope.pack` for charger history read under [binding]: `main`
  /// for the first.
  final String historyKey;

  /// The pack calibration in force: chemistry, nominalV, seriesCells,
  /// ratedAh, usableFraction, currentSign. Null until first recorded.
  final Map<String, Object?>? calibration;

  /// The setup revision that made it (null for the first).
  final int? setupRev;
  final PackEpochReason reason;

  /// When, by the dash clock: for display only, never for attribution.
  final DateTime? wallAt;

  /// [wallAt] came from a confirmed clock.
  final bool wallTrusted;

  /// Replay claims and history are owned per installation and binding (a
  /// recalibration keeps both).
  ({int install, int binding}) get owner =>
      (install: install, binding: binding);

  PackEpoch copyWith({Map<String, Object?>? calibration}) => PackEpoch(
      seq: seq,
      install: install,
      rev: rev,
      binding: binding,
      historyKey: historyKey,
      calibration: calibration ?? this.calibration,
      setupRev: setupRev,
      reason: reason,
      wallAt: wallAt,
      wallTrusted: wallTrusted);

  @override
  String toString() => 'PackEpoch(seq $seq, install $install, rev $rev, '
      'binding $binding, key $historyKey, ${reason.name})';
}

String? encodeJsonOrNull(Map<String, Object?>? m) =>
    m == null ? null : jsonEncode(m);

Map<String, Object?>? decodeJsonOrNull(Object? s) =>
    s is String ? jsonDecode(s) as Map<String, Object?> : null;
