import 'dart:math' as math;

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../format.dart';
import '../shell/pane.dart';
import '../time/wall_clock.dart';
import '../weather/weather_alerts.dart';
import '../weather/weather_art.dart';
import '../weather/weather_charts.dart';
import '../weather/weather_model.dart';
import '../weather/weather_service.dart';

/// The Weather app's registry id.
const String kWeatherAppId = 'builtin.weather';

/// Weather, graphics first, located by the cart's GPS
/// (docs/specs/2026-10-26-weather-app.md). Top to bottom: official alerts
/// when any are in force (tap for the full text), **now** (animated art,
/// the big temperature, feels-like, wind and gusts, humidity, rain in the
/// next hour), the next 24 hours (temperature curve over chance-of-rain
/// bars) and seven days. The header line says where, from which service
/// and how old it is; offline it keeps the cached forecast, marked stale.
class WeatherPane extends StatefulWidget {
  const WeatherPane({super.key});

  @override
  State<WeatherPane> createState() => _WeatherPaneState();
}

class _WeatherPaneState extends State<WeatherPane> {
  /// The alert opened for its full text.
  String? _alert;
  bool _settings = false;

  @override
  Widget build(BuildContext context) {
    final w = context.dash.weather;
    return ListenableBuilder(
      listenable: w,
      builder: (context, _) {
        // The banner, the takeover or a widget asked for this alert.
        final asked = w.takeRequestedAlert();
        if (asked != null) _alert = asked;
        if (_settings) {
          return WeatherSettingsView(
              weather: w, onBack: () => setState(() => _settings = false));
        }
        final open = _alert;
        if (open != null) {
          final a = [...w.active, ...w.allAlerts]
              .where((x) => x.id == open)
              .firstOrNull;
          if (a != null) {
            return AlertDetailView(
                alert: a,
                active: a.activeAt(w.now),
                onBack: () => setState(() => _alert = null));
          }
        }
        return _main(context, w);
      },
    );
  }

  /// The alerts in force here, then what is uncertain about them.
  List<Widget> _alertRows(WeatherService w) {
    final elsewhere = w.activeElsewhere;
    return [
      for (final a in w.active)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: AlertCard(
              alert: a,
              onTap: () {
                w.acknowledge(a.id);
                setState(() => _alert = a.id);
              }),
        ),
      if (w.alertsIncomplete && !w.alertsElsewhere)
        const _Note(
            key: Key('weather.alertsIncomplete'),
            icon: Icons.warning_amber_rounded,
            text: 'Part of the alert check failed: some alerts may be '
                'missing. Retrying.'),
      if (elsewhere.isNotEmpty)
        _Note(
            key: const Key('weather.alertsElsewhere'),
            icon: Icons.near_me_disabled_outlined,
            text:
                '${elsewhere.length == 1 ? 'An alert was' : '${elsewhere.length} alerts were'} '
                'in force where the cart was earlier '
                '(${elsewhere.map((a) => a.event).join(', ')}). '
                'Checking alerts here.'),
    ];
  }

  Widget _main(BuildContext context, WeatherService w) {
    final header = PaneHeader(
      title: 'Weather',
      back: true,
      trailing: Semantics(
        button: true,
        label: 'Weather settings',
        child: GestureDetector(
          key: const Key('weather.settings'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _settings = true),
          child: SizedBox(
            width: 64,
            height: 64,
            child: Icon(Icons.tune_rounded,
                size: 30, color: context.palette.textDim),
          ),
        ),
      ),
    );
    final report = w.report;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      if (report == null)
        // Alerts are fetched on their own: shown with or without a
        // forecast. Under the HUD, full width; several cards scroll, the
        // empty state fills what is left.
        Expanded(
          child: HudAvoid(
            mode: HudAvoidMode.below,
            child: CustomScrollView(
              key: const Key('weather.noReport'),
              slivers: [
                SliverList.list(children: _alertRows(w)),
                SliverFillRemaining(
                    hasScrollBody: false, child: WeatherEmptyState(weather: w)),
              ],
            ),
          ),
        )
      else
        Expanded(
          // A list from the top of the body: under the HUD, full width
          // (not a strip beside it all the way down).
          child: HudAvoid(
              mode: HudAvoidMode.below,
              child: ListView(
                key: const Key('weather.list'),
                padding: const EdgeInsets.only(bottom: 12),
                children: [
                  _StatusLine(weather: w, report: report),
                  const SizedBox(height: 10),
                  ..._alertRows(w),
                  if (!w.alertsSupported)
                    const _Note(
                        key: Key('weather.noAlerts'),
                        icon: Icons.info_outline_rounded,
                        text: 'Official alerts are not available here '
                            '(outside the National Weather Service area).'),
                  _NowBlock(
                      current: w.current!,
                      units: w.units,
                      stale: w.stale,
                      now: w.now),
                  const SizedBox(height: 18),
                  const SectionLabel('Next 24 hours'),
                  SizedBox(
                    key: const Key('weather.hourly'),
                    height: 150,
                    child: HourlyChart(
                        points: report.hoursFrom(w.now), units: w.units),
                  ),
                  const SizedBox(height: 22),
                  const SectionLabel('7 days'),
                  _DailyList(
                      days: report.daysFrom(displayClock.wall(w.now)),
                      units: w.units),
                  const SizedBox(height: 14),
                  Text('Source: ${report.source.label}',
                      key: const Key('weather.source'),
                      style: context.type.caption),
                ],
              )),
        ),
    ]);
  }
}

