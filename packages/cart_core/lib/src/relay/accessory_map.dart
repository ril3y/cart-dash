import 'package:vehicle_bus/vehicle_bus.dart';

/// How an accessory switches (docs/specs/relay-box-and-mesh-integration.md
/// §3).
enum AccessoryKind {
  /// Stays as set (lights, fan).
  latching,

  /// On only while held, capped by the box's pulse timer at `maxOn` (horn).
  momentary,

  /// Fire-and-forget, no readable state (a garage-door remote, an Android
  /// shortcut).
  trigger,
}

/// Who may switch it and how (spec §3, "Policy tiers").
enum AccessoryTier {
  /// Built-ins and their Home widgets; a tap.
  comfort,

  /// Built-ins only (never a Home widget); hold to confirm.
  guarded,
}

/// What the head unit does for a channel that was on when the box
/// restarted (spec §6.4). Nothing turns on by default.
enum RestorePolicy {
  never,

  /// The box came back within 30 s while the head unit stayed up.
  afterBoxRestart,

  /// The above, and also at key-on (the box appearing after a longer
  /// outage or the head unit's own start).
  afterBoxRestartAndKeyOn,
}

/// Where an accessory's command goes. Only [RelayChannel] is wired in v1;
/// the other two are modelled so the map editor and the grid can hold them
/// (spec §11 P5).
sealed class AccessoryProvider {
  const AccessoryProvider();

  Map<String, Object?> toJson();

  static AccessoryProvider fromJson(Map<String, Object?> j) =>
      switch (j['type']) {
        'relay' => RelayChannel(_str(j, 'role')),
        'remote' => MeshRemoteNode(_str(j, 'node'), _str(j, 'role')),
        'shortcut' => AndroidShortcut(_str(j, 'target')),
        final t => throw FormatException('unknown accessory provider "$t"'),
      };
}

/// One `RELAY_n` on the bound box.
final class RelayChannel extends AccessoryProvider {
  const RelayChannel(this.role);

  /// `RELAY_1` .. `RELAY_6`.
  final String role;

  @override
  Map<String, Object?> toJson() => {'type': 'relay', 'role': role};

  @override
  bool operator ==(Object other) => other is RelayChannel && other.role == role;
  @override
  int get hashCode => role.hashCode;
  @override
  String toString() => role;
}

/// A role on a remote BM2 node, through the box's `control send` (P5, not
/// wired yet).
final class MeshRemoteNode extends AccessoryProvider {
  const MeshRemoteNode(this.nodeId, this.role);
  final String nodeId;
  final String role;

  @override
  Map<String, Object?> toJson() =>
      {'type': 'remote', 'node': nodeId, 'role': role};
  @override
  String toString() => '$nodeId/$role';
}

/// An Android app shortcut or hosted widget (P5, not wired yet).
final class AndroidShortcut extends AccessoryProvider {
  const AndroidShortcut(this.target);
  final String target;

  @override
  Map<String, Object?> toJson() => {'type': 'shortcut', 'target': target};
  @override
  String toString() => target;
}

/// The relay roles the board declares (`control gpio list`, bench
/// 2026-10-27: GPIO 1, 2, 41, 42, 45, 46).
const List<String> kRelayRoles = [
  'RELAY_1',
  'RELAY_2',
  'RELAY_3',
  'RELAY_4',
  'RELAY_5',
  'RELAY_6',
];

/// A momentary channel's dead-man cap by default ...
const Duration kDefaultMaxOn = Duration(milliseconds: 1500);

/// ... and the range the guard accepts.
const Duration kMinPulse = Duration(milliseconds: 50);
const Duration kMaxPulse = Duration(seconds: 10);

/// One accessory in the map: what it is, where it is wired, and its policy.
class AccessoryConfig {
  const AccessoryConfig({
    required this.id,
    required this.label,
    required this.provider,
    this.icon = 'switch',
    this.kind = AccessoryKind.latching,
    this.maxOn = kDefaultMaxOn,
    this.tier = AccessoryTier.comfort,
    this.activeLow = false,
    this.lockWhileMoving = false,
    this.restore = RestorePolicy.never,
    this.showOnHome = false,
  });

  /// From the closed catalog ([Keys.accessoryIds]).
  final String id;
  final String label;

  /// An icon name the app knows (`headlight`, `strip`, `fan`, `horn`, ...).
  final String icon;
  final AccessoryProvider provider;
  final AccessoryKind kind;

  /// Momentary only: the box's pulse timer ends it after this.
  final Duration maxOn;
  final AccessoryTier tier;

  /// The pin reads 0 when the load is on (an inverting driver).
  final bool activeLow;

  /// Turning it off while moving needs a hold, and a remote off while
  /// moving is undone once (spec §6.4). Default on for headlights.
  final bool lockWhileMoving;
  final RestorePolicy restore;

  /// Offered on the Lighting Home widget (comfort tier only).
  final bool showOnHome;

  String? get role => switch (provider) {
        RelayChannel(:final role) => role,
        _ => null,
      };

  AccessoryConfig copyWith({
    String? label,
    String? icon,
    AccessoryProvider? provider,
    AccessoryKind? kind,
    Duration? maxOn,
    AccessoryTier? tier,
    bool? activeLow,
    bool? lockWhileMoving,
    RestorePolicy? restore,
    bool? showOnHome,
  }) =>
      AccessoryConfig(
        id: id,
        label: label ?? this.label,
        icon: icon ?? this.icon,
        provider: provider ?? this.provider,
        kind: kind ?? this.kind,
        maxOn: maxOn ?? this.maxOn,
        tier: tier ?? this.tier,
        activeLow: activeLow ?? this.activeLow,
        lockWhileMoving: lockWhileMoving ?? this.lockWhileMoving,
        restore: restore ?? this.restore,
        showOnHome: showOnHome ?? this.showOnHome,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'icon': icon,
        'provider': provider.toJson(),
        'kind': kind.name,
        'maxOnMs': maxOn.inMilliseconds,
        'tier': tier.name,
        'activeLow': activeLow,
        'lockWhileMoving': lockWhileMoving,
        'restore': restore.name,
        'showOnHome': showOnHome,
      };

