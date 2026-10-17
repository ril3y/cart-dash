/// Read-only EXCAR / Bintelli controller driver (pure Dart, no dart:io).
///
/// There is no API that writes controller memory. See README.md.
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
