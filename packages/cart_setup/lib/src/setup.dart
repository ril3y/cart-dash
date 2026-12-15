// The cart setup model and its JSON form (schema "cartdash.setup", v1).
//
// A setup is portable: it says what hardware a cart has, never anything
// that only this head unit knows (pack installation ids, epochs, dates,
// calibration revisions). That local state lives beside it, not in it, so
// importing a setup can never claim another unit's history.
//
// v1 has exactly the cardinality the app supports: one traction pack and at
// most one of each device. Each device names the pack it belongs to.

/// Thrown for a setup that cannot be read: bad JSON shape, an unknown
/// field or value, or a number out of range. [path] points at the field.
class SetupFormatException implements Exception {
  const SetupFormatException(this.path, this.message);
  final String path;
  final String message;
  @override
  String toString() => 'SetupFormatException($path): $message';
}

/// Thrown for a setup saved by a newer build. Callers keep the saved bytes
/// untouched and do not fall back to anything that would overwrite them.
class SetupTooNewException implements Exception {
  const SetupTooNewException(this.version);
  final int version;
  @override
  String toString() =>
      'SetupTooNewException: version $version, this build reads up to '
      '${CartSetup.currentVersion}';
}

/// Pack chemistry. [unknown] turns every chemistry-dependent inference off;
/// it is never read as lead-acid.
enum Chemistry {
  flooded,
  agm,
  gel,
  lithium,
  unknown;

  static Chemistry parse(String s, String path) =>
      _byName(values, s, path, 'chemistry');
}

enum ControllerKind {
  none,

  /// EXCAR / Tercel over the FTDI cable, read-only in the default build.
  excar;
}

enum ChargerKind {
  none,

  /// Lester Summit II over Bluetooth.
  lester,

  /// A charger the dash cannot talk to; charging is seen only as pack
  /// current.
  external,

  /// The battery's own BMS runs charging; needs a [MonitorKind.bms].
  bmsManaged;
}

enum MonitorKind { none, bms, shunt }

enum RelayBoxKind {
  none,

  /// The BattleMesh relay box on USB.
  battlemesh;
}

/// How the controller signs pack current. Physical meaning, not a flip:
/// [dischargePositive] = current out of the pack (driving) reads positive.
enum CurrentSign { dischargePositive, chargePositive }

/// Whether the head unit's ACC input follows the key on this cart. Only
/// confirmed wiring makes the ACC signal a key signal.
enum AccWiring { unknown, followsKey, constant }

/// The traction pack.
class PackSetup {
  const PackSetup({
    this.id = 'main',
    this.label = 'Main pack',
    required this.chemistry,
    required this.nominalV,
    this.seriesCells,
    required this.ratedAh,
    required this.usableFraction,
    required this.defaultWhPerMile,
  });

  /// Stable within the setup; devices bind to it. Not an installation id.
  final String id;
  final String label;
  final Chemistry chemistry;
  final double nominalV;

  /// Cells in series, when known (null = derive from chemistry, if any).
  final int? seriesCells;

  /// Rated capacity (20 h rate for lead-acid).
  final double ratedAh;

  /// Share of [ratedAh] between the dash's 100 % and 0 %.
  final double usableFraction;

  /// The range basis until the dash has learned one.
  final double defaultWhPerMile;

  PackSetup copyWith({
    String? label,
    Chemistry? chemistry,
    double? nominalV,
    int? Function()? seriesCells,
    double? ratedAh,
    double? usableFraction,
    double? defaultWhPerMile,
  }) =>
      PackSetup(
        id: id,
        label: label ?? this.label,
        chemistry: chemistry ?? this.chemistry,
        nominalV: nominalV ?? this.nominalV,
        seriesCells: seriesCells == null ? this.seriesCells : seriesCells(),
        ratedAh: ratedAh ?? this.ratedAh,
        usableFraction: usableFraction ?? this.usableFraction,
        defaultWhPerMile: defaultWhPerMile ?? this.defaultWhPerMile,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'chemistry': chemistry.name,
        'nominalV': nominalV,
        if (seriesCells != null) 'seriesCells': seriesCells,
        'ratedAh': ratedAh,
        'usableFraction': usableFraction,
        'defaultWhPerMile': defaultWhPerMile,
      };

