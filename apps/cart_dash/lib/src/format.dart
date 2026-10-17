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
