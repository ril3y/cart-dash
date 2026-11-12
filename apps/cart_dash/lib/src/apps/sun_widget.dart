import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:sky/sky.dart';

import '../dash_controller.dart';
import '../format.dart';
import '../sky/sky_context.dart';
import '../time/wall_clock.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';

/// A sun time to the nearest minute, as almanacs give it ("6:50").
String sunTime(DateTime t) =>
    displayClock.time(t.add(const Duration(seconds: 30)));

/// "in 1 h 12 m" until [t] from [now]; "now" under a minute.
String untilText(DateTime t, DateTime now) {
  final m = t.difference(now).inSeconds / 60;
  return m < 1 ? 'now' : 'in ${durationText(m.floor())}';
}

/// Home's sun and moon (spec: location-and-ambient, slices 1 and 1b).
/// While the sun is up: the next sunset and its countdown, with today's sun
/// path and the sun riding it. After sunset: the next sunrise and the moon
/// at its real phase and tilt (the lit side facing the sun as it does from
/// here), its next rise or set, and a "Supermoon" tag on a supermoon. It
/// reads only the sun context (`DashController.sky`), so it rebuilds once
/// a minute, not with the bus.
///
/// - 1x1: the sunset (or sunrise) time and countdown, a mini arc (by night
///   the moon);
/// - 2x1: the same beside the full arc (by night the moon, its name and
///   how much is lit);
/// - 2x2: the arc with sunrise and sunset under its ends, the headline,
///   dawn, golden hour and dusk, and the moon: by night a small arc of its
///   path tonight with the moon riding it, with its rise and set.
///
/// Without a position (no fix, none saved) it says so; it never guesses a
/// place.
class SunWidget extends StatelessWidget {
  const SunWidget({super.key, required this.span});
  final GridSpan span;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final ctx = dash.sky;
    return ListenableBuilder(
      listenable: ctx,
      builder: (context, _) {
        final s = ctx.sky, path = ctx.path;
        if (s == null || path == null) {
          return Glance(
            label: 'Sun',
            figure: '—',
            figureKey: const Key('widget.sun.time'),
            lines: [
              glanceLine(context, 'Waiting for GPS',
                  key: const Key('widget.sun.missing')),
            ],
          );
        }
        final v = _SunView(s, path, dash.now(), ctx.moon);
        return switch (span) {
          GridSpan(cols: 1) => _Small(v),
          GridSpan(rows: 1) => _Wide(v),
          _ => _Large(v),
        };
      },
    );
  }
}

/// What the widget shows, worked out once per build.
class _SunView {
  _SunView(this.sky, this.path, this.now, this.moonNow)
      : up = sky.sunUp,
        frac = path.fraction(now);

  final Sky sky;
  final SunPath path;
  final DateTime now;
  final MoonNow? moonNow;

  /// The sun is above the horizon: count down to sunset.
  final bool up;
  final double frac;

  String get label => up ? 'Sunset' : 'Sunrise';

  /// The next sunset (sun up) or sunrise (sun down); null in a polar day
  /// or night.
  DateTime? get next => up ? sky.nextSunset : sky.nextSunrise;

  String get time => next == null ? '—' : sunTime(next!);

  String get until => next == null
      ? (up ? 'Up all day' : 'No sunrise today')
      : untilText(next!, now);

  /// "Sunset 6:41 · in 1 h 12 m".
  String get headline =>
      next == null ? until : '$label $time · ${untilText(next!, now)}';

  /// The sun dot's place on the arc (null outside the window drawn).
  double? get dot => frac >= 0 && frac <= 1 ? frac : null;

  /// The day the arc draws (tomorrow's once today's is over).
  SunDay get day => path.day;

  double? at(DateTime? t) => t == null ? null : path.fraction(t);

  String get moonName => sky.moon.name.label;
  String get moonLit => '${(sky.moon.illumination * 100).round()} % lit';

  /// A supermoon is full tonight.
  bool get supermoon => moonNow?.supermoon ?? false;

