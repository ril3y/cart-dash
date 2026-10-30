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
        'sensed' => SensedInput(_str(j, 'source')),
        'shortcut' => AndroidShortcut(_str(j, 'target')),
        final t => throw FormatException('unknown accessory provider "$t"'),
      };
}

/// A light the dash only senses, never switches. Read from maps saved
/// before the headlight input became a Lighting setting (the app migrates
/// `light.low_beam` = `ill` to that setting and drops the entry); no
/// longer part of [AccessoryMap.defaults], never shown as a tile.
final class SensedInput extends AccessoryProvider {
  const SensedInput(this.source);

  /// `ill` for now.
  final String source;

  @override
  Map<String, Object?> toJson() => {'type': 'sensed', 'source': source};

  @override
  bool operator ==(Object other) =>
      other is SensedInput && other.source == source;
  @override
  int get hashCode => source.hashCode;
  @override
  String toString() => 'sensed:$source';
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

  /// The default map (owner, 2026-10-27): CH1 running lights (inverted:
  /// wired through the relay's NC contact, so they stay on if the box or
  /// head unit is off), CH2 rope lights, CH3-CH6 unassigned (the owner maps
  /// them). Every restore policy is `never`. Sensed lights (the low beams
  /// on the ILL wire) are not accessories: the app's Lighting settings
  /// choose the headlight input, shown as a status-bar telltale only.
  static final AccessoryMap defaults = AccessoryMap([
    AccessoryCatalog.config('light.running', const RelayChannel('RELAY_1')),
    AccessoryCatalog.config('light.rope', const RelayChannel('RELAY_2')),
  ]);

  /// This map without its [SensedInput] entries (maps saved before the
  /// headlight input became a Lighting setting carry one).
  AccessoryMap withoutSensed() =>
      AccessoryMap(accessories.where((a) => a.provider is! SensedInput));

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

/// What each function in the closed catalog ([Keys.accessoryIds]) is by
/// default: its label, icon, kind and policy. Giving a relay a function in
/// Settings starts from this; the owner can change any of it.
abstract final class AccessoryCatalog {
  /// [id]'s defaults, wired to [provider].
  ///
  /// Low and high beams are taps to turn on and a hold to turn off while
  /// moving (`lockWhileMoving`); they stay off the Home widget. The horn is
  /// momentary and guarded; the garage door a guarded trigger. Running,
  /// rope, overhead and underglow lights are comfort toggles offered on
  /// the Home widget.
  static AccessoryConfig config(String id, AccessoryProvider provider) {
    if (!Keys.accessoryIds.contains(id)) {
      throw ArgumentError.value(id, 'id', 'not in the accessory catalog');
    }
    final (label, icon) = labelOf(id);
    return switch (id) {
      'light.low_beam' || 'light.high_beam' => AccessoryConfig(
          id: id,
          label: label,
          icon: icon,
          provider: provider,
          lockWhileMoving: true),
      'horn' => AccessoryConfig(
          id: id,
          label: label,
          icon: icon,
          provider: provider,
          kind: AccessoryKind.momentary,
          tier: AccessoryTier.guarded),
      'garage.door' => AccessoryConfig(
          id: id,
          label: label,
          icon: icon,
          provider: provider,
          kind: AccessoryKind.trigger,
          tier: AccessoryTier.guarded),
      // Running lights default to inverted (active-low): wired through the
      // relay's NC contact they stay on like today if the box or the head
      // unit is off (fail-on), and the dash turns them off by energising
      // the coil. The readback, signal and telltale stay the lamp's state.
      'light.running' => AccessoryConfig(
          id: id,
          label: label,
          icon: icon,
          provider: provider,
          activeLow: provider is RelayChannel,
          showOnHome: true),
      'light.rope' || 'light.overhead' || 'light.underglow' => AccessoryConfig(
          id: id,
          label: label,
          icon: icon,
          provider: provider,
          showOnHome: true),
      _ =>
        AccessoryConfig(id: id, label: label, icon: icon, provider: provider),
    };
  }

  /// The default label and icon name of [id].
  static (String, String) labelOf(String id) => switch (id) {
        'light.low_beam' => ('Low beams', 'low_beam'),
        'light.high_beam' => ('High beams', 'high_beam'),
        'light.running' => ('Running lights', 'running'),
        'light.rope' => ('Rope lights', 'rope'),
        'light.overhead' => ('Overhead LEDs', 'strip'),
        'light.underglow' => ('Underglow', 'underglow'),
        'aux.fan' => ('Fan', 'fan'),
        'horn' => ('Horn', 'horn'),
        'garage.door' => ('Garage door', 'garage'),
        _ when id.startsWith('aux.') => ('Aux ${id.substring(4)}', 'switch'),
        _ => (id, 'switch'),
      };
}
