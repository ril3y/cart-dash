import 'dart:convert';

import 'package:cart_log/cart_log.dart';
import 'package:cart_setup/cart_setup.dart';

import '../trip/trip_meter.dart';

/// Classifies a setup inside the log's commit transaction, against the
/// setup that was actually committed. Pack state is split into named
/// fields so a new generation can retain just those that still apply.
SetupEffect classifyPackSetup(SetupCommitKind kind,
    Map<String, Object?>? committed, Map<String, Object?> candidate) {
  final next = CartSetup.fromJson(candidate);
  final issues = validateSetup(next);
  if (issues.isNotEmpty) throw SetupBlocked(issues.join(', '));
  if (committed == null) return const SetupEffect();
  final changes = classifySetupChange(CartSetup.fromJson(committed), next);
  final rebind = changes.contains(SetupChange.charger);
  final sign = changes.contains(SetupChange.currentSign);
  final reserve = changes.contains(SetupChange.packReserve);
  final calibration = changes.any((c) => c.invalidatesPackAnchors);
  final replace = kind == SetupCommitKind.replacePack;
  const learned = {'whPerMile', 'learnedMiles'};
  const tripSinceCharge = {
    'sinceCharge',
    'chargeSeen',
    'chargeInferred',
    'completionTaken'
  };
  final Set<String> carry;
  if (replace) {
    carry = sign ? const {} : learned;
  } else {
    carry = {
      'watering', // the physical pack is the same
      if (!sign) ...learned,
      if (!sign) ...tripSinceCharge,
      // A saved SOC may already have been clamped at the old reserve.
      if (!calibration && !reserve) 'lastSoc',
      if (rebind && !calibration && !reserve) 'estimate',
      // The charger's cumulative Ah belongs to its binding; it is a
      // separate row from the battery estimate and is never carried.
    };
  }
  return SetupEffect(
      changes: [for (final c in changes) c.name],
      recalibrates: calibration,
      rebinds: rebind,
      reprojects: reserve,
      signChanged: sign,
      carry: carry,
      transformCartState: sign ? _newSignSegment : null);
}

/// A sign correction starts new energy totals for the cart and for the
/// current drive. Each keeps its distance and moving time, and the miles
/// before this change have unknown energy coverage.
Map<String, String?> _newSignSegment(Map<String, String?> saved) {
  Map<String, Object?> resetTotals(Map<String, Object?> old) {
    final t = TripTotals.fromJson(old);
    return TripTotals(km: t.km, movingSeconds: t.movingSeconds, unknownKm: t.km)
        .toJson();
  }

  final total = saved['total'], drive = saved['drive'];
  final oldDrive =
      drive == null ? null : jsonDecode(drive) as Map<String, Object?>;
  return {
    if (total != null)
      'total':
          jsonEncode(resetTotals(jsonDecode(total) as Map<String, Object?>)),
    if (oldDrive != null)
      'drive': jsonEncode({
        ...oldDrive,
        'base': resetTotals(oldDrive['base'] as Map<String, Object?>)
      }),
  };
}
