/// The relay box this cart is bound to: its BM2 node id plus its public
/// key (docs/specs/relay-box-and-mesh-integration.md §6.1). Any other box
/// is read-only: no relay writes, no inbox drain.
class BoxBinding {
  BoxBinding(
      {required String nodeId,
      required String publicKey,
      this.automatic = false})
      : nodeId = nodeId.toUpperCase(),
        publicKey = publicKey.toUpperCase();

  /// Bound on its own: the first box that attached over USB and provisioned
  /// cleanly (owner, 2026-10-27: a box on the cart's own USB is enough).
  final bool automatic;

  /// 16 hex (`identity` → `nodeId`).
  final String nodeId;

  /// 64 hex (`identity` → `publicKey`).
  final String publicKey;

  /// The key fingerprint shown to the owner: its first 4 bytes, the same
  /// 8 hex `control auth list` prints for a controller.
  String get fingerprint => fingerprintOf(publicKey);

  static String fingerprintOf(String publicKey) {
    final k = publicKey.toUpperCase();
    return k.length < 8 ? k : k.substring(0, 8);
  }

  /// [nodeId] and [publicKey] as the box reported them match this binding.
  /// The whole key is compared; the fingerprint is only for people.
  bool matches(String nodeId, String? publicKey) =>
      nodeId.toUpperCase() == this.nodeId &&
      publicKey != null &&
      publicKey.toUpperCase() == this.publicKey;

  Map<String, Object?> toJson() => {
        'nodeId': nodeId,
        'publicKey': publicKey,
        if (automatic) 'automatic': true,
      };

  static BoxBinding? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final id = j['nodeId'], pk = j['publicKey'];
    if (id is! String || pk is! String) return null;
    if (!RegExp(r'^[0-9A-Fa-f]{16}$').hasMatch(id) ||
        !RegExp(r'^[0-9A-Fa-f]{64}$').hasMatch(pk)) {
      return null;
    }
    return BoxBinding(
        nodeId: id, publicKey: pk, automatic: j['automatic'] == true);
  }

  @override
  bool operator ==(Object other) =>
      other is BoxBinding &&
      other.nodeId == nodeId &&
      other.publicKey == publicKey;
  @override
  int get hashCode => Object.hash(nodeId, publicKey);
  @override
  String toString() => 'BoxBinding($nodeId $fingerprint)';
}
