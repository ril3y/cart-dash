import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Wall-clock time in the owner's chosen zone (Settings › Time & date),
/// independent of the head unit's system zone. The K706 keeps correct UTC
/// but, with no SIM, its zone sits at the factory's Asia/Shanghai; the dash
/// still shows the right local time because every label goes through
/// [displayClock] instead of `DateTime.toLocal()`.
///
/// Instants (trip starts, fault times, `DashController.now()`) stay plain
/// `DateTime`s; only display converts.

/// Zones offered first in the picker (US first: the owner's cart is in the
/// US), with a friendly name.
const List<(String, String)> kCommonZones = [
  ('America/New_York', 'Eastern'),
  ('America/Chicago', 'Central'),
  ('America/Denver', 'Mountain'),
  ('America/Phoenix', 'Arizona'),
  ('America/Los_Angeles', 'Pacific'),
  ('America/Anchorage', 'Alaska'),
  ('Pacific/Honolulu', 'Hawaii'),
  ('America/Puerto_Rico', 'Atlantic (Puerto Rico)'),
];

const _regions = {
  'Africa',
  'America',
  'Antarctica',
  'Arctic',
  'Asia',
  'Atlantic',
  'Australia',
  'Europe',
  'Indian',
  'Pacific',
};

bool _loaded = false;

/// Loads the embedded IANA database once (about 50 ms; done lazily).
void ensureTimeZones() {
  if (_loaded) return;
  tzdata.initializeTimeZones();
  _loaded = true;
}

/// Every geographic IANA zone (`Region/City`, plus `UTC`), sorted; legacy
/// aliases (`US/Eastern`, `Etc/GMT+5`, `EST5EDT`) are left out.
List<String> allZoneIds() {
  ensureTimeZones();
  return _all ??= List.unmodifiable([
    'UTC',
    ...tz.timeZoneDatabase.locations.keys
        .where((id) => _regions.contains(id.split('/').first))
        .toList()
      ..sort(),
  ]);
}

List<String>? _all;

/// True when [id] names a zone in the database.
bool isKnownZone(String id) {
  ensureTimeZones();
  return id == 'UTC' || tz.timeZoneDatabase.locations.containsKey(id);
}

/// "UTC−4", "UTC+5:30", "UTC".
String utcOffsetText(Duration offset) {
  if (offset == Duration.zero) return 'UTC';
  final m = offset.inMinutes.abs();
  final hm = m % 60 == 0
      ? '${m ~/ 60}'
      : '${m ~/ 60}:${(m % 60).toString().padLeft(2, '0')}';
  return 'UTC${offset.isNegative ? '−' : '+'}$hm';
}

/// The friendly name for a common zone, else the city part
/// (`America/Argentina/Buenos_Aires` -> `Buenos Aires`).
String zoneLabel(String id) {
  for (final (z, name) in kCommonZones) {
    if (z == id) return name;
  }
  return id.split('/').last.replaceAll('_', ' ');
}

/// How the dash shows wall-clock time: in [zoneId] (null = the system
/// zone) and 12- or 24-hour.
class WallClock {
  const WallClock({this.zoneId, this.use24h = false});

  /// IANA zone, or null for the head unit's system zone.
  final String? zoneId;
  final bool use24h;

  tz.Location? get _location {
    final id = zoneId;
    if (id == null) return null;
    ensureTimeZones();
    return id == 'UTC' ? tz.UTC : tz.timeZoneDatabase.locations[id];
  }

  /// [instant] as wall-clock time: its `hour`, `day` etc. are in the
  /// chosen zone. An unknown zone falls back to the system zone.
  DateTime wall(DateTime instant) {
    final loc = _location;
    return loc == null ? instant.toLocal() : tz.TZDateTime.from(instant, loc);
  }

  /// The instant the wall clock in this zone reads [year]-[month]-[day]
  /// [hour]:00 (out-of-range parts roll over, as in [DateTime]). A wall
  /// time a DST change skips or repeats resolves as the zone database (or
  /// the system) does.
  DateTime instantOf(int year, int month, int day, [int hour = 0]) {
    final loc = _location;
    return loc == null
        ? DateTime(year, month, day, hour)
        : tz.TZDateTime(loc, year, month, day, hour);
  }

  /// "5:01" (12-hour, no AM/PM, as a car clock) or "17:01".
  String time(DateTime instant) {
    final w = wall(instant);
    final m = w.minute.toString().padLeft(2, '0');
    if (use24h) return '${w.hour.toString().padLeft(2, '0')}:$m';
    final h = w.hour % 12 == 0 ? 12 : w.hour % 12;
    return '$h:$m';
  }

  /// The zone's offset from UTC at [instant].
  Duration offset(DateTime instant) => wall(instant).timeZoneOffset;

  /// The zone's abbreviation at [instant] ("EDT", "CST").
  String abbreviation(DateTime instant) => wall(instant).timeZoneName;
}

/// The clock every wall-clock label reads. `DashController` keeps it in
/// step with `DashSettings.timeZone` / `use24h`; tests that never set it
/// get the system zone, 12-hour.
WallClock displayClock = const WallClock();