  static PackSetup fromJson(Object? j, String path) {
    final m = _map(j, path, const {
      'id',
      'label',
      'chemistry',
      'nominalV',
      'seriesCells',
      'ratedAh',
      'usableFraction',
      'defaultWhPerMile',
    });
    return PackSetup(
      id: _id(m['id'], '$path.id'),
      label: _string(m['label'], '$path.label'),
      chemistry: Chemistry.parse(
          _string(m['chemistry'], '$path.chemistry'), '$path.chemistry'),
      nominalV: _number(m['nominalV'], '$path.nominalV'),
      seriesCells: m['seriesCells'] == null
          ? null
          : _int(m['seriesCells'], '$path.seriesCells'),
      ratedAh: _number(m['ratedAh'], '$path.ratedAh'),
      usableFraction: _number(m['usableFraction'], '$path.usableFraction'),
      defaultWhPerMile:
          _number(m['defaultWhPerMile'], '$path.defaultWhPerMile'),
    );
  }
}

/// Which USB device carries the controller link.
sealed class CableChoice {
  const CableChoice();

  Map<String, Object?> toJson();

  static CableChoice fromJson(Object? j, String path) {
    final m = _map(j, path, const {'match', 'vid', 'pid', 'product', 'serial'});
    return switch (m['match']) {
      'auto' => m.length == 1
          ? const AutoCable()
          : throw SetupFormatException(path, 'auto takes no other fields'),
      'usb' => UsbCable(
          vid: _int(m['vid'], '$path.vid'),
          pid: _int(m['pid'], '$path.pid'),
          product: m['product'] == null
              ? null
              : _string(m['product'], '$path.product'),
          serial:
              m['serial'] == null ? null : _string(m['serial'], '$path.serial'),
        ),
      _ => throw SetupFormatException('$path.match', 'expected auto or usb'),
    };
  }
}

/// The driver's own rule picks the cable (today: the FTDI FT232).
class AutoCable extends CableChoice {
  const AutoCable();
  @override
  Map<String, Object?> toJson() => {'match': 'auto'};
  @override
  bool operator ==(Object other) => other is AutoCable;
  @override
  int get hashCode => 0;
}

/// Matches VID:PID and any saved USB product and serial descriptors. Two
/// indistinguishable adapters are ambiguous and the link opens neither.
class UsbCable extends CableChoice {
  const UsbCable(
      {required this.vid, required this.pid, this.product, this.serial});
  final int vid;
  final int pid;
  final String? product;
  final String? serial;

  @override
  Map<String, Object?> toJson() => {
        'match': 'usb',
        'vid': vid,
        'pid': pid,
        if (product != null) 'product': product,
        if (serial != null) 'serial': serial,
      };

  @override
  bool operator ==(Object other) =>
      other is UsbCable &&
      other.vid == vid &&
      other.pid == pid &&
      other.product == product &&
      other.serial == serial;
  @override
  int get hashCode => Object.hash(vid, pid, product, serial);

  @override
  String toString() => '${_hex(vid)}:${_hex(pid)}'
      '${product == null ? '' : ' "$product"'}'
      '${serial == null ? '' : ' (serial $serial)'}';
}

class ControllerSetup {
  const ControllerSetup.none()
      : kind = ControllerKind.none,
        pack = null,
        currentSign = CurrentSign.dischargePositive,
        cable = const AutoCable(),
        driver = const {};