  /// Strict: an unknown id, provider, kind or out-of-range `maxOn` throws
  /// [FormatException] (a half-read map must never drive a relay).
  factory AccessoryConfig.fromJson(Map<String, Object?> j) {
    final id = _str(j, 'id');
    if (!Keys.accessoryIds.contains(id)) {
      throw FormatException('unknown accessory id "$id"');
    }
    final provider = j['provider'];
    if (provider is! Map<String, Object?>) {
      throw FormatException('accessory "$id" has no provider');
    }
    final maxOn = Duration(
        milliseconds:
            (j['maxOnMs'] as num?)?.toInt() ?? kDefaultMaxOn.inMilliseconds);
    if (maxOn < kMinPulse || maxOn > kMaxPulse) {
      throw FormatException('accessory "$id": maxOn $maxOn out of range');
    }
    return AccessoryConfig(
      id: id,
      label: _str(j, 'label'),
      icon: j['icon'] as String? ?? 'switch',
      provider: AccessoryProvider.fromJson(provider),
      kind: _enum(AccessoryKind.values, j['kind'], AccessoryKind.latching),
      maxOn: maxOn,
      tier: _enum(AccessoryTier.values, j['tier'], AccessoryTier.comfort),
      activeLow: j['activeLow'] == true,
      lockWhileMoving: j['lockWhileMoving'] == true,
      restore: _enum(RestorePolicy.values, j['restore'], RestorePolicy.never),
      showOnHome: j['showOnHome'] == true,
    );
  }
}

/// Which accessory is on which channel: Cart Dash's own settings (Settings
/// › Devices › Relay box), nothing is stored on the box.
class AccessoryMap {
  AccessoryMap(Iterable<AccessoryConfig> accessories)
      : accessories = List.unmodifiable(accessories) {
    final ids = <String>{}, roles = <String>{};
    for (final a in this.accessories) {
      if (!ids.add(a.id)) throw ArgumentError('accessory ${a.id} mapped twice');
      final r = a.role;
      if (r != null && !roles.add(r)) {
        throw ArgumentError('$r mapped to two accessories');
      }
    }
  }

  final List<AccessoryConfig> accessories;

  /// The default wiring for the six-channel board: headlights first, the
  /// horn kept off the GPIO45/46 strap pins (CH5/CH6) until the P3
  /// power-up click test (spec §9). Every restore policy is `never`.
  static final AccessoryMap defaults = AccessoryMap(const [
    AccessoryConfig(
        id: 'light.headlights',
        label: 'Headlights',
        icon: 'headlight',
        provider: RelayChannel('RELAY_1'),
        lockWhileMoving: true),
    AccessoryConfig(
        id: 'light.overhead',
        label: 'Overhead LEDs',
        icon: 'strip',
        provider: RelayChannel('RELAY_2'),
        showOnHome: true),
    AccessoryConfig(
        id: 'light.underglow',
        label: 'Underglow',
        icon: 'underglow',
        provider: RelayChannel('RELAY_3'),
        showOnHome: true),
    AccessoryConfig(
        id: 'horn',
        label: 'Horn',
        icon: 'horn',
        provider: RelayChannel('RELAY_4'),
        kind: AccessoryKind.momentary,
        tier: AccessoryTier.guarded),
    AccessoryConfig(
        id: 'aux.fan',
        label: 'Fan',
        icon: 'fan',
        provider: RelayChannel('RELAY_5'),
        showOnHome: true),
    AccessoryConfig(
        id: 'aux.1', label: 'Aux 1', provider: RelayChannel('RELAY_6')),
  ]);

  AccessoryConfig? operator [](String id) {
    for (final a in accessories) {
      if (a.id == id) return a;
    }
    return null;
  }

  AccessoryConfig? byRole(String role) {
    for (final a in accessories) {
      if (a.role == role) return a;
    }
    return null;
  }

  /// Relay roles the map uses.
  Iterable<String> get roles => accessories.map((a) => a.role).nonNulls;

  bool get hasMomentary =>
      accessories.any((a) => a.kind == AccessoryKind.momentary);

  AccessoryMap replace(AccessoryConfig a) =>
      AccessoryMap([for (final x in accessories) x.id == a.id ? a : x]);

  List<Object?> toJson() => [for (final a in accessories) a.toJson()];

  /// Throws [FormatException] (or [ArgumentError] for a duplicate).
  factory AccessoryMap.fromJson(Object? j) {
    if (j is! List) throw const FormatException('accessory map is not a list');
    return AccessoryMap([
      for (final e in j)
        if (e is Map<String, Object?>)
          AccessoryConfig.fromJson(e)
        else
          throw const FormatException('accessory entry is not an object'),
    ]);
  }
}

String _str(Map<String, Object?> j, String k) {
  final v = j[k];
  if (v is String && v.isNotEmpty) return v;
  throw FormatException('missing "$k"');
}

T _enum<T extends Enum>(List<T> values, Object? v, T fallback) {
  if (v == null) return fallback;
  for (final e in values) {
    if (e.name == v) return e;
  }
  throw FormatException('unknown value "$v"');
}
