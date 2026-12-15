import 'dart:async';
import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../lighting/lighting_automation.dart';
import '../lighting/sensing.dart';
import '../relay/relay_ui.dart';
import '../shell/pane.dart';
import '../widgets/widget_spec.dart' show GridSpan;

/// Lighting. With a relay box (Settings › Data sources): a 2 × 3 grid of
/// accessory tiles (docs/specs/relay-box-and-mesh-integration.md §8), the
/// headlights first, each showing the box's readback and every state a
/// command can be in; All lights off (parked) and Restore in the header.
/// Without one: on the Mac the simulator toggle standing in for the
/// headlight input. Sensed headlights are never a tile: the status bar's
/// telltale shows them (Lighting settings › Sensing picks the input).
class LightingPane extends StatelessWidget {
  const LightingPane({super.key});

  @override
  Widget build(BuildContext context) {
    final port = AccessoryCommandScope.of(context);
    final link = context.bus.text(Keys.relayLink);
    if (port == null || link == null || link == 'off') {
      return const _IllOnly();
    }
    return _AccessoryGrid(port: port);
  }
}

/// No relay box: the headlights as the ILL input (or its simulator) says.
class _IllOnly extends StatelessWidget {
  const _IllOnly();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final b = context.dash.backend;
    final sim = b.simLights != null;
    final on = bus.flag(Keys.bodyLights) ?? false;
    void toggle() => b.setSimLights(!on);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Lighting', trailing: LightingSettingsButton()),
      const SizedBox(height: 8),
      if (!sim)
        ListenableBuilder(
          listenable: context.dash.sensedLights.settings,
          builder: (context, _) => Text(
              context.dash.sensedLights.sensing
                  ? 'No relay box. The headlights show in the status bar '
                      'while they are on.'
                  : 'No relay box. Choose a headlight input in Lighting '
                      'settings to show the headlights in the status bar.',
              key: const Key('lighting.noBox'),
              style: t.small),
        )
      else ...[
        CartTile(
          key: const Key('lighting.tile'),
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
          onTap: toggle,
          semanticLabel: 'Headlights',
          child: Row(children: [
            HeadlampIcon(size: 36, color: on ? p.text : p.textFaint),
            const SizedBox(width: 18),
            Expanded(
              child: Text('Headlights',
                  style: t.label
                      .copyWith(color: p.text, fontWeight: FontWeight.w700)),
            ),
            Switch(
              key: const Key('lighting.headlights'),
              value: on,
              onChanged: (_) => toggle(),
            ),
          ]),
        ),
        const SizedBox(height: 14),
        Text("Simulated: stands in for the head unit's ILL input.",
            style: t.small),
      ],
      const SizedBox(height: 6),
      Text(
          'With Theme on Auto the dash turns to night while the '
          'headlights are on.',
          style: t.small),
    ]);
  }
}

class _AccessoryGrid extends StatefulWidget {
  const _AccessoryGrid({required this.port});
  final AccessoryCommandPort port;

  @override
  State<_AccessoryGrid> createState() => _AccessoryGridState();
}

class _AccessoryGridState extends State<_AccessoryGrid> {
  late AccessoryWatch _watch;
  StreamSubscription<void>? _changes;
  StreamSubscription<String>? _toasts;
  String? _toast;
  Timer? _toastTimer;

