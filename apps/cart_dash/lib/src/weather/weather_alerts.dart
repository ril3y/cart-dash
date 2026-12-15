import 'package:flutter/foundation.dart';

/// One alert check: what was found, and whether every part of the check
/// answered ([complete] false: some alerts may be missing).
@immutable
class AlertFetch {
  const AlertFetch(this.alerts, {this.complete = true});
  final List<WeatherAlert> alerts;
  final bool complete;
}

/// Official weather alerts (NWS) and how Cart Dash raises them. Pure logic:
/// the level mapping, active/expired, announce-once and where an alert may
/// show (never a modal while moving) are all functions the tests call
/// directly. See docs/specs/2026-10-26-weather-app.md, "Alerts".

/// How loudly Cart Dash raises an alert.
enum AlertLevel {
  /// Not shown (tests, exercises, cancelled).
  none,

  /// Statements and minor products: in the Weather app only.
  minor,

  /// Watches and advisories: the status-bar weather icon, and the app.
  advisory,

  /// Warnings and emergencies: announced (a banner while moving, a
  /// dismissable takeover while parked), plus the icon and the app.
  warning;

  bool operator >(AlertLevel o) => index > o.index;
  bool operator >=(AlertLevel o) => index >= o.index;

  static AlertLevel max(AlertLevel a, AlertLevel b) => a >= b ? a : b;
}

/// One alert as NWS publishes it (`/alerts/active`, CAP fields).
@immutable
class WeatherAlert {
  const WeatherAlert({
    required this.id,
    required this.event,
    required this.headline,
    required this.area,
    this.severity = 'Unknown',
    this.urgency = 'Unknown',
    this.certainty = 'Unknown',
    this.status = 'Actual',
    this.messageType = 'Alert',
    this.sent,
    this.effective,
    this.onset,
    this.expires,
    this.ends,
    this.description = '',
    this.instruction = '',
    this.sender = 'National Weather Service',
    this.references = const [],
    this.vtecAction,
    this.marine = false,
  });

  /// CAP identifier (`urn:oid:...`); an update gets a new id and lists the
  /// old one in [references].
  final String id;

  /// "Tornado Warning", "Rip Current Statement".
  final String event;
  final String headline;

  /// The zones it covers, in words ("Coastal Charlotte; Coastal Lee").
  final String area;
  final String severity;
  final String urgency;
  final String certainty;

  /// Actual, Exercise, System, Test, Draft: only Actual is shown.
  final String status;

  /// Alert, Update, Cancel.
  final String messageType;
  final DateTime? sent;
  final DateTime? effective;
  final DateTime? onset;

  /// When this message expires. NWS keeps an alert in `/alerts/active` past
  /// its `expires` while the hazard's [ends] is still ahead (seen live
  /// 2026-10-26 on a Coastal Flood Advisory), so [ends] wins when present.
  final DateTime? expires;

  /// When the hazard ends; null when NWS did not say.
  final DateTime? ends;
  final String description;
  final String instruction;

  /// "NWS Key West FL".
  final String sender;

  /// Ids of the earlier messages this one updates or replaces.
  final List<String> references;

  /// The P-VTEC action (NEW, CON, EXT, UPG, CAN, EXP...), when present.
  final String? vtecAction;

  /// Came only from a nearby marine zone (the waters off the island), not
  /// from the cart's own point or land zone.
  final bool marine;

  /// When it stops applying: [ends], else [expires]; null = no end given.
  DateTime? get until => ends ?? expires;

  /// In force at [now]: an actual, not cancelled or expired message, and
  /// [until] still ahead. With no end time at all it counts as active
  /// only while the list it came from is fresh (the service decides).
  bool activeAt(DateTime now) {
    if (status != 'Actual') return false;
    if (messageType == 'Cancel') return false;
    if (vtecAction == 'CAN' || vtecAction == 'EXP') return false;
    final u = until;
    return u == null || now.isBefore(u);
  }

  AlertLevel get level => alertLevelFor(this);

