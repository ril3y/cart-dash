import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../controller/change_tracker.dart';
import '../controller/controller_store.dart';
import '../controller/power_monitor.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../shell/pane.dart';
import '../widgets/glance.dart';
import '../widgets/widget_spec.dart';
import 'faults_page.dart';

enum ControllerTab { live, changes, power, settings, faults, info }

/// The motor controller, read-only: live readings, pack power and
/// resistance, the stored settings (vendor menus), faults and identity.
class ControllerPane extends StatefulWidget {
  const ControllerPane({super.key, this.initialTab = ControllerTab.live});
  final ControllerTab initialTab;

  @override
  State<ControllerPane> createState() => _ControllerPaneState();
}

class _ControllerPaneState extends State<ControllerPane> {
  late ControllerTab _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Controller'),
      const _Identity(),
      const SizedBox(height: 8),
      SegmentedButton<ControllerTab>(
        key: const Key('controller.tabs'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: ControllerTab.live, label: Text('Live')),
          ButtonSegment(value: ControllerTab.changes, label: Text('Changes')),
          ButtonSegment(value: ControllerTab.power, label: Text('Power')),
          ButtonSegment(value: ControllerTab.settings, label: Text('Settings')),
          ButtonSegment(value: ControllerTab.faults, label: Text('Faults')),
          ButtonSegment(value: ControllerTab.info, label: Text('Info')),
        ],
        selected: {_tab},
        onSelectionChanged: (v) => setState(() => _tab = v.single),
      ),
      const SizedBox(height: 12),
      Expanded(
        child: switch (_tab) {
          ControllerTab.live => const _LiveTab(),
          ControllerTab.changes => const _ChangesTab(),
          ControllerTab.power => const _PowerTab(),
          ControllerTab.settings => const _SettingsTab(),
          ControllerTab.faults => const FaultsPage(),
          ControllerTab.info => const _InfoTab(),
        },
      ),
    ]);
  }
}

String? _n(BusModel bus, String key, int decimals, [String unit = '']) {
  final v = bus.number(key);
  if (v == null) return null;
  return '${v.toStringAsFixed(decimals)}$unit';
}

/// A fixed-width figure (label above, value below).
class _Figure extends StatelessWidget {
  const _Figure(this.label, this.value, {super.key, this.stale = false});
  final String label;
  final String? value;
  final bool stale;
  static const width = 160.0;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
          border: Border.all(color: p.line),
          borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: t.caption, maxLines: 1),
        Text(value ?? '—',
            maxLines: 1,
            style: t.body.copyWith(
                color: stale ? p.textFaint : p.text,
                fontWeight: FontWeight.w700)),
      ]),
    );
  }
}

// ----------------------------------------------------------------- Live --

class _LiveTab extends StatefulWidget {
  const _LiveTab();

  @override
  State<_LiveTab> createState() => _LiveTabState();
}