  /// Repaints chips and stale ages once a second.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _follow();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _follow() {
    _watch = widget.port.watch();
    _changes = widget.port.changes.listen((_) {
      if (mounted) setState(() {});
    });
    _toasts = widget.port.toasts.listen(_showToast);
  }

  void _unfollow() {
    _watch.cancel();
    unawaited(_changes?.cancel());
    unawaited(_toasts?.cancel());
  }

  @override
  void didUpdateWidget(_AccessoryGrid old) {
    super.didUpdateWidget(old);
    if (!identical(old.port, widget.port)) {
      _unfollow();
      _follow();
    }
  }

  void _showToast(String text) {
    if (!mounted) return;
    setState(() => _toast = text);
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  @override
  void dispose() {
    _unfollow();
    _tick?.cancel();
    _toastTimer?.cancel();
    super.dispose();
  }

  Future<void> _restore() async {
    final done = await widget.port.restore();
    if (done.isEmpty) _showToast("Didn't restore");
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final port = widget.port;
    final bus = context.bus;
    final headline = relayHeadline(bus.text(Keys.relayLink),
        detail: context.dash.relayStatus.detail);
    final restorable = port.restorable;
    final tiles = port.accessories.take(6).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
        title: 'Lighting',
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (restorable.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: OutlinedButton.icon(
                key: const Key('lighting.restore'),
                onPressed: _restore,
                icon: const Icon(Icons.restore_rounded),
                label: const Text('Restore'),
              ),
            ),
          const LightingSettingsButton(),
          const SizedBox(width: 6),
          AllLightsOffButton(
              key: const Key('lighting.allOff'), onResult: _showToast),
        ]),
      ),
      SizedBox(
        height: 30,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            _toast ?? headline ?? '',
            key: const Key('lighting.headline'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.small.copyWith(
                color: _toast == kDashSwitchHint
                    ? p.warn
                    : _toast != null
                        ? p.text
                        : headline != null
                            ? p.warn
                            : p.textDim,
                fontWeight: FontWeight.w600),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Expanded(
        child: LayoutBuilder(builder: (context, c) {
          const gap = 12.0;
          // One or two lights: full-width rows, so the name and why a
          // tile can't be tapped read in full (a third-width tile cut
          // "Running lights" and its status short).
          final rowsOnly = tiles.length <= 2;
          final cols = rowsOnly ? 1 : (c.maxWidth < 520 ? 2 : 3);
          final rows = (tiles.length / cols).ceil().clamp(1, 3);
          final w = (c.maxWidth - gap * (cols - 1)) / cols;
          final h = rowsOnly
              ? 104.0
              : math.max(120.0,
                  math.min(170.0, (c.maxHeight - gap * (rows - 1)) / rows));
          return SingleChildScrollView(
            child: Wrap(spacing: gap, runSpacing: gap, children: [
              for (final a in tiles)
                SizedBox(
                  width: w,
                  height: h,
                  child: AccessoryTile(
                    key: Key('lighting.tile.${a.id}'),
                    config: a,
                    port: port,
                    row: rowsOnly,
                  ),
                ),
            ]),
          );
        }),
      ),
      const SizedBox(height: 8),
      ListenableBuilder(
        listenable: Listenable.merge(
            [context.dash.lightingAuto, context.dash.lightingAutoSettings]),
        builder: (context, _) {
          final auto = automationLines(context.dash.lightingAuto);
          if (auto.isNotEmpty) {
            return Text(auto.join('\n'),
                key: const Key('lighting.auto.status'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: t.small);
          }
          return Text(
              'With Theme on Auto the dash turns to night while the '
              'headlights are on.',
              style: t.small);
        },
      ),
    ]);
  }
}

/// What Lighting's rules are doing, one short line per light whose rules
/// hold now ("Running lights · off while charging"); nothing when no rule
/// holds.
List<String> automationLines(LightingAutomation a) {
  if (a.held) {
    final ruled = a.switched.any((l) => !a.settings.rulesFor(l.id).isEmpty);
    return [if (ruled) 'All lights off until the next key-on'];
  }
  return [
    for (final l in a.switched)
      if (a.isManual(l.id) && !a.settings.rulesFor(l.id).isEmpty)
        '${l.label} · manual for now'
      else if (a.verdictFor(l.id)?.why case final why?)
        '${l.label} · ${switch (why) {
          LightOff.charging => 'off while charging',
          LightOff.headlightsOff => 'off while the headlights are off',
          LightOn.key => 'on with the key',
          LightOn.headlights => 'on with the headlights',
          LightOn.dark => 'on after dark',
          _ => '',
        }}'
      else if (a.inputs != null &&
          a.inputs!.charging == null &&
          a.settings.rulesFor(l.id).off.contains(LightOff.charging))
        '${l.label} · charge status unavailable',
  ];
}