  /// [driver] is copied and frozen: later edits to the map passed in (or
  /// to a [toJson] export) never reach this setup.
  factory ControllerSetup.excar({
    required String pack,
    CurrentSign currentSign = CurrentSign.dischargePositive,
    CableChoice cable = const AutoCable(),
    Map<String, Object?> driver = const {},
  }) =>
      ControllerSetup._(
          kind: ControllerKind.excar,
          pack: pack,
          currentSign: currentSign,
          cable: cable,
          driver: _frozenJson(driver, r'$.controller.driver')
              as Map<String, Object?>);

  const ControllerSetup._({
    required this.kind,
    required this.pack,
    required this.currentSign,
    required this.cable,
    required this.driver,
  });

  final ControllerKind kind;

  /// The pack whose current it measures; null when [kind] is none.
  final String? pack;
  final CurrentSign currentSign;
  final CableChoice cable;

  /// Driver-owned settings (EXCAR: `controller` and `inputs`), kept as
  /// JSON. The driver validates it; the setup only carries it.
  final Map<String, Object?> driver;

  Map<String, Object?> toJson() => kind == ControllerKind.none
      ? {'kind': 'none'}
      : {
          'kind': kind.name,
          'pack': pack,
          'currentSign': currentSign.name,
          'cable': cable.toJson(),
          if (driver.isNotEmpty) 'driver': _thawedJson(driver),
        };

  static ControllerSetup fromJson(Object? j, String path) {
    final m =
        _map(j, path, const {'kind', 'pack', 'currentSign', 'cable', 'driver'});
    final kind = _byName(ControllerKind.values,
        _string(m['kind'], '$path.kind'), '$path.kind', 'controller kind');
    if (kind == ControllerKind.none) {
      _onlyKind(m, path);
      return const ControllerSetup.none();
    }
    final driver = m['driver'];
    if (driver != null && driver is! Map<String, Object?>) {
      throw SetupFormatException('$path.driver', 'expected an object');
    }
    return ControllerSetup.excar(
      pack: _id(m['pack'], '$path.pack'),
      currentSign: _byName(
          CurrentSign.values,
          _string(m['currentSign'], '$path.currentSign'),
          '$path.currentSign',
          'current sign'),
      cable: CableChoice.fromJson(m['cable'], '$path.cable'),
      driver: (driver as Map<String, Object?>?) ?? const {},
    );
  }
}

class ChargerSetup {
  const ChargerSetup({
    required this.kind,
    required String this.pack,
    this.bleId,
    this.bleName,
  });

  const ChargerSetup.none()
      : kind = ChargerKind.none,
        pack = null,
        bleId = null,
        bleName = null;

  final ChargerKind kind;
  final String? pack;

  /// The chosen Bluetooth device (Lester only; [validateSetup] refuses it
  /// on other kinds); null = none chosen yet. [bleName] is what the device
  /// called itself, shown to the user; the id is the binding.
  final String? bleId;
  final String? bleName;

  Map<String, Object?> toJson() => kind == ChargerKind.none
      ? {'kind': 'none'}
      : {
          'kind': kind.name,
          'pack': pack,
          if (bleId != null) 'ble': {'id': bleId, 'name': bleName},
        };

  static ChargerSetup fromJson(Object? j, String path) {
    final m = _map(j, path, const {'kind', 'pack', 'ble'});
    final kind = _byName(ChargerKind.values, _string(m['kind'], '$path.kind'),
        '$path.kind', 'charger kind');
    if (kind == ChargerKind.none) {
      _onlyKind(m, path);
      return const ChargerSetup.none();
    }
    String? id, name;
    if (m['ble'] != null) {
      if (kind != ChargerKind.lester) {
        throw SetupFormatException(
            '$path.ble', 'only a Lester charger has a Bluetooth device');
      }
      final b = _map(m['ble'], '$path.ble', const {'id', 'name'});
      id = _string(b['id'], '$path.ble.id');
      name = b['name'] == null ? null : _string(b['name'], '$path.ble.name');
    }
    return ChargerSetup(
        kind: kind,
        pack: _id(m['pack'], '$path.pack'),
        bleId: id,
        bleName: name);
  }
}

