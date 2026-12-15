import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../charge_stage.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../registry.dart';
import '../tides/tide_service.dart';
import '../time/wall_clock.dart';
import '../weather/weather_art.dart';
import '../widgets/widget_spec.dart';

/// One reading of a text [TopBarStat]: the number (null = unknown, shown as
/// "—"), its unit, and whether it is stale.
typedef StatReading = ({String? value, String unit, bool stale});

/// A live figure an app offers for the status bar (Settings › Display ›
/// Top bar). Apps register theirs in [AppEntry.topBarStats]; the owner
/// pins up to [kTopBarMax] of them from every enabled app, and a tap on a
/// pinned figure opens [opens] (default: the app that offers it). Mini apps
/// register through the same field.
///
/// A figure is either a text reading ([read]: number, unit, an optional
/// short [tag]) or a compact widget ([build]: an icon and a few
/// characters, null while there is nothing to show, e.g. no tide data or
/// not plugged in; it then leaves the bar until there is).
///
/// Each fact appears once on screen: a figure steps aside while a pane or
/// Home widget that shows it is open ([panes], [widgets]), and while the
/// shell shows it itself ([aside]: the stage's SOC, kW and range).
class TopBarStat {
  const TopBarStat({
    required this.id,
    required this.label,
    required this.icon,
    this.read,
    this.build,
    this.tag,
    this.opens,
    this.section,
    this.panes = const {},
    this.widgets = const {},
    this.aside,
  }) : assert((read == null) != (build == null), 'read or build, not both');

  /// Stable id, persisted in `settings.v1` (`topBar`).
  final String id;

  /// The picker row and the figure's semantics label.
  final String label;

  /// The picker's icon for it.
  final IconData icon;

  /// A short word before the number where the unit alone is ambiguous
  /// ("MCU 35°C" vs "MOT 30°C"); null for pack volts and amps.
  final String? tag;
  final StatReading Function(BuildContext context)? read;
  final Widget? Function(BuildContext context)? build;

  /// The app a tap opens; null = the app offering the figure.
  final String? opens;

  /// Where in that app ([DashController.open]'s section).
  final String? section;

  /// Apps whose pane shows this figure.
  final Set<String> panes;

  /// Home widgets (by id) that show it, at the spans the test passes.
  final Map<String, bool Function(GridSpan)> widgets;

  /// The shell itself shows it right now (the stage's arch, say).
  final bool Function(DashController dash)? aside;

  /// True while a pane, a Home widget or the shell shows this figure.
  bool shownElsewhere(DashController dash) {
    if (aside?.call(dash) ?? false) return true;
    if (panes.contains(dash.currentApp)) return true;
    if (dash.currentApp != kHomeAppId) return false;
    return dash.homeLayout.visible
        .any((w) => widgets[w.spec.id]?.call(w.span) ?? false);
  }

  /// The figure as the bar shows it; null = nothing to show now.
  Widget? figure(BuildContext context) =>
      build != null ? build!(context) : _TextFigure(this);
}

/// A registered figure with the app that offers it.
typedef OfferedStat = ({AppEntry app, TopBarStat stat});

extension TopBarStatsOf on AppRegistry {
  /// Every figure the enabled apps offer, in app order.
  List<OfferedStat> get topBarStats => [
        for (final a in enabled)
          for (final s in a.topBarStats) (app: a, stat: s)
      ];

  /// The enabled app offering [id] and the figure; null when no enabled
  /// app offers it (its saved id is kept, not shown).
  OfferedStat? topBarStat(String id) {
    for (final o in topBarStats) {
      if (o.stat.id == id) return o;
    }
    return null;
  }
}

StatReading _bus(BuildContext context, String key, int decimals, String unit) {
  final bus = context.bus;
  return (
    value: fixed(bus.number(key), decimals),
    unit: unit,
    stale: bus.stale(key)
  );
}

const _battery = 'builtin.battery', _controller = 'builtin.controller';
bool _any(GridSpan _) => true;
bool _detailed(GridSpan s) => s.detailed;

/// The stage is on screen (Home, and apps without focus).
bool _stage(DashController dash) => !dash.focusLayout;

