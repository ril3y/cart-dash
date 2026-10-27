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
/// charger is doing post-charge, "Topping off" with no time left, else
/// "Full in …"; null without a countdown.
String? chargeCountdownLine(String? stage, num? minutes) {
  final post = postChargeLine(stage);
  if (post != null) return post;
  if (minutes != null && minutes <= 0) return 'Topping off';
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
