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
