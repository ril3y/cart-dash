/// Key namespaces. Every bus key is `<namespace>.<name>`.
enum Namespace {
  /// Motion: speed, rpm, throttle, gear, power.
  drive,

  /// The traction pack as the controller sees it.
  pack,

  /// The Lester charger (live and last known).
  charger,

  /// Motor controller health, temperatures, link, active limit.
  ctrl,

  /// Body inputs (lights).
  body,

  /// Active faults and alarms.
  fault,

  /// The head unit's own GPS receiver (position, course, fix).
  gps,

  /// The pack as the dash understands it, whatever measures it: one
  /// voltage, current, state and state of charge, from a BMS, a shunt, the
  /// charger or the controller (docs/specs/2026-10-27-pack-data-model.md).
  battery,

  /// Switched accessories (lights, fan, horn): the relay box's readback
  /// (docs/specs/relay-box-and-mesh-integration.md §3).
  accessory,

  /// The relay box link.
  relay,

  /// The cart's mesh radio (the relay box's BattleMesh node): a summary
  /// only, never message bodies.
  mesh;

  static Namespace? of(String key) {
    final dot = key.indexOf('.');
    if (dot <= 0) return null;
    final ns = key.substring(0, dot);
    for (final n in values) {
      if (n.name == ns) return n;
    }
    return null;
  }
}

enum ValueKind { number, boolean, text, list }

/// How a session recorder samples a key while a session that wants it is
/// open (`cart_log`): a sample at least every [every], and sooner when the
/// value moves by [deadband] or more (any change for text and flags).
class RecordHint {
  const RecordHint({required this.every, this.deadband = 0});

  final Duration every;

  /// Change that is worth a sample before [every] runs out (numbers only;
  /// 0 = any change).
  final double deadband;
}

/// Registry entry for one key.
class KeySpec {
  const KeySpec(this.key, this.kind,
      {this.unit, this.maxAge, this.record, required this.description});

  final String key;
  final ValueKind kind;
  final String? unit;

  /// A fresh value older than this is marked stale by
  /// `BusWriter.sweepStale`. Null = event-driven, never ages out.
  final Duration? maxAge;
  final String description;

  /// Sampling hint for the session recorder; null = not recorded.
  final RecordHint? record;

  Namespace get namespace => Namespace.of(key)!;

  bool accepts(Object? v) =>
      v == null ||
      switch (kind) {
        ValueKind.number => v is num,
        ValueKind.boolean => v is bool,
        ValueKind.text => v is String,
        ValueKind.list => v is List,
      };
}

const _fast = Duration(seconds: 1);
const _slow = Duration(seconds: 5);
const _charger = Duration(seconds: 20);

/// The battery source publishes at least every 5 s while it runs.
const _battery = Duration(seconds: 30);

/// GPS fixes arrive at 1-2 Hz; a few missed ones mean the fix is gone.
const _gps = Duration(seconds: 5);

/// The relay box is polled every 2 s (5 s in the background).
const _accessory = Duration(seconds: 15);

/// `peers` is polled every 10 s.
const _meshPeers = Duration(seconds: 30);

// Recording hints (cart_log): the charge curve every 5 s, slow figures
// every minute, both sooner on a real change.
const _curveRec = RecordHint(every: Duration(seconds: 5), deadband: 0.2);
const _ampsRec = RecordHint(every: Duration(seconds: 5), deadband: 0.5);
const _slowRec = RecordHint(every: Duration(minutes: 1), deadband: 1);
const _eventRec = RecordHint(every: Duration(minutes: 1));
const _minutesRec = RecordHint(every: Duration(minutes: 1), deadband: 5);
const _ahRec = RecordHint(every: Duration(minutes: 1), deadband: 0.5);
const _acRec = RecordHint(every: Duration(minutes: 1), deadband: 3);

