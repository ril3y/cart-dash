import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../faults/expected_alarms.dart';
import '../faults/fault_log.dart';
import '../format.dart';
import '../shell/pane.dart';

/// A snapshot under this fraction of the resting voltage while current
/// flows is the supply dropping out, not a sag (fault details).
const double kDropoutFraction = .5;

/// Records this soon after a dropout belong to the same event.
const Duration kDropoutWindow = Duration(seconds: 10);

/// Settings › Faults: active faults and alarms, then the controller's
/// stored history (cached, read again automatically on connect and when a
/// new fault appears). Tapping any of them opens [FaultDetail]: what it
/// means, what to check, the controller's snapshot from that moment, the
/// lifetime count, and the mileage when the dash can tell it.
class FaultsPage extends StatefulWidget {
  const FaultsPage({super.key, this.onBack});

  /// Back to where it was opened from; null when embedded as a tab (no
  /// header).
  final VoidCallback? onBack;

  @override
  State<FaultsPage> createState() => _FaultsPageState();
}

/// What the detail view shows: a history record, or an active code.
typedef _Selection = ({FaultHistoryEntry? entry, int code, bool alarm});

class _FaultsPageState extends State<FaultsPage> {
  _Selection? _selected;

  @override
  Widget build(BuildContext context) {
    final log = context.dash.faultLog;
    return ListenableBuilder(
      listenable: log,
      builder: (context, _) {
        final sel = _selected;
        if (sel != null) {
          return FaultDetail(
            entry: sel.entry,
            code: sel.code,
            alarm: sel.alarm,
            log: log,
            onBack: () => setState(() => _selected = null),
          );
        }
        return _List(
          log: log,
          onBack: widget.onBack,
          onOpen: (s) => setState(() => _selected = s),
        );
      },
    );
  }
}

class _List extends StatelessWidget {
  const _List({required this.log, required this.onBack, required this.onOpen});
  final FaultLog log;
  final VoidCallback? onBack;
  final ValueChanged<_Selection> onOpen;

  @override
  Widget build(BuildContext context) {
    final bus = context.bus;
    final cat = log.catalog;
    final faults = [for (final c in bus.list(Keys.faultCodes)) c as int];
    final alarms = [for (final c in bus.list(Keys.alarmCodes)) c as int];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (onBack != null)
        PaneHeader(title: 'Faults', back: true, onBack: onBack),
      Expanded(
        child: ListView(children: [
          _Active(
              faults: faults,
              alarms: alarms,
              catalog: cat,
              stale: bus.stale(Keys.faultCodes),
              onOpen: (code, alarm) =>
                  onOpen((entry: null, code: code, alarm: alarm))),
          const SizedBox(height: 18),
          _History(
              log: log,
              onOpen: (e) => onOpen((entry: e, code: e.code, alarm: e.alarm))),
          if (cat != null)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text('Fault table ${cat.table}',
                  style: context.type.caption
                      .copyWith(color: context.palette.textFaint)),
            ),
        ]),
      ),
    ]);
  }
}

class _Active extends StatelessWidget {
  const _Active({
    required this.faults,
    required this.alarms,
    required this.catalog,
    required this.stale,
    required this.onOpen,
  });

  final List<int> faults;
  final List<int> alarms;
  final FaultCatalog? catalog;
  final bool stale;
  final void Function(int code, bool alarm) onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final none = faults.isEmpty && alarms.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionLabel('Active now',
          trailing: stale ? Text('last known', style: t.caption) : null),
      if (none)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Icon(Icons.check_circle_outline_rounded, size: 28, color: p.charge),
            const SizedBox(width: 12),
            Text('No active faults or alarms',
                key: const Key('faults.none'), style: t.body),
          ]),
        )
      else ...[
        for (final c in faults)
          _FaultCard(
              code: c,
              info: catalog?[c],
              alarm: false,
              onTap: () => onOpen(c, false)),
        for (final c in alarms)
          _FaultCard(
              code: c,
              info: catalog?[c],
              alarm: true,
              expected: alarmExpectedReason(catalog?[c], context.bus),
              onTap: () => onOpen(c, true)),
      ],
    ]);
  }
}