/// The header's sliders: Lighting settings.
class LightingSettingsButton extends StatelessWidget {
  const LightingSettingsButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const Key('lighting.auto.settings'),
        tooltip: 'Lighting settings',
        onPressed: () => showLightingAutoSettings(context),
        icon: const Icon(Icons.tune_rounded),
      );
}

/// Lighting settings. Sensing: where the headlight indicator reads the
/// headlights (only the sources this unit has). Automatic: each switched
/// light's rules, as chips. On when any of Key on, Headlights on, Dark;
/// Off when Charging or Headlights off (Off wins); the headlight ones need
/// a headlight input.
Future<void> showLightingAutoSettings(BuildContext context) {
  final dash = context.dashRead;
  final s = dash.lightingAutoSettings;
  final a = dash.lightingAuto;
  final sensed = dash.sensedLights;
  // The dialog's route sits above the dash's theme: take the type here.
  final t = context.type;
  final warn = context.palette.warn;
  return showDialog<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([s, sensed.settings]),
      builder: (context, _) {
        final lights = a.switched;
        final sensing = sensed.sensing;
        Widget heading(String text) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(text,
                  style: t.body.copyWith(fontWeight: FontWeight.w700)),
            );
        Widget chip(String key, String label, bool on, VoidCallback tap) =>
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FilterChip(
                  key: Key(key),
                  visualDensity: VisualDensity.compact,
                  label: Text(label),
                  selected: on,
                  onSelected: (_) => tap()),
            );
        return AlertDialog(
          title: const Text('Lighting settings'),
          content: SizedBox(
            width: 680,
            child: SingleChildScrollView(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    heading('Headlights indicator'),
                    SegmentedButton<HeadlightSource>(
                      key: const Key('lighting.sensing.headlights'),
                      showSelectedIcon: false,
                      segments: [
                        for (final o in sensed.offered)
                          ButtonSegment(
                              value: o,
                              label: Text(o.label,
                                  key: Key(
                                      'lighting.sensing.headlights.${o.id}'))),
                      ],
                      selected: {sensed.active},
                      onSelectionChanged: (v) =>
                          sensed.settings.headlights = v.single,
                    ),
                    const SizedBox(height: 6),
                    Text(
                        sensed.offered.length == 1
                            ? 'This head unit has no headlight input.'
                            : 'A green headlight in the status bar '
                                'while the headlights are on.',
                        style: t.caption),
                    const SizedBox(height: 20),
                    heading('Automatic'),
                    if (lights.isEmpty)
                      Text('Give a relay a light first.', style: t.caption),
                    for (final l in lights)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 190,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(l.label,
                                      style: t.body.copyWith(
                                          fontWeight: FontWeight.w600)),
                                ),
                              ),
                              Expanded(child: Builder(builder: (context) {
                                final r = s.rulesFor(l.id);
                                Widget row(String title, List<Widget> chips) =>
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: Row(children: [
                                        SizedBox(
                                            width: 80,
                                            child:
                                                Text(title, style: t.caption)),
                                        ...chips,
                                      ]),
                                    );
                                return Column(children: [
                                  row('On when', [
                                    for (final (o, label) in const [
                                      (LightOn.key, 'Key on'),
                                      (LightOn.headlights, 'Headlights on'),
                                      (LightOn.dark, 'Dark'),
                                    ])
                                      chip(
                                          'lighting.auto.${l.id}.${o.name}',
                                          label,
                                          r.on.contains(o),
                                          () =>
                                              s.setRules(l.id, r.toggleOn(o))),
                                  ]),
                                  row('Off when', [
                                    for (final (o, label) in const [
                                      (LightOff.charging, 'Charging'),
                                      (
                                        LightOff.headlightsOff,
                                        'Headlights off'
                                      ),
                                    ])
                                      chip(
                                          'lighting.auto.${l.id}.${o.name}',
                                          label,
                                          r.off.contains(o),
                                          () =>
                                              s.setRules(l.id, r.toggleOff(o))),
                                  ]),
                                  if (!sensing &&
                                      (r.on.contains(LightOn.headlights) ||
                                          r.off.contains(
                                              LightOff.headlightsOff)))
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                          'Headlight rules: needs '
                                          'headlight sensing (Lighting '
                                          'settings)',
                                          key: Key(
                                              'lighting.auto.${l.id}.needsSensing'),
                                          style:
                                              t.caption.copyWith(color: warn)),
                                    ),
                                ]);
                              })),
                            ]),
                      ),
                    if (lights.isNotEmpty)
                      Text(
                          'Change a light yourself and it stays that way '
                          'until what its rules watch changes. All '
                          'lights off holds until the next key-on.',
                          style: t.caption),
                  ]),
            ),
          ),
          actions: [
            TextButton(
                key: const Key('lighting.auto.done'),
                onPressed: () => Navigator.pop(context),
                child: const Text('Done')),
          ],
        );
      },
    ),
  );
}