// Trips: about 1 Hz while the value moves past the deadband (the recorder
// never samples a key twice within a second), a heartbeat when it holds.
const _speedRec = RecordHint(every: Duration(seconds: 5), deadband: 0.5);
const _kwRec = RecordHint(every: Duration(seconds: 5), deadband: 0.1);
const _tempRec = RecordHint(every: Duration(minutes: 1), deadband: 1);

/// The fused pack voltage and current (`battery.*`), which trips use for
/// sag and the resistance steps: every 2 s, and as soon as they move (the
/// cart's first trips had them only every 3-5 s, too few step pairs).
const _packVRec = RecordHint(every: Duration(seconds: 2), deadband: 0.1);
const _packARec = RecordHint(every: Duration(seconds: 2), deadband: 0.5);

/// Any 0.1 km step of the controller's odometer.
const _odoRec = RecordHint(every: Duration(minutes: 1), deadband: 0.05);

/// About 2 m of latitude (a little less of longitude): the route.
const _gpsRec = RecordHint(every: Duration(seconds: 5), deadband: 0.00002);

/// Every key the bus accepts. Publishing anything else throws, so a typo
/// fails loudly instead of creating a value nobody reads.
abstract final class Keys {
  // drive.*  (fast lane, ~10 Hz)
  static const speedMph = 'drive.speed_mph';
  static const speedKmh = 'drive.speed_kmh';
  static const speedFromRpmMph = 'drive.speed_from_rpm_mph';
  static const motorRpm = 'drive.motor_rpm';
  static const throttlePct = 'drive.throttle_pct';
  static const gear = 'drive.gear';
  static const powerKw = 'drive.power_kw';
  static const parkBrake = 'drive.park_brake';
  static const brakePedal = 'drive.brake_pedal';

  // pack.*
  static const packVoltage = 'pack.voltage';
  static const packCurrent = 'pack.current';
  static const packSocPct = 'pack.soc_pct';

  // ctrl.*
  static const ctrlLink = 'ctrl.link';
  static const ctrlMotorCurrent = 'ctrl.motor_current';
  static const ctrlKsiVoltage = 'ctrl.ksi_voltage';
  static const ctrlSupplyVoltage = 'ctrl.supply_voltage';
  static const ctrlIgbtTempC = 'ctrl.igbt_temp_c';
  static const ctrlMotorTempC = 'ctrl.motor_temp_c';
  static const ctrlBoardTempC = 'ctrl.board_temp_c';
  static const ctrlOdometerKm = 'ctrl.odometer_km';
  static const ctrlOperatingHours = 'ctrl.operating_hours';
  static const ctrlActiveFaultCode = 'ctrl.active_fault_code';
  static const ctrlUvDeratePct = 'ctrl.uv_derate_pct';
  static const ctrlLimitReason = 'ctrl.limit_reason';
  static const ctrlInputMap = 'ctrl.input_map';
  static const ctrlInputsVerified = 'ctrl.inputs_verified';

  // fault.*
  static const faultCodes = 'fault.codes';
  static const faultNames = 'fault.names';
  static const alarmCodes = 'fault.alarm_codes';
  static const alarmNames = 'fault.alarm_names';

  // charger.*
  static const chargerLink = 'charger.link';
  static const chargerReleased = 'charger.released';
  static const chargerOtherClient = 'charger.other_client';
  static const chargerCharging = 'charger.charging';
  static const chargerPhase = 'charger.phase';
  static const chargerStage = 'charger.stage';
  static const chargerSocPct = 'charger.soc_pct';
  static const chargerMinutesLeft = 'charger.minutes_left';
  static const chargerMinutesCharging = 'charger.minutes_charging';
  static const chargerAmpHours = 'charger.amp_hours';
  static const chargerAcVolts = 'charger.ac_volts';
  static const chargerAcPresent = 'charger.ac_present';
  static const chargerVolts = 'charger.volts';
  static const chargerAmps = 'charger.amps';
  static const chargerBatteryTempC = 'charger.battery_temp_c';
  static const chargerLedFault = 'charger.led_fault';
  static const chargerProfile = 'charger.profile_number';

