import 'package:vehicle_bus/vehicle_bus.dart';

/// Where one bus (charger or controller) gets its data (spec 4.4).
enum SourceMode {
  /// Built-in simulator (default on the Mac and in tests).
  sim,

  /// Recorded captures.
  replay,

  /// Real hardware through a bridge (EXCAR: `tools/excar_tcp_bridge.py`
  /// on TCP 5331).
  bridge,

  /// Real hardware attached to this device.
  live;

  static SourceMode parse(String s) {
    final v = s.trim().toLowerCase();
    for (final m in values) {
      if (m.name == v) return m;
    }
    // "tcp" is what the task list calls the bridge.
    if (v == 'tcp') return bridge;
    throw FormatException('unknown source mode "$s" '
        '(expected sim, replay, bridge or live)');
  }

  /// Quality stamped on fresh values from this source.
  SignalQuality get quality => switch (this) {
        sim => SignalQuality.sim,
        replay => SignalQuality.replay,
        bridge || live => SignalQuality.live,
      };
}

/// What the simulators play.
enum SimScenario {
  /// Controller: scripted 60 s drive (0 -> 25 mph, hill sag with the
  /// UnderVoltageCutback alarm, regen). Charger: idle, unplugged.
  drive,

  /// Controller: parked (values from the owner's dump). Charger: scripted
  /// bulk -> absorb -> equalize with SOC rising.
  charging;

  static SimScenario parse(String s) {
    final v = s.trim().toLowerCase();
    for (final m in values) {
      if (m.name == v) return m;
    }
    throw FormatException('unknown sim scenario "$s" (drive or charging)');
  }
}

/// Where the relay box comes from (`RELAY_SOURCE`, Settings › Data
/// sources).
enum RelayMode {
  /// No relay box: Lighting shows the head unit's ILL input only.
  off,

  /// A scripted box (`FakeNode`) with six relays.
  sim,

  /// The real box on the head unit's USB (BLE later).
  live;

  static RelayMode parse(String s) {
    final v = s.trim().toLowerCase();
    for (final m in values) {
      if (m.name == v) return m;
    }
    throw FormatException('unknown relay source "$s" (off, sim or live)');
  }
}

/// Source per bus, e.g. live BLE charger + simulated controller on the Mac.
class SourceConfig {
  const SourceConfig({
    this.charger = SourceMode.sim,
    this.excar = SourceMode.sim,
    this.scenario = SimScenario.drive,
    this.relay = RelayMode.off,
    this.bridgeHost = '127.0.0.1',
    this.bridgePort = 5331,
  });

  final SourceMode charger;
  final SourceMode excar;
  final SimScenario scenario;

  /// The relay box (accessories and the mesh radio).
  final RelayMode relay;
  final String bridgeHost;
  final int bridgePort;

  /// From `--dart-define`s / environment: `CHARGER_SOURCE`, `EXCAR_SOURCE`,
  /// `SIM_SCENARIO`, `RELAY_SOURCE`, `EXCAR_BRIDGE` (`host:port`). A missing or empty value
  /// falls back to [defaults] (the all-sim [SourceConfig] unless the caller
  /// passes another, e.g. live on the head unit).
  factory SourceConfig.fromEnvironment(Map<String, String> env,
      {SourceConfig defaults = const SourceConfig()}) {
    String? get(String k) {
      final v = env[k]?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    var host = defaults.bridgeHost;
    var port = defaults.bridgePort;
    final bridge = get('EXCAR_BRIDGE');
    if (bridge != null) {
      final i = bridge.lastIndexOf(':');
      if (i < 0) {
        host = bridge;
      } else {
        host = bridge.substring(0, i);
        port = int.tryParse(bridge.substring(i + 1)) ??
            (throw FormatException('bad EXCAR_BRIDGE port in "$bridge"'));
      }
    }
    return SourceConfig(
      charger: SourceMode.parse(get('CHARGER_SOURCE') ?? defaults.charger.name),
      excar: SourceMode.parse(get('EXCAR_SOURCE') ?? defaults.excar.name),
      scenario:
          SimScenario.parse(get('SIM_SCENARIO') ?? defaults.scenario.name),
      relay: RelayMode.parse(get('RELAY_SOURCE') ?? defaults.relay.name),
      bridgeHost: host,
      bridgePort: port,
    );
  }

  SourceConfig copyWith(
          {SourceMode? charger,
          SourceMode? excar,
          SimScenario? scenario,
          RelayMode? relay}) =>
      SourceConfig(
          charger: charger ?? this.charger,
          excar: excar ?? this.excar,
          scenario: scenario ?? this.scenario,
          relay: relay ?? this.relay,
          bridgeHost: bridgeHost,
          bridgePort: bridgePort);

  @override
  String toString() => 'SourceConfig(charger: ${charger.name}, '
      'excar: ${excar.name}, scenario: ${scenario.name}, '
      'relay: ${relay.name})';
}
