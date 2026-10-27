import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../bus_model.dart';
import '../charge_stage.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../log/session_log.dart';
import '../shell/pane.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
import 'charge_views.dart';
import 'charger_connection.dart';
import 'charger_notice.dart';

const _phases = ['Bulk', 'Absorb', 'Finish'];

int? phaseIndex(String? stage) => switch (stage) {
      'bulk' => 0,
      'absorb' => 1,
      'finish' => 2,
      'equalize' || 'balance' => 3,
      _ => null,
    };

/// What the charger is doing, as one line ("Equalize stage", "Not plugged
/// in"). The SOC and time to full are on the stage, not here.
String chargeStateLine({
  required bool released,
  required String? stage,
  required bool charging,
  required bool plugged,
  required bool complete,
}) =>
    switch (()) {
      _ when released => 'Released to phone',
      _ when stage == 'bulk' && charging => 'Bulk stage',
      _ when stage == 'absorb' && charging => 'Absorb stage',
      _ when stage == 'finish' && charging => 'Finish stage',
      _ when stage == 'equalize' && charging => 'Equalizing',
      _ when stage == 'balance' && charging => 'Balancing cells',
      _ when charging => 'Charging',
      _ when complete => 'Charge complete',
      _ when plugged => 'Plugged in',
      _ => 'AC unplugged',
    };

/// Charging, graphics first. **Now:** what the charger is doing, the lit
/// stage bar, four big figures (amps, volts, Ah in, time to full; their
/// colours are the chart's legend) and the hero chart: this charge's volts
/// and amps as it is recorded, stage bands behind, a pulse at the leading
/// edge. Hold-to-confirm Start / Stop (ConfirmedIntent through the scoped
/// command port: logged in sim, sent and checked with the live charger)
/// in one row under the chart; wide (the focus layout) the figures stack
/// beside the chart instead. **History:**
/// every recorded charge, then its curve and summary. SOC is on the stage
/// (full screen, the first figure).
class ChargingPane extends StatefulWidget {
  const ChargingPane({super.key, this.connection = false});

  /// Open on Charging › Connection (the status bar's charger-link icon).
  final bool connection;

  @override
  State<ChargingPane> createState() => _ChargingPaneState();
}

class _ChargingPaneState extends State<ChargingPane> {
  String? _note;
  bool _noteIsError = false;

  /// Showing Charging › Connection.
  late bool _connection = widget.connection;

  /// Now or History.
  bool _history = false;

  /// A charge opened from History.
  ChargeEntry? _detail;

  /// The hold in progress; cart_core times it from here to the release.
  ChargerHold? _hold;

  void _begin(ChargerCommandPort? port, ChargerCommand c) =>
      _hold = port?.beginHold(c);

  Future<void> _confirm(ChargerCommandPort? port, ChargerCommand c) async {
    final hold = _hold;
    _hold = null;
    if (port == null || hold == null || hold.command != c) return;
    setState(() {
      _note = '${_label(c)}: sending…';
      _noteIsError = false;
    });
    try {
      final note = await port.release(hold);
      if (!mounted) return;
      setState(() {
        _note = '${_label(c)}: $note';
        _noteIsError = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _note = e is IntentRejected
            ? '${_label(c)} refused: ${e.reason}'
            : '${_label(c)}: $e';
        _noteIsError = true;
      });
    }
  }

  static String _label(ChargerCommand c) => switch (c) {
        ChargerCommand.start => 'Start',
        ChargerCommand.stop => 'Stop',
      };

