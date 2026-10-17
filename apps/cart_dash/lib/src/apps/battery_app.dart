import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../dash_controller.dart';

/// Battery: health grade from charger_health (via cart_core), watering and
/// equalize lines with a compact "Log watering" row, and a sparkline of
/// charge time per charge (equalize charges marked).
class BatteryScreen extends StatefulWidget {
  const BatteryScreen({super.key});

  @override
  State<BatteryScreen> createState() => _BatteryScreenState();
}

class _BatteryScreenState extends State<BatteryScreen> {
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
    final dash = context.dash;
    _refresh(dash);
    return FutureBuilder<BatteryHealthView>(
      future: _future,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
            child: CartPanel(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.history_toggle_off_rounded,
                    size: 48, color: context.palette.textDim),
                const SizedBox(height: 12),
                Text('Battery health needs the charge history',
                    style: context.type.title),
                const SizedBox(height: 6),
                Text(
                    'History sync is wired in M2; in M0 only the simulated '
                    'charger has history.',
                    textAlign: TextAlign.center,
                    style: context.type.small),
              ]),
            ),
          );
        }
        final v = snap.data;
        if (v == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return _BatteryBody(view: v);
      },
    );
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
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        width: 280,
        child: CartPanel(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Battery health', style: t.label),
            const SizedBox(height: 18),
            Container(
              key: const Key('battery.grade'),
              width: 132,
              height: 132,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: gradeColor.withValues(alpha: .14),
                border: Border.all(color: gradeColor, width: 4),
              ),
              child: Text(v.grade ?? '—',
                  style: t.numberXL.copyWith(color: gradeColor, fontSize: 80)),
            ),
            const SizedBox(height: 16),
            Text(v.gradeLabel, style: t.title),
            const SizedBox(height: 6),
            Text('${v.totalCharges} charges logged', style: t.small),
            const Spacer(),
            for (final n in v.needs.take(2))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('• $n', style: t.caption),
              ),
            Text(
                v.source.contains('sim')
                    ? 'Demo history (simulated charger)'
                    : v.source,
                style: t.caption.copyWith(color: p.textFaint)),
          ]),
        ),
      ),
      const SizedBox(width: 16),
      Expanded(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          CartPanel(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text('Charge time, last ${recent.length} charges',
                    style: t.label),
                const Spacer(),
                Container(
                    width: 10,
                    height: 10,
                    decoration:
                        BoxDecoration(color: p.charge, shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Text('equalize', style: t.caption),
              ]),
              const SizedBox(height: 8),
              Sparkline(
                key: const Key('battery.sparkline'),
                values: [for (final c in recent) c.minutes / 60],
                marked: {
                  for (var i = 0; i < recent.length; i++)
                    if (recent[i].postCharge) i
                },
                height: 104,
              ),
              if (recent.isNotEmpty)
                Text(
                    'Latest ${(recent.last.minutes / 60).toStringAsFixed(1)} h'
                    ' · ${recent.last.ampHours.toStringAsFixed(0)} Ah',
                    style: t.caption),
            ]),
          ),
          const SizedBox(height: 14),
          CartPanel(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _Line(
                  icon: Icons.water_drop_rounded,
                  text: v.wateringLine,
                  color: v.wateringOverdue ? p.warn : null,
                  key: const Key('battery.watering')),
              const SizedBox(height: 4),
              _LogWateringRow(chargeCount: v.totalCharges),
              Divider(height: 18, color: p.line),
              _Line(
                  icon: Icons.waves_rounded,
                  text: v.equalizeLine,
                  key: const Key('battery.equalize')),
            ]),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: CartPanel(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: v.findings.isEmpty
                  ? Text('No findings', style: t.small)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final f in v.findings.take(2))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Icon(_severityIcon(f.severity),
                                        size: 20,
                                        color: _severityColor(p, f.severity)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(f.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: t.small.copyWith(
                                            color: p.text,
                                            fontWeight: FontWeight.w600)),
                                  ),
                                ]),
                          ),
                      ],
                    ),
            ),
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

class _Line extends StatelessWidget {
  const _Line({super.key, required this.icon, required this.text, this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.palette.text;
    return Row(children: [
      Icon(icon, size: 22, color: color ?? context.palette.accent),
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
  const _LogWateringRow({required this.chargeCount});
  final int chargeCount;

  @override
  State<_LogWateringRow> createState() => _LogWateringRowState();
}

class _LogWateringRowState extends State<_LogWateringRow> {
  DateTime? _date;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final today = dash.now();
    final d = _date ?? DateTime(today.year, today.month, today.day);
    final label =
        _sameDay(d, today) ? 'Today' : '${d.month}/${d.day}/${d.year}';
    final t = context.type;
    return Row(children: [
      const SizedBox(width: 32),
      Text('Log watering', style: t.caption),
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
        icon: const Icon(Icons.calendar_today_rounded, size: 18),
        label: Text(label,
            style: t.caption.copyWith(color: context.palette.accent)),
      ),
      const Spacer(),
      FilledButton.tonal(
        key: const Key('battery.logWater'),
        onPressed: () async {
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
          if (ok == true) {
            dash.settings
                .logWatering(WateringLog(d, chargeCount: widget.chargeCount));
            setState(() => _date = null);
          }
        },
        child: Text('Log', style: t.caption),
      ),
    ]);
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}