class MonitorSetup {
  const MonitorSetup(
      {required this.kind,
      required String this.pack,
      this.driver,
      this.device});

  const MonitorSetup.none()
      : kind = MonitorKind.none,
        pack = null,
        driver = null,
        device = null;

  final MonitorKind kind;
  final String? pack;

  /// The driver family (for a BMS: its make) and the device id.
  final String? driver;
  final String? device;

  Map<String, Object?> toJson() => kind == MonitorKind.none
      ? {'kind': 'none'}
      : {
          'kind': kind.name,
          'pack': pack,
          if (driver != null) 'driver': driver,
          if (device != null) 'device': device,
        };

  static MonitorSetup fromJson(Object? j, String path) {
    final m = _map(j, path, const {'kind', 'pack', 'driver', 'device'});
    final kind = _byName(MonitorKind.values, _string(m['kind'], '$path.kind'),
        '$path.kind', 'monitor kind');
    if (kind == MonitorKind.none) {
      _onlyKind(m, path);
      return const MonitorSetup.none();
    }
    return MonitorSetup(
      kind: kind,
      pack: _id(m['pack'], '$path.pack'),
      driver: m['driver'] == null ? null : _string(m['driver'], '$path.driver'),
      device: m['device'] == null ? null : _string(m['device'], '$path.device'),
    );
  }
}

/// What the cart has. Operating modes (sim, live, off) are not here: a
/// relay box that is installed can still be switched off in Data sources.
class CartSetup {
  const CartSetup({
    required this.pack,
    this.controller = const ControllerSetup.none(),
    this.charger = const ChargerSetup.none(),
    this.monitor = const MonitorSetup.none(),
    this.relayBox = RelayBoxKind.none,
    this.accWiring = AccWiring.unknown,
  });

  static const schema = 'cartdash.setup';
  static const currentVersion = 1;

  final PackSetup pack;
  final ControllerSetup controller;
  final ChargerSetup charger;
  final MonitorSetup monitor;
  final RelayBoxKind relayBox;
  final AccWiring accWiring;

  CartSetup copyWith({
    PackSetup? pack,
    ControllerSetup? controller,
    ChargerSetup? charger,
    MonitorSetup? monitor,
    RelayBoxKind? relayBox,
    AccWiring? accWiring,
  }) =>
      CartSetup(
        pack: pack ?? this.pack,
        controller: controller ?? this.controller,
        charger: charger ?? this.charger,
        monitor: monitor ?? this.monitor,
        relayBox: relayBox ?? this.relayBox,
        accWiring: accWiring ?? this.accWiring,
      );

  Map<String, Object?> toJson() => {
        'schema': schema,
        'version': currentVersion,
        'pack': pack.toJson(),
        'controller': controller.toJson(),
        'charger': charger.toJson(),
        'monitor': monitor.toJson(),
        'relayBox': {'kind': relayBox.name},
        'headUnit': {'acc': accWiring.name},
      };

