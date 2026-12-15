/// One recorded value of one bus key. Numbers and flags (1/0) go in
/// [value], text (e.g. the charge stage) in [text].
class SampleRow {
  const SampleRow(this.key, this.at,
      {this.value, this.text, this.sessions = const []});

  final String key;
  final DateTime at;
  final double? value;
  final String? text;

  /// The sessions open (and recording this key) when the reading was
  /// taken: the store bounds each session's readings by them
  /// ([LogStore.sessionSamples]). Empty for a reading no session owns.
  final List<int> sessions;

  SampleRow owned(List<int> by) =>
      SampleRow(key, at, value: value, text: text, sessions: by);

  @override
  String toString() =>
      'SampleRow($key@${at.toIso8601String()}=${value ?? text})';
}

/// One point of a series read back from the store.
class SamplePoint {
  const SamplePoint(this.at, {this.value, this.text, this.part = 0});
  final DateTime at;
  final double? value;
  final String? text;

  /// Which part of its session the reading is from (a run of the app in
  /// one clock era; see `SessionSamples`). Analyzers integrate within a
  /// part: nothing held is carried from one part into the next.
  final int part;

  SamplePoint withValue(double? v) =>
      SamplePoint(at, value: v, text: text, part: part);
}

/// [samples] split by [SamplePoint.part], in part order. One entry when
/// all are from one part (the usual case).
Map<int, Map<String, List<SamplePoint>>> byPart(
    Map<String, List<SamplePoint>> samples) {
  final parts = <int>{
    for (final l in samples.values)
      for (final p in l) p.part
  }.toList()
    ..sort();
  if (parts.length <= 1) return {parts.firstOrNull ?? 0: samples};
  return {
    for (final n in parts)
      n: {
        for (final e in samples.entries)
          e.key: [
            for (final p in e.value)
              if (p.part == n) p
          ]
      }
  };
}

/// Where each part of [samples] ends: the last at [sessionEnd], the others
/// at their latest reading of any key.
Map<int, DateTime> partEnds(
    Map<String, List<SamplePoint>> samples, DateTime sessionEnd) {
  final ends = <int, DateTime>{};
  for (final l in samples.values) {
    for (final p in l) {
      final e = ends[p.part];
      if (e == null || p.at.isAfter(e)) ends[p.part] = p.at;
    }
  }
  if (ends.isEmpty) return {0: sessionEnd};
  final last = ends.keys.reduce((a, b) => a > b ? a : b);
  ends[last] = sessionEnd;
  return ends;
}

/// Session types. A detector owns one type.
abstract final class SessionTypes {
  static const charge = 'charge';

  /// Key on to key off, kept once the cart has gone 500 yd
  /// (`TripDetector`).
  static const trip = 'trip';
}

/// Why a session closed.
abstract final class EndReasons {
  /// The device reported successful completion for this charge.
  static const complete = 'complete';

  static const interrupted = 'interrupted';
  static const fault = 'fault';

  /// Energy flow stopped without a confirmed terminal outcome.
  static const stopped = 'stopped';

  /// The charger reported AC gone.
  static const unplugged = 'unplugged';

  /// No fresh data for longer than the grace (link lost, or the charger
  /// lost power when it was unplugged). Ended where it was last seen; may be
  /// reopened when the same charge shows up again.
  static const lost = 'lost';

  /// A new charge replaced it (the charger's minutes-charging count
  /// restarted while the head unit was away).
  static const replaced = 'replaced';

  /// A trip: the key was seen off (KSI low, head-unit ACC off, or the
  /// charger plugged in). A key-powered controller just goes quiet at key
  /// off, which ends the trip as [lost] once it cannot be a blip.
  static const keyOff = 'key_off';

  /// A trip ended by a pack or calibration change committed while it was
  /// open (no trip spans two calibrations); the next movement starts a
  /// new one.
  static const setupChanged = 'setup_changed';
}

/// A time span of one type (a charge, a trip) with its summary
/// metrics stored separately (`metrics` table).
class SessionRecord {
  const SessionRecord({
    this.id,
    required this.type,
    required this.sim,
    required this.startedAt,
    required this.lastSeenAt,
    this.startKnown = false,
    this.endedAt,
    this.endReason,
    this.startSoc,
    this.source,
    this.outcomeAt,
    this.endSoc,
    this.clockConfirmed,
  });

  /// Store row id; null until inserted.
  final int? id;
  final String type;

  /// Recorded from simulated data (kept apart from real sessions in views).
  final bool sim;

  /// When it began. For a charge first seen mid-way this is backdated from
  /// the charger's own minutes-charging count when [startKnown].
  final DateTime startedAt;

  /// [startedAt] is the real start (seen, or dated by the source), not just
  /// when the head unit first noticed it.
  final bool startKnown;

  /// The last time fresh data said the session was still running.
  final DateTime lastSeenAt;
  final DateTime? endedAt;
  final String? endReason;

  /// SOC at the start, only when the start itself was seen (or the charge
  /// was at most a couple of minutes old).
  final double? startSoc;

  /// The bus source it was detected from (`charger.live`, `charger.sim`).
  final String? source;

  /// The device outcome this session's current close owns (its time), and
  /// the dash's SOC as that outcome left it (the estimate's
  /// `battery.charge_end_soc_pct` for it). Stored with the session;
  /// cleared when it is reopened.
  final DateTime? outcomeAt;
  final double? endSoc;

  /// The dash's own clock was confirmed right (against its hardware clock)
  /// every time this session's times were written: true only then. False
  /// once any write was unconfirmed; null when not tracked (older rows,
  /// stores without a clock check). Device history is matched only to
  /// confirmed sessions.
  final bool? clockConfirmed;

  bool get isOpen => endedAt == null;

  /// Start to end (or to last seen while open).
  Duration get duration => (endedAt ?? lastSeenAt).difference(startedAt);

  SessionRecord copyWith({
    int? id,
    DateTime? startedAt,
    bool? startKnown,
    DateTime? lastSeenAt,
    DateTime? endedAt,
    String? endReason,
    double? startSoc,
    DateTime? outcomeAt,
    double? endSoc,
    bool? clockConfirmed,
    bool reopen = false,
  }) =>
      SessionRecord(
        id: id ?? this.id,
        type: type,
        sim: sim,
        startedAt: startedAt ?? this.startedAt,
        startKnown: startKnown ?? this.startKnown,
        lastSeenAt: lastSeenAt ?? this.lastSeenAt,
        endedAt: reopen ? null : (endedAt ?? this.endedAt),
        endReason: reopen ? null : (endReason ?? this.endReason),
        startSoc: startSoc ?? this.startSoc,
        source: source,
        outcomeAt: reopen ? null : (outcomeAt ?? this.outcomeAt),
        endSoc: reopen ? null : (endSoc ?? this.endSoc),
        clockConfirmed: clockConfirmed ?? this.clockConfirmed,
      );

  @override
  String toString() => 'Session#$id($type${sim ? ' sim' : ''} '
      '${startedAt.toIso8601String()}..${endedAt?.toIso8601String() ?? 'open'}'
      '${endReason == null ? '' : ' $endReason'})';
}
