/// Wording for the charger's stages, shared by the car stage and Charging.
///
/// The words follow what the charger reports, never the battery type we
/// assume: a lead-acid profile on the Lester runs a post-charge equalize
/// and/or balance cycle, a lithium profile normally reports neither, so the
/// dash never claims a stage the charger did not report.
library;

/// The charger's post-charge stages: the battery is full and the charger is
/// evening out the cells. A "time to full" means nothing here.
bool isPostCharge(String? stage) => stage == 'equalize' || stage == 'balance';

/// "Equalizing" / "Balancing" while the charger reports that stage, else null.
String? postChargeLine(String? stage) => switch (stage) {
      'equalize' => 'Equalizing',
      'balance' => 'Balancing',
      _ => null,
    };

/// The fourth step of the stage bar, named after what the charger is doing
/// (Equalize unless it reports balance).
String postChargeStep(String? stage) =>
    stage == 'balance' ? 'Balance' : 'Equalize';
