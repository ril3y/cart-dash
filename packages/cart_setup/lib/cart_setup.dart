/// Cart Dash cart setup: what pack, controller, charger, battery monitor
/// and relay box a cart has. Pure Dart, imports no driver.
library;

export 'src/changes.dart' show SetupChange, classifySetupChange;
export 'src/legacy.dart' show LegacySettings, LegacySetup, setupFromLegacy;
export 'src/setup.dart';
export 'src/validate.dart'
    show SetupIssue, kMainPackId, kReservedUsbVendor, validateSetup;
