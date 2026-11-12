import 'keys.dart';

/// Hard ceiling for any subscriber (spec 5.3: `min(maxRateHz, scope cap,
/// 10 Hz)`).
const double kMaxSubscriberHz = 10;

/// Read permissions (spec 5.4). There is deliberately no write scope: no
/// scope grants controller writes, charger commands, profiles, clock, labels,
/// or raw BLE/serial.
enum Scope {
  driveRead('vehicle.drive.read', ['drive.*'], 10),
  packRead('vehicle.pack.read', ['pack.*', 'battery.*'], 5),
  thermalRead('vehicle.thermal.read',
      ['ctrl.igbt_temp_c', 'ctrl.motor_temp_c', 'ctrl.board_temp_c'], 1),
  faultsRead('vehicle.faults.read',
      ['fault.*', 'ctrl.limit_reason', 'ctrl.active_fault_code'], 2),
  ctrlRead('vehicle.ctrl.read', ['ctrl.*'], 5),
  chargerRead('charger.status.read', ['charger.*'], 2),
  bodyRead('vehicle.body.read', ['body.*'], 2),
  locationRead('location.read', ['gps.*'], 5),

  /// Accessory state and the relay box link (no message bodies, no
  /// commands).
  accessoryRead('vehicle.accessory.read',
      ['accessory.*', 'relay.link', 'relay.transport'], 2),

  /// The mesh summary: link, unread count, last sender, peers. Never a
  /// message body.
  meshSummaryRead('mesh.summary.read', ['mesh.*'], 2);

  const Scope(this.id, this.patterns, this.maxHz);

  /// Manifest string, e.g. `vehicle.drive.read`.
  final String id;

  /// Keys granted: exact keys or `ns.*`.
  final List<String> patterns;

  /// Rate cap for keys granted by this scope.
  final double maxHz;

  bool grants(String key) => patterns.any((p) => Keys.matches(p, key));

  /// Parses a manifest permission. Unknown strings throw: a bundle asking
  /// for a capability we do not know is rejected, never half-loaded.
  static Scope parse(String id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    throw UnknownScopeException(id);
  }
}

class UnknownScopeException implements Exception {
  const UnknownScopeException(this.id);
  final String id;
  @override
  String toString() => 'UnknownScopeException: "$id" is not a known scope';
}

class ScopeViolation implements Exception {
  const ScopeViolation(this.pattern, this.scopes);
  final String pattern;
  final ScopeSet scopes;
  @override
  String toString() =>
      'ScopeViolation: "$pattern" is not granted by ${scopes.ids}';
}

/// The scopes granted to one subscriber.
class ScopeSet {
  ScopeSet(Iterable<Scope> scopes) : scopes = Set.unmodifiable(scopes);

  /// Parses manifest strings (throws on any unknown one).
  factory ScopeSet.parse(Iterable<String> ids) =>
      ScopeSet(ids.map(Scope.parse));

  /// Everything (built-in apps inside the launcher).
  static final ScopeSet all = ScopeSet(Scope.values);

  final Set<Scope> scopes;

  List<String> get ids => [for (final s in scopes) s.id]..sort();

  bool allows(String key) => scopes.any((s) => s.grants(key));

  /// Highest rate any granting scope allows for [key] (0 when not granted),
  /// never above [kMaxSubscriberHz].
  double rateCapFor(String key) {
    var cap = 0.0;
    for (final s in scopes) {
      if (s.grants(key) && s.maxHz > cap) cap = s.maxHz;
    }
    return cap > kMaxSubscriberHz ? kMaxSubscriberHz : cap;
  }

  /// Keys of [pattern] this set allows; throws [ScopeViolation] when the
  /// pattern names any key it does not allow, or no key at all.
  List<String> resolve(String pattern) {
    final keys = Keys.matching(pattern).toList();
    if (keys.isEmpty) {
      throw ArgumentError.value(pattern, 'pattern', 'matches no known key');
    }
    if (!keys.every(allows)) throw ScopeViolation(pattern, this);
    return keys;
  }
}