class _LiveTabState extends State<_LiveTab> {
  ControllerStore? _store;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = context.dash.controllerStore;
    if (!identical(s, _store)) {
      _store?.unwatchLive();
      _store = s..watchLive();
    }
  }

  @override
  void dispose() {
    _store?.unwatchLive();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final dash = context.dash;
    final store = dash.controllerStore;
    bool st(String k) => bus.stale(k);
    final amps = dash.profile.packSign(bus.number(Keys.packCurrent));
    final kw = dash.profile.packSign(bus.number(Keys.powerKw));
    final figures = [
      _Figure('Pack voltage', _n(bus, Keys.packVoltage, 2, ' V'),
          key: const Key('controller.live.volts'), stale: st(Keys.packVoltage)),
      _Figure('Current', amps == null ? null : '${amps.toStringAsFixed(1)} A',
          key: const Key('controller.live.amps'), stale: st(Keys.packCurrent)),
      _Figure('Power', kw == null ? null : '${kw.toStringAsFixed(2)} kW',
          stale: st(Keys.powerKw)),
      _Figure('Motor speed', _n(bus, Keys.motorRpm, 0, ' rpm'),
          stale: st(Keys.motorRpm)),
      _Figure('Motor current', _n(bus, Keys.ctrlMotorCurrent, 1, ' A'),
          stale: st(Keys.ctrlMotorCurrent)),
      _Figure('Throttle', _n(bus, Keys.throttlePct, 0, ' %'),
          stale: st(Keys.throttlePct)),
      _Figure('Key voltage', _n(bus, Keys.ctrlKsiVoltage, 2, ' V'),
          stale: st(Keys.ctrlKsiVoltage)),
      _Figure('12 V supply', _n(bus, Keys.ctrlSupplyVoltage, 2, ' V'),
          stale: st(Keys.ctrlSupplyVoltage)),
      _Figure('Power stage', _n(bus, Keys.ctrlIgbtTempC, 0, ' °C'),
          stale: st(Keys.ctrlIgbtTempC)),
      _Figure('Motor', _n(bus, Keys.ctrlMotorTempC, 0, ' °C'),
          stale: st(Keys.ctrlMotorTempC)),
      _Figure('Board', _n(bus, Keys.ctrlBoardTempC, 0, ' °C'),
          stale: st(Keys.ctrlBoardTempC)),
      _Figure('Low-V power', _n(bus, Keys.ctrlUvDeratePct, 0, ' %'),
          stale: st(Keys.ctrlUvDeratePct)),
    ];
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final live = store.live;
        return ListView(children: [
          Wrap(spacing: 8, runSpacing: 8, children: figures),
          if (live != null) ...[
            const SizedBox(height: 18),
            SectionLabel('All readings (${live.values.length})'),
            for (final e in live.byGroup.entries)
              _Group(e.key, e.value,
                  key: Key('controller.live.group.${e.key}'),
                  initiallyExpanded: e.key == 'Monitor'),
          ],
        ]);
      },
    );
  }
}

/// A vendor menu group, collapsible; tapping a row shows its help.
class _Group extends StatelessWidget {
  const _Group(this.name, this.values,
      {super.key, this.initiallyExpanded = false});
  final String name;
  final List<ControllerValue> values;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final p = context.palette;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        initiallyExpanded: initiallyExpanded,
        title: Text('$name (${values.length})',
            style: t.body.copyWith(color: p.text, fontWeight: FontWeight.w700)),
        children: [for (final v in values) _ValueRow(v)],
      ),
    );
  }
}

class _ValueRow extends StatefulWidget {
  const _ValueRow(this.v);
  final ControllerValue v;

  @override
  State<_ValueRow> createState() => _ValueRowState();
}

class _ValueRowState extends State<_ValueRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final v = widget.v;
    final t = context.type;
    final p = context.palette;
    final help = v.help;
    return InkWell(
      key: Key('controller.value.${v.name}'),
      onTap: () => setState(() => _open = !_open),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(v.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.small.copyWith(color: p.text)),
            ),
            const SizedBox(width: 12),
            Text('${v.text}${v.unit == null ? '' : ' ${v.unit}'}',
                style: t.small
                    .copyWith(color: p.text, fontWeight: FontWeight.w700)),
          ]),
          if (_open)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                  [
                    v.name,
                    if (v.raw != null) 'raw ${v.raw}',
                    if (help != null) help,
                  ].join(' · '),
                  key: Key('controller.value.${v.name}.detail'),
                  style: t.caption),
            ),
        ]),
      ),
    );
  }
}

// -------------------------------------------------------------- Changes --

/// How recently a reading must have changed to stay on the list. The default
/// (~5 s) is a couple of poll cycles; the owner can widen it while hunting a
/// register that only flips briefly.
const List<(Duration, String)> _kWindows = [
  (Duration(seconds: 5), '5s'),
  (Duration(seconds: 15), '15s'),
  (Duration(seconds: 60), '60s'),
];