/// A compact figure: an icon (or glyph) and a short text, 24 px.
class StatLine extends StatelessWidget {
  const StatLine(
      {super.key,
      this.icon,
      this.glyph,
      required this.text,
      this.stale = false,
      this.color});
  final IconData? icon;
  final Widget? glyph;
  final String text;
  final bool stale;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ink = stale ? p.textFaint : (color ?? p.text);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (glyph != null) glyph!,
      if (icon != null) Icon(icon, size: 26, color: stale ? p.textFaint : ink),
      if (icon != null || glyph != null) const SizedBox(width: 6),
      Text(text,
          maxLines: 1,
          softWrap: false,
          style: context.type.numberM.copyWith(color: ink)),
    ]);
  }
}

// ---- Battery ----------------------------------------------------------

final List<TopBarStat> batteryStats = [
  TopBarStat(
    id: 'pack.voltage',
    label: 'Pack voltage',
    icon: Icons.electric_bolt_rounded,
    read: (c) => _bus(c, Keys.batteryVoltage, 1, 'V'),
    panes: const {_battery, _controller},
    widgets: const {
      'builtin.battery.health': _detailed,
      'builtin.controller.power': _any,
    },
  ),
  TopBarStat(
    id: 'pack.current',
    label: 'Pack current',
    icon: Icons.swap_vert_rounded,
    // Draw positive, as the dash shows pack current everywhere.
    read: (c) => (
      value: fixed(c.bus.drawAmps, 0),
      unit: 'A',
      stale: c.bus.stale(Keys.batteryCurrent)
    ),
    panes: const {_battery, _controller},
    widgets: const {
      'builtin.battery.health': _detailed,
      'builtin.controller.power': _any,
    },
  ),
  // The arch carries the SOC while the stage is up; with an app full width
  // this takes the place of the number beside the battery glyph.
  TopBarStat(
    id: 'pack.soc',
    label: 'Charge (SOC)',
    icon: Icons.battery_5_bar_rounded,
    read: (c) {
      final soc = c.bus.displaySoc;
      return (value: fixed(soc.value), unit: '%', stale: soc.stale);
    },
    aside: _stage,
  ),
];

// ---- Controller -------------------------------------------------------