/// "Key West, FL · updated 4 min ago", plus offline/stale and how fresh
/// the alerts are.
class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.weather, required this.report});
  final WeatherService weather;
  final WeatherReport report;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final w = weather;
    final where = report.place ?? (w.fixLive ? 'Here' : 'Last known position');
    final age = w.now.difference(report.fetchedAt);
    final parts = [
      where,
      // Fetched "in the future": the clock went back, its age is unknown.
      if (age.isNegative && w.stale)
        'update time unknown'
      else
        'updated ${agoText(report.fetchedAt, w.now)}',
      if (w.offline) 'offline' else if (w.updateFailed) 'update failed',
    ];
    final alertsLine = w.alertsSupported && w.alertsStale
        ? (w.alertsCheckedAt == null
            ? 'Alerts not checked yet'
            : w.alertsCheckAgeUnknown
                ? 'Alerts last checked at an unknown time'
                : 'Alerts checked ${agoText(w.alertsCheckedAt!, w.now)}')
        : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(parts.join(' · '),
          key: const Key('weather.status'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.small.copyWith(
              color:
                  w.stale || w.offline || w.updateFailed ? p.warn : p.textDim,
              fontWeight: w.stale ? FontWeight.w700 : null)),
      if (alertsLine != null)
        Text(alertsLine,
            key: const Key('weather.alertsStale'),
            style: t.caption.copyWith(color: p.warn)),
    ]);
  }
}

/// Now: the art, the big temperature and condition, then four facts.
class _NowBlock extends StatelessWidget {
  const _NowBlock(
      {required this.current,
      required this.units,
      required this.stale,
      required this.now});
  final CurrentWeather current;
  final WeatherUnits units;
  final bool stale;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final n = current.now;
    // A last report is history: faint, and no live sky art.
    final faint = stale || !current.live;
    final ink = faint ? p.textFaint : p.text;
    final gust = n.gustKmh;
    final wind = [
      if (n.windDir != null) n.windDir!,
      units.windText(n.windKmh),
    ].join(' ');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        if (current.live)
          WeatherArt(
              key: const Key('weather.art'),
              condition: n.condition,
              isDay: n.isDay,
              size: 132,
              animate: true)
        else
          SizedBox(
              key: const Key('weather.art.none'),
              width: 132,
              height: 132,
              child: Icon(Icons.history_rounded, size: 64, color: p.textFaint)),
        const SizedBox(width: 14),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(units.deg(n.tempC),
                key: const Key('weather.temp'),
                style: t.numberXL.copyWith(
                    fontSize: 84, fontWeight: FontWeight.w800, color: ink)),
            const SizedBox(height: 4),
            Text(n.text,
                key: const Key('weather.condition'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style:
                    t.body.copyWith(fontWeight: FontWeight.w700, color: ink)),
            Text('Feels like ${units.deg(n.feelsLikeC)}',
                key: const Key('weather.feels'), style: t.small),
            Text(currentKindText(current, (at) => shortDateText(at, now)),
                key: const Key('weather.kind'),
                style: t.caption.copyWith(color: current.live ? null : p.warn)),
          ]),
        ),
      ]),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(
            child: Fact(
                label: 'Wind',
                value: wind,
                stale: stale,
                valueKey: const Key('weather.wind'))),
        Expanded(
            child: Fact(
                label: 'Gusts',
                value: gust == null ? '—' : units.windText(gust),
                stale: stale,
                valueKey: const Key('weather.gust'))),
        Expanded(
            child: Fact(
                label: 'Humidity',
                value:
                    n.humidityPct == null ? null : '${n.humidityPct!.round()}%',
                stale: stale,
                valueKey: const Key('weather.humidity'))),
        Expanded(
            child: Fact(
                label: 'Rain, 1 h',
                value: n.rainNextHourPct == null
                    ? null
                    : '${n.rainNextHourPct!.round()}%',
                stale: stale,
                valueKey: const Key('weather.rain'))),
      ]),
    ]);
  }
}

