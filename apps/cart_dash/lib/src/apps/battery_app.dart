import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../shell/pane.dart';
import '../time/wall_clock.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';

/// Battery (parked only): health grade from charger_health (via
/// cart_core), a sparkline of charge time per charge (equalize charges
/// marked), watering and equalize lines with a compact "Log watering" row,
/// and the top findings. Plain text, no boxes; the SOC is on the stage.
/// Loads the battery health view for the current backend and watering log,
/// again when either changes. Shared by the pane and the Home widget.
class BatteryHealthLoader extends StatefulWidget {
  const BatteryHealthLoader({super.key, required this.builder});
  final Widget Function(BuildContext context,
      AsyncSnapshot<BatteryHealthView> snap, VoidCallback retry) builder;

  @override
  State<BatteryHealthLoader> createState() => _BatteryHealthLoaderState();
}

class _BatteryHealthLoaderState extends State<BatteryHealthLoader> {
  Future<BatteryHealthView>? _future;
  DashBackend? _for;
  int _wateringCount = -1;

  void _refresh(DashController dash) {
    final w = dash.settings.watering;
    if (_for != dash.backend || _wateringCount != w.length) {
      _for = dash.backend;
      _wateringCount = w.length;
      _future = dash.backend.batteryHealth(watering: w);
    }
  }

  @override
  Widget build(BuildContext context) {
    _refresh(context.dash);
    return FutureBuilder<BatteryHealthView>(
        future: _future,
        builder: (context, snap) => widget.builder(context, snap, () {
              setState(() => _for = null);
            }));
  }
}

class BatteryPane extends StatelessWidget {
  const BatteryPane({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Battery', back: true),
      const HudAvoid(child: SocBasisLine()),
      Expanded(
        child: BatteryHealthLoader(
          builder: (context, snap, retry) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              final unsupported = snap.error is UnsupportedError;
              return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                      unsupported
                          ? 'Battery health analysis unavailable'
                          : 'Battery health check failed',
                      textAlign: TextAlign.center,
                      style: context.type.body),
                  if (unsupported)
                    Text('Recorded charges are listed in Charging › History.',
                        style: context.type.small, textAlign: TextAlign.center)
                  else
                    TextButton(onPressed: retry, child: const Text('Retry')),
                ]),
              );
            }
            final v = snap.requireData;
            return _BatteryBody(view: v);
          },
        ),
      ),
    ]);
  }
}

class _BatteryBody extends StatelessWidget {
  const _BatteryBody({required this.view});
  final BatteryHealthView view;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final v = view;
    final gradeColor = switch (v.grade) {
      'A' => p.charge,
      'B' => p.accent,
      'C' => p.warn,
      'D' => p.fault,
      _ => p.textFaint,
    };
    final recent = v.cycles.length > 30
        ? v.cycles.sublist(v.cycles.length - 30)
        : v.cycles;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 6),
      // The grade and its words keep beside the HUD.
      HudAvoid(
        child: Row(children: [
          Container(
            key: const Key('battery.grade'),
            width: 96,
            height: 96,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: gradeColor, width: 4),
            ),
            child: Text(v.grade ?? '—',
                style: t.numberXL.copyWith(color: gradeColor, fontSize: 52)),
          ),
          const SizedBox(width: 22),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v.gradeLabel,
                  style: t.body
                      .copyWith(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text('${v.totalCharges} charges logged', style: t.small),
              Text(
                  v.source.contains('sim')
                      ? 'Demo history (simulated charger)'
                      : v.source,
                  style: t.caption.copyWith(color: p.textFaint)),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 18),
      const _PackFacts(),
      const SizedBox(height: 20),
      SectionLabel('Charge time, last ${recent.length} charges',
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 9,
                height: 9,
                decoration:
                    BoxDecoration(color: p.charge, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text('equalize', style: t.caption),
          ])),
      Sparkline(
        key: const Key('battery.sparkline'),
        values: [for (final c in recent) c.minutes / 60],
        marked: {
          for (var i = 0; i < recent.length; i++)
            if (recent[i].postCharge) i
        },
        height: 84,
      ),
      if (recent.isNotEmpty)
        Text(
            'Latest ${(recent.last.minutes / 60).toStringAsFixed(1)} h'
            ' · ${recent.last.ampHours.toStringAsFixed(0)} Ah',
            style: t.caption),
      Divider(height: 28, color: p.line),
      _Line(
          icon: Icons.water_drop_rounded,
          text: v.wateringLine,
          color: v.wateringOverdue ? p.warn : null,
          key: const Key('battery.watering')),
      _LogWateringRow(view: v),
      _Line(
          icon: Icons.waves_rounded,
          text: v.equalizeLine,
          key: const Key('battery.equalize')),
      Divider(height: 28, color: p.line),
      if (v.findings.isEmpty)
        Text('No findings', style: t.small)
      else
        for (final f in v.findings.take(2))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Icon(_severityIcon(f.severity),
                  size: 22, color: _severityColor(p, f.severity)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(f.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.small
                        .copyWith(color: p.text, fontWeight: FontWeight.w600)),
              ),
            ]),
          ),
    ]);
  }

  static IconData _severityIcon(String s) => switch (s) {
        'critical' => Icons.error_rounded,
        'warning' => Icons.warning_amber_rounded,
        'advice' => Icons.tips_and_updates_rounded,
        _ => Icons.info_outline_rounded,
      };

  static Color _severityColor(CartPalette p, String s) => switch (s) {
        'critical' => p.fault,
        'warning' => p.warn,
        'advice' => p.accent,
        _ => p.textDim,
      };
}

