import 'dart:async';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../settings.dart';
import '../shell/pane.dart';
import 'system_time.dart';
import 'wall_clock.dart';

/// Settings › Time & date: the zone the dash shows time in (searchable IANA
/// list, US zones first), 12/24-hour, and, where the unit allows it, setting
/// the head unit's own system zone. The dash's zone is Cart Dash's own
/// setting, so the clock is right even when the system zone is not.
class TimePage extends StatefulWidget {
  const TimePage({super.key, required this.onBack, this.system});
  final VoidCallback onBack;

  /// The head unit's clock settings; null hides the System section
  /// (Mac dev, tests).
  final SystemTime? system;

  @override
  State<TimePage> createState() => _TimePageState();
}

class _TimePageState extends State<TimePage> {
  final _query = TextEditingController();
  Timer? _tick;
  SystemTimeStatus? _sys;
  bool _busy = false;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() {});
    });
    _query.addListener(() => setState(() {}));
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final s = await widget.system?.status();
    if (mounted && s != null) setState(() => _sys = s);
  }

  Future<void> _setSystem(String id) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final r = await widget.system!.setZone(id);
    await _refresh();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _messageIsError = !r.ok;
      _message = !r.ok
          ? (r.error ?? 'The head unit refused the change.')
          : r.needsRestart
              ? 'System zone set to $id. Other apps and the system status '
                  'bar follow after the head unit restarts.'
              : 'System zone set to $id.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.dash.settings;
    final now = context.dash.now();
    final q = _query.text.trim().toLowerCase();
    final common = [for (final (id, _) in kCommonZones) id];
    final matches = q.isEmpty
        ? common
        : [
            for (final id in allZoneIds())
              if (id.toLowerCase().contains(q) ||
                  id.toLowerCase().replaceAll('_', ' ').contains(q) ||
                  zoneLabel(id).toLowerCase().contains(q))
                id
          ];
    final header = <Widget>[
      _Now(now: now, settings: s),
      const SizedBox(height: 16),
      Row(children: [
        Expanded(
          child: Text('24-hour clock',
              style: context.type.body.copyWith(fontWeight: FontWeight.w600)),
        ),
        Switch(
          key: const Key('time.24h'),
          value: s.use24h,
          onChanged: (v) => s.use24h = v,
        ),
      ]),
      if (widget.system != null) ...[
        const SizedBox(height: 18),
        _systemSection(context, s, now),
      ],
      const SizedBox(height: 18),
      const SectionLabel('Time zone'),
      TextField(
        key: const Key('time.search'),
        controller: _query,
        decoration: const InputDecoration(
          labelText: 'Search zones (city or region)',
          prefixIcon: Icon(Icons.search_rounded),
        ),
      ),
      const SizedBox(height: 12),
      if (q.isEmpty) ...[
        _ZoneRow(
            id: s.gpsTimeZone,
            auto: true,
            selected: s.autoTimeZone,
            now: now,
            onTap: () => s.autoTimeZone = true),
        _ZoneRow(
            id: null,
            selected: !s.autoTimeZone && s.timeZone == null,
            now: now,
            onTap: () => s.pickTimeZone(null)),
      ],
      if (q.isEmpty &&
          !s.autoTimeZone &&
          s.timeZone != null &&
          !common.contains(s.timeZone))
        _ZoneRow(id: s.timeZone, selected: true, now: now, onTap: () {}),
      if (matches.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('No zone matches "${_query.text.trim()}".',
              key: const Key('time.noMatch'), style: context.type.small),
        ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Time & date', back: true, onBack: widget.onBack),
      const SizedBox(height: 8),
      Expanded(
        child: ListView.builder(
          key: const Key('time.list'),
          itemCount: header.length + matches.length,
          itemBuilder: (context, i) {
            if (i < header.length) return header[i];
            final id = matches[i - header.length];
            return _ZoneRow(
                id: id,
                selected: !s.autoTimeZone && s.timeZone == id,
                now: now,
                onTap: () => s.pickTimeZone(id));
          },
        ),
      ),
    ]);
  }

  Widget _systemSection(BuildContext context, DashSettings s, DateTime now) {
    final p = context.palette;
    final t = context.type;
    final sys = _sys;
    final sysZone = sys?.zone;
    final utc = (sys?.utc ?? now).toUtc();
    final utcText = '${utc.hour.toString().padLeft(2, '0')}:'
        '${utc.minute.toString().padLeft(2, '0')} UTC';
    String sysLine;
    if (sysZone == null) {
      sysLine = 'Head unit zone unknown · $utcText';
    } else {
      final c = WallClock(zoneId: sysZone, use24h: s.use24h);
      sysLine = '$sysZone (${c.abbreviation(utc)}, '
          '${utcOffsetText(c.offset(utc))}) · $utcText';
    }
    final want = s.effectiveTimeZone;
    final mismatch = want != null && sysZone != null && want != sysZone;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SectionLabel('Head unit'),
      Text(sysLine, key: const Key('time.system'), style: t.small),
      if (sys?.autoTime != null || sys?.autoTimeZone != null)
        Text(
            'Automatic time ${sys?.autoTime ?? false ? 'on' : 'off'} · '
            'automatic zone ${sys?.autoTimeZone ?? false ? 'on' : 'off'} '
            '(needs a SIM; none here)',
            style: t.caption),
      if (mismatch) ...[
        const SizedBox(height: 8),
        Text(
            'Cart Dash shows ${zoneLabel(want)} time either way. Setting the '
            'system zone fixes other apps too; they follow after the head '
            'unit restarts.',
            style: t.caption),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            key: const Key('time.setSystem'),
            style: FilledButton.styleFrom(minimumSize: const Size(64, 64)),
            onPressed: _busy ? null : () => _setSystem(want),
            child: Text(
                _busy ? 'Setting…' : 'Set system zone to ${zoneLabel(want)}'),
          ),
        ),
      ],
      if (_message != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_message!,
              key: const Key('time.message'),
              style: t.small.copyWith(color: _messageIsError ? p.warn : null)),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const Key('time.androidSettings'),
          style: TextButton.styleFrom(minimumSize: const Size(64, 64)),
          onPressed: () => widget.system!.openDateSettings(),
          child: const Text('Android date & time settings'),
        ),
      ),
    ]);
  }
}