/// A row is highlighted (flashes) for this long after it changes.
const Duration _kFlashFor = Duration(milliseconds: 1200);

/// The vendor group of unscaled ADC counts (phase currents, throttle/brake
/// AI, pin signals). They jitter every poll at rest, so they're hidden unless
/// the owner turns them on; otherwise they push a real 0↔1 flip off screen.
const String _kRawGroup = 'Raw Signal';

/// The diagnostic view: only the readings whose value is actively changing,
/// most-recently-changed first, so a physical input (brake, throttle, key,
/// gear, pedal) can be mapped to its register during bring-up.
///
/// It taps the same live source as the Live tab — the shared
/// [ControllerStore] poll (`watchLive`), not a second poll loop — and keeps a
/// [ControllerChangeTracker] of the previous value per reading. A light
/// ticker re-renders so the "Xs ago" ages, rows fade as they go quiet, and
/// they drop off once past the window; it polls nothing.
class _ChangesTab extends StatefulWidget {
  const _ChangesTab();

  @override
  State<_ChangesTab> createState() => _ChangesTabState();
}

class _ChangesTabState extends State<_ChangesTab> {
  final _tracker = ControllerChangeTracker();
  ControllerStore? _store;
  ControllerReadout? _lastIngested;
  Duration _window = _kWindows.first.$1;
  bool _showRaw = false;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // UI-only ticker: fade / "Xs ago" / expiry between the 2 s data polls.
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final s = context.dash.controllerStore;
    if (!identical(s, _store)) {
      _store?.unwatchLive();
      _store?.removeListener(_onStore);
      _tracker.reset();
      _lastIngested = null;
      _store = s
        ..watchLive()
        ..addListener(_onStore);
      _onStore();
    }
  }

  void _onStore() {
    final live = _store?.live;
    // Each poll makes a new readout; ignore notifications that are not a
    // fresh snapshot (e.g. a settings read notifying the same store).
    if (live != null && !identical(live, _lastIngested)) {
      _lastIngested = live;
      _tracker.ingest(live);
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _store?.unwatchLive();
    _store?.removeListener(_onStore);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final bus = context.bus;
    final dash = context.dash;
    final now = dash.now();
    final changes = [
      for (final c in _tracker.changesWithin(now, _window))
        if (_showRaw || c.current.group != _kRawGroup) c
    ];
    final link = bus.text(Keys.ctrlLink);
    final connected = link == 'connected';

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(
              connected
                  ? 'Readings that changed in the last ${_fmt(_window)}'
                  : 'Controller link: ${link ?? 'off'} — showing last seen',
              key: const Key('controller.changes.status'),
              style: t.caption.copyWith(
                  color: connected ? null : context.palette.warn)),
        ),
        const SizedBox(width: 12),
        FilterChip(
          key: const Key('controller.changes.raw'),
          label: const Text('Raw'),
          selected: _showRaw,
          onSelected: (v) => setState(() => _showRaw = v),
        ),
        const SizedBox(width: 8),
        SegmentedButton<Duration>(
          key: const Key('controller.changes.window'),
          showSelectedIcon: false,
          style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          segments: [
            for (final (d, l) in _kWindows)
              ButtonSegment(value: d, label: Text(l)),
          ],
          selected: {_window},
          onSelectionChanged: (v) => setState(() => _window = v.single),
        ),
      ]),
      const SizedBox(height: 12),
      Expanded(
        child: changes.isEmpty
            ? Center(
                child: Text(
                    connected
                        ? 'Waiting for a value to change…'
                        : 'Waiting for the controller…',
                    key: const Key('controller.changes.empty'),
                    style: t.body.copyWith(color: context.palette.textFaint)),
              )
            : ListView.builder(
                key: const Key('controller.changes.list'),
                itemCount: changes.length,
                itemBuilder: (context, i) =>
                    _ChangeRow(changes[i], now: now, window: _window),
              ),
      ),
    ]);
  }

  static String _fmt(Duration d) => '${d.inSeconds}s';
}