  // body.*
  static const bodyLights = 'body.lights';
  static const bodyAcc = 'body.acc';

  // gps.*  (1-2 Hz; the head unit's own receiver)
  static const gpsFix = 'gps.fix';
  static const gpsLat = 'gps.lat';
  static const gpsLon = 'gps.lon';
  static const gpsHeadingDeg = 'gps.heading_deg';
  static const gpsSpeedMph = 'gps.speed_mph';
  static const gpsAccuracyM = 'gps.accuracy_m';

  // battery.*  The pack in one vocabulary, whatever measures it
  // (docs/specs/2026-10-27-pack-data-model.md): cart_core's PackFusion
  // publishes the readings from the best device that has them; the SOC
  // keys come from the estimate (or a measured SOC passed through).
  static const batteryVoltage = 'battery.voltage';
  static const batteryCurrent = 'battery.current';
  static const batteryState = 'battery.state';
  static const batteryPlugged = 'battery.plugged';
  static const batteryStage = 'battery.stage';
  static const batteryChargePhase = 'battery.charge_phase';
  static const batteryChargeOutcome = 'battery.charge_outcome';
  static const batteryChargeEndSocPct = 'battery.charge_end_soc_pct';
  static const batteryChargeAh = 'battery.charge_ah';
  static const batteryChargeMinutes = 'battery.charge_minutes';
  static const batteryTempC = 'battery.temp_c';
  static const batteryDeviceSocPct = 'battery.device_soc_pct';
  static const batteryDeviceSocKind = 'battery.device_soc_kind';
  static const batteryDeviceSocRole = 'battery.device_soc_role';
  static const batterySocPct = 'battery.soc_pct';
  static const batterySocSource = 'battery.soc_source';
  static const batterySocAnchor = 'battery.soc_anchor';
  static const batteryAhSinceFull = 'battery.ah_since_full';

  // accessory.*  (the relay box readback; one pair per catalog id)
  /// The closed accessory catalog: the FUNCTIONS a relay can be given
  /// (owner, 2026-10-27: "running lights, low beams, high beams, LED rope
  /// lights"). An id is `<group>.<name>` or a bare name; its keys are
  /// `accessory.<id>` and `accessory.<id>_src`, published from the relay
  /// box's readback only, never from a tap. The launcher draws the lights
  /// and telltales from them; mini apps read them with
  /// `vehicle.accessory.read`.
  static const List<String> accessoryIds = [
    'light.low_beam',
    'light.high_beam',
    'light.running',
    'light.rope',
    'light.overhead',
    'light.underglow',
    'aux.fan',
    'aux.1',
    'aux.2',
    'aux.3',
    'aux.4',
    'horn',
    'garage.door',
  ];

  /// `accessory.<id>`: on/off as the box reads it back.
  static String accessory(String id) => 'accessory.$id';

  /// `accessory.<id>_src`: who changed it last, as far as the dash can
  /// tell (`self | remote | unknown`).
  static String accessorySource(String id) => 'accessory.${id}_src';

  // relay.*
  static const relayLink = 'relay.link';
  static const relayTransport = 'relay.transport';

  // mesh.*  (a summary; message bodies never go on the bus)
  static const meshLink = 'mesh.link';
  static const meshUnread = 'mesh.unread';
  static const meshUnreadBroadcast = 'mesh.unread_broadcast';
  static const meshLastSender = 'mesh.last_sender';
  static const meshPeers = 'mesh.peers';