/// One accessory tile (spec §8 "Tile states"): On (filled), Off (outlined),
/// Pending (spinner, at most 1 s), Didn't switch (amber, tap to retry),
/// Changed remotely (4 s chip), Stale (hatched, with age), Unavailable
/// (grey, with a reason) and Sent (trigger accessories). Guarded
/// accessories (and a lock-while-moving one turned off while moving) are
/// hold-to-confirm; momentary ones are hold to sound.
class AccessoryTile extends StatefulWidget {
  const AccessoryTile({
    super.key,
    required this.config,
    required this.port,
    this.compact = false,
    this.row = false,
  });

  final AccessoryConfig config;
  final AccessoryCommandPort port;

  /// The Home widget's smaller tile.
  final bool compact;

  /// The Home widget's one-line tile for a narrow widget: icon, then the
  /// label over the state, full width (no chip).
  final bool row;

  @override
  State<AccessoryTile> createState() => _AccessoryTileState();
}

enum _Phase { idle, pending, failed, sent }

class _AccessoryTileState extends State<AccessoryTile>
    with SingleTickerProviderStateMixin {
  _Phase _phase = _Phase.idle;
  String? _note;
  late final Ticker _ticker = createTicker(_onTick);
  AccessoryHold? _hold;
  Duration _held = Duration.zero;
  bool _pressing = false;

  String get _id => widget.config.id;

  void _onTick(Duration d) => setState(() => _held = d);

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  Future<void> _run(Future<AccessoryResult> Function() command) async {
    setState(() {
      _phase = _Phase.pending;
      _note = null;
    });
    final r = await command();
    if (!mounted) return;
    setState(() {
      switch (r.outcome) {
        case AccessoryOutcome.confirmed:
          _phase = widget.config.kind == AccessoryKind.trigger
              ? _Phase.sent
              : _Phase.idle;
        case AccessoryOutcome.notConfirmed:
          _phase = _Phase.failed;
          _note = r.message ?? "Didn't switch, tap to retry";
        case AccessoryOutcome.interrupted:
          // The tile goes Stale on the bus; nothing is replayed.
          _phase = _Phase.idle;
        case AccessoryOutcome.refused:
          _phase = _Phase.idle;
          _note = r.message;
      }
    });
  }

  void _tap(bool target) {
    if (widget.port.needsHold(_id, on: target)) {
      setState(() => _note =
          target ? 'Hold to confirm' : 'Hold to turn off while driving');
      return;
    }
    unawaited(_run(() => widget.port.set(_id, on: target)));
  }

  void _holdDown(bool target) {
    _hold = widget.port.beginHold(_id, on: target);
    _held = Duration.zero;
    unawaited(_ticker.start());
  }

  void _holdUp() {
    final hold = _hold;
    _hold = null;
    _ticker.stop();
    final enough = _held >= widget.port.holdTime;
    setState(() => _held = Duration.zero);
    if (hold == null) return;
    if (!enough) {
      final a = widget.config;
      setState(() => _note =
          a.tier == AccessoryTier.comfort && a.lockWhileMoving && !hold.on
              ? 'Hold to turn off while driving'
              : 'Hold to confirm');
      return;
    }
    unawaited(_run(() => widget.port.releaseHold(hold)));
  }

  void _holdCancel() {
    _hold = null;
    _ticker.stop();
    setState(() => _held = Duration.zero);
  }

  void _pressDown() {
    setState(() => _pressing = true);
    unawaited(_run(() => widget.port.press(_id)));
  }

  void _pressUp() {
    if (!_pressing) return;
    setState(() => _pressing = false);
    unawaited(widget.port.release(_id));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final bus = context.bus;
    final a = widget.config;
    final sig = bus[Keys.accessory(_id)];
    final on = sig?.asBool;
    final link = bus.text(Keys.relayLink);
    final offline = link == 'offline' || link == 'yielded';
    final stale = sig != null && (sig.isStale || offline);
    final why = widget.port.unavailableReason(_id);
    final unavailable = why != null && !offline;
    final chip = widget.port.chip(_id);
    final showChip = !widget.compact && !widget.row && chip != null;
    final momentary = a.kind == AccessoryKind.momentary;
    final target = !(on ?? false);
    final hold = !momentary && widget.port.needsHold(_id, on: target);
    final enabled = !unavailable && !stale && _phase != _Phase.pending;
    final lit = (on ?? false) && !stale && !unavailable;

    final String status;
    var statusColor = p.textDim;
    if (unavailable) {
      status = why;
    } else if (stale) {
      // Why it can't be tapped first, then the last reading: a link that
      // reads READY with no fresh readback is the box not answering.
      final age = context.dash.now().difference(sig.timestamp);
      final was = 'was ${on ?? false ? 'on' : 'off'} ${_age(age)} ago';
      if (widget.row) {
        // Full width: the whole reason on one line.
        final reason = offline
            ? (why ?? 'Relay box offline')
            : 'No answer from the relay box';
        status = '$reason · $was';
      } else {
        // A grid tile: two short lines (the header has the full reason).
        status = '${offline ? 'Offline' : 'No answer'}\n$was';
      }
      statusColor = p.warn;
    } else if (offline) {
      status = 'Offline';
    } else if (_phase == _Phase.pending) {
      status = 'Switching…';
    } else if (_phase == _Phase.failed) {
      status = _note ?? "Didn't switch, tap to retry";
      statusColor = p.warn;
    } else if (_phase == _Phase.sent) {
      status = 'Sent';
    } else if (_hold != null) {
      status = _held >= widget.port.holdTime ? 'Release' : 'Keep holding…';
    } else if (_note != null) {
      status = _note!;
    } else if (momentary) {
      status = _pressing ? 'Sounding' : 'Hold to sound';
    } else if (on == null) {
      status = '—';
    } else {
      status = on ? 'On' : 'Off';
      if (hold) statusColor = p.textDim;
    }
    final fg = lit ? p.background : (unavailable ? p.textFaint : p.text);
    final progress = _hold == null || widget.port.holdTime == Duration.zero
        ? 0.0
        : (_held.inMicroseconds / widget.port.holdTime.inMicroseconds)
            .clamp(0.0, 1.0);
    final small = widget.compact || widget.row;
    final icon = accessoryIcon(a.icon,
        size: small ? 26 : 34, color: stale ? p.textDim : fg);
    final badge = _phase == _Phase.pending
        ? SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
                key: Key('lighting.pending.$_id'), strokeWidth: 3, color: fg),
          )
        : hold && enabled
            ? Icon(Icons.touch_app_rounded,
                size: 22, color: lit ? fg : p.textDim)
            : null;
    // A long name in a third-width tile shrinks to fit rather than being
    // cut ("Running lig…").
    final label = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(a.label,
          maxLines: 1,
          style: t.label.copyWith(
              color: stale ? p.textDim : fg,
              fontWeight: FontWeight.w700,
              fontSize: small ? 18 : 22)),
    );
    final statusLine = Text(status,
        key: Key('lighting.status.$_id'),
        // Two lines fit only without a chip under them.
        maxLines: small || showChip ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: t.small.copyWith(
            color: lit && statusColor == p.textDim
                ? p.background.withValues(alpha: .8)
                : statusColor,
            fontWeight: FontWeight.w600));

    Widget body = Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: lit ? p.text : (unavailable ? p.surface : p.surface),
        borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
        border: Border.all(
            color: _phase == _Phase.failed
                ? p.warn
                : lit
                    ? p.text
                    : p.line,
            width: _phase == _Phase.failed ? 3 : 2),
      ),
      child: Stack(children: [
        if (stale)
          Positioned.fill(
              child: CustomPaint(
                  key: Key('lighting.stale.$_id'),
                  painter: _Hatch(p.textFaint.withValues(alpha: .25)))),
        if (progress > 0)
          Positioned.fill(
            child: FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: progress,
              child: ColoredBox(color: p.accent.withValues(alpha: .28)),
            ),
          ),
        if (widget.row)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(children: [
              icon,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [label, statusLine]),
              ),
              if (badge != null) badge,
            ]),
          )
        else
          Padding(
            padding: EdgeInsets.all(widget.compact ? 12 : 16),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                icon,
                const Spacer(),
                if (badge != null) badge,
              ]),
              const Spacer(),
              label,
              statusLine,
              if (showChip)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: _Chip(
                      key: Key('lighting.chip.$_id'),
                      text: chip,
                      warn: chip.contains('driving'),
                      onLit: lit),
                ),
            ]),
          ),
      ]),
    );

    if (!enabled) {
      return Semantics(
          label: '${a.label}: $status', enabled: false, child: body);
    }
    if (momentary) {
      body = Listener(
        onPointerDown: (_) => _pressDown(),
        onPointerUp: (_) => _pressUp(),
        onPointerCancel: (_) => _pressUp(),
        child: body,
      );
    } else if (hold) {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _holdDown(target),
        onTapUp: (_) => _holdUp(),
        onTapCancel: _holdCancel,
        child: body,
      );
    } else {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _tap(target),
        child: body,
      );
    }
    return Semantics(
      button: true,
      label: '${a.label}: $status',
      hint: momentary
          ? 'Hold to sound'
          : hold
              ? 'Hold to confirm'
              : null,
      child: body,
    );
  }

  static String _age(Duration d) => d.inSeconds < 60
      ? '${d.inSeconds} s'
      : d.inMinutes < 60
          ? '${d.inMinutes} min'
          : '${fixed(d.inMinutes / 60, 1)} h';
}