  @override
  Widget build(BuildContext context) {
    if (_connection) {
      return ChargerConnectionView(
          onBack: () => setState(() => _connection = false));
    }
    final detail = _detail;
    if (detail != null) {
      return ChargeDetailView(
          entry: detail, onBack: () => setState(() => _detail = null));
    }
    final header = PaneHeader(
      title: 'Charging',
      back: true,
      trailing: _ViewToggle(
        history: _history,
        onChanged: (h) => setState(() => _history = h),
      ),
    );
    if (_history) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        const SizedBox(height: 8),
        Expanded(
            // The list scrolls under the HUD: it keeps beside it.
            child: HudAvoid(
                child: ChargeHistoryList(
                    onOpen: (e) => setState(() => _detail = e)))),
      ]);
    }
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final dash = context.dash;
    final port = ChargerCommandScope.of(context);
    final stage = bus.text(Keys.chargerStage);
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final ac = bus.flag(Keys.chargerAcPresent) ?? false;
    final released = bus.flag(Keys.chargerReleased) ?? false;
    final soc = bus.displaySoc.value;
    final idx = phaseIndex(stage);
    final complete = !charging && ac && (soc ?? 0) >= 99.5;
    final line = chargeStateLine(
        released: released,
        stage: stage,
        charging: charging,
        plugged: ac,
        complete: complete);
    final commands = port != null;

    String? reason(ChargerCommand c) {
      if (port == null) return 'not available here';
      final r = port.blockedReason(c);
      if (r != null) return r;
      if (c == ChargerCommand.start && charging) return 'already charging';
      if (c == ChargerCommand.stop && !charging) return 'not charging';
      if (c != ChargerCommand.stop && !ac) return 'not plugged in';
      return null;
    }

    Widget holdButton(
            ChargerCommand c, String key, IconData icon, ChipTone tone) =>
        Expanded(
          child: HoldToConfirmButton(
            key: Key(key),
            label: _label(c),
            icon: icon,
            tone: tone,
            hold: IntentIssuer.minHold,
            disabledReason: reason(c),
            onHoldStart: () => _begin(port, c),
            onHoldCancel: () => _hold = null,
            onDisabledTap: reason(c) == ChargerCommandGate.noticeReason
                ? () => showChargerNotice(context, dash.settings)
                    .then((_) => mounted ? setState(() {}) : null)
                : null,
            onConfirmed: (_) => _confirm(port, c),
          ),
        );

    final temp = bus.number(Keys.chargerBatteryTempC);
    final acV = bus.number(Keys.chargerAcVolts);
    final extras = [
      if (acV != null) 'AC line ${fixed(acV)} V',
      if (temp != null) 'Battery ${fixed(temp)} °C',
    ].join('   ·   ');

    final figures = [
      // Full screen there is no stage or top bar to carry the SOC.
      if (FullScreen.of(context))
        _HeroFigure(
            key: const Key('charging.soc'),
            label: 'Battery',
            value: soc,
            decimals: 0,
            unit: '%',
            color: p.charge,
            stale: soc == null),
      _HeroFigure(
          key: const Key('charging.amps'),
          label: 'Current',
          value: bus.number(Keys.chargerAmps),
          decimals: 1,
          unit: 'A',
          color: p.charge,
          stale: bus.stale(Keys.chargerAmps)),
      _HeroFigure(
          key: const Key('charging.volts'),
          label: 'Voltage',
          value: bus.number(Keys.chargerVolts),
          decimals: 1,
          unit: 'V',
          color: p.accent,
          stale: bus.stale(Keys.chargerVolts)),
      _HeroFigure(
          key: const Key('charging.ah'),
          label: 'Put in',
          value: bus.number(Keys.chargerAmpHours),
          decimals: (bus.number(Keys.chargerAmpHours) ?? 0) >= 100 ? 0 : 1,
          unit: 'Ah',
          color: p.text,
          stale: bus.stale(Keys.chargerAmpHours)),
      _HeroFigure(
          key: const Key('charging.left'),
          // Post-charge the pack is already full: it's time remaining.
          label: isPostCharge(stage) ? 'Time left' : 'To full',
          text: charging
              ? durationText(bus.number(Keys.chargerMinutesLeft))
              : null,
          color: p.text,
          stale: bus.stale(Keys.chargerMinutesLeft)),
    ];

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      // The link and the headline stay beside the HUD.
      HudAvoid(
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ChargerLinkRow(onOpen: () => setState(() => _connection = true)),
          const SizedBox(height: 2),
          Text(line,
              key: const Key('charging.headline'),
              style: t.label.copyWith(
                  // Blue for the post-charge stage: full, evening out the
                  // cells.
                  color: charging && isPostCharge(stage)
                      ? p.accent
                      : (charging || complete ? p.charge : p.text),
                  fontWeight: FontWeight.w700)),
        ]),
      ),
      const SizedBox(height: 14),
      StageBar(
          key: const Key('charging.phases'),
          steps: [..._phases, postChargeStep(stage)],
          active: charging ? idx : null,
          activeColor: charging && isPostCharge(stage) ? p.accent : null,
          complete: complete),
      const SizedBox(height: 16),
      Expanded(
        child: LayoutBuilder(builder: (context, box) {
          final chart = LiveChargeChart(charging: charging);
          // Wide (the focus layout): the figures stacked beside the chart.
          if (box.maxWidth >= kWidePane) {
            return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 200,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final f in figures) ...[
                            f,
                            // Five figures (full screen, with the SOC)
                            // pack closer.
                            SizedBox(height: figures.length > 4 ? 8 : 18),
                          ],
                        ]),
                  ),
                  const SizedBox(width: 24),
                  Expanded(child: chart),
                ]);
          }
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  for (final f in figures) Expanded(child: f),
                ]),
                const SizedBox(height: 6),
                Expanded(child: chart),
              ]);
        }),
      ),
      SizedBox(
        height: 24,
        child: Text(extras,
            key: const Key('charging.extras'),
            maxLines: 1,
            style: t.caption.copyWith(
                color:
                    bus.stale(Keys.chargerAcVolts) ? p.textFaint : p.textDim)),
      ),
      if (commands) ...[
        const SizedBox(height: 8),
        Row(children: [
          holdButton(ChargerCommand.start, 'charging.start',
              Icons.play_arrow_rounded, ChipTone.charge),
          const SizedBox(width: 10),
          holdButton(ChargerCommand.stop, 'charging.stop', Icons.stop_rounded,
              ChipTone.warn),
        ]),
        SizedBox(
          height: 26,
          child: Align(
            alignment: Alignment.bottomLeft,
            child: Text(
              _note ?? '',
              key: const Key('charging.note'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  t.caption.copyWith(color: _noteIsError ? p.warn : p.textDim),
            ),
          ),
        ),
      ],
    ]);
  }
}