/// One changed reading: name, old → new (with unit), a flash while fresh, and
/// a fade + "Xs ago" as it goes quiet.
class _ChangeRow extends StatelessWidget {
  const _ChangeRow(this.change, {required this.now, required this.window});
  final ReadingChange change;
  final DateTime now;
  final Duration window;

  static String _text(ControllerValue v) =>
      '${v.text}${v.unit == null ? '' : ' ${v.unit}'}';

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final age = now.difference(change.changedAt);
    final ageMs = age.inMilliseconds;
    final fresh = ageMs < _kFlashFor.inMilliseconds;
    // 1.0 at the moment of change, fading to a floor as it nears the window.
    final frac = (ageMs / window.inMilliseconds).clamp(0.0, 1.0);
    final opacity = 1.0 - 0.65 * frac;
    final ageText = ageMs < 1000 ? 'now' : '${(ageMs / 1000).round()}s ago';
    final cur = change.current;

    return AnimatedContainer(
      key: Key('controller.changes.row.${change.name}'),
      duration: const Duration(milliseconds: 250),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: fresh ? p.accent.withValues(alpha: 0.18) : Colors.transparent,
        border: Border.all(color: fresh ? p.accent : p.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Opacity(
        opacity: opacity,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(cur.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.body.copyWith(color: p.text)),
            ),
            const SizedBox(width: 12),
            Text(ageText, style: t.caption),
          ]),
          const SizedBox(height: 2),
          Row(children: [
            Expanded(
              child: Text('${cur.name}  ·  ${_text(change.previous)} → ',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.small),
            ),
            Text(_text(cur),
                key: Key('controller.changes.row.${change.name}.value'),
                style: t.small
                    .copyWith(color: p.text, fontWeight: FontWeight.w700)),
          ]),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- Power --

class _PowerTab extends StatelessWidget {
  const _PowerTab();

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final m = dash.powerMonitor;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) => _power(context, dash, m),
    );
  }

  Widget _power(BuildContext context, DashController dash, PowerMonitor m) {
    final p = context.palette;
    final t = context.type;
    final trace = m.trace;
    final last = trace.isEmpty ? null : trace.last;
    final r = m.resistance;
    final rs = m.estimates;
    String? v(double? x, int d, String u) =>
        x == null ? null : '${x.toStringAsFixed(d)} $u';
    return ListView(children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        _Figure('Pack voltage', v(last?.volts, 2, 'V'),
            key: const Key('controller.power.volts')),
        _Figure('Current', v(last?.amps, 1, 'A'),
            key: const Key('controller.power.amps')),
        _Figure('Lowest voltage', v(m.minVolts, 2, 'V'),
            key: const Key('controller.power.min')),
        _Figure('Highest current', v(m.maxAmps, 1, 'A'),
            key: const Key('controller.power.max')),
        _Figure('Pack resistance',
            r == null ? null : '${r.milliohms.toStringAsFixed(0)} mΩ',
            key: const Key('controller.power.resistance')),
        if (r != null)
          _Figure('At rest (fit)', v(r.restVolts, 1, 'V'),
              key: const Key('controller.power.rest')),
      ]),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
          child: Text(
              m.since == null
                  ? ''
                  : 'Lowest and highest since '
                      '${shortDateText(m.since!, dash.now())}',
              style: t.caption),
        ),
        TextButton(
          key: const Key('controller.power.reset'),
          onPressed: m.resetExtremes,
          child: const Text('Reset'),
        ),
      ]),
      if (trace.length >= 2) ...[
        const SizedBox(height: 10),
        const SectionLabel('Pack voltage, last 2 minutes'),
        Sparkline(
            key: const Key('controller.power.voltTrace'),
            values: [for (final s in trace) s.volts],
            height: 90),
        const SizedBox(height: 10),
        const SectionLabel('Controller current, last 2 minutes'),
        Sparkline(
            key: const Key('controller.power.ampTrace'),
            values: [for (final s in trace) s.amps],
            color: p.warn,
            height: 90),
      ],
      if (rs.length >= 2) ...[
        const SizedBox(height: 10),
        const SectionLabel('Pack resistance this session (mΩ)'),
        Sparkline(
            key: const Key('controller.power.resistanceTrace'),
            values: [for (final e in rs) e.milliohms],
            height: 90),
      ],
      const SizedBox(height: 10),
      Text(
          'Resistance comes from how far the voltage drops as the current '
          'rises; it updates on every hard pull. About 30–40 mΩ is a healthy '
          'pack with good connections.',
          style: t.caption),
    ]);
  }
}