final List<TopBarStat> controllerStats = [
  TopBarStat(
    id: 'ctrl.igbt_temp_c',
    label: 'Controller temperature',
    icon: Icons.thermostat_rounded,
    tag: 'MCU',
    read: (c) => _bus(c, Keys.ctrlIgbtTempC, 0, '°C'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'ctrl.motor_temp_c',
    label: 'Motor temperature',
    icon: Icons.thermostat_auto_rounded,
    tag: 'MOT',
    read: (c) => _bus(c, Keys.ctrlMotorTempC, 0, '°C'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'ctrl.supply_voltage',
    label: '12 V supply',
    icon: Icons.car_repair_rounded,
    tag: '12V',
    read: (c) => _bus(c, Keys.ctrlSupplyVoltage, 1, 'V'),
    panes: const {_controller},
  ),
  TopBarStat(
    id: 'ctrl.ksi_voltage',
    label: 'Key voltage',
    icon: Icons.key_rounded,
    tag: 'KEY',
    read: (c) => _bus(c, Keys.ctrlKsiVoltage, 1, 'V'),
    panes: const {_controller},
  ),
  // The stage shows kW beside the arch; full width there is none.
  TopBarStat(
    id: 'drive.power_kw',
    label: 'Power (kW)',
    icon: Icons.speed_rounded,
    read: (c) => _bus(c, Keys.powerKw, 1, 'kW'),
    section: 'power',
    aside: _stage,
    panes: const {_controller},
    widgets: const {'builtin.controller.power': _any},
  ),
  // The limit itself, short, only while one holds the cart back (the
  // HUD and the stage spell it out under MPH).
  TopBarStat(
    id: 'ctrl.limit',
    label: 'Speed limit (while limiting)',
    icon: Icons.speed_rounded,
    build: (c) {
      final bus = c.bus;
      final r = bus.text(Keys.ctrlLimitReason);
      if (r == null || r.trim().isEmpty) return null;
      final cap = RegExp(r'^Speed cap\s+(\d+)').firstMatch(r);
      final word = cap != null
          ? '${cap[1]} mph'
          : switch (r) {
              'Battery sag' => 'Low V',
              'Voltage sag' => 'Sag',
              'Thermal' => 'Hot',
              'Power limited' => 'Full',
              _ => r,
            };
      final warn = r == 'Battery sag' || r == 'Thermal';
      return StatLine(
          icon: Icons.speed_rounded,
          text: word,
          stale: bus.stale(Keys.ctrlLimitReason),
          color: warn ? c.palette.warn : null);
    },
  ),
];

// ---- Trips ------------------------------------------------------------

final List<TopBarStat> tripStats = [
  TopBarStat(
    id: 'trip.drive',
    label: 'This drive',
    icon: Icons.route_rounded,
    tag: 'TRIP',
    // Tenths only under 10 mi, so the figure stays narrow.
    read: (c) {
      final mi = c.dash.trip.meter.drive.miles;
      return (value: fixed(mi, mi < 9.95 ? 1 : 0), unit: 'mi', stale: false);
    },
    panes: const {'builtin.trip'},
    widgets: const {'builtin.trip.summary': _any},
  ),
  // On the arch while the stage is up, and on Trips' basis line.
  TopBarStat(
    id: 'trip.range',
    label: 'Range',
    icon: Icons.ev_station_outlined,
    tag: 'RANGE',
    read: (c) {
      final soc = c.bus.displaySoc;
      final mi = soc.stale ? null : c.dash.trip.meter.rangeMiles(soc.value);
      return (value: fixed(mi), unit: 'mi', stale: soc.stale);
    },
    aside: _stage,
    panes: const {'builtin.trip'},
  ),
];

// ---- Charging ---------------------------------------------------------

final List<TopBarStat> chargingStats = [
  // While plugged in (away from the stage, which shows it in its arch):
  // time to full while charging, else the charger's stage word.
  TopBarStat(
    id: 'charger.status',
    label: 'Charging (while plugged in)',
    icon: Icons.ev_station_rounded,
    build: (c) {
      final bus = c.bus;
      final plugged = bus.flag(Keys.chargerAcPresent) ?? false;
      final released = bus.flag(Keys.chargerReleased) ?? false;
      if (!plugged || released) return null;
      final charging = bus.flag(Keys.chargerCharging) ?? false;
      final left = durationText(bus.number(Keys.chargerMinutesLeft));
      final stage = bus.text(Keys.chargerStage);
      // Post-charge (equalize / balance) the pack is full: say what the
      // charger is doing, not a time to full (as the stage does).
      final post = isPostCharge(stage);
      final text = charging && !post && left != null
          ? left
          : switch (stage) {
              'done' => 'Full',
              'equalize' => 'Equalize',
              'balance' => 'Balance',
              null || 'idle' => 'Plugged',
              final s => stageWord(s),
            };
      return StatLine(
          icon: Icons.bolt_rounded,
          text: text,
          stale: bus.stale(Keys.chargerCharging),
          color: charging ? c.palette.charge : null);
    },
    aside: _stage,
    panes: const {'builtin.charging'},
    widgets: const {'builtin.charging.status': _any},
  ),
];

// ---- Weather ----------------------------------------------------------

final List<TopBarStat> weatherStats = [
  TopBarStat(
    id: 'weather.now',
    label: 'Temperature and sky',
    icon: Icons.wb_cloudy_outlined,
    build: (c) {
      final w = c.dash.weather;
      // Current weather only: a last report is not shown as now.
      final cur = w.current;
      if (cur == null || !cur.live) return null;
      return StatLine(
          glyph: WeatherArt(
              condition: cur.now.condition, isDay: cur.now.isDay, size: 28),
          text: w.units.deg(cur.now.tempC),
          stale: w.stale);
    },
    panes: const {'builtin.weather'},
    widgets: const {'builtin.weather.now': _any},
  ),
  TopBarStat(
    id: 'weather.alert',
    label: 'Weather alert (while one is active)',
    icon: Icons.thunderstorm_rounded,
    build: (c) {
      final active = c.dash.weather.active;
      if (active.isEmpty) return null;
      final e = active.first.event;
      return StatLine(
          icon: Icons.thunderstorm_rounded,
          text: e.length > 16 ? '${e.substring(0, 15)}…' : e,
          color: c.palette.warn);
    },
    panes: const {'builtin.weather'},
  ),
];

// ---- Tides ------------------------------------------------------------

/// The tide service the figures read (tests swap it).
TideService Function() topBarTides = () => TideService.shared;

final List<TopBarStat> tideStats = [
  // The height now, the arrow the way it is going.
  TopBarStat(
    id: 'tide.now',
    label: 'Tide height (rising or falling)',
    icon: Icons.waves_rounded,
    build: (c) {
      final t = topBarTides().current;
      if (t == null) return null;
      return StatLine(
          icon: t.rising
              ? Icons.arrow_upward_rounded
              : Icons.arrow_downward_rounded,
          text: '${t.heightFt.toStringAsFixed(1)} ft');
    },
    panes: const {'builtin.tides'},
    widgets: const {'builtin.tides.now': _any},
  ),
  // The next turn: a high with the water rising (up arrow), a low with it
  // falling (down arrow), and its time.
  TopBarStat(
    id: 'tide.next',
    label: 'Next high or low tide',
    icon: Icons.schedule_rounded,
    build: (c) {
      final t = topBarTides().current;
      if (t == null) return null;
      final high = t.next.high;
      return StatLine(
          icon: high ? Icons.north_rounded : Icons.south_rounded,
          text: '${high ? 'H' : 'L'} ${displayClock.time(t.next.at)}');
    },
    panes: const {'builtin.tides'},
    widgets: const {'builtin.tides.now': _any},
  ),
];

// ---- Sun and moon (the Map app's) -------------------------------------

final List<TopBarStat> skyStats = [
  // Time to sunset by day, to sunrise by night.
  TopBarStat(
    id: 'sun.next',
    label: 'Sunset / sunrise countdown',
    icon: Icons.wb_twilight_rounded,
    build: (c) {
      final dash = c.dash;
      final s = dash.sky.sky;
      if (s == null) return null;
      final next = s.sunUp ? s.nextSunset : s.nextSunrise;
      if (next == null) return null;
      final mins = next.difference(dash.clockCheck.now().toUtc()).inMinutes;
      return StatLine(
          icon: s.sunUp ? Icons.wb_twilight_rounded : Icons.wb_sunny_outlined,
          text: durationText(mins) ?? '—');
    },
    widgets: const {'builtin.map.sun': _any},
  ),
  TopBarStat(
    id: 'moon.phase',
    label: 'Moon phase',
    icon: Icons.nightlight_round,
    build: (c) {
      final s = c.dash.sky.sky;
      if (s == null) return null;
      return StatLine(
          glyph: MoonGlyph(
              phase: s.moon.phase, illumination: s.moon.illumination, size: 26),
          text: '${(s.moon.illumination * 100).round()}%');
    },
    widgets: const {'builtin.map.sun': _any},
  ),
];

/// A text figure: 24 px, the tag dim, the whole figure faint while stale or
/// unknown.
class _TextFigure extends StatelessWidget {
  const _TextFigure(this.stat);
  final TopBarStat stat;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type.numberM;
    final r = stat.read!(context);
    final faint = r.stale || r.value == null;
    final ink = faint ? p.textFaint : p.text;
    return Text.rich(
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
    );
  }
}

/// One figure as the bar and the picker show it, announced by its label.
/// With nothing to show now (a compact figure's null), a faint "—" (the
/// picker's preview; the bar leaves such a figure out).
class TopBarFigure extends StatelessWidget {
  const TopBarFigure(this.stat, {super.key});
  final TopBarStat stat;

  @override
  Widget build(BuildContext context) {
    final f = stat.figure(context);
    final String label;
    if (stat.read case final read?) {
      final r = read(context);
      label = '${stat.label} ${r.value ?? 'unknown'} ${r.unit}';
    } else {
      label = stat.label;
    }
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: KeyedSubtree(
        key: stat.read == null ? Key('status.stat.${stat.id}') : null,
        child: f ??
            Text('—',
                style: context.type.numberM
                    .copyWith(color: context.palette.textFaint)),
      ),
    );
  }
}