  WeatherAlert asMarine() => WeatherAlert(
        id: id,
        event: event,
        headline: headline,
        area: area,
        severity: severity,
        urgency: urgency,
        certainty: certainty,
        status: status,
        messageType: messageType,
        sent: sent,
        effective: effective,
        onset: onset,
        expires: expires,
        ends: ends,
        description: description,
        instruction: instruction,
        sender: sender,
        references: references,
        vtecAction: vtecAction,
        marine: true,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'event': event,
        'headline': headline,
        'area': area,
        'severity': severity,
        'urgency': urgency,
        'certainty': certainty,
        'status': status,
        'messageType': messageType,
        'sent': sent?.toIso8601String(),
        'effective': effective?.toIso8601String(),
        'onset': onset?.toIso8601String(),
        'expires': expires?.toIso8601String(),
        'ends': ends?.toIso8601String(),
        'description': description,
        'instruction': instruction,
        'sender': sender,
        'references': references,
        'vtec': vtecAction,
        'marine': marine,
      };

  static WeatherAlert fromJson(Map<Object?, Object?> j) {
    DateTime? t(String k) => DateTime.tryParse(j[k] as String? ?? '');
    return WeatherAlert(
      id: j['id'] as String,
      event: j['event'] as String? ?? 'Weather alert',
      headline: j['headline'] as String? ?? '',
      area: j['area'] as String? ?? '',
      severity: j['severity'] as String? ?? 'Unknown',
      urgency: j['urgency'] as String? ?? 'Unknown',
      certainty: j['certainty'] as String? ?? 'Unknown',
      status: j['status'] as String? ?? 'Actual',
      messageType: j['messageType'] as String? ?? 'Alert',
      sent: t('sent'),
      effective: t('effective'),
      onset: t('onset'),
      expires: t('expires'),
      ends: t('ends'),
      description: j['description'] as String? ?? '',
      instruction: j['instruction'] as String? ?? '',
      sender: j['sender'] as String? ?? 'National Weather Service',
      references: [
        for (final r in (j['references'] as List? ?? const [])) '$r'
      ],
      vtecAction: j['vtec'] as String?,
      marine: j['marine'] == true,
    );
  }
}

/// Events that are always warning level, whatever their CAP severity says:
/// the ones that call for action now on a barrier island in a golf cart.
const Set<String> kWarningEvents = {
  'tornado warning',
  'severe thunderstorm warning',
  'hurricane warning',
  'storm surge warning',
  'tropical storm warning',
  'flash flood warning',
  'flood warning',
  'coastal flood warning',
  'extreme wind warning',
  'high wind warning',
  'tsunami warning',
  'extreme heat warning',
  'excessive heat warning',
  'dust storm warning',
  'fire warning',
  'evacuation immediate',
  'shelter in place warning',
  'civil danger warning',
  'civil emergency message',
  'law enforcement warning',
  'nuclear power plant warning',
  'hazardous materials warning',
};

/// Statements that still deserve the status-bar icon here: a beach island
/// lives with these.
const Set<String> kAdvisoryStatements = {
  'rip current statement',
  'beach hazards statement',
  'hurricane local statement',
  'tropical cyclone statement',
  'severe weather statement',
  'flash flood statement',
  'coastal flood statement',
};

/// Products for the water, not the road. From a nearby marine zone they
/// never go past [AlertLevel.advisory]: the cart is on land.
const Set<String> kMarineEvents = {
  'small craft advisory',
  'gale warning',
  'gale watch',
  'storm warning',
  'storm watch',
  'hurricane force wind warning',
  'hurricane force wind watch',
  'special marine warning',
  'marine weather statement',
  'hazardous seas warning',
  'hazardous seas watch',
  'brisk wind advisory',
};