// ------------------------------------------------------------- Settings --

class _SettingsTab extends StatelessWidget {
  const _SettingsTab();

  @override
  Widget build(BuildContext context) {
    final store = context.dash.controllerStore;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => _settings(context, store),
    );
  }

  Widget _settings(BuildContext context, ControllerStore store) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final s = store.settings;
    final err = store.settingsError;
    final status = store.readingSettings
        ? 'Reading from the controller…'
        : s == null
            ? ''
            : 'Read ${shortDateText(s.readAt, dash.now())} · '
                '${s.values.length} settings';
    return ListView(children: [
      Row(children: [
        Expanded(
            child: Text(status,
                key: const Key('controller.settings.status'),
                style: t.caption)),
        FilledButton.icon(
          key: const Key('controller.settings.read'),
          onPressed: store.readingSettings ? null : store.readSettings,
          icon: const Icon(Icons.download_rounded, size: 22),
          label: Text(s == null ? 'Read' : 'Read again'),
        ),
      ]),
      if (err != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
              'Could not read the settings: '
              '${err.toString().replaceFirst('Bad state: ', '')}',
              key: const Key('controller.settings.error'),
              style: t.small.copyWith(color: p.warn)),
        ),
      if (s != null) ...[
        _BatteryProtection(s),
        const SizedBox(height: 8),
        for (final e in _ordered(s.byGroup))
          _Group(e.key, e.value,
              key: Key('controller.settings.group.${e.key}'),
              initiallyExpanded: false),
      ],
    ]);
  }

  /// Battery first: it is what the owner reads most.
  static List<MapEntry<String, List<ControllerValue>>> _ordered(
      Map<String, List<ControllerValue>> g) {
    final e = g.entries.toList();
    e.sort(
        (a, b) => (a.key == 'Battery' ? 0 : 1) - (b.key == 'Battery' ? 0 : 1));
    return e;
  }
}

/// The settings that decide when the controller cuts power on low voltage,
/// and what its charge gauge counts as empty and full.
class _BatteryProtection extends StatelessWidget {
  const _BatteryProtection(this.s);
  final ControllerReadout s;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final p = context.palette;
    String? f(String name) {
      final v = s[name];
      if (v == null) return null;
      return '${v.text}${v.unit == null ? '' : ' ${v.unit}'}';
    }