class _Chip extends StatelessWidget {
  const _Chip(
      {super.key, required this.text, this.warn = false, this.onLit = false});
  final String text;
  final bool warn;

  /// On a filled (On) tile: light text on a light wash.
  final bool onLit;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: (warn ? p.warn : (onLit ? p.background : p.accent))
            .withValues(alpha: onLit ? .22 : .18),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.type.caption.copyWith(
              color: warn ? p.warn : (onLit ? p.background : p.text),
              fontWeight: FontWeight.w700)),
    );
  }
}

/// Diagonal hatching for a stale tile (its last known state, greyed).
class _Hatch extends CustomPainter {
  _Hatch(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3;
    for (var x = -size.height; x < size.width; x += 14) {
      canvas.drawLine(
          Offset(x, size.height), Offset(x + size.height, 0), paint);
    }
  }

  @override
  bool shouldRepaint(_Hatch old) => old.color != color;
}

/// Lighting's Home widget: every comfort accessory marked "On the Lighting
/// Home widget" (Settings › Relay box), latching or momentary (hold to
/// sound), and the box's status dot. Guarded accessories never appear here
/// (they need a hold). The tiles fill the span ([grid]); only when they do
/// not fit does the header add "+N more", which opens Lighting.
class LightingWidget extends StatefulWidget {
  const LightingWidget({super.key, required this.span});
  final GridSpan span;

