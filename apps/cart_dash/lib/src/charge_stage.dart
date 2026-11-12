/// Wording for the charger's stages, shared by the car stage and Charging.
///
/// The words follow what the charger reports, never the battery type we
/// assume: a lead-acid profile on the Lester runs a post-charge equalize
/// and/or balance cycle, a lithium profile normally reports neither, so the
/// dash never claims a stage the charger did not report.
library;

import 'format.dart';

/// The charger's post-charge stages: the battery is full and the charger is
/// evening out the cells. A "time to full" means nothing here.
bool isPostCharge(String? stage) => stage == 'equalize' || stage == 'balance';

/// "Equalizing" / "Balancing" while the charger reports that stage, else null.
String? postChargeLine(String? stage) => switch (stage) {
      'equalize' => 'Equalizing',
      'balance' => 'Balancing',
      _ => null,
    };

/// The line under the SOC while charging (car stage, idle saver): what the
/// charger is doing post-charge, "Topping off" with no time left, in the
/// finish stage or at a [soc] that shows as 100 %, else "Full in …"; null
/// without a countdown. The charger's minutes-left figure runs on past full:
/// the dash read "Full in 2 h 55 m" under 100 % (2026-11-06).
String? chargeCountdownLine(String? stage, num? minutes, {num? soc}) {
  final post = postChargeLine(stage);
  if (post != null) return post;
  if ((minutes != null && minutes <= 0) ||
      (soc != null && soc >= 99.5) ||
      stage == 'finish' ||
      stage == 'done') {
    return 'Topping off';
  }
  final left = durationText(minutes);
  return left == null ? null : 'Full in $left';
}

/// A reported stage as one capitalised word (`bulk` -> `Bulk`).
String stageWord(String stage) =>
    stage.isEmpty ? stage : '${stage[0].toUpperCase()}${stage.substring(1)}';

/// The fourth step of the stage bar, named after what the charger is doing
/// (Equalize unless it reports balance).
String postChargeStep(String? stage) =>
    stage == 'balance' ? 'Balance' : 'Equalize';