  /// Reads a setup. Throws [SetupTooNewException] for a newer version and
  /// [SetupFormatException] for anything malformed. Structural only: run
  /// [validateSetup] for the rules between fields.
  static CartSetup fromJson(Object? j) {
    if (j is! Map<String, Object?>) {
      throw const SetupFormatException(r'$', 'expected an object');
    }
    if (j['schema'] != schema) {
      throw const SetupFormatException(r'$.schema', 'not a Cart Dash setup');
    }
    final v = j['version'];
    if (v is! int || v < 1) {
      throw const SetupFormatException(r'$.version', 'expected a version');
    }
    if (v > currentVersion) throw SetupTooNewException(v);
    final m = _map(j, r'$', const {
      'schema',
      'version',
      'pack',
      'controller',
      'charger',
      'monitor',
      'relayBox',
      'headUnit',
    });
    final relay = _map(m['relayBox'], r'$.relayBox', const {'kind'});
    final head = _map(m['headUnit'], r'$.headUnit', const {'acc'});
    return CartSetup(
      pack: PackSetup.fromJson(m['pack'], r'$.pack'),
      controller: ControllerSetup.fromJson(m['controller'], r'$.controller'),
      charger: ChargerSetup.fromJson(m['charger'], r'$.charger'),
      monitor: MonitorSetup.fromJson(m['monitor'], r'$.monitor'),
      relayBox: _byName(
          RelayBoxKind.values,
          _string(relay['kind'], r'$.relayBox.kind'),
          r'$.relayBox.kind',
          'relay box kind'),
      accWiring: _byName(AccWiring.values,
          _string(head['acc'], r'$.headUnit.acc'), r'$.headUnit.acc', 'acc'),
    );
  }
}

// --- JSON helpers -----------------------------------------------------------

T _byName<T extends Enum>(List<T> values, String s, String path, String what) {
  for (final v in values) {
    if (v.name == s) return v;
  }
  throw SetupFormatException(path, 'unknown $what "$s"');
}

Map<String, Object?> _map(Object? j, String path, Set<String> allowed) {
  if (j is! Map<String, Object?>) {
    throw SetupFormatException(path, 'expected an object');
  }
  for (final k in j.keys) {
    if (!allowed.contains(k)) {
      throw SetupFormatException('$path.$k', 'unknown field');
    }
  }
  return j;
}

void _onlyKind(Map<String, Object?> m, String path) {
  if (m.length != 1) {
    throw SetupFormatException(path, '"none" takes no other fields');
  }
}

String _string(Object? v, String path) => v is String && v.trim().isNotEmpty
    ? v
    : throw SetupFormatException(path, 'expected text, not blank');

String _id(Object? v, String path) {
  final s = _string(v, path);
  if (!RegExp(r'^[a-z0-9_]{1,32}$').hasMatch(s)) {
    throw SetupFormatException(path, 'ids are a-z, 0-9 and _');
  }
  return s;
}

double _number(Object? v, String path) {
  if (v is! num || !v.isFinite) {
    throw SetupFormatException(path, 'expected a number');
  }
  return v.toDouble();
}

int _int(Object? v, String path) {
  if (v is int) return v;
  throw SetupFormatException(path, 'expected a whole number');
}

String _hex(int v) => v.toRadixString(16).padLeft(4, '0').toUpperCase();

/// A deep, unmodifiable copy of JSON data; refuses anything JSON cannot
/// hold (non-finite numbers, non-string keys, other objects).
Object? _frozenJson(Object? v, String path) => switch (v) {
      null || bool() || String() => v,
      num() when v.isFinite => v,
      num() => throw SetupFormatException(path, 'expected a finite number'),
      List() => List<Object?>.unmodifiable(
          [for (var i = 0; i < v.length; i++) _frozenJson(v[i], '$path[$i]')]),
      Map() => _frozenMap(v, path),
      _ => throw SetupFormatException(path, 'not JSON data'),
    };

Map<String, Object?> _frozenMap(Map<Object?, Object?> m, String path) {
  final out = <String, Object?>{};
  for (final MapEntry(:key, :value) in m.entries) {
    if (key is! String) throw SetupFormatException(path, 'keys must be text');
    out[key] = _frozenJson(value, '$path.$key');
  }
  return Map.unmodifiable(out);
}

/// A deep, modifiable copy of frozen JSON, for exports.
Object? _thawedJson(Object? v) => switch (v) {
      List() => [for (final e in v) _thawedJson(e)],
      Map() => <String, Object?>{
          for (final e in v.entries) e.key as String: _thawedJson(e.value)
        },
      _ => v,
    };
