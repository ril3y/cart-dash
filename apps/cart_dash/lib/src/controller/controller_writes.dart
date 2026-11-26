/// Controller writes (drive modes) are built into this app only when it is
/// built with `--dart-define=CARTDASH_CONTROLLER_WRITES=true`. Off by
/// default: the normal build cannot send any write to the motor controller
/// (docs/specs/2026-11-26-drive-modes.md, section 10).
const bool kControllerWrites =
    bool.fromEnvironment('CARTDASH_CONTROLLER_WRITES');

/// The parked-test probe's operator command (docs/specs/2026-11-26-drive-modes.md,
/// section 13): only in a build with controller writes AND
/// `--dart-define=CARTDASH_PROBE_TEST=true`. Off by default.
const bool kProbeTest =
    kControllerWrites && bool.fromEnvironment('CARTDASH_PROBE_TEST');
