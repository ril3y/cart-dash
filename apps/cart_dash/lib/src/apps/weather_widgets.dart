import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../format.dart';
import '../time/wall_clock.dart';
import '../weather/weather_alerts.dart';
import '../weather/weather_art.dart';
import '../weather/weather_charts.dart';
import '../weather/weather_model.dart';
import '../weather/weather_service.dart';
import '../widgets/widget_spec.dart';
import 'weather_app.dart';

/// The Weather widget on Home, by span (still art: no ticker on Home):
///
/// - 1x1: the temperature and art, the condition, rain in the next hour.
/// - 2x1: that, plus the next 12 hours as a mini curve over rain bars.
/// - 2x2: that, plus the next three days.
///
/// While an alert is at watch/advisory level or above, a coloured strip
/// with the event takes the top of the widget (red for a warning), so Home
/// shows it at a glance; tapping the widget opens Weather as usual.
class WeatherWidget extends StatelessWidget {
  const WeatherWidget({super.key, required this.span});
  final GridSpan span;

  @override
  Widget build(BuildContext context) {
    final w = context.dash.weather;
    return ListenableBuilder(
      listenable: w,
      builder: (context, _) {
        final report = w.report;
        final alert =
            w.active.where((a) => a.level >= AlertLevel.advisory).firstOrNull;
        final body =
            report == null ? _Missing(weather: w) : _body(context, w, report);
        if (alert == null) return body;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AlertStrip(alert: alert, compact: span.cols == 1),
              const SizedBox(height: 8),
              Expanded(child: body),
            ]);
      },
    );
  }

  Widget _body(BuildContext context, WeatherService w, WeatherReport r) {
    final now = _NowGlance(
        report: r,
        current: w.current!,
        units: w.units,
        stale: w.stale,
        failed: w.updateFailed,
        now: w.now);
    if (span.cols == 1) return now;
    final hours = r.hoursFrom(w.now);
    final top = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(width: 196, child: now),
      const SizedBox(width: 12),
      Expanded(
        child: HourlyChart(
            key: const Key('weather.widget.curve'),
            points: hours,
            units: w.units,
            hours: 12,
            detailed: false),
      ),
    ]);
    if (span.rows == 1) return top;
    final days = r.daysFrom(displayClock.wall(w.now)).take(3).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(flex: 5, child: top),
      Divider(height: 18, color: context.palette.line),
      Expanded(
        flex: 4,
        child: Column(children: [
          for (final (i, d) in days.indexed)
            Expanded(child: _DayRow(day: d, index: i, units: w.units)),
        ]),
      ),
    ]);
  }
}

/// Temperature and art, the condition, rain in the next hour.
class _NowGlance extends StatelessWidget {
  const _NowGlance(
      {required this.report,
      required this.current,
      required this.units,
      required this.stale,
      required this.failed,
      required this.now});
  final WeatherReport report;
  final CurrentWeather current;
  final bool failed;
  final WeatherUnits units;
  final bool stale;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final n = current.now;
    final rain = n.rainNextHourPct;
    final faint = stale || !current.live;
    return LayoutBuilder(builder: (context, box) {
      // Short cells (an alert strip above): drop the condition line.
      final roomy = box.maxHeight >= 120;
      final figure = box.maxHeight >= 100 ? 52.0 : 40.0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(children: [
            Flexible(
              child: Text(units.deg(n.tempC),
                  key: const Key('weather.widget.temp'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                  style: t.numberXL.copyWith(
                      fontSize: figure,
                      fontWeight: FontWeight.w800,
                      color: faint ? p.textFaint : p.text)),
            ),
            const SizedBox(width: 8),
            if (current.live)
              WeatherArt(
                  condition: n.condition, isDay: n.isDay, size: figure + 8)
            else
              Icon(Icons.history_rounded,
                  key: const Key('weather.widget.art.none'),
                  size: figure,
                  color: p.textFaint),
          ]),
          if (roomy)
            Text(
                current.live
                    ? n.text
                    : currentKindText(current, (at) => shortDateText(at, now)),
                key: const Key('weather.widget.condition'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.small
                    .copyWith(color: p.text, fontWeight: FontWeight.w600)),
          Text(
              failed
                  ? 'Update failed'
                  : stale || rain == null || !current.live
                      ? 'Updated ${agoText(report.fetchedAt, now)}'
                      : 'Rain ${rain.round()}% next hr',
              key: const Key('weather.widget.rain'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.small.copyWith(
                  color: failed
                      ? p.warn
                      : rain != null && rain >= 30 && current.live
                          ? p.accent
                          : null)),
        ],
      );
    });
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow({required this.day, required this.index, required this.units});
  final DailyPoint day;
  final int index;
  final WeatherUnits units;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final pop = day.popPct ?? 0;
    return Row(children: [
      SizedBox(
          width: 88,
          child: Text(dayName(day.date, index, tonight: day.highC == null),
              maxLines: 1,
              softWrap: false,
              style: t.small
                  .copyWith(color: p.text, fontWeight: FontWeight.w700))),
      WeatherArt(condition: day.condition, isDay: true, size: 30),
      const SizedBox(width: 8),
      Expanded(
        child: Text(pop >= 20 ? '${pop.round()}%' : '',
            style: t.caption
                .copyWith(color: p.accent, fontWeight: FontWeight.w700)),
      ),
      Text('${units.deg(day.lowC)}  ${units.deg(day.highC)}',
          style: t.small.copyWith(color: p.text, fontWeight: FontWeight.w700)),
    ]);
  }
}

/// The alert state's strip: icon and event on the level's colour.
class _AlertStrip extends StatelessWidget {
  const _AlertStrip({required this.alert, required this.compact});
  final WeatherAlert alert;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final c = alertColor(p, alert.level);
    return Container(
      key: const Key('weather.widget.alert'),
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration:
          BoxDecoration(color: c, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(alertIcon(alert), size: 22, color: Colors.white),
        const SizedBox(width: 8),
        Expanded(
          child: Text(alert.event,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.caption.copyWith(
                  color: Colors.white,
                  fontSize: compact ? 15 : 16,
                  fontWeight: FontWeight.w800)),
        ),
      ]),
    );
  }
}

/// No report yet: why, in a line.
class _Missing extends StatelessWidget {
  const _Missing({required this.weather});
  final WeatherService weather;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final line = switch (weather.state) {
      WeatherState.noFix => 'Waiting for GPS',
      WeatherState.offline => 'Offline',
      WeatherState.error => 'Could not load',
      WeatherState.unavailable => 'Not available',
      _ => 'Loading…',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('Weather', style: t.caption.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('—', key: const Key('weather.widget.temp'), style: t.numberL),
        Text(line,
            key: const Key('weather.widget.state'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.small),
      ],
    );
  }
}
