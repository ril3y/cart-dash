import 'package:cart_log/cart_log.dart' show TripCapabilities;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../log/session_log.dart' show TripEntry;
import '../shell/pane.dart';
import '../trip/trip_tracker.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
import 'trip_views.dart';

/// "512 Wh", "1.24 kWh"; null for unknown.
String? energyText(double? wh) {
  if (wh == null) return null;
  if (wh.abs() < 999.5) return '${wh.round()} Wh';
  return '${(wh / 1000).toStringAsFixed(2)} kWh';
}

/// Trips › Now: "This drive" and "Since charge" side by side at the top
/// (plain rows, no boxes): miles, energy out, regen back (green), net,
/// Wh/mi, average speed and when each started. Under them the trip being
/// recorded (speed or volts with amps, growing as it goes) and what the
/// controller cannot give a trip. Wide (the focus layout) the table sits
/// left and the chart beside it. The range itself is on the stage (once);
/// this view shows what it is based on. "Reset this drive" asks first, so
/// a brush does not reset it (hold buttons stay reserved for charger
/// commands).
class TripNowView extends StatelessWidget {
  const TripNowView({super.key, this.onOpen});

  /// Opens a trip's detail (the last trip, between drives).
  final void Function(TripEntry entry)? onOpen;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    return ListenableBuilder(
      listenable: dash.trip,
      builder: (context, _) {
        final m = dash.trip.meter;
        final p = context.palette;
        final a = m.drive, b = m.sinceCharge;
        String? mph(double? v) => v == null ? null : '${v.round()} mph';
        final rows = <_Metric>[
          _Metric('miles', 'Distance', (x) => '${fixed(x.miles, 1)} mi'),
          _Metric('used', 'Energy used', (x) => energyText(x.whOut)),
          _Metric('regen', 'Regen recovered', (x) => energyText(x.whIn),
              color: p.charge),
          _Metric('net', 'Net', (x) => energyText(x.whNet)),
          _Metric('whmi', 'Wh/mi', (x) => fixed(x.whPerMile)),
          // Only when pack data was missing for part of a trip: its energy
          // totals miss those miles, and Wh/mi is over the rest.
          if ([a, b].any((x) => (x.energyCoverage ?? 1) < .99))
            _Metric('metered', 'Energy measured', (x) {
              if (x.energyCoverage == null) return null;
              // Distances, not a share: miles from before the update have
              // unknown coverage and are named apart.
              final known = x.miles - x.unknownMiles;
              final older = x.unknownMiles >= .05
                  ? ' (+${fixed(x.unknownMiles, 1)} older)'
                  : '';
              return '${fixed(x.meteredMiles, 1)} of ${fixed(known, 1)} mi'
                  '$older';
            }),
          _Metric('avg', 'Avg speed', (x) => mph(x.avgMph)),
          _Metric('started', 'Started',
              (x) => shortDateText(x.startedAt, dash.now())),
        ];
        final bus = context.bus;
        final gaps = TripCapabilities.gaps((k) => bus[k] != null);
        final table = [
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
          TripGapNotes(gaps: gaps, only: const {'current', 'distance'}),
        ];
        return LayoutBuilder(builder: (context, box) {
          // Wide (the focus layout): the table left, the chart beside it.
          final wide = box.maxWidth >= kWidePane;
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const HudAvoid(child: TripStatusLine()),
                const SizedBox(height: 4),
                if (wide)
                  Expanded(
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Whichever column the HUD is over starts below it.
                          SizedBox(
                            width: 500,
                            child: HudAvoid(
                              mode: HudAvoidMode.below,
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: table),
                            ),
                          ),
                          const SizedBox(width: 28),
                          Expanded(
                              child: HudAvoid(
                                  mode: HudAvoidMode.below,
                                  child: LiveTripChart(onOpen: onOpen))),
                        ]),
                  )
                else ...[
                  ...table,
                  const SizedBox(height: 6),
                  Expanded(child: LiveTripChart(onOpen: onOpen)),
                ],
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(child: _RangeBasis(meter: m)),
                  const SizedBox(width: 12),
                  const _ResetRow(),
                ]),
                const SizedBox(height: 8),
              ]);
        });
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
    final value = t.numberM.copyWith(fontSize: 20, color: color ?? p.text);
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
      height: header ? 26 : 34,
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
    return Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: 56,
        child: OutlinedButton.icon(
          key: const Key('trip.reset'),
          style: OutlinedButton.styleFrom(
              foregroundColor: p.text,
              side: BorderSide(color: p.line, width: 2),
              padding: const EdgeInsets.symmetric(horizontal: 18)),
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
            if ((ok ?? false) && context.mounted) {
              context.dashRead.trip.resetDrive();
            }
          },
        ),
      ),
    ]);
  }
}

/// The range and what it rests on, in words: "Range 35 mi" (with Trips
/// full width: the stage, whose arch shows it, is away), then the usable
/// energy and the Wh/mi it is divided by, and where that Wh/mi comes
/// from.
class _RangeBasis extends StatelessWidget {
  const _RangeBasis({required this.meter});
  final TripMeter meter;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final p = context.palette;
    final t = context.type;
    final soc = context.bus.displaySoc;
    final range =
        !dash.focusLayout || soc.stale ? null : meter.rangeMiles(soc.value);
    final usable = energyText(meter.config.usableWh);
    final w = meter.rangeWhPerMile.round();
    final from = meter.recentWhPerMile == null
        ? 'a default until a mile is driven'
        : 'recent metered driving';
    return Text.rich(
        TextSpan(children: [
          if (range != null) ...[
            TextSpan(
                text: 'Range ',
                style: t.small
                    .copyWith(color: p.textDim, fontWeight: FontWeight.w700)),
            TextSpan(
                text: '${fixed(range)} mi',
                style: t.body.copyWith(fontWeight: FontWeight.w700)),
            TextSpan(text: '   ', style: t.caption),
          ],
          TextSpan(
              text: '$usable usable at $w Wh/mi ($from)',
              style: t.caption.copyWith(color: p.textDim)),
        ]),
        key: const Key('trip.basis'),
        maxLines: 2);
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