/// Now | History, in the pane header.
class _ViewToggle extends StatelessWidget {
  const _ViewToggle({required this.history, required this.onChanged});
  final bool history;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget seg(String label, bool on, bool value) => GestureDetector(
          key: Key('charging.view.${label.toLowerCase()}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? p.surfaceHigh : p.surface,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Text(label,
                style: t.small.copyWith(
                    color: on ? p.text : p.textDim,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
          color: p.surface, borderRadius: BorderRadius.circular(28)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg('Now', !history, false),
        seg('History', history, true),
      ]),
    );
  }
}

/// A big glanceable figure: a small label over a large number in the
/// chart's colour for that signal (so the figures double as its legend).
class _HeroFigure extends StatelessWidget {
  const _HeroFigure({
    super.key,
    required this.label,
    required this.color,
    this.value,
    this.decimals = 0,
    this.unit = '',
    this.text,
    this.stale = false,
  });

  final String label;
  final double? value;
  final int decimals;
  final String unit;

  /// Shown instead of [value] (already formatted).
  final String? text;
  final Color color;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final c = stale ? p.textFaint : color;
    final big = t.numberL.copyWith(
        color: c, fontSize: 32, fontWeight: FontWeight.w800, height: 1.05);
    Widget figure(double? v) {
      final s = text ?? fixed(v, decimals);
      return Text.rich(
        TextSpan(children: [
          TextSpan(text: s ?? '—', style: big),
          if (text == null && s != null && unit.isNotEmpty)
            TextSpan(
                text: ' $unit',
                style: t.caption.copyWith(
                    color: c, fontSize: 17, fontWeight: FontWeight.w700)),
        ]),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.fade,
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label.toUpperCase(),
          style: t.caption.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
              color: p.textDim)),
      const SizedBox(height: 2),
      if (text != null || value == null)
        figure(value)
      else
        SmoothNumber(value: value, snap: stale, builder: (_, v) => figure(v)),
    ]);
  }
}

/// The charge state in a few words (only what the stage doesn't say).
String? chargingSubtitle(BuildContext context) {
  final bus = context.bus;
  final charging = bus.flag(Keys.chargerCharging) ?? false;
  final ac = bus.flag(Keys.chargerAcPresent) ?? false;
  final released = bus.flag(Keys.chargerReleased) ?? false;
  if (released) return 'Released to phone';
  if (charging) {
    final s = chargeStateLine(
        released: false,
        stage: bus.text(Keys.chargerStage),
        charging: true,
        plugged: ac,
        complete: false);
    return s == 'Charging' ? null : s;
  }
  if (!ac) return 'AC unplugged';
  return (bus.displaySoc.value ?? 0) >= 99.5 ? 'Charge complete' : 'Plugged in';
}

/// Home widget. Unplugged: the state and when the last charge ended (the
/// start of the "since charge" trip). Charging: the stage and amps; wide
/// (2x1) or tall (1x2) adds volts, Ah this charge and battery temperature.
/// Never time to full (the arch shows it).
class ChargingWidget extends StatelessWidget {
  const ChargingWidget({super.key, required this.span});
  final GridSpan span;

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final dash = context.dash;
    final charging = bus.flag(Keys.chargerCharging) ?? false;
    final since = dash.trip.meter.sinceCharge.startedAt;
    final amps = fixed(bus.number(Keys.chargerAmps), 1);
    final volts = fixed(bus.number(Keys.chargerVolts), 1);
    final ah = fixed(bus.number(Keys.chargerAmpHours), 1);
    final temp = fixed(bus.number(Keys.chargerBatteryTempC));
    Color? faint(String k) => bus.stale(k) ? context.palette.textFaint : null;
    return Glance(
      label: 'Charging',
      figure: chargingSubtitle(context) ?? 'Charging',
      figureKey: const Key('widget.charging.state'),
      figureStyle: context.type.numberM,
      stale: bus.stale(Keys.chargerCharging),
      lines: [
        if (charging)
          glanceLine(context, '${amps ?? '—'} A',
              key: const Key('widget.charging.amps'),
              color: faint(Keys.chargerAmps))
        else if (dash.trip.meter.chargeSeen)
          glanceLine(context, 'Last charge ${shortDateText(since, dash.now())}',
              key: const Key('widget.charging.last')),
      ],
      stacked: span.cols == 1,
      side: span.detailed
          ? Glance.column([
              glanceLine(context, '${volts ?? '—'} V',
                  key: const Key('widget.charging.volts'),
                  color: faint(Keys.chargerVolts)),
              glanceLine(context, '${ah ?? '—'} Ah this charge',
                  key: const Key('widget.charging.ah'),
                  color: faint(Keys.chargerAmpHours)),
              glanceLine(context, '${temp ?? '—'} °C battery',
                  key: const Key('widget.charging.temp'),
                  color: faint(Keys.chargerBatteryTempC)),
            ])
          : null,
    );
  }
}