  /// The moon's next event first: "Moonset 8:14" while it is up,
  /// "Moonrise 6:52" while down; null without moon data.
  String? get moonEvent {
    final m = moonNow;
    if (m == null) return null;
    final t = m.up ? m.nextSet : m.nextRise;
    if (t == null) return m.up ? 'Moon up all day' : 'Moon down all day';
    return '${m.up ? 'Moonset' : 'Moonrise'} ${sunTime(t)}';
  }

  /// Both, in order: "Moonrise 6:52 · set 8:14".
  String? get moonEvents {
    final m = moonNow;
    final first = moonEvent;
    if (m == null || first == null) return null;
    final t = m.up ? m.nextRise : m.nextSet;
    final firstAt = m.up ? m.nextSet : m.nextRise;
    if (t == null || firstAt == null || t.isBefore(firstAt)) return first;
    return '$first · ${m.up ? 'rise' : 'set'} ${sunTime(t)}';
  }

  /// The tilt to draw: the real one while the moon is up, none otherwise.
  double? get limb => (moonNow?.up ?? false) ? moonNow!.brightLimbDeg : null;

  /// Tonight's moon path, with the moon riding it (2x2 by night).
  Widget? moonArc() {
    final m = moonNow;
    if (m == null || up) return null;
    final f = m.path.fraction(now);
    double? at(DateTime? t) {
      if (t == null) return null;
      final x = m.path.fraction(t);
      return x >= 0 && x <= 1 ? x : null;
    }

    return MoonArc(
      key: const Key('widget.sun.moonArc'),
      samples: m.path.samples,
      now: f >= 0 && f <= 1 ? f : null,
      rise: at(m.nextRise),
      set: at(m.nextSet),
      dot: 6,
      horizon: .74,
      moon: MoonMark(
          phase: sky.moon.phase,
          illumination: sky.moon.illumination,
          limbDeg: m.brightLimbDeg),
    );
  }

  Widget arc({double dotSize = 7, double horizon = .72}) => SunArc(
        key: const Key('widget.sun.arc'),
        samples: path.samples,
        now: dot,
        progress: frac.clamp(0.0, 1.0),
        rise: at(day.sunrise),
        set: at(day.sunset),
        horizon: horizon,
        dot: dotSize,
      );

  Widget moon(double size) => MoonGlyph(
        key: const Key('widget.sun.moon'),
        phase: sky.moon.phase,
        illumination: sky.moon.illumination,
        size: size,
        limbDeg: limb,
        semanticLabel: '$moonName, $moonLit',
      );
}

/// "Supermoon", as a small pill.
Widget _superTag(BuildContext context) {
  final p = context.palette;
  return Container(
    key: const Key('widget.sun.supermoon'),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: p.moon.withValues(alpha: p.isNight ? .18 : .5),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text('Supermoon',
        maxLines: 1,
        style: context.type.caption
            .copyWith(fontWeight: FontWeight.w700, color: p.text)),
  );
}

Text _label(BuildContext context, String s) => Text(s,
    key: const Key('widget.sun.label'),
    style: context.type.caption.copyWith(fontWeight: FontWeight.w600));

Text _figure(BuildContext context, String s) => Text(s,
    key: const Key('widget.sun.time'),
    maxLines: 1,
    style: context.type.numberL.copyWith(color: context.palette.text));

class _Small extends StatelessWidget {
  const _Small(this.v);
  final _SunView v;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _label(context, v.label),
      const SizedBox(height: 4),
      _figure(context, v.time),
      const SizedBox(height: 2),
      glanceLine(context, v.until, key: const Key('widget.sun.in')),
      const SizedBox(height: 6),
      Expanded(
        child: v.up
            ? v.arc(dotSize: 5, horizon: .78)
            : Row(children: [
                v.moon(30),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        glanceLine(
                            context, v.supermoon ? 'Supermoon' : v.moonLit,
                            key: const Key('widget.sun.moonText')),
                        if (v.moonEvent != null)
                          glanceLine(context, v.moonEvent!,
                              key: const Key('widget.sun.moonEvent'),
                              color: context.palette.textDim),
                      ]),
                ),
              ]),
      ),
    ]);
  }
}