String _effectLine(String effect) => faultDisplayName(
    effect.replaceAll('\n', ' ').replaceAll(RegExp(r';\s*$'), '').trim());

class _FaultCard extends StatelessWidget {
  const _FaultCard({
    required this.code,
    required this.info,
    required this.alarm,
    required this.onTap,
    this.expected,
  });
  final int code;
  final FaultInfo? info;
  final bool alarm;
  final VoidCallback onTap;

  /// Why this alarm is expected right now (shown calm, with this note).
  final String? expected;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final calm = expected != null;
    final c = calm ? p.textDim : (alarm ? p.warn : p.fault);
    return InkWell(
      key: Key('faults.active.$code'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
                calm
                    ? Icons.info_outline_rounded
                    : (alarm ? Icons.warning_rounded : Icons.error_rounded),
                color: c,
                size: 26),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(info == null ? 'Code $code' : faultDisplayName(info!.name),
                  style: t.body.copyWith(fontWeight: FontWeight.w700)),
              Text(
                  [
                    alarm ? 'Alarm $code' : 'Fault $code',
                    if (info?.effect != null) _effectLine(info!.effect!),
                  ].join(' · '),
                  style: t.caption),
              if (calm) ...[
                const SizedBox(height: 4),
                Text(expected!,
                    key: Key('faults.expected.$code'),
                    style: t.small.copyWith(color: p.text)),
              ] else if (info?.remedy != null) ...[
                const SizedBox(height: 4),
                Text(info!.remedy!, style: t.small.copyWith(color: p.text)),
              ],
            ]),
          ),
          Icon(Icons.chevron_right_rounded, color: p.textFaint, size: 28),
        ]),
      ),
    );
  }
}

class _History extends StatelessWidget {
  const _History({required this.log, required this.onOpen});
  final FaultLog log;
  final ValueChanged<FaultHistoryEntry> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final h = log.history;
    final err = log.error;
    final status = log.reading
        ? 'Reading from the controller…'
        : h == null
            ? 'Not read yet. It is read automatically when the controller '
                'connects.'
            : 'Read ${shortDateText(h.readAt, dash.now())} · oldest first. '
                'Times are key-on hours, approximate.';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Divider(height: 1, color: p.line),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SectionLabel('History'),
            Text(status, key: const Key('faults.status'), style: t.caption),
          ]),
        ),
        const SizedBox(width: 12),
        FilledButton.icon(
          key: const Key('faults.readHistory'),
          onPressed: log.reading ? null : log.read,
          icon: const Icon(Icons.download_rounded, size: 22),
          label: Text(h == null ? 'Read' : 'Read again'),
        ),
      ]),
      if (err != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
              'Could not read the history: '
              '${err.toString().replaceFirst('Bad state: ', '')}'
              '${h == null ? '' : ' (showing the last read)'}',
              key: const Key('faults.error'),
              style: t.small.copyWith(color: p.warn)),
        ),
      const SizedBox(height: 10),
      if (h != null && h.faults.isEmpty && h.alarms.isEmpty)
        Text('History is empty', style: t.small),
      if (h != null) ...[
        if (h.faults.isNotEmpty) const _Heading('Faults'),
        for (final e in h.faults)
          _HistoryRow(e, log: log, onTap: () => onOpen(e)),
        if (h.alarms.isNotEmpty) const _Heading('Alarms'),
        for (final e in h.alarms)
          _HistoryRow(e, log: log, onTap: () => onOpen(e)),
      ],
    ]);
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 2),
        child: Text(text,
            style: context.type.caption.copyWith(fontWeight: FontWeight.w700)),
      );
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow(this.e, {required this.log, required this.onTap});
  final FaultHistoryEntry e;
  final FaultLog log;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final s = e.snapshot;
    final mi = log.mileageAt(e.runtimeSeconds);
    final right = [
      if (s != null) '${s.packVolts.toStringAsFixed(1)} V',
      if (mi != null) '${mi.exact ? '' : '~'}${mi.miles.toStringAsFixed(1)} mi',
      e.approxRuntime,
    ].join(' · ');
    return InkWell(
      key: Key('faults.history.${e.alarm ? 'a' : 'f'}${e.order}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Icon(
              e.alarm
                  ? Icons.warning_amber_rounded
                  : Icons.error_outline_rounded,
              size: 22,
              color: e.alarm ? p.warn : p.fault),
          const SizedBox(width: 8),
          Expanded(
            child: Text(faultDisplayName(e.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.small.copyWith(color: p.text)),
          ),
          const SizedBox(width: 12),
          Text(right,
              textAlign: TextAlign.right,
              maxLines: 1,
              softWrap: false,
              style: t.caption),
          Icon(Icons.chevron_right_rounded, color: p.textFaint, size: 26),
        ]),
      ),
    );
  }
}

