import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../shell/pane.dart';
import '../widgets/glance.dart';
import 'charger_connection.dart';
import 'charger_notice.dart';
import '../widgets/widget_spec.dart';

const _phases = ['Bulk', 'Absorb', 'Finish', 'Equalize'];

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
      _ when stage == 'equalize' && charging => 'Equalize stage',
      _ when stage == 'balance' && charging => 'Balance stage',
      _ when charging => 'Charging',
      _ when complete => 'Charge complete',
      _ when plugged => 'Plugged in',
      _ => 'AC unplugged',
    };

/// Charging, parked: what the charger is doing, the phase track, charger
/// volts/amps, AC line and amp-hours put in, and hold-to-confirm Start /
/// Stop (ConfirmedIntent through the scoped command port: logged in sim,
/// sent and checked with the live charger). SOC and time to full are on the
/// stage.
class ChargingPane extends StatefulWidget {
  const ChargingPane({super.key});

  @override
  State<ChargingPane> createState() => _ChargingPaneState();
}

class _ChargingPaneState extends State<ChargingPane> {
  String? _note;
  bool _noteIsError = false;

  /// Showing Charging › Connection.
  bool _connection = false;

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
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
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
        HoldToConfirmButton(
          key: Key(key),
          label: _label(c),
          icon: icon,
          tone: tone,
          hold: IntentIssuer.minHold,
          disabledReason: reason(c),
          onHoldStart: () => _begin(port, c),
          onHoldCancel: () => _hold = null,
          onDisabledTap: reason(c) == ChargerCommandGate.noticeReason
              ? () => showChargerNotice(context, context.dash.settings)
                  .then((_) => mounted ? setState(() {}) : null)
              : null,
          onConfirmed: (_) => _confirm(port, c),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Charging', back: true),
      ChargerLinkRow(onOpen: () => setState(() => _connection = true)),
      const SizedBox(height: 4),
      Text(line,
          key: const Key('charging.headline'),
          style: t.label.copyWith(
              color: charging || complete ? p.charge : p.text,
              fontWeight: FontWeight.w700)),
      const SizedBox(height: 18),
      PhaseTrack(
          key: const Key('charging.phases'),
          steps: _phases,
          active: charging ? idx : null,
          complete: complete),
      const SizedBox(height: 22),
      // Charger values step at 4 Hz (the charger's poll); eased.
      SmoothNumber(
        value: bus.number(Keys.chargerVolts),
        snap: bus.stale(Keys.chargerVolts),
        builder: (context, v) => SmoothNumber(
          value: bus.number(Keys.chargerAmps),
          snap: bus.stale(Keys.chargerAmps),
          builder: (context, a) => FactRow(
              label: 'Charger output',
              value: _va(v, a),
              stale: bus.stale(Keys.chargerVolts)),
        ),
      ),
      SmoothNumber(
        value: bus.number(Keys.chargerAcVolts),
        snap: bus.stale(Keys.chargerAcVolts),
        builder: (context, v) => FactRow(
            label: 'AC line',
            value: v == null ? null : '${fixed(v)} V',
            stale: bus.stale(Keys.chargerAcVolts)),
      ),
      SmoothNumber(
        value: bus.number(Keys.chargerAmpHours),
        snap: bus.stale(Keys.chargerAmpHours),
        builder: (context, ah) => FactRow(
            label: 'Put in this charge',
            value: ah == null ? null : '${fixed(ah, 1)} Ah',
            stale: bus.stale(Keys.chargerAmpHours),
            last: true),
      ),
      const Spacer(),
      holdButton(ChargerCommand.start, 'charging.start',
          Icons.play_arrow_rounded, ChipTone.charge),
      const SizedBox(height: 12),
      holdButton(ChargerCommand.stop, 'charging.stop', Icons.stop_rounded,
          ChipTone.warn),
      SizedBox(
        height: 30,
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Text(
            _note ?? '',
            key: const Key('charging.note'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.caption.copyWith(color: _noteIsError ? p.warn : p.textDim),
          ),
        ),
      ),
    ]);
  }

  static String? _va(double? v, double? a) {
    if (v == null && a == null) return null;
    return '${fixed(v, 1) ?? '—'} V · ${fixed(a, 1) ?? '—'} A';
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
/// adds volts, Ah this charge and battery temperature. Never time to full
/// (the arch shows it).
class ChargingWidget extends StatelessWidget {
  const ChargingWidget({super.key, required this.size});
  final WidgetSize size;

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
      side: size == WidgetSize.wide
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
