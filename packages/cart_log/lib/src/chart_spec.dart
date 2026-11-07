import 'package:vehicle_bus/vehicle_bus.dart';

import 'legacy.dart';
import 'model.dart';

/// Which side's scale a plotted signal uses.
enum ChartAxis { left, right }

/// One plotted signal.
class PlotSignal {
  const PlotSignal(this.key,
      {required this.label,
      required this.axis,
      this.decimals = 1,
      this.zeroBased = false,
      this.magnitude = false,
      this.negate = false});
  final String key;
  final String label;
  final ChartAxis axis;
  final int decimals;

  /// The scale always includes 0 (speed, amps); otherwise it hugs the data
  /// (volts).
  final bool zeroBased;

  /// Plot the size of the value, never its sign (speed: reverse is
  /// negative on the bus), so a zero-based axis starts at 0.
  final bool magnitude;

  /// Plot −value: a trip's amps as draw (`battery.current` is positive
  /// into the pack), so a drive reads upward like the power meter.
  final bool negate;

  /// [v] as plotted.
  double plotted(double v) => magnitude ? v.abs() : (negate ? -v : v);

  String? get unit => Keys.spec(key)?.unit;
}

/// A chart, declared: which session type, which signals on which axis, and
/// an optional text signal whose changes become bands (the charge stage).
/// Views bind it to a session and a store (Charging, Trips; Battery and
/// Home widgets later).
class ChartSpec {
  const ChartSpec({
    required this.sessionType,
    required this.signals,
    this.bandKey,
    this.hiddenBands = const {'idle'},
  });

  final String sessionType;
  final List<PlotSignal> signals;

  /// Text signal shaded as bands (each value until the next).
  final String? bandKey;

  /// Band values that are not shaded.
  final Set<String> hiddenBands;

  List<String> get keys => [
        for (final s in signals) s.key,
        if (bandKey != null) bandKey!,
      ];

  /// What to load from the store: [keys] and, for sessions recorded
  /// before `battery.*`, the keys that stand in for them
  /// ([LegacyPackMap.resolve] then fills [keys]).
  List<String> get storedKeys => LegacyPackMap.withSources(sessionType, keys);

  /// The charge curve: pack volts (left) and amps in (right), stage bands
  /// when a device reports stages.
  static const charge = ChartSpec(
    sessionType: SessionTypes.charge,
    signals: [
      PlotSignal(Keys.batteryVoltage, label: 'Volts', axis: ChartAxis.left),
      PlotSignal(Keys.batteryCurrent,
          label: 'Amps', axis: ChartAxis.right, zeroBased: true),
    ],
    bandKey: Keys.batteryStage,
  );

  /// A trip: speed (left) and pack amps drawn (right).
  static const tripSpeed = ChartSpec(
    sessionType: SessionTypes.trip,
    signals: [
      PlotSignal(Keys.speedMph,
          label: 'Speed',
          axis: ChartAxis.left,
          zeroBased: true,
          magnitude: true),
      PlotSignal(Keys.batteryCurrent,
          label: 'Amps', axis: ChartAxis.right, zeroBased: true, negate: true),
    ],
  );

  /// A trip: pack volts (left, the sag) and amps drawn (right).
  static const tripVolts = ChartSpec(
    sessionType: SessionTypes.trip,
    signals: [
      PlotSignal(Keys.batteryVoltage, label: 'Volts', axis: ChartAxis.left),
      PlotSignal(Keys.batteryCurrent,
          label: 'Amps', axis: ChartAxis.right, zeroBased: true, negate: true),
    ],
  );
}

/// A stretch of one band value (e.g. `absorb` from 21:40 to 23:05).
class Band {
  const Band(this.label, this.from, this.to);
  final String label;
  final DateTime from;
  final DateTime to;
}

/// Bands from text samples: each value lasts until the next different one
/// (the last until [end]); [hidden] values are dropped.
List<Band> bandsFrom(List<SamplePoint> points, DateTime end,
    {Set<String> hidden = const {}}) {
  final out = <Band>[];
  String? cur;
  DateTime? from;
  for (final p in points) {
    final v = p.text;
    if (v == cur) continue;
    if (cur != null && from != null && !hidden.contains(cur)) {
      out.add(Band(cur, from, p.at));
    }
    cur = v;
    from = p.at;
  }
  if (cur != null &&
      from != null &&
      !hidden.contains(cur) &&
      end.isAfter(from)) {
    out.add(Band(cur, from, end));
  }
  return out;
}
