import 'package:cart_setup/cart_setup.dart';

import 'setup_profile.dart';

/// Checks whether the backend can honor the requested configuration.
/// Declaring a monitor or charger without a driver is valid: the device
/// inventory reports it as unsupported, and other devices keep running.
String? packSetupCompatibility(CartSetup current, CartSetup candidate) {
  return setupCompositionIssue(candidate);
}

String? setupCompositionIssue(CartSetup candidate) {
  final issues = validateSetup(candidate);
  if (issues.isNotEmpty) return issues.join(', ');
  try {
    setupControllerInputs(candidate.controller, 'Cart setup');
  } on FormatException catch (error) {
    return 'Invalid EXCAR controller inputs: ${error.message}';
  }
  return null;
}
