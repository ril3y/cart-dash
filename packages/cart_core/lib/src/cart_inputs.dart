import 'package:excar_tables/excar_tables.dart';

/// A cart profile's controller inputs: the controller identity they apply
/// to (`controller` block) and which variable carries each input (`inputs`
/// block). Opaque: the parsed map stays inside cart_core, the app only
/// builds one and hands it to `CartCore.create(cartInputs:)`.
final class CartInputs {
  CartInputs._(this._map);

  final InputMap _map;

  /// Strictly parses the profile's [controller] and [inputs] blocks (see
  /// docs/controller/input-maps.md). Throws [FormatException].
  factory CartInputs.fromProfile(
          {required String name,
          required Object? controller,
          required Object? inputs}) =>
      CartInputs._(InputMap.fromJson({
        'id': 'cart-profile',
        'name': name,
        'source': 'cart profile',
        'match': controller,
        'inputs': inputs,
      }));

  /// `table TFW-P0301 · firmware 3.1 · configuration 149 · software 4`.
  String get controller => _map.match.describe();

  /// Every sensed input was checked on the cart.
  bool get verified => _map.verified;

  /// Input id -> `DISignal bit 14 active-low`, or null = not sensed.
  Map<String, String?> get sources =>
      {for (final e in _map.inputs.entries) e.key: e.value?.describe()};

  /// The date [input] was checked on the cart, or null.
  String? verifiedOn(String input) => _map.inputs[input]?.verified;

  /// [input] decoded from a raw value of its variable; null when the
  /// profile does not sense it.
  bool? decode(String input, int raw) => _map.inputs[input]?.decode(raw);
}

/// The parsed map, for cart_core only (not exported).
InputMap cartInputsMap(CartInputs c) => c._map;
