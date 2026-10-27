import 'package:sky/sky.dart';

import '../sky/sky_context.dart' show SkyFix;

/// When it is dark, one of Lighting's rule inputs ("On when Dark"). Never
/// for the headlights: the cart's own hand control switches those (owner,
/// 2026-10-27).
///
/// The seam for a better input later: an I2C lux sensor on the relay box
/// would be another [DarknessSource] (dark below a threshold, with its own
/// hysteresis); the rules do not care which.
abstract interface class DarknessSource {
  /// Dark now, or null when it cannot tell (no position yet).
  bool? isDark(DateTime now);

  /// The next change after [now] (dusk or dawn), or null.
  DateTime? nextChange(DateTime now);
}

/// Dark from civil dusk to civil dawn (the sun more than 6° down), worked
/// out from the cart's position and the date: the live GPS fix, else the
/// last one saved (the same position the Island theme's day and night
/// use). Never needs a light sensor.
class SunDarkness implements DarknessSource {
  SunDarkness(this._position);

  /// The position to use now; null when there is none.
  final SkyFix? Function() _position;

  @override
  bool? isDark(DateTime now) {
    final f = _position();
    if (f == null) return null;
    return sunElevationGeometric(now.toUtc(), f.lat, f.lon) < kCivilDeg;
  }

  @override
  DateTime? nextChange(DateTime now) {
    final f = _position();
    if (f == null) return null;
    final u = now.toUtc();
    DateTime? best;
    for (final d in [0, 1, 2]) {
      final day = SunDay.around(u.add(Duration(days: d)), f.lat, f.lon);
      for (final t in [day.civilDawn, day.civilDusk]) {
        if (t != null && t.isAfter(u) && (best == null || t.isBefore(best))) {
          best = t;
        }
      }
      if (best != null) break;
    }
    return best?.toLocal();
  }
}
