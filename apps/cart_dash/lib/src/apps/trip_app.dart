import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../format.dart';
import '../shell/pane.dart';
import '../trip/trip_tracker.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';

/// "512 Wh", "1.24 kWh"; null for unknown.
String? energyText(double? wh) {
  if (wh == null) return null;
  if (wh.abs() < 999.5) return '${wh.round()} Wh';
  return '${(wh / 1000).toStringAsFixed(2)} kWh';
}

/// Trip: "This drive" and "Since charge" side by side (plain rows, no
/// boxes): miles, energy out, regen back (green), net, Wh/mi, Ah/mi, regen
/// share, average speed, moving time and when each started. The range
/// itself is on the stage (once); this pane shows what it is based on.
/// "Reset this drive" asks first, so a brush does not reset it (hold
/// buttons stay reserved for charger commands).
class TripPane extends StatelessWidget {
  const TripPane({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return ListenableBuilder(
      listenable: dash.trip,
      builder: (context, _) {
        final m = dash.trip.meter;
        final p = context.palette;
        final a = m.drive, b = m.sinceCharge;
        String? pct(double? v) => v == null ? null : '${v.round()} %';
        String? mph(double? v) => v == null ? null : '${v.round()} mph';
        final rows = <_Metric>[
          _Metric('miles', 'Distance', (x) => '${fixed(x.miles, 1)} mi'),
          _Metric('used', 'Energy used', (x) => energyText(x.whOut)),
          _Metric('regen', 'Regen recovered', (x) => energyText(x.whIn),
              color: p.charge),
          _Metric('net', 'Net', (x) => energyText(x.whNet)),
          _Metric('whmi', 'Wh/mi', (x) => fixed(x.whPerMile)),
          _Metric('ahmi', 'Ah/mi', (x) => fixed(x.ahPerMile, 2)),
          _Metric('regenPct', 'Regen share', (x) => pct(x.regenPct),
              color: p.charge),
          _Metric('avg', 'Avg speed', (x) => mph(x.avgMph)),
          _Metric('moving', 'Moving time',
              (x) => durationText(x.movingTime.inSeconds / 60)),
          _Metric('started', 'Started',
              (x) => shortDateText(x.startedAt, dash.now())),
        ];
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const PaneHeader(title: 'Trip', back: true),
              const _TripRow(
                  id: null, label: '', a: 'THIS DRIVE', b: 'SINCE CHARGE'),
              for (final (i, r) in rows.indexed)
                _TripRow(
                  id: r.id,
                  label: r.label,
                  a: r.value(a),
                  b: r.value(b),
                  color: r.color,
                  last: i == rows.length - 1,
                ),
              const Spacer(),
              _RangeBasis(meter: m),
              const SizedBox(height: 12),
              const _ResetRow(),
              const SizedBox(height: 8),
            ]);
      },
    );
  }
}

class _Metric {
  const _Metric(this.id, this.label, this.value, {this.color});
  final String id;
  final String label;
  final String? Function(Trip trip) value;
  final Color? color;
}

/// One metric for both trips; [id] null = the column header.
class _TripRow extends StatelessWidget {
  const _TripRow({
    required this.id,
    required this.label,
    required this.a,
    required this.b,
    this.color,
    this.last = false,
  });
  final String? id;
  final String label;
  final String? a, b;
  final Color? color;
  final bool last;

  bool get header => id == null;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final head = t.caption.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.6,
        color: p.textDim);
    final value = t.numberM.copyWith(fontSize: 22, color: color ?? p.text);
    Widget cell(String? v, String trip) => Expanded(
          flex: 3,
          child: Text(v ?? '—',
              key: header ? null : Key('trip.$id.$trip'),
              textAlign: TextAlign.right,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: header
                  ? head
                  : (v == null ? value.copyWith(color: p.textFaint) : value)),
        );
    return Container(
      height: header ? 30 : 41,
      decoration: BoxDecoration(
          border: header || last
              ? null
              : Border(bottom: BorderSide(color: p.line))),
      child: Row(children: [
        Expanded(flex: 4, child: Text(label, style: t.small)),
        cell(a, 'drive'),
        cell(b, 'charge'),
      ]),
    );
  }
}