  /// A compact tile narrower than this truncates its label.
  static const double minTileWidth = 140;

  /// A compact tile's icon, label and state.
  static const double minTileHeight = 104;

  /// A one-line tile ([AccessoryTile.row]): label and state beside the icon.
  static const double minRowHeight = 64;

  static const double gap = 10;

  /// The tiles that fit in [size]: (columns, rows, one-line tiles).
  /// Compact tiles when two fit side by side; in a narrow widget, one-line
  /// tiles down its height; in one small cell, two compact tiles (their
  /// labels may be cut short there).
  static (int, int, bool) grid(Size size) {
    final cols = ((size.width + gap) / (minTileWidth + gap)).floor();
    final rows = ((size.height + gap) / (minTileHeight + gap)).floor();
    if (cols >= 2) return (cols, math.max(1, rows), false);
    final lines = ((size.height + gap) / (minRowHeight + gap)).floor();
    if (lines >= 2) return (1, lines, true);
    return (size.width >= 200 ? 2 : 1, 1, false);
  }

  @override
  State<LightingWidget> createState() => _LightingWidgetState();
}

class _LightingWidgetState extends State<LightingWidget> {
  AccessoryWatch? _watch;
  AccessoryCommandPort? _port;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final port = AccessoryCommandScope.of(context);
    if (!identical(port, _port)) {
      _watch?.cancel();
      _port = port;
      _watch = port?.watch();
    }
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final port = _port;
    final link = context.bus.text(Keys.relayLink);
    if (port == null || link == null || link == 'off') {
      return Center(
          child: Text('No relay box',
              key: const Key('widget.lighting.none'), style: t.small));
    }
    final picks = [
      for (final a in port.accessories)
        if (a.showOnHome &&
            a.tier == AccessoryTier.comfort &&
            a.kind != AccessoryKind.trigger)
          a
    ];
    final dot = switch (link) {
      'ready' => p.charge,
      'offline' || 'yielded' => p.warn,
      _ => p.fault,
    };
    const header = 30.0, gap = LightingWidget.gap;
    return LayoutBuilder(builder: (context, c) {
      final (cols, rows, line) = LightingWidget.grid(
          Size(c.maxWidth, math.max(0, c.maxHeight - header - gap)));
      final shown = picks.take(cols * rows).toList();
      final more = picks.length - shown.length;
      Widget slot(int i) => i < shown.length
          ? AccessoryTile(
              key: Key('widget.lighting.${shown[i].id}'),
              config: shown[i],
              port: port,
              compact: !line,
              row: line)
          : const SizedBox.shrink();
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: header,
          child: Row(children: [
            Expanded(
              child: Text('Lighting',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.label.copyWith(fontWeight: FontWeight.w700)),
            ),

            // Not every toggle fits: the rest are in Lighting.
            if (more > 0)
              Semantics(
                button: true,
                label: '$more more lights: open Lighting',
                child: GestureDetector(
                  key: const Key('widget.lighting.more'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => context.dashRead.open(kLightingAppId),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text('+$more more',
                        style: t.small.copyWith(
                            color: p.accent, fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            Container(
                key: const Key('widget.lighting.dot'),
                width: 12,
                height: 12,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          ]),
        ),
        const SizedBox(height: gap),
        Expanded(
          child: picks.isEmpty
              ? Center(
                  child: Text('Pick toggles in Settings › Relay box',
                      style: t.small))
              : Column(children: [
                  for (var r = 0; r < rows; r++) ...[
                    if (r > 0) const SizedBox(height: gap),
                    Expanded(
                      child: Row(children: [
                        for (var col = 0; col < cols; col++) ...[
                          if (col > 0) const SizedBox(width: gap),
                          Expanded(child: slot(r * cols + col)),
                        ],
                      ]),
                    ),
                  ],
                ]),
        ),
      ]);
    });
  }
}

/// "All lights off" (relay spec §8): every light function off, whenever
/// the box is connected. A tap when parked; a hold when moving or with no
/// live speed (the same rule as headlights off). Reports the result (or
/// "Turn the dash headlight switch off too") through [onResult].
class AllLightsOffButton extends StatefulWidget {
  const AllLightsOffButton({super.key, required this.onResult});
  final void Function(String text) onResult;

  @override
  State<AllLightsOffButton> createState() => _AllLightsOffButtonState();
}

class _AllLightsOffButtonState extends State<AllLightsOffButton>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  AccessoryHold? _hold;
  Duration _held = Duration.zero;
  bool _busy = false;

  void _tick(Duration d) => setState(() => _held = d);

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  Future<void> _finish(Future<AccessoryResult> f) async {
    setState(() => _busy = true);
    final r = await f;
    if (!mounted) return;
    setState(() => _busy = false);
    widget
        .onResult(r.message ?? (r.ok ? 'Lights off' : "Lights didn't switch"));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final action = context.dash.lightsOff;
    final blocked = action.blockedReason;
    final hold = action.needsHold;
    final ready = _hold != null && _held >= action.holdTime;
    final progress = _hold == null
        ? 0.0
        : (_held.inMicroseconds / action.holdTime.inMicroseconds)
            .clamp(0.0, 1.0);
    final enabled = blocked == null && !_busy;
    final fg = enabled ? p.text : p.textFaint;
    Widget body = Container(
      height: 52,
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: p.surfaceHigh,
        borderRadius: BorderRadius.circular(26),
      ),
      child: Stack(alignment: Alignment.centerLeft, children: [
        Positioned.fill(
          left: -18,
          right: -18,
          child: FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: progress,
            child: ColoredBox(color: p.accent.withValues(alpha: .28)),
          ),
        ),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.lightbulb_outline_rounded, color: fg),
          const SizedBox(width: 8),
          Text(
              hold
                  ? (ready ? 'Release: all lights off' : 'Hold: all lights off')
                  : 'All lights off',
              key: const Key('lighting.allOff.label'),
              style: t.label.copyWith(
                  color: fg, fontSize: 18, fontWeight: FontWeight.w700)),
        ]),
      ]),
    );
    if (!enabled) {
      return Semantics(
          label: 'All lights off: ${blocked ?? 'working'}', child: body);
    }
    if (hold) {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) {
          _hold = action.beginHold();
          _held = Duration.zero;
          unawaited(_ticker.start());
        },
        onTapUp: (_) {
          final h = _hold;
          _hold = null;
          _ticker.stop();
          setState(() => _held = Duration.zero);
          if (h != null) unawaited(_finish(action.releaseHold(h)));
        },
        onTapCancel: () {
          _hold = null;
          _ticker.stop();
          setState(() => _held = Duration.zero);
        },
        child: body,
      );
    } else {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(_finish(action.tap())),
        child: body,
      );
    }
    return Semantics(
        button: true,
        label: 'All lights off',
        hint: hold ? 'Hold to confirm' : null,
        child: body);
  }
}