/// The pack's live voltage and current (the only place volts appear).
class _PackFacts extends StatelessWidget {
  const _PackFacts();

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    return Row(children: [
      Expanded(
        child: SmoothNumber(
          value: bus.number(Keys.batteryVoltage),
          snap: bus.stale(Keys.batteryVoltage),
          snapDelta: kSnapVolts,
          builder: (context, v) => Fact(
              label: 'Pack',
              value: v == null ? null : '${fixed(v, 1)} V',
              valueKey: const Key('battery.packV'),
              stale: bus.stale(Keys.batteryVoltage)),
        ),
      ),
      Expanded(
        child: SmoothNumber(
          value: bus.drawAmps,
          snap: bus.stale(Keys.batteryCurrent),
          builder: (context, a) => Fact(
              label: 'Current',
              value: a == null ? null : '${fixed(a)} A',
              stale: bus.stale(Keys.batteryCurrent)),
        ),
      ),
    ]);
  }
}

class _Line extends StatelessWidget {
  const _Line({super.key, required this.icon, required this.text, this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.palette.text;
    return Row(children: [
      Icon(icon, size: 22, color: color ?? context.palette.textDim),
      const SizedBox(width: 10),
      Expanded(
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.small.copyWith(color: c)),
      ),
    ]);
  }
}

/// Compact "Log watering" row: date picker, then a confirmation.
class _LogWateringRow extends StatefulWidget {
  const _LogWateringRow({required this.view});
  final BatteryHealthView view;

  @override
  State<_LogWateringRow> createState() => _LogWateringRowState();
}

class _LogWateringRowState extends State<_LogWateringRow> {
  DateTime? _date;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final today = displayClock.wall(dash.now());
    final d = _date ?? DateTime(today.year, today.month, today.day);
    final label =
        _sameDay(d, today) ? 'Today' : '${d.month}/${d.day}/${d.year}';
    final t = context.type;
    return Row(children: [
      const SizedBox(width: 32),
      Text('Watered', style: t.caption),
      const SizedBox(width: 12),
      TextButton.icon(
        key: const Key('battery.waterDate'),
        onPressed: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: d,
            firstDate: today.subtract(const Duration(days: 365)),
            lastDate: today,
          );
          if (picked != null) setState(() => _date = picked);
        },
        icon: Icon(Icons.calendar_today_rounded,
            size: 18, color: context.palette.text),
        label: Text(label,
            style: t.caption.copyWith(
                color: context.palette.text, fontWeight: FontWeight.w700)),
      ),
      const Spacer(),
      FilledButton(
        key: const Key('battery.logWater'),
        onPressed: () async {
          final backend = dash.backend;
          final view = widget.view;
          final recordWatering = dash.settings.wateringForCurrentPack();
          final ok = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Log watering?'),
              content: Text('Watered on $label.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: const Text('Cancel')),
                FilledButton(
                    key: const Key('battery.logWater.confirm'),
                    onPressed: () => Navigator.pop(c, true),
                    child: const Text('Log it')),
              ],
            ),
          );
          if ((ok ?? false) && mounted) {
            final mode = dash.backend.config.charger;
            final live = mode == SourceMode.live || mode == SourceMode.bridge;
            final verifiedToday = live &&
                identical(backend, dash.backend) &&
                _sameDay(d, displayClock.wall(dash.now())) &&
                _sameDay(d, displayClock.wall(view.at));
            recordWatering(WateringLog(d,
                chargeCount:
                    verifiedToday ? view.observedLifetimeCharges : null));
            setState(() => _date = null);
          }
        },
        child: const Text('Log watering'),
      ),
    ]);
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

