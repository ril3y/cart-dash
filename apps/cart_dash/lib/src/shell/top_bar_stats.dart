import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../widgets/widget_spec.dart';

/// One reading of a [TopBarStat]: the number (null = unknown, shown as
/// "—"), its unit, and whether it is stale.
typedef StatReading = ({String? value, String unit, bool stale});

/// A live figure the owner can pin to the status bar (Settings › Top bar).
///
/// The stage's own facts (speed, SOC, range, kW, gear) are not offered:
/// each fact appears once on screen. For the same reason a pinned figure
/// steps aside while a pane or Home widget that shows it is on screen.
class TopBarStat {
  const TopBarStat({
    required this.id,
    required this.label,
    required this.read,
    this.tag,
    this.panes = const {},
    this.widgets = const {},
  });

  /// Stable id, persisted in `settings.v1` (`topBar`).
  final String id;

  /// Settings row and the figure's semantics label.
  final String label;

  /// A short word before the number where the unit alone is ambiguous
  /// ("MCU 35°C" vs "MOT 30°C"); null for pack volts and amps.
  final String? tag;
  final StatReading Function(BuildContext context) read;

  /// Apps whose pane shows this figure.
  final Set<String> panes;

  /// Home widgets (by id) that show it, at the spans the test passes.
  final Map<String, bool Function(GridSpan)> widgets;

  /// True while a pane or Home widget showing this figure is on screen.
  bool shownElsewhere(DashController dash) {
    if (panes.contains(dash.currentApp)) return true;
    if (dash.currentApp != kHomeAppId) return false;
    return dash.homeLayout.visible
        .any((w) => widgets[w.spec.id]?.call(w.span) ?? false);
  }
}

StatReading _bus(BuildContext context, String key, int decimals, String unit,
    {bool signed = false}) {
  final bus = context.bus;
  var v = bus.number(key);
  if (signed) v = context.dash.profile.packSign(v);
  return (value: fixed(v, decimals), unit: unit, stale: bus.stale(key));
}

const _battery = 'builtin.battery', _controller = 'builtin.controller';
bool _any(GridSpan _) => true;
bool _detailed(GridSpan s) => s.detailed;

/// Every figure offered, in the order Settings lists them. Keys are
/// vehicle_bus keys, except This drive (the Trip meter).
final List<TopBarStat> kTopBarStats = [
  TopBarStat(
    id: 'pack.voltage',
    label: 'Pack voltage',
    read: (c) => _bus(c, Keys.packVoltage, 1, 'V'),
    panes: const {_battery, _controller},
    widgets: const {
      'builtin.battery.health': _detailed,
      'builtin.controller.power': _any,
    },
  ),
  TopBarStat(
    id: 'pack.current',
    label: 'Pack current',
    read: (c) => _bus(c, Keys.packCurrent, 0, 'A', signed: true),
    panes: const {_battery, _controller},
    widgets: const {
      'builtin.battery.health': _detailed,
      'builtin.controller.power': _any,
    },
  ),
  TopBarStat(
    id: 'ctrl.igbt_temp_c',
    label: 'Controller temperature',
    tag: 'MCU',
    read: (c) => _bus(c, Keys.ctrlIgbtTempC, 0, '°C'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'ctrl.motor_temp_c',
    label: 'Motor temperature',
    tag: 'MOT',
    read: (c) => _bus(c, Keys.ctrlMotorTempC, 0, '°C'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'ctrl.supply_voltage',
    label: '12 V supply',
    tag: '12V',
    read: (c) => _bus(c, Keys.ctrlSupplyVoltage, 1, 'V'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'ctrl.ksi_voltage',
    label: 'Key voltage',
    tag: 'KEY',
    read: (c) => _bus(c, Keys.ctrlKsiVoltage, 1, 'V'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'trip.drive',
    label: 'This drive',
    tag: 'TRIP',
    // Tenths only under 10 mi, so the figure stays narrow.
    read: (c) {
      final mi = c.dash.trip.meter.drive.miles;
      return (value: fixed(mi, mi < 9.95 ? 1 : 0), unit: 'mi', stale: false);
    },
    panes: const {'builtin.trip'},
    widgets: const {'builtin.trip.summary': _any},
  ),
];

final Map<String, TopBarStat> kTopBarStatsById = {
  for (final s in kTopBarStats) s.id: s
};

/// One pinned figure in the status bar: 24 px, the tag dim, the whole
/// figure faint while stale or unknown.
class TopBarFigure extends StatelessWidget {
  const TopBarFigure(this.stat, {super.key});
  final TopBarStat stat;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type.numberM;
    final r = stat.read(context);
    final faint = r.stale || r.value == null;
    final ink = faint ? p.textFaint : p.text;
    return Semantics(
      label: '${stat.label} ${r.value ?? 'unknown'} ${r.unit}',
      excludeSemantics: true,
      child: Text.rich(
        TextSpan(children: [
          if (stat.tag != null)
            TextSpan(
                text: '${stat.tag} ',
                style: t.copyWith(
                    color: faint ? p.textFaint : p.textDim,
                    fontWeight: FontWeight.w500)),
          TextSpan(text: r.value ?? '—', style: t.copyWith(color: ink)),
          TextSpan(
              text: r.unit.startsWith('°') ? r.unit : ' ${r.unit}',
              style: t.copyWith(color: ink, fontWeight: FontWeight.w500)),
        ]),
        key: Key('status.stat.${stat.id}'),
        maxLines: 1,
        softWrap: false,
      ),
    );
  }
}
