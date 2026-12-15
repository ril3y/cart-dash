/// Values read from an older build's preferences at log creation. The app
/// decodes its preference formats before passing the resulting state here.
class LegacyLogState {
  const LegacyLogState({
    this.pack = const {},
    this.cart = const {},
    this.odometerKm,
  });

  /// Named values encoded exactly as the current pack and cart writers save
  /// them. All these keys belong to the copied log's first installation.
  final Map<String, String?> pack;
  final Map<String, String?> cart;

  /// The sole value with cart-wide meaning when no legacy log was copied.
  final double? odometerKm;
}