/// "Reset this drive", then a confirmation.
class _ResetRow extends StatelessWidget {
  const _ResetRow();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Row(children: [
      const Spacer(),
      SizedBox(
        height: 64,
        child: OutlinedButton.icon(
          key: const Key('trip.reset'),
          style: OutlinedButton.styleFrom(
              foregroundColor: p.text,
              side: BorderSide(color: p.line, width: 2),
              padding: const EdgeInsets.symmetric(horizontal: 24)),
          icon: const Icon(Icons.restart_alt_rounded, size: 26),
          label: Text('Reset this drive',
              style: context.type.body.copyWith(fontWeight: FontWeight.w700)),
          onPressed: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: const Text('Reset this drive?'),
                content: const Text('Distance and energy for this drive start '
                    'over from zero. Since charge is kept.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      key: const Key('trip.reset.confirm'),
                      onPressed: () => Navigator.pop(c, true),
                      child: const Text('Reset')),
                ],
              ),
            );
            if (ok == true && context.mounted) {
              context.dashRead.trip.resetDrive();
            }
          },
        ),
      ),
    ]);
  }
}

/// What the stage's range is based on (not the range itself).
class _RangeBasis extends StatelessWidget {
  const _RangeBasis({required this.meter});
  final TripMeter meter;

  @override
  Widget build(BuildContext context) {
    final usable = energyText(meter.config.usableWh);
    final w = meter.rangeWhPerMile.round();
    final basis = meter.recentWhPerMile == null
        ? '$w Wh/mi (default until a mile is driven)'
        : '$w Wh/mi (last ${meter.config.rangeWindowMiles.round()} mi)';
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(Icons.info_outline_rounded,
          size: 20, color: context.palette.textDim),
      const SizedBox(width: 8),
      Expanded(
        child: Text('Range on the stage: SOC × $usable usable ÷ $basis',
            key: const Key('trip.basis'),
            maxLines: 2,
            style: context.type.caption),
      ),
    ]);
  }
}

/// Home widget: this drive's miles and Wh/mi; wide (2x1) or tall (1x2)
/// adds the regen share and a draw-vs-regen bar.
class TripWidget extends StatelessWidget {
  const TripWidget({super.key, required this.span});
  final GridSpan span;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return ListenableBuilder(
      listenable: dash.trip,
      builder: (context, _) {
        final p = context.palette;
        final d = dash.trip.meter.drive;
        final w = d.whPerMile;
        final regen = d.regenPct;
        return Glance(
          label: 'This drive',
          figure: '${fixed(d.miles, 1)} mi',
          figureKey: const Key('widget.trip.miles'),
          lines: [
            glanceLine(context, w == null ? '— Wh/mi' : '${w.round()} Wh/mi',
                key: const Key('widget.trip.whmi')),
          ],
          stacked: span.cols == 1,
          side: span.detailed
              ? Glance.column([
                  glanceLine(context,
                      regen == null ? 'Regen —' : 'Regen ${regen.round()} %',
                      key: const Key('widget.trip.regen'),
                      color: regen == null ? null : p.charge),
                  const SizedBox(height: 10),
                  _RegenBar(
                      share:
                          regen == null ? null : (regen / 100).clamp(0.0, 1.0)),
                ])
              : null,
        );
      },
    );
  }
}

/// Draw vs regen for this drive: the green end is the share won back. A
/// null [share] (regen unknown) is a faint empty track, not a 0 % bar.
class _RegenBar extends StatelessWidget {
  const _RegenBar({required this.share});
  final double? share;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        key: const Key('widget.trip.bar'),
        height: 8,
        child: share == null
            ? ColoredBox(key: const Key('widget.trip.bar.empty'), color: p.line)
            : Stack(fit: StackFit.expand, children: [
                ColoredBox(color: p.text),
                FractionallySizedBox(
                  alignment: Alignment.centerRight,
                  widthFactor: share,
                  child: ColoredBox(color: p.charge),
                ),
              ]),
      ),
    );
  }
}