class _Wide extends StatelessWidget {
  const _Wide(this.v);
  final _SunView v;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final golden = v.day.goldenHourStart;
    final extra = v.up
        ? (golden != null && v.now.isBefore(golden)
            ? 'Golden hour ${sunTime(golden)}'
            : 'Golden hour now')
        : v.moonName;
    return Row(children: [
      Expanded(
        flex: 5,
        child: Glance.column([
          _label(context, v.label),
          const SizedBox(height: 4),
          _figure(context, v.time),
          const SizedBox(height: 2),
          glanceLine(context, v.until, key: const Key('widget.sun.in')),
          glanceLine(context, extra,
              key: const Key('widget.sun.extra'),
              color: v.up ? null : p.textDim),
        ]),
      ),
      const SizedBox(width: 12),
      Expanded(
        flex: 6,
        child: v.up
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: v.arc(),
              )
            : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                v.moon(68),
                const SizedBox(width: 14),
                Flexible(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (v.supermoon) ...[
                          _superTag(context),
                          const SizedBox(height: 4),
                        ],
                        Text(v.moonLit,
                            key: const Key('widget.sun.moonText'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.type.small),
                        if (v.moonEvent != null)
                          Text(v.moonEvent!,
                              key: const Key('widget.sun.moonEvent'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.type.small
                                  .copyWith(color: p.textDim)),
                      ]),
                ),
              ]),
      ),
    ]);
  }
}

class _Large extends StatelessWidget {
  const _Large(this.v);
  final _SunView v;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final d = v.day;
    final arc = v.moonArc();
    String at(DateTime? x) => x == null ? '—' : sunTime(x);
    Widget fact(String label, DateTime? x, Key key) => Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: t.caption),
            Text(at(x),
                key: key, maxLines: 1, style: t.numberM.copyWith(fontSize: 22)),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(v.headline,
          key: const Key('widget.sun.headline'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.numberM),
      const SizedBox(height: 8),
      // The arc, with sunrise and sunset under their ticks.
      Expanded(
        child: LayoutBuilder(builder: (context, box) {
          const dot = 9.0, horizon = .8, w = 64.0;
          final arcH = box.maxHeight - 22;
          final y = arcH * horizon + 6;
          double x(double f) =>
              (dot + 3 + (box.maxWidth - 2 * (dot + 3)) * f - w / 2)
                  .clamp(0, box.maxWidth - w);
          Widget tick(DateTime? e, Key key, TextAlign align) {
            final f = v.at(e);
            if (f == null) return const SizedBox.shrink();
            return Positioned(
                left: x(f),
                top: y,
                width: w,
                child:
                    Text(at(e), key: key, textAlign: align, style: t.caption));
          }

          return Stack(children: [
            Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: arcH,
                child: v.arc(dotSize: dot, horizon: horizon)),
            tick(d.sunrise, const Key('widget.sun.rise'), TextAlign.center),
            tick(d.sunset, const Key('widget.sun.set'), TextAlign.center),
          ]);
        }),
      ),
      const SizedBox(height: 10),
      Row(children: [
        fact('Dawn', d.civilDawn, const Key('widget.sun.dawn')),
        fact('Golden hour', d.goldenHourStart, const Key('widget.sun.golden')),
        fact('Dusk', d.civilDusk, const Key('widget.sun.dusk')),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        if (arc != null)
          SizedBox(width: 132, height: 52, child: arc)
        else
          v.moon(30),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text('${v.moonName} · ${v.moonLit}',
                    key: const Key('widget.sun.moonText'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.small),
              ),
              if (v.supermoon) ...[
                const SizedBox(width: 8),
                _superTag(context),
              ],
            ]),
            if (v.moonEvents != null)
              Text(v.moonEvents!,
                  key: const Key('widget.sun.moonEvent'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.caption),
          ]),
        ),
      ]),
    ]);
  }
}