/// Cart Dash's level for [a]: the event type first (Warning, Watch,
/// Advisory, Statement), then CAP severity/urgency/certainty can raise or
/// lower it. See the spec's mapping table.
AlertLevel alertLevelFor(WeatherAlert a) {
  if (a.status != 'Actual' || a.messageType == 'Cancel') {
    return AlertLevel.none;
  }
  final e = a.event.trim().toLowerCase();
  final marineEvent = kMarineEvents.contains(e);
  var level = switch (e) {
    _ when kWarningEvents.contains(e) => AlertLevel.warning,
    _ when e.endsWith(' emergency') => AlertLevel.warning,
    _ when e.endsWith(' warning') => AlertLevel.warning,
    _ when e.endsWith(' watch') => AlertLevel.advisory,
    _ when e.endsWith(' advisory') => AlertLevel.advisory,
    _ when kAdvisoryStatements.contains(e) => AlertLevel.advisory,
    _ => AlertLevel.minor,
  };
  // CAP can raise it: an Extreme event, or a Severe one happening now.
  if (a.severity == 'Extreme' && a.certainty != 'Unlikely') {
    level = AlertLevel.warning;
  } else if (a.severity == 'Severe' &&
      a.urgency == 'Immediate' &&
      (a.certainty == 'Observed' || a.certainty == 'Likely')) {
    level = AlertLevel.warning;
  }
  // ... or lower it: over, or unlikely.
  if (a.urgency == 'Past') level = AlertLevel.minor;
  if (a.certainty == 'Unlikely' && level == AlertLevel.warning) {
    level = AlertLevel.advisory;
  }
  // Water products, and anything only for the nearby waters: no takeover.
  if ((marineEvent || a.marine) && level == AlertLevel.warning) {
    level = AlertLevel.advisory;
  }
  return level;
}

/// Alerts in force at [now], most serious first, then soonest ending.
List<WeatherAlert> activeAlerts(Iterable<WeatherAlert> all, DateTime now) {
  final out = [
    for (final a in all)
      if (a.activeAt(now) && a.level != AlertLevel.none) a
  ];
  out.sort((a, b) {
    final l = b.level.index.compareTo(a.level.index);
    if (l != 0) return l;
    final ua = a.until, ub = b.until;
    if (ua == null && ub == null) return 0;
    if (ua == null || ub == null) return ua == null ? 1 : -1;
    return ua.compareTo(ub);
  });
  return out;
}

/// The highest level among [active] ([AlertLevel.none] when empty).
AlertLevel topLevel(Iterable<WeatherAlert> active) =>
    active.fold(AlertLevel.none, (m, a) => AlertLevel.max(m, a.level));

/// Announce once per alert. A warning is announced the first time its id is
/// seen, and again only when it is upgraded: a later message that replaces
/// it (lists it in `references`) at a higher level. Updates at the same
/// level inherit what the owner already saw and dismissed. An announcement
/// stays pending until the owner dismisses or opens it, or the alert
/// expires or is cancelled.
class AlertTracker {
  AlertTracker({this.forget = const Duration(days: 3)});

  /// Ids not seen for this long are dropped (bounded memory and file).
  final Duration forget;

  /// Highest level announced (or inherited) per id, and when last seen.
  final Map<String, ({AlertLevel level, DateTime seen})> _known = {};

  /// Announced and not yet dismissed.
  final Set<String> _pending = {};

  /// Ids of the alerts announced by the last [update] (for tests and the
  /// takeover: something new to show).
  List<String> get pendingIds => List.unmodifiable(_pending);

