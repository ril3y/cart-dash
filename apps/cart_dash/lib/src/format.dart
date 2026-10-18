/// Display helpers. Null -> null (ValueText shows an em dash).
String? fixed(double? v, [int decimals = 0]) => v?.toStringAsFixed(decimals);

/// Speed is shown as a whole number; tiny creep reads as 0.
String? speedText(double? mph) => mph?.abs().round().toString();

/// "2 h 05 m", "45 m", null for unknown.
String? durationText(num? minutes) {
  if (minutes == null || minutes < 0) return null;
  final m = minutes.round();
  if (m < 60) return '$m m';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} m';
}

const double kmPerMile = 1.609344;

/// Controller fault names for display: `UnderVoltageCutback` ->
/// `Under voltage cutback`, `GearFault` -> `Gear fault`. Acronyms and
/// names with separators (`HPD/SRO Fault`) keep their capitals, so a
/// title wraps between words instead of mid-word.
String faultDisplayName(String name) {
  if (name.contains(' ') || name.contains('/') || name.contains('_')) {
    return name;
  }
  final words = name
      .replaceAllMapped(
          RegExp(r'(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])'),
          (_) => ' ')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.length < 2) return name;
  return [
    words.first,
    for (final w in words.skip(1))
      w.length > 1 && w == w.toUpperCase() ? w : w.toLowerCase(),
  ].join(' ');
}

/// Jumps larger than these are shown at once instead of eased
/// ([SmoothNumber.snapDelta]): a source switch or a first reading, not
/// motion. Speed in mph, SOC in %, volts, °C, miles.
const double kSnapMph = 15;
const double kSnapSoc = 5;
const double kSnapVolts = 6;
const double kSnapTempC = 10;
const double kSnapMiles = 1;

/// Stage kW readout: "6.4 kW", "−2.4 kW" (regen), "— kW" when unknown.
/// Values that round to zero read "0.0 kW", never "−0.0 kW".
String kwText(double? kw) {
  if (kw == null) return '— kW';
  final s = kw.abs().toStringAsFixed(1);
  return '${kw < 0 && s != '0.0' ? '−' : ''}$s kW';
}

/// The one quiet line under MPH while a limit is active, from the
/// controller-derived `ctrl.limit_reason` label; null when nothing limits.
/// [warning] is true for limits the driver should act on (battery, heat).
({String text, bool warning})? limitLine(String? reason) {
  if (reason == null || reason.trim().isEmpty) return null;
  final cap = RegExp(r'^Speed cap\s+(\d+)').firstMatch(reason);
  if (cap != null) return (text: 'Limited to ${cap[1]} mph', warning: false);
  return switch (reason) {
    'Battery sag' => (text: 'Low battery: less power', warning: true),
    'Thermal' => (text: 'Running hot: less power', warning: true),
    'Power limited' => (text: 'At full power', warning: false),
    _ => (text: reason, warning: false),
  };
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "2:05" today, "Oct 15" before.
String shortDateText(DateTime at, DateTime now) {
  final l = at.toLocal();
  if (l.year == now.year && l.month == now.month && l.day == now.day) {
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    return '$h:${l.minute.toString().padLeft(2, '0')}';
  }
  return '${_months[l.month - 1]} ${l.day}';
}