    final steps = <(String, String)>[
      for (var i = 0; i <= 6; i++)
        if (s['BatUNVDegradeVolt$i'] != null &&
            s['BatUNVDegradeCoeff$i'] != null)
          (f('BatUNVDegradeVolt$i')!, f('BatUNVDegradeCoeff$i')!),
    ];
    final facts = <(String, String?)>[
      ('Low-voltage cutback', f('BatUnderVoltageDeratingEnable')),
      ('Shuts down below', f('UnitUnderVoltTrip')),
      ('Nominal pack voltage', f('BatNomVoltage')),
      ('Gauge empty at', f('BatEmptyVolts')),
      ('Gauge full at', f('BatFullVolts')),
    ];
    final shown = [
      for (final x in facts)
        if (x.$2 != null) x
    ];
    if (steps.isEmpty && shown.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: const Key('controller.settings.battery'),
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionLabel('Battery protection'),
        for (final (label, value) in shown) FactRow(label: label, value: value),
        if (steps.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Power allowed as the pack voltage falls',
              style: t.caption.copyWith(fontWeight: FontWeight.w700)),
          for (final (volts, pct) in steps)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Expanded(
                    child: Text('at $volts',
                        style: t.small.copyWith(color: p.text))),
                Text(pct,
                    style: t.small
                        .copyWith(color: p.text, fontWeight: FontWeight.w700)),
              ]),
            ),
        ],
      ]),
    );
  }
}

// ----------------------------------------------------------------- Info --

class _InfoTab extends StatelessWidget {
  const _InfoTab();

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final i = context.dash.controllerStore.info;
    final km = bus.number(Keys.ctrlOdometerKm);
    final h = bus.number(Keys.ctrlOperatingHours);
    final rows = <(String, String?)>[
      ('Link', bus.text(Keys.ctrlLink)),
      ('Key-on hours', h?.toStringAsFixed(2)),
      (
        'Odometer',
        km == null ? null : '${(km / 1.609344).toStringAsFixed(1)} mi'
      ),
      if (i != null) ...[
        ('Parameter table', i.table),
        ('Firmware', '${i.fwId}.${i.fwVer}'),
        ('Software', '${i.swId}.${i.swVer}'),
        ('Frame', '${i.frameId}'),
        ('Configuration', '${i.configId}'),
        ('Motor', '${i.motId} (type ${i.motType})'),
      ],
    ];
    return ListView(children: [
      for (var k = 0; k < rows.length; k++)
        if (rows[k].$2 != null)
          FactRow(
              key: Key('controller.info.$k'),
              label: rows[k].$1,
              value: rows[k].$2,
              last: k == rows.length - 1),
    ]);
  }
}

/// Home widget: the pack as the controller sees it. Small: voltage and
/// current now, lowest voltage. Wide adds the pack resistance.
class ControllerPowerWidget extends StatelessWidget {
  const ControllerPowerWidget({super.key, required this.size});
  final WidgetSize size;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final m = dash.powerMonitor;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        final bus = context.bus;
        final v = bus.number(Keys.packVoltage);
        final a = dash.profile.packSign(bus.number(Keys.packCurrent));
        final r = m.resistance;
        final lines = [
          glanceLine(
              context, a == null ? '— A' : '${a.toStringAsFixed(0)} A now',
              key: const Key('widget.controller.amps')),
          if (m.minVolts != null)
            glanceLine(context, 'Lowest ${m.minVolts!.toStringAsFixed(1)} V',
                key: const Key('widget.controller.min')),
        ];
        return Glance(
          label: 'Pack',
          figure: v == null ? '—' : '${v.toStringAsFixed(1)} V',
          figureKey: const Key('widget.controller.volts'),
          stale: bus.stale(Keys.packVoltage),
          lines: lines,
          side: size == WidgetSize.wide && r != null
              ? Glance.column([
                  glanceLine(context,
                      'Resistance ${r.milliohms.toStringAsFixed(0)} mΩ',
                      key: const Key('widget.controller.resistance')),
                ])
              : null,
        );
      },
    );
  }
}

/// Which controller this is, under the title.
class _Identity extends StatelessWidget {
  const _Identity();

  @override
  Widget build(BuildContext context) {
    final i = context.dash.controllerStore.info;
    final parts = [
      'EXCAR motor controller',
      if (i != null) ...[
        'firmware ${i.fwId}.${i.fwVer}',
        'table ${i.table}',
      ],
    ];
    return Text(parts.join(' · '),
        key: const Key('controller.identity'), style: context.type.caption);
  }
}