/// Seven rows: day, art, chance of rain, low, the range bar, high.
class _DailyList extends StatelessWidget {
  const _DailyList({required this.days, required this.units});
  final List<DailyPoint> days;
  final WeatherUnits units;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final temps = [
      for (final d in days) ...[d.lowC, d.highC]
    ].whereType<double>();
    if (days.isEmpty || temps.isEmpty) {
      return Text('No daily forecast', style: t.small);
    }
    final lo = temps.reduce(math.min), hi = temps.reduce(math.max);
    final fig = t.numberM.copyWith(fontSize: 20);
    return Column(children: [
      for (final (i, d) in days.take(7).indexed)
        Container(
          key: Key('weather.day.$i'),
          height: 52,
          decoration: BoxDecoration(
            border: i == math.min(days.length, 7) - 1
                ? null
                : Border(bottom: BorderSide(color: p.line)),
          ),
          child: Row(children: [
            SizedBox(
              width: 90,
              child: Text(dayName(d.date, i, tonight: d.highC == null),
                  maxLines: 1,
                  softWrap: false,
                  style: t.body.copyWith(fontWeight: FontWeight.w700)),
            ),
            WeatherArt(condition: d.condition, isDay: true, size: 38),
            SizedBox(
              width: 54,
              child: Text((d.popPct ?? 0) >= 20 ? '${d.popPct!.round()}%' : '',
                  textAlign: TextAlign.center,
                  style: t.caption
                      .copyWith(color: p.accent, fontWeight: FontWeight.w700)),
            ),
            SizedBox(
                width: 46,
                child: Text(units.deg(d.lowC),
                    textAlign: TextAlign.right,
                    style: fig.copyWith(color: p.textDim))),
            const SizedBox(width: 10),
            Expanded(
              child: TempRangeBar(
                  low: d.lowC, high: d.highC, weekLow: lo, weekHigh: hi),
            ),
            const SizedBox(width: 10),
            SizedBox(
                width: 46,
                child: Text(units.deg(d.highC),
                    textAlign: TextAlign.right, style: fig)),
          ]),
        ),
    ]);
  }
}

/// "Today" ("Tonight" once the day's high is past), then "Tue", "Wed"...
String dayName(DateTime date, int index, {bool tonight = false}) {
  if (index == 0) return tonight ? 'Tonight' : 'Today';
  const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return names[date.weekday - 1];
}

/// Empty and first-run states: waiting for GPS, loading, offline with no
/// cache, an error with no cache, no service.
class WeatherEmptyState extends StatelessWidget {
  const WeatherEmptyState({super.key, required this.weather});
  final WeatherService weather;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final (icon, title, line) = switch (weather.state) {
      WeatherState.noFix => (
          Icons.gps_not_fixed_rounded,
          'Waiting for GPS',
          'Weather follows the cart. It loads once the head unit has a '
              'position.'
        ),
      WeatherState.offline => (
          Icons.cloud_off_rounded,
          'Offline',
          'No weather saved yet. It loads as soon as the unit is online '
              '(Wi-Fi or the phone hotspot).'
        ),
      WeatherState.error => (
          Icons.error_outline_rounded,
          'Could not load the weather',
          'Trying again shortly.'
        ),
      WeatherState.unavailable => (
          Icons.cloud_off_rounded,
          'Weather is not available',
          'This build has no weather service.'
        ),
      _ => (
          Icons.cloud_download_outlined,
          'Loading the weather',
          'Getting the forecast for where the cart is.'
        ),
    };
    return Center(
      key: Key('weather.empty.${weather.state.name}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 56, color: p.textFaint),
          const SizedBox(height: 14),
          Text(title, style: t.title, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(line, style: t.small, textAlign: TextAlign.center),
        ]),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Icon(icon, size: 22, color: context.palette.textDim),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: context.type.caption)),
        ]),
      );
}

