// Planted leaks for no_command_surface_test (never imported by lib/).
import 'package:excar_driver/excar_driver.dart';

class Leaky {
  Leaky(this._link);
  final SerialLink _link;

  /// Leak: hands out the link.
  SerialLink get link => _link;

  /// Fine: the link goes in, nothing comes out.
  void takes(SerialLink input) {}

  /// Leak: the callback receives a controller.
  void callback(void Function(ExcarController controller) f) {}

  /// Fine: private.
  void _private(SerialLink l) {}
  void usePrivate() => _private(_link);
}

/// Leak: a typedef that returns a link.
typedef Opener = Future<SerialLink> Function();

/// Leak: a list of links.
List<SerialLink> links() => const [];

/// Leak: inherits the driver's members.
abstract class SubLink implements SerialLink {}

/// Not a driver type itself, but hands one out.
class Wrapper {
  final SerialLink? inner = null;
}

/// Leak through a non-driver type that is not exported by name.
Wrapper wrapper() => Wrapper();
