import 'package:excar_driver/excar_driver.dart';

/// Where a launch capture goes: the app's file. [ExcarBusSource] drives the
/// lifecycle (request, begin, records, end) at poll-cycle boundaries.
abstract interface class LaunchCaptureSink {
  /// A capture is being asked for (the app's flag). The source checks this
  /// at most about once a second, and only while not capturing.
  bool get requested;

  /// Starts a capture described by [header], consuming the request (one
  /// request, one capture). False: refused (nothing is captured).
  bool begin(Map<String, Object?> header);

  /// One record. False: the capture must end now (its time or size limit,
  /// a stop request, or an unwritable file).
  bool record(Map<String, Object?> record);

  /// Why the last [record] returned false ("time limit", "size limit",
  /// "stop requested", "file unwritable"); null when it didn't.
  String? get stopReason;

  /// The capture ended: [reason], and counters in [summary].
  void end(String reason, Map<String, Object?> summary);
}

/// A short, read-only, full-rate capture of the controller's throttle path,
/// for tuning drive modes (docs/specs/2026-11-26-drive-modes.md, sections 6
/// and 8).
///
/// While a capture runs, [kLaunchVars] join the 10 Hz fast lane (reads only;
/// nothing is ever written to the controller) and every poll cycle becomes
/// one record. When it ends, the poll plan goes back to the normal lanes at
/// the next cycle boundary, without reconnecting.
abstract final class LaunchCapture {
  /// Set by the app; null means captures are impossible.
  static LaunchCaptureSink? sink;

  /// The variables in every record: the usual fast lane, the launch set,
  /// and the direction inputs (promoted to the fast lane while capturing).
  static const List<String> vars = [
    ...kFastVars,
    ...kLaunchVars,
    'FwdDI',
    'RevDI',
  ];

  /// Extra fast-lane variables while capturing.
  static const List<String> extraFastVars = [...kLaunchVars, 'FwdDI', 'RevDI'];

  /// Read once (bulk lane, read only) into the header: the settings that
  /// decide the throttle-to-speed path, so a log carries the tune it was
  /// made under.
  static const List<String> headerParams = [
    'ControlMode',
    'SpdRefResponseMode',
    'SPCLowSpeed',
    'SPCHighSpeed',
    'SpdRefLowAccTime',
    'SpdRefFullAccTimeLS',
    'SpdRefFullAccTimeHS',
    'SpdRefPartiDecTime',
    'SpeedRefRampFilterEnable',
    'FastDriveFilterGain',
    'SoftDriveFilterGain',
    'SAccRateLowLimit',
    'SAccRateHighLimit',
    'AccelerationLimitFunc',
    'ThroDeadband',
    'ThroMax',
    'ThroOffset',
    'ThroMap1',
    'ThroMap',
    'ThroHyst',
    'ThroDIVoltIIRGain',
    'FwdSpeedLimit',
    'FwdSpeedLimitLSM',
    'MotorParaMaxSpeedRpm',
    'TorqueLimit',
    'InterfaceParameterRetain',
  ];

  /// Record format version, in the header.
  static const int format = 1;

  /// One record for snapshot [s]:
  /// - `t`: the cycle's wall time, ms since epoch (can jump with the clock);
  /// - `m`: ms since the capture began (monotonic, for lining up);
  /// - `c`: the poller cycle; `cms`: how long this cycle's poll took;
  ///   `pms`: how long the previous complete step took (poll, mask reads,
  ///   publishing and the sink's write), to show overruns;
  /// - `v`: per variable, `[value, raw, reqAge, doneAge]` when fresh, where
  ///   the ages are ms before `t` that its read was requested and completed
  ///   (the sample lies in between; the reads of one cycle are sequential),
  ///   and when not fresh `[value, raw, reqAge, doneAge, status, note,
  ///   lastRaw, lastRawAge]`: value and raw are then the last accepted ones,
  ///   and lastRaw is the newest sample even if the gates rejected it.
  ///   Values are the controller's own, before any dashboard handling (for
  ///   example DCCurrent keeps the controller's sign; see the header).
  static Map<String, Object?> recordOf(ExcarSnapshot s,
      {required int monoMs, int? cycleMs, int? prevStepMs}) {
    final t = s.time;
    int? age(DateTime? at) =>
        at == null ? null : t.difference(at).inMilliseconds;
    final v = <String, Object?>{};
    for (final n in vars) {
      final r = s[n];
      if (r == null) {
        v[n] = null;
        continue;
      }
      final base = [r.value, r.raw, age(r.updatedAt), age(r.readDoneAt)];
      v[n] = r.isFresh
          ? base
          : [
              ...base,
              r.status.name,
              r.note,
              r.lastRaw,
              age(r.lastRawAt),
            ];
    }
    return {
      't': t.millisecondsSinceEpoch,
      'm': monoMs,
      'c': s.cycle,
      if (cycleMs != null) 'cms': cycleMs,
      if (prevStepMs != null) 'pms': prevStepMs,
      'v': v,
    };
  }
}