  /// Takes the alerts in force at [now]; returns the ones announced just
  /// now (new, or upgraded).
  List<WeatherAlert> update(List<WeatherAlert> active, DateTime now) {
    final announced = <WeatherAlert>[];
    final activeIds = {for (final a in active) a.id};
    for (final a in active) {
      final level = a.level;
      // What the owner already knows about this alert's thread.
      var inherited = _known[a.id]?.level;
      var inheritedPending = _pending.contains(a.id);
      for (final r in a.references) {
        final k = _known[r];
        if (k == null) continue;
        inherited =
            inherited == null ? k.level : AlertLevel.max(inherited, k.level);
        if (_pending.contains(r)) inheritedPending = true;
      }
      final announce = level == AlertLevel.warning &&
          (inherited == null || level > inherited);
      _known[a.id] = (
        level: inherited == null ? level : AlertLevel.max(level, inherited),
        seen: now,
      );
      if (announce) {
        _pending.add(a.id);
        announced.add(a);
      } else if (inheritedPending && level == AlertLevel.warning) {
        // An update of something still on screen carries it on.
        _pending.add(a.id);
      }
    }
    // Expired, cancelled or replaced: no longer pending.
    _pending.removeWhere((id) => !activeIds.contains(id));
    _known.removeWhere((_, v) => now.difference(v.seen) > forget);
    return announced;
  }

  /// The owner dismissed or opened [id].
  void acknowledge(String id) => _pending.remove(id);

  void acknowledgeAll() => _pending.clear();

  bool isPending(String id) => _pending.contains(id);

  Map<String, Object?> toJson() => {
        'known': {
          for (final e in _known.entries)
            e.key: {
              'level': e.value.level.name,
              'seen': e.value.seen.toIso8601String()
            }
        },
        'pending': _pending.toList(),
      };

  void loadJson(Object? j) {
    if (j is! Map) return;
    final known = j['known'];
    if (known is Map) {
      for (final e in known.entries) {
        final v = e.value;
        if (v is! Map) continue;
        final level = AlertLevel.values.asNameMap()[v['level']];
        final seen = DateTime.tryParse(v['seen'] as String? ?? '');
        if (level != null && seen != null) {
          _known['${e.key}'] = (level: level, seen: seen);
        }
      }
    }
    final pending = j['pending'];
    if (pending is List) _pending.addAll(pending.whereType<String>());
  }
}

/// Where a pending announcement may show.
enum AlertSurface {
  /// Nothing over the pane (the icon and the app still show it).
  none,

  /// A large, high-contrast strip at the top of the content pane: never
  /// modal, never covers the car stage, tap for details.
  banner,

  /// The whole content pane, with Dismiss and Details. Parked only.
  takeover,
}

/// The driving-safety rule: never a blocking modal while moving. A pending
/// warning is a [AlertSurface.banner] while [moving] and a
/// [AlertSurface.takeover] while parked; anything less is never announced.
AlertSurface alertSurface({required bool moving, AlertLevel? pending}) {
  if (pending != AlertLevel.warning) return AlertSurface.none;
  return moving ? AlertSurface.banner : AlertSurface.takeover;
}

/// What the status bar's alert slot shows: the fault part exactly as
/// before (a fault is red, alarms only amber), and the weather icon as its
/// own item beside it. A fault still wins the slot's colour: with a fault
/// or alarm showing, the weather icon is drawn [WeatherTone.muted] so the
/// two never compete.
@immutable
class StatusAlerts {
  const StatusAlerts({this.fault, this.weather});

  /// Null when there is no fault or alarm.
  final FaultTone? fault;

  /// Null when no alert is at advisory level or above.
  final WeatherTone? weather;

  bool get isEmpty => fault == null && weather == null;
}

enum FaultTone { fault, alarm }

enum WeatherTone {
  /// A warning, nothing else in the slot: warning colour.
  warning,

  /// A watch or advisory, nothing else in the slot.
  advisory,

  /// Any weather alert while a fault or alarm holds the slot.
  muted,
}

StatusAlerts statusAlerts(
    {required int faults, required int alarms, required AlertLevel weather}) {
  final fault = faults > 0
      ? FaultTone.fault
      : alarms > 0
          ? FaultTone.alarm
          : null;
  final w = switch (weather) {
    AlertLevel.none || AlertLevel.minor => null,
    _ when fault != null => WeatherTone.muted,
    AlertLevel.warning => WeatherTone.warning,
    AlertLevel.advisory => WeatherTone.advisory,
  };
  return StatusAlerts(fault: fault, weather: w);
}