/// One fault or alarm in detail.
class FaultDetail extends StatelessWidget {
  const FaultDetail({
    super.key,
    required this.entry,
    required this.code,
    required this.alarm,
    required this.log,
    required this.onBack,
  });

  /// The history record; null for an active code with no record yet.
  final FaultHistoryEntry? entry;
  final int code;
  final bool alarm;
  final FaultLog log;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final e = entry;
    final info = e?.info ?? log.catalog?[code];
    final count = e == null ? null : log.history?.countFor(e);
    final s = e?.snapshot;
    final mi = e == null ? null : log.mileageAt(e.runtimeSeconds);
    final ev = e == null ? null : log.eventFor(e);
    final title = info == null ? 'Code $code' : faultDisplayName(info.name);
    final sag = (e == null || s == null) ? null : _sag(e, s, context);

    Widget section(String label, List<Widget> body) => Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionLabel(label),
                const SizedBox(height: 4),
                ...body
              ]),
        );
    Widget line(String text, {Key? key}) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(text, key: key, style: t.body.copyWith(color: p.text)),
        );

    String? eventLine(FaultEvent ev) {
      final parts = [
        'Seen by the dash ${shortDateText(ev.at, dash.now())}',
        if (ev.mph != null) 'at ${ev.mph!.abs().toStringAsFixed(0)} mph',
        if (ev.lat != null && ev.lon != null)
          '${ev.lat!.toStringAsFixed(5)}, ${ev.lon!.toStringAsFixed(5)}',
      ];
      return parts.join(' · ');
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: title, back: true, onBack: onBack),
      Expanded(
        child: ListView(children: [
          Text(
              [
                alarm ? 'Alarm $code' : 'Fault $code',
                if (e != null && e.subcode != 0) 'subcode ${e.subcode}',
                if (count != null)
                  count == 1
                      ? 'happened once'
                      : 'happened $count times in total',
              ].join(' · '),
              key: const Key('fault.detail.kind'),
              style: t.caption),
          if (e != null)
            section('When', [
              line('Key-on time ${runtimeHms(e.runtimeSeconds)} '
                  '(approximate)'),
              if (mi != null)
                line(
                    '${mi.exact ? 'At' : 'About'} '
                    '${mi.miles.toStringAsFixed(1)} mi on the odometer',
                    key: const Key('fault.detail.mileage')),
              if (ev != null)
                line(eventLine(ev)!, key: const Key('fault.detail.event')),
            ]),
          if (e != null && s != null)
            section('At that moment', [
              Wrap(spacing: 10, runSpacing: 10, children: [
                _Figure('Pack voltage', '${s.packVolts.toStringAsFixed(2)} V',
                    key: const Key('fault.detail.volts')),
                _Figure('Pack current', '${s.packAmps.toStringAsFixed(1)} A',
                    key: const Key('fault.detail.amps')),
                _Figure('Motor speed', '${s.motorRpm.abs().round()} rpm',
                    key: const Key('fault.detail.rpm'),
                    sub: s.motorRpm < 0
                        ? 'backward'
                        : (s.motorRpm > 0 ? 'forward' : null)),
                _Figure('Motor current', '${s.motorAmps.toStringAsFixed(1)} A'),
                _Figure('Motor', '${s.motorTempC} °C'),
                _Figure('Controller', '${s.igbtTempC} °C'),
              ]),
            ]),
          if (sag != null)
            section('Voltage drop', [
              line(sag, key: const Key('fault.detail.sag')),
            ]),
          if (info?.effect != null)
            section(
                'What the controller does', [line(_effectLine(info!.effect!))]),
          if (info?.remedy != null)
            section('What to check', [line(info!.remedy!)]),
        ]),
      ),
    ]);
  }

  /// "From 50.4 V resting to 38.97 V at 180 A …", when the record shows a
  /// real draw and a resting voltage is known.
  String? _sag(FaultHistoryEntry e, FaultSnapshot s, BuildContext context) {
    if (s.packAmps < 20) return null;
    final (rest, from) = _restVolts(e, context);
    if (rest == null) return null;
    final amps = s.packAmps.toStringAsFixed(0);
    if (s.packVolts < rest * kDropoutFraction) {
      // Near zero while current flows is no sag: no pack does that while
      // delivering 150 A (the K706 cart's 0.87 V @ 157.5 A, 74:52:39).
      return 'From ${rest.toStringAsFixed(1)} V resting ($from) to '
          '${s.packVolts.toStringAsFixed(2)} V at $amps A. That is not a '
          'voltage sag: a pack cannot fall that far while it delivers '
          'current. Its supply to the controller dropped out under load: '
          "the battery's BMS cutting off, a main fuse or disconnect "
          'opening, or a main cable losing contact.';
    }
    final after = _afterDropout(e, rest);
    if (after != null) {
      return '${after.$1} s after a dropout to '
          '${after.$2.toStringAsFixed(2)} V: the same event, with the '
          'supply still coming back, so no resistance can be read from it.';
    }
    final r = s.resistanceOhms(rest);
    if (r == null) return null;
    final mohm = r * 1000;
    return 'From ${rest.toStringAsFixed(1)} V resting ($from) to '
        '${s.packVolts.toStringAsFixed(2)} V at $amps A: a drop of '
        '${(rest - s.packVolts).toStringAsFixed(1)} V, about '
        '${mohm.toStringAsFixed(0)} mΩ across the pack and its cables. '
        'A healthy pack with good connections is roughly 30–40 mΩ; much '
        'higher points to a weak battery or a loose or corroded '
        'connection. A partly discharged pack also reads higher.';
  }

  /// A record at most [kDropoutWindow] before [e] that read a dropout:
  /// (seconds before, its voltage).
  (int, double)? _afterDropout(FaultHistoryEntry e, double rest) {
    final h = log.history;
    for (final o in [...?h?.faults, ...?h?.alarms]) {
      final os = o.snapshot;
      if (identical(o, e) || os == null || os.packAmps < 20) continue;
      final dt = e.runtimeSeconds - o.runtimeSeconds;
      if (dt < 0 || dt > kDropoutWindow.inSeconds) continue;
      if (os.packVolts < rest * kDropoutFraction) return (dt, os.packVolts);
    }
    return null;
  }

  /// A resting pack voltage near [e]: the latest earlier record in the
  /// history with no current (within an hour of key-on time), else the
  /// live pack voltage while parked with no current.
  (double?, String) _restVolts(FaultHistoryEntry e, BuildContext context) {
    final h = log.history;
    FaultHistoryEntry? best;
    for (final o in [...?h?.faults, ...?h?.alarms]) {
      final os = o.snapshot;
      if (os == null || os.packAmps.abs() > 5 || os.packVolts < 10) continue;
      final dt = e.runtimeSeconds - o.runtimeSeconds;
      if (dt < 0 || dt > 3600) continue;
      if (best == null || o.runtimeSeconds > best.runtimeSeconds) best = o;
    }
    if (best != null) {
      return (
        best.snapshot!.packVolts,
        'at ${runtimeHms(best.runtimeSeconds)} key-on'
      );
    }
    final bus = context.bus;
    final v = bus.stale(Keys.packVoltage) ? null : bus.number(Keys.packVoltage);
    final a = bus.number(Keys.packCurrent);
    if (v != null && !bus.moving && (a == null || a.abs() < 5)) {
      return (v, 'parked now');
    }
    return (null, '');
  }
}

class _Figure extends StatelessWidget {
  const _Figure(this.label, this.value, {super.key, this.sub});
  final String label;
  final String value;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Container(
      width: 200,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
          border: Border.all(color: p.line),
          borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: t.caption),
        Text(value,
            style: t.body.copyWith(color: p.text, fontWeight: FontWeight.w700)),
        if (sub != null) Text(sub!, style: t.caption),
      ]),
    );
  }
}