  static final List<KeySpec> specs = List.unmodifiable(<KeySpec>[
    const KeySpec(speedMph, ValueKind.number,
        unit: 'mph',
        maxAge: _fast,
        record: _speedRec,
        description: 'Vehicle speed'),
    const KeySpec(speedKmh, ValueKind.number,
        unit: 'km/h',
        maxAge: _fast,
        description: 'Vehicle speed (VehSpeedKmh)'),
    const KeySpec(speedFromRpmMph, ValueKind.number,
        unit: 'mph',
        maxAge: _fast,
        description: 'Speed derived from motor rpm (cross-check only)'),
    const KeySpec(motorRpm, ValueKind.number,
        unit: 'rpm', maxAge: _fast, description: 'Motor speed'),
    const KeySpec(throttlePct, ValueKind.number,
        unit: '%', maxAge: _fast, description: 'Throttle opening'),
    const KeySpec(gear, ValueKind.text,
        maxAge: _slow, description: 'F, N or R from the direction inputs'),
    const KeySpec(powerKw, ValueKind.number,
        unit: 'kW',
        maxAge: _fast,
        record: _kwRec,
        description: 'Pack power; positive = draw, negative = regen'),
    const KeySpec(parkBrake, ValueKind.boolean,
        maxAge: _slow,
        description: 'Parking brake set, per the active input map '
            '(ctrl.input_map). Absent where the map has no source for it; '
            'trust it only when ctrl.inputs_verified lists park_brake'),
    const KeySpec(brakePedal, ValueKind.boolean,
        maxAge: _slow,
        description: 'Foot brake pressed, per the active input map. Absent '
            'where the cart does not sense the pedal; trust it only when '
            'ctrl.inputs_verified lists brake_pedal'),
    const KeySpec(packVoltage, ValueKind.number,
        unit: 'V',
        maxAge: _fast,
        record: _curveRec,
        description: 'Pack voltage (DCVoltage)'),
    const KeySpec(packCurrent, ValueKind.number,
        unit: 'A',
        maxAge: _fast,
        record: _ampsRec,
        description: 'Pack current (DCCurrent) as the controller sees it: '
            "draw positive, regen negative (after the cart profile's "
            'invertPackCurrent)'),
    const KeySpec(packSocPct, ValueKind.number,
        unit: '%',
        maxAge: _slow,
        record: _slowRec,
        description: 'SOC (BatBdiPercentage)'),
    const KeySpec(ctrlLink, ValueKind.text,
        description: 'none (no cable) | connecting | connected | off (cable '
            'present, controller silent: key off) | lost'),
    const KeySpec(ctrlMotorCurrent, ValueKind.number,
        unit: 'A', maxAge: _fast, description: 'Motor current'),
    const KeySpec(ctrlKsiVoltage, ValueKind.number,
        unit: 'V', maxAge: _slow, description: 'Key switch input voltage'),
    const KeySpec(ctrlSupplyVoltage, ValueKind.number,
        unit: 'V', maxAge: _slow, description: 'Controller 12 V supply'),
    const KeySpec(ctrlIgbtTempC, ValueKind.number,
        unit: '°C',
        maxAge: _slow,
        record: _tempRec,
        description: 'Controller (MCU) temperature'),
    const KeySpec(ctrlMotorTempC, ValueKind.number,
        unit: '°C',
        maxAge: _slow,
        record: _tempRec,
        description: 'Motor temperature'),
    const KeySpec(ctrlBoardTempC, ValueKind.number,
        unit: '°C',
        maxAge: _slow,
        record: _tempRec,
        description: 'Control board temperature'),
    const KeySpec(ctrlOdometerKm, ValueKind.number,
        unit: 'km',
        maxAge: _slow,
        record: _odoRec,
        description: 'Odometer (TotalMeater)'),
    const KeySpec(ctrlOperatingHours, ValueKind.number,
        unit: 'h', maxAge: _slow, description: 'Controller operating time'),
    const KeySpec(ctrlActiveFaultCode, ValueKind.number,
        maxAge: _slow, description: 'ActiveFault (0 = none)'),
    const KeySpec(ctrlUvDeratePct, ValueKind.number,
        unit: '%',
        maxAge: _fast,
        description: 'Under-voltage power allowance from the derate table'),
    const KeySpec(ctrlLimitReason, ValueKind.text,
        maxAge: _fast,
        description: 'Active limit label, or null when nothing limits'),
    const KeySpec(ctrlInputMap, ValueKind.text,
        description: 'Id of the active controller input map (by identity '
            "or the owner's pick); null when none fits"),
    const KeySpec(ctrlInputsVerified, ValueKind.list,
        description: 'Inputs of the active map checked on a real cart '
            '(e.g. [park_brake, gear_forward]); the rest are vendor logic'),
    const KeySpec(faultCodes, ValueKind.list,
        maxAge: _slow, description: 'Active fault codes'),
    const KeySpec(faultNames, ValueKind.list,
        maxAge: _slow, description: 'Active fault names'),
    const KeySpec(alarmCodes, ValueKind.list,
        maxAge: _slow, description: 'Active alarm codes'),
    const KeySpec(alarmNames, ValueKind.list,
        maxAge: _slow, description: 'Active alarm names'),
    const KeySpec(chargerLink, ValueKind.text,
        description: 'idle | connecting | ready | reconnecting | released'),
    const KeySpec(chargerReleased, ValueKind.boolean,
        description: 'Head unit released the charger link for the phone'),
    const KeySpec(chargerOtherClient, ValueKind.boolean,
        description: 'Another phone/tablet seems connected to the charger'),
    const KeySpec(chargerCharging, ValueKind.boolean,
        maxAge: _charger,
        record: _eventRec,
        description: 'A charge cycle is running'),
    const KeySpec(chargerPhase, ValueKind.number,
        maxAge: _charger,
        record: _eventRec,
        description: 'Raw charge phase (-1 = idle)'),
    const KeySpec(chargerStage, ValueKind.text,
        maxAge: _charger,
        record: _eventRec,
        description: 'idle | bulk | absorb | finish | equalize | balance | '
            'phase N'),
    const KeySpec(chargerSocPct, ValueKind.number,
        unit: '%',
        maxAge: _charger,
        record: _slowRec,
        description: 'Charger SOC estimate'),
    const KeySpec(chargerMinutesLeft, ValueKind.number,
        unit: 'min',
        maxAge: _charger,
        record: _minutesRec,
        description: 'Charge time remaining'),
    const KeySpec(chargerMinutesCharging, ValueKind.number,
        unit: 'min',
        maxAge: _charger,
        description: "Minutes since this charge started, by the charger's "
            'own count (dates a charge first seen mid-way)'),
    const KeySpec(chargerAmpHours, ValueKind.number,
        unit: 'Ah',
        maxAge: _charger,
        record: _ahRec,
        description: 'Ah into this charge'),
    const KeySpec(chargerAcVolts, ValueKind.number,
        unit: 'V',
        maxAge: _charger,
        record: _acRec,
        description: 'AC line voltage'),
    const KeySpec(chargerAcPresent, ValueKind.boolean,
        maxAge: _charger,
        record: _eventRec,
        description: 'AC present (heartbeat)'),
    const KeySpec(chargerVolts, ValueKind.number,
        unit: 'V',
        maxAge: _charger,
        record: _curveRec,
        description: 'Output voltage (heartbeat)'),
    const KeySpec(chargerAmps, ValueKind.number,
        unit: 'A',
        maxAge: _charger,
        record: _ampsRec,
        description: 'Output current (heartbeat)'),
    const KeySpec(chargerBatteryTempC, ValueKind.number,
        unit: '°C',
        maxAge: _charger,
        record: _slowRec,
        description: 'Battery probe temperature'),
    const KeySpec(chargerLedFault, ValueKind.text,
        maxAge: _charger, description: 'Fault inferred from the LEDs'),
    const KeySpec(chargerProfile, ValueKind.number,
        maxAge: _charger, description: 'Active profile number'),
    const KeySpec(bodyLights, ValueKind.boolean,
        description: 'Headlights on (head unit ILL input)'),
    const KeySpec(bodyAcc, ValueKind.boolean,
        record: _eventRec,
        description: 'Key on, as the head unit sees its ACC input. The '
            "trip detector's fallback when the controller gives no key "
            'state; not published yet (the QF ACC_ON/ACC_OFF broadcasts are '
            'not wired to the bus)'),
    const KeySpec(gpsFix, ValueKind.boolean,
        description: 'The receiver has a position fix. Published on each '
            'change, so its timestamp is when the fix came or went'),
    const KeySpec(gpsLat, ValueKind.number,
        unit: '°',
        maxAge: _gps,
        record: _gpsRec,
        description: 'Latitude (WGS84)'),
    const KeySpec(gpsLon, ValueKind.number,
        unit: '°',
        maxAge: _gps,
        record: _gpsRec,
        description: 'Longitude (WGS84)'),
    const KeySpec(gpsHeadingDeg, ValueKind.number,
        unit: '°',
        maxAge: _gps,
        description: 'Course over ground, clockwise from north; null when '
            'the receiver reports none (standing still)'),
    const KeySpec(gpsSpeedMph, ValueKind.number,
        unit: 'mph',
        maxAge: _gps,
        description: 'Ground speed from GPS (cross-check; the dash shows '
            'drive.speed_mph)'),
    const KeySpec(gpsAccuracyM, ValueKind.number,
        unit: 'm', maxAge: _gps, description: 'Horizontal accuracy'),
    const KeySpec(batteryVoltage, ValueKind.number,
        unit: 'V',
        maxAge: _charger,
        record: _packVRec,
        description: 'Pack voltage, from the best device that measures it '
            '(source names it)'),
    const KeySpec(batteryCurrent, ValueKind.number,
        unit: 'A',
        maxAge: _charger,
        record: _packARec,
        description: 'Pack current: positive = into the pack (charge, '
            'regen), negative = out (draw). The one sign convention'),
    const KeySpec(batteryState, ValueKind.text,
        maxAge: _charger,
        record: _eventRec,
        description: 'charging | discharging | resting, from the current '
            '(with hysteresis); a device that says it charges only when '
            'nothing measures the current'),
    const KeySpec(batteryPlugged, ValueKind.boolean,
        maxAge: _charger,
        record: _eventRec,
        description: 'A charger is connected (a device that can tell)'),
    const KeySpec(batteryStage, ValueKind.text,
        maxAge: _charger,
        record: _eventRec,
        description: "The charging device's own name for its stage "
            '(display and diagnostics only; decisions use '
            'battery.charge_phase and battery.charge_outcome)'),
    const KeySpec(batteryChargePhase, ValueKind.text,
        maxAge: _charger,
        record: _eventRec,
        description: 'Charge phase, from a device that reports one: idle | '
            'charging (main charge) | topping (absorption, finishing) | '
            'maintaining (after a completed charge: float, equalize, '
            'balance). Absent: no device reports phases'),
    const KeySpec(batteryChargeOutcome, ValueKind.text,
        record: _eventRec,
        description: 'How the last charge on this plug-in ended, by the '
            'device that ran it: complete | interrupted | fault | unknown. '
            'The timestamp is when it ended. A completed charge is not by '
            'itself a full pack (battery.soc_anchor says that)'),
    const KeySpec(batteryChargeEndSocPct, ValueKind.number,
        unit: '%',
        record: _eventRec,
        description: 'The SOC estimate as it stood once it took a charge '
            "outcome (a charge's final SOC, whatever the device). The "
            "timestamp is the outcome's"),
    const KeySpec(batteryChargeAh, ValueKind.number,
        unit: 'Ah',
        maxAge: _charger,
        record: _ahRec,
        description: "Ah into the pack this charge: a device's counter, "
            'else counted from battery.current while charging'),
    const KeySpec(batteryChargeMinutes, ValueKind.number,
        unit: 'min',
        maxAge: _charger,
        description: "Minutes this charge has run by a device's own count "
            '(dates a charge first seen mid-way)'),
    const KeySpec(batteryTempC, ValueKind.number,
        unit: '°C',
        maxAge: _charger,
        record: _slowRec,
        description: 'Warmest pack temperature a device reports'),
    const KeySpec(batteryDeviceSocPct, ValueKind.number,
        unit: '%',
        maxAge: _charger,
        description: "The best SOC a device reports (input to the dash's "
            'own battery.soc_pct)'),
    const KeySpec(batteryDeviceSocKind, ValueKind.text,
        maxAge: _charger,
        description: 'measured | estimated: how far to trust '
            'battery.device_soc_pct'),
    const KeySpec(batteryDeviceSocRole, ValueKind.text,
        maxAge: _charger,
        description: 'bms | shunt | charger | controller: the kind of '
            'device behind battery.device_soc_pct'),
    const KeySpec(batterySocPct, ValueKind.number,
        unit: '%',
        maxAge: _battery,
        record: _slowRec,
        description: "The dash's state of charge (0 % = the usable floor)"),
    const KeySpec(batterySocSource, ValueKind.text,
        maxAge: _battery,
        record: _eventRec,
        description: 'bms | shunt | estimate'),
    const KeySpec(batterySocAnchor, ValueKind.text,
        maxAge: _battery,
        record: _eventRec,
        description: 'Estimate pinned to: full | rest_voltage | controller | '
            'charger | measured'),
    const KeySpec(batteryAhSinceFull, ValueKind.number,
        unit: 'Ah',
        maxAge: _battery,
        record: _ahRec,
        description: 'Net Ah out since the last full charge (estimate)'),
    for (final id in accessoryIds) ...[
      KeySpec('accessory.$id', ValueKind.boolean,
          maxAge: _accessory,
          description: 'On as the relay box reads its pin back (GPIO level, '
              'not proof the load has power)'),
      KeySpec('accessory.${id}_src', ValueKind.text,
          maxAge: _accessory,
          description: 'self | remote | unknown: who changed it last'),
    ],
    const KeySpec(relayLink, ValueKind.text,
        description: 'off | sim | bridge | ready | yielded | unbound | '
            'wrong_box | misconfigured | offline'),
    const KeySpec(relayTransport, ValueKind.text,
        description: 'usb | none: the box is wired to a head-unit USB '
            'port (USB-only)'),
    const KeySpec(meshLink, ValueKind.text,
        description: 'off | ready | offline: the mesh radio (the relay box)'),
    const KeySpec(meshUnread, ValueKind.number,
        description: 'Unread direct messages in the head-unit history'),
    const KeySpec(meshUnreadBroadcast, ValueKind.number,
        description: 'Unread broadcasts (Everyone) in the head-unit history'),
    const KeySpec(meshLastSender, ValueKind.text,
        description: 'Petname or short id of the newest DM sender '
            '(broadcasts never set it); null when none'),
    const KeySpec(meshPeers, ValueKind.number,
        maxAge: _meshPeers, description: 'Mesh peers the box can hear'),
  ]);

  static final Map<String, KeySpec> byKey = {for (final s in specs) s.key: s};

  static KeySpec? spec(String key) => byKey[key];

  /// Keys matching [pattern]: an exact key, or `ns.*`.
  static Iterable<String> matching(String pattern) {
    if (pattern.endsWith('.*')) {
      final prefix = pattern.substring(0, pattern.length - 1);
      return byKey.keys.where((k) => k.startsWith(prefix));
    }
    return byKey.containsKey(pattern) ? [pattern] : const [];
  }

  static bool matches(String pattern, String key) => pattern.endsWith('.*')
      ? key.startsWith(pattern.substring(0, pattern.length - 1))
      : pattern == key;
}
