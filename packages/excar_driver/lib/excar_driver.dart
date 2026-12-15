/// EXCAR / Bintelli controller driver (pure Dart, no dart:io). Read-only,
/// except one reviewed RAM-only tuning write ([TuningWriteLink]) that only a
/// build with `CARTDASH_CONTROLLER_WRITES` can reach (docs/safety.md).
library;

export 'src/blocks.dart';
export 'src/controller.dart';
export 'src/faults.dart';
export 'src/identity.dart';
export 'src/links/drive_scenario.dart';
export 'src/links/replay_link.dart';
export 'src/links/sim_target.dart';
export 'src/links/simulated_link.dart';
export 'src/plausibility.dart';
export 'src/serial_link.dart';
export 'src/telemetry.dart';