/// The colour for an alert level: red for warnings, amber for watches and
/// advisories, grey for statements.
Color alertColor(CartPalette p, AlertLevel l) => switch (l) {
      AlertLevel.warning => p.fault,
      AlertLevel.advisory => p.warn,
      _ => p.textDim,
    };

/// The icon for an alert's event.
IconData alertIcon(WeatherAlert a) {
  final e = a.event.toLowerCase();
  return switch (e) {
    _ when e.contains('tornado') => Icons.tornado_rounded,
    _ when e.contains('hurricane') || e.contains('tropical') =>
      Icons.cyclone_rounded,
    _ when e.contains('thunderstorm') => Icons.thunderstorm_rounded,
    _ when e.contains('flood') || e.contains('surge') => Icons.flood_rounded,
    _ when e.contains('rip current') || e.contains('beach') =>
      Icons.waves_rounded,
    _ when e.contains('wind') || e.contains('gale') => Icons.air_rounded,
    _ when e.contains('heat') => Icons.thermostat_rounded,
    _ when e.contains('fog') => Icons.foggy,
    _ when e.contains('marine') || e.contains('craft') => Icons.sailing_rounded,
    _ => Icons.warning_amber_rounded,
  };
}

/// "Tue 5:00 PM" (12-hour, with AM/PM: an alert time must not be
/// ambiguous) or "Tue 17:00", in the owner's zone.
String alertTimeText(DateTime t) {
  final w = displayClock.wall(t);
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final m = w.minute.toString().padLeft(2, '0');
  final time = displayClock.use24h
      ? '${w.hour.toString().padLeft(2, '0')}:$m'
      : '${w.hour % 12 == 0 ? 12 : w.hour % 12}:$m ${w.hour < 12 ? 'AM' : 'PM'}';
  return '${days[w.weekday - 1]} $time';
}

/// "Until Tue 5:00 AM", or "In effect" when no end was given.
String untilText(WeatherAlert a) {
  final u = a.until;
  return u == null ? 'In effect' : 'Until ${alertTimeText(u)}';
}

/// One alert in the list: a level-coloured edge, the event, until when,
/// and the area.
class AlertCard extends StatelessWidget {
  const AlertCard({super.key, required this.alert, this.onTap});
  final WeatherAlert alert;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final c = alertColor(p, alert.level);
    return Semantics(
      button: true,
      label: alert.event,
      child: GestureDetector(
        key: Key('weather.alert.${alert.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: c.withValues(alpha: p.isNight ? .16 : .10),
            borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
            border: Border(left: BorderSide(color: c, width: 6)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(children: [
            Icon(alertIcon(alert), size: 34, color: c),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(alert.event,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.body.copyWith(
                            fontWeight: FontWeight.w800,
                            color:
                                alert.level == AlertLevel.minor ? p.text : c)),
                    Text(
                        [
                          untilText(alert),
                          if (alert.marine) 'nearby waters',
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.small.copyWith(color: p.text)),
                  ]),
            ),
            Icon(Icons.chevron_right_rounded, size: 30, color: p.textDim),
          ]),
        ),
      ),
    );
  }
}

/// An alert's full text: event, headline, area, effective and until,
/// description, what to do, and the source.
class AlertDetailView extends StatelessWidget {
  const AlertDetailView(
      {super.key,
      required this.alert,
      required this.onBack,
      this.active = true});
  final WeatherAlert alert;
  final VoidCallback onBack;