/// Home widget: health grade and charges logged; wide (2x1) or tall (1x2)
/// adds the pack's volts and amps and the watering line. Not the SOC (it is
/// on the arch).
class BatteryWidget extends StatelessWidget {
  const BatteryWidget({super.key, required this.span});
  final GridSpan span;

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    return BatteryHealthLoader(builder: (context, snap, retry) {
      final v = snap.connectionState == ConnectionState.done ? snap.data : null;
      final volts = fixed(bus.number(Keys.batteryVoltage), 1);
      final amps = fixed(bus.drawAmps, 1);
      return Glance(
        label: 'Battery',
        figure: v?.grade ?? '—',
        figureKey: const Key('widget.battery.grade'),
        lines: [
          glanceLine(
              context,
              v?.gradeLabel ??
                  (snap.connectionState != ConnectionState.done
                      ? 'Checking health'
                      : snap.error is UnsupportedError
                          ? 'Analysis unavailable'
                          : 'Health check failed'),
              key: const Key('widget.battery.label')),
          if (v != null)
            glanceLine(context, '${v.totalCharges} charges',
                key: const Key('widget.battery.charges')),
        ],
        stacked: span.cols == 1,
        side: span.detailed
            ? Glance.column([
                glanceLine(context, '${volts ?? '—'} V · ${amps ?? '—'} A',
                    key: const Key('widget.battery.pack'),
                    color: bus.stale(Keys.batteryVoltage) ||
                            bus.stale(Keys.batteryCurrent)
                        ? context.palette.textFaint
                        : null),
                if (v != null)
                  glanceLine(context, v.wateringLine,
                      key: const Key('widget.battery.water'),
                      color: v.wateringOverdue ? context.palette.warn : null),
              ])
            : null,
      );
    });
  }
}

/// Where the dash's state of charge comes from (`battery.*`): "88 % ·
/// Estimate · 18.0 Ah out since the last full charge". Nothing without a
/// battery source.
class SocBasisLine extends StatelessWidget {
  const SocBasisLine({super.key});

  /// The line for a source, an anchor and the Ah out since full.
  static String text(
      {required double soc,
      required String? source,
      String? anchor,
      double? ahOut}) {
    final who = switch (source) {
      'bms' => "The battery's BMS",
      'shunt' => 'Battery monitor',
      _ => 'Estimate',
    };
    final basis = source != 'estimate'
        ? null
        : switch (anchor) {
            'full' => '${fixed(ahOut ?? 0, 1)} Ah out since the last full '
                'charge',
            'rest_voltage' => 'checked against the resting voltage',
            'controller' => "started from the controller's reading; exact "
                'after the next full charge',
            'charger' => "started from the charger's reading; exact after "
                'the next full charge',
            _ => null,
          };
    return [
      '${soc.round()} %',
      who,
      if (basis != null) basis,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final soc = bus.number(Keys.batterySocPct);
    if (soc == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Text(
        text(
            soc: soc,
            source: bus.text(Keys.batterySocSource),
            anchor: bus.text(Keys.batterySocAnchor),
            ahOut: bus.number(Keys.batteryAhSinceFull)),
        key: const Key('battery.socBasis'),
        // Faint while nothing feeds the estimate (cart off, no charger).
        style: context.type.small.copyWith(
            color: bus.stale(Keys.batterySocPct) || !bus.socBacked
                ? context.palette.textFaint
                : context.palette.textDim),
      ),
    );
  }
}