/// The time as the dash shows it, with its zone.
class _Now extends StatelessWidget {
  const _Now({required this.now, required this.settings});
  final DateTime now;
  final DashSettings settings;

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = displayClock;
    final w = c.wall(now);
    final zone = settings.effectiveTimeZone;
    final zoneText = zone == null
        ? 'System zone · ${c.abbreviation(now)}'
        : '${zoneLabel(zone)} · ${c.abbreviation(now)} '
            '(${utcOffsetText(c.offset(now))})';
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text(c.time(now), key: const Key('time.now'), style: t.numberXL),
      if (!c.use24h)
        Padding(
          padding: const EdgeInsets.only(left: 6, bottom: 6),
          child: Text(w.hour < 12 ? 'AM' : 'PM', style: t.unit),
        ),
      const SizedBox(width: 16),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                '${_days[w.weekday - 1]} ${_months[w.month - 1]} ${w.day}, '
                '${w.year}',
                style: t.body.copyWith(fontWeight: FontWeight.w600)),
            Text(zoneText,
                key: const Key('time.zone'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.small),
          ]),
        ),
      ),
    ]);
  }
}

/// One zone: name, IANA id and current offset; tick when chosen.
/// [id] null = "Use the head unit's zone".
class _ZoneRow extends StatelessWidget {
  const _ZoneRow(
      {required this.id,
      this.auto = false,
      required this.selected,
      required this.now,
      required this.onTap});
  final String? id;

  /// The "Automatic (GPS)" row: [id] is the zone GPS last gave, if any.
  final bool auto;
  final bool selected;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final id = this.id;
    final c = WallClock(zoneId: id);
    final title = auto
        ? 'Automatic (GPS)'
        : (id == null ? 'Head unit zone' : zoneLabel(id));
    final sub = auto
        ? (id == null
            ? "From the cart's position, once GPS and the internet have "
                'found it'
            : '${zoneLabel(id)} · ${utcOffsetText(c.offset(now))} · '
                'also sets the head unit')
        : id == null
            ? 'Follow the system setting'
            : '$id · ${utcOffsetText(c.offset(now))}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: CartTile(
        key: Key(auto ? 'time.zone.auto' : 'time.zone.${id ?? 'system'}'),
        semanticLabel: title,
        selected: selected,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        onTap: onTap,
        child: SizedBox(
          height: 64,
          child: Row(children: [
            Expanded(
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.body.copyWith(fontWeight: FontWeight.w600)),
                    Text(sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.caption),
                  ]),
            ),
            Text(c.time(now), style: t.small),
            const SizedBox(width: 10),
            Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: selected ? p.accent : p.textFaint),
          ]),
        ),
      ),
    );
  }
}