  /// False when it has expired or was cancelled since it was opened.
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final a = alert;
    final c = alertColor(p, a.level);
    final from = a.onset ?? a.effective;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Weather alert', back: true, onBack: onBack),
      Expanded(
        // Under the HUD, full width: the event and its chip never sit
        // behind it.
        child: HudAvoid(
            mode: HudAvoidMode.below,
            child: ListView(key: const Key('weather.alertDetail'), children: [
              Text(a.event,
                  key: const Key('weather.alert.event'),
                  style:
                      t.title.copyWith(color: c, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              Row(children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                      color: c, borderRadius: BorderRadius.circular(14)),
                  child: Text(
                      active
                          ? switch (a.level) {
                              AlertLevel.warning => 'WARNING',
                              AlertLevel.advisory => 'WATCH / ADVISORY',
                              _ => 'STATEMENT',
                            }
                          : 'NO LONGER IN EFFECT',
                      style: t.caption.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.2)),
                ),
                if (a.marine) ...[
                  const SizedBox(width: 10),
                  Text('For the nearby waters', style: t.small),
                ],
              ]),
              const SizedBox(height: 12),
              if (a.headline.isNotEmpty)
                Text(a.headline,
                    key: const Key('weather.alert.headline'),
                    style: t.body.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              if (a.area.isNotEmpty) ...[
                const SectionLabel('Area'),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(a.area,
                      key: const Key('weather.alert.area'),
                      style: t.small.copyWith(color: p.text)),
                ),
              ],
              if (from != null)
                FactRow(
                    key: const Key('weather.alert.from'),
                    label: 'From',
                    value: alertTimeText(from)),
              FactRow(
                  key: const Key('weather.alert.until'),
                  label: 'Until',
                  value:
                      a.until == null ? 'Not given' : alertTimeText(a.until!)),
              const SizedBox(height: 14),
              if (a.description.isNotEmpty) ...[
                const SectionLabel('What'),
                Text(_unwrap(a.description),
                    key: const Key('weather.alert.description'), style: t.body),
                const SizedBox(height: 14),
              ],
              if (a.instruction.isNotEmpty) ...[
                const SectionLabel('What to do'),
                Text(_unwrap(a.instruction),
                    key: const Key('weather.alert.instruction'),
                    style: t.body.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 14),
              ],
              Text('Source: National Weather Service · ${a.sender}',
                  key: const Key('weather.alert.source'), style: t.caption),
              const SizedBox(height: 16),
            ])),
      ),
    ]);
  }

  /// NWS wraps text at ~70 columns; keep its paragraphs, drop the wraps.
  static String _unwrap(String s) => s
      .split(RegExp(r'\n\s*\n'))
      .map((para) => para.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim())
      .join('\n\n');
}

/// Weather › Settings: units, and what is sent where.
class WeatherSettingsView extends StatelessWidget {
  const WeatherSettingsView(
      {super.key, required this.weather, required this.onBack});
  final WeatherService weather;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final u = weather.units;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Weather settings', back: true, onBack: onBack),
      Expanded(
        // Under the HUD, full width.
        child: HudAvoid(
            mode: HudAvoidMode.below,
            child: ListView(children: [
              const SectionLabel('Temperature'),
              SegmentedButton<TempUnit>(
                key: const Key('weather.units.temp'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: TempUnit.f, label: Text('°F')),
                  ButtonSegment(value: TempUnit.c, label: Text('°C')),
                ],
                selected: {u.temp},
                onSelectionChanged: (s) =>
                    weather.units = weather.units.copyWith(temp: s.first),
              ),
              const SizedBox(height: 18),
              const SectionLabel('Wind'),
              SegmentedButton<WindUnit>(
                key: const Key('weather.units.wind'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: WindUnit.mph, label: Text('mph')),
                  ButtonSegment(value: WindUnit.kmh, label: Text('km/h')),
                ],
                selected: {u.wind},
                onSelectionChanged: (s) =>
                    weather.units = weather.units.copyWith(wind: s.first),
              ),
              const SizedBox(height: 24),
              const SectionLabel('Privacy'),
              Text(
                  "The cart's position is rounded to about 1 km before it is "
                  'sent to the National Weather Service (US) or Open-Meteo '
                  '(elsewhere). The last forecast and position stay on this '
                  'unit.',
                  style: t.small),
              const SizedBox(height: 14),
              Text(
                  'Weather and alerts refresh on any connection, the phone '
                  'hotspot included: alerts every 5 minutes, the forecast '
                  'every 30.',
                  style: t.small),
            ])),
      ),
    ]);
  }
}
