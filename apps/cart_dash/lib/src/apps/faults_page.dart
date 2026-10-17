import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../shell/pane.dart';

/// Settings > Faults: active faults/alarms first, with name, effect and
/// remedy from the controller's fault table; the stored history on
/// request, in ring-slot order with approximate times. The history's
/// analog snapshot (rpm, currents, voltage, temperatures) is unverified and
/// never shown.
class FaultsPage extends StatefulWidget {
  const FaultsPage({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  State<FaultsPage> createState() => _FaultsPageState();
}

class _FaultsPageState extends State<FaultsPage> {
  Future<FaultCatalog>? _catalog;
  Future<FaultHistoryView>? _history;
  DashBackend? _for;

  void _bind(DashController dash) {
    if (_for != dash.backend) {
      _for = dash.backend;
      _catalog = dash.backend.faultCatalog();
      _history = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    _bind(dash);
    final bus = context.bus;
    final faults = [for (final c in bus.list(Keys.faultCodes)) c as int];
    final alarms = [for (final c in bus.list(Keys.alarmCodes)) c as int];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Faults', back: true, onBack: widget.onBack),
      Expanded(
        child: FutureBuilder<FaultCatalog>(
          future: _catalog,
          builder: (context, snap) {
            final cat = snap.data;
            return ListView(children: [
              _Active(
                  faults: faults,
                  alarms: alarms,
                  catalog: cat,
                  stale: bus.stale(Keys.faultCodes)),
              const SizedBox(height: 18),
              _History(
                future: _history,
                onRead: () {
                  final f = dash.backend.readFaultHistory();
                  setState(() {
                    _history = f;
                  });
                },
              ),
              if (cat != null)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text('Fault table ${cat.table}',
                      style: context.type.caption
                          .copyWith(color: context.palette.textFaint)),
                ),
            ]);
          },
        ),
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
  });

  final List<int> faults;
  final List<int> alarms;
  final FaultCatalog? catalog;
  final bool stale;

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
          _FaultCard(code: c, info: catalog?[c], alarm: false),
        for (final c in alarms)
          _FaultCard(code: c, info: catalog?[c], alarm: true),
      ],
    ]);
  }
}

class _FaultCard extends StatelessWidget {
  const _FaultCard(
      {required this.code, required this.info, required this.alarm});
  final int code;
  final FaultInfo? info;
  final bool alarm;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final c = alarm ? p.warn : p.fault;
    return Padding(
      key: Key('faults.active.$code'),
      padding: const EdgeInsets.only(top: 6, bottom: 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(alarm ? Icons.warning_rounded : Icons.error_rounded,
              color: c, size: 26),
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
                  if (info?.effect != null)
                    faultDisplayName(info!.effect!
                        .replaceAll('\n', ' ')
                        .replaceAll(RegExp(r';\s*$'), '')
                        .trim()),
                ].join(' · '),
                style: t.caption),
            if (info?.remedy != null) ...[
              const SizedBox(height: 4),
              Text(info!.remedy!, style: t.small.copyWith(color: p.text)),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _History extends StatelessWidget {
  const _History({required this.future, required this.onRead});
  final Future<FaultHistoryView>? future;
  final VoidCallback onRead;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget body;
    if (future == null) {
      body =
          Text('Read the stored history from the controller.', style: t.small);
    } else {
      body = FutureBuilder<FaultHistoryView>(
        future: future,
        builder: (context, snap) {
          if (snap.hasError) {
            return Text(
                'Could not read the history: '
                '${snap.error.toString().replaceFirst('Bad state: ', '')}',
                style: t.small.copyWith(color: p.warn));
          }
          final h = snap.data;
          if (h == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (h.faults.isEmpty && h.alarms.isEmpty) {
            return Text('History is empty', style: t.small);
          }
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (h.faults.isNotEmpty) const _Heading('Faults'),
                for (final e in h.faults) _HistoryRow(e),
                if (h.alarms.isNotEmpty) const _Heading('Alarms'),
                for (final e in h.alarms) _HistoryRow(e),
              ]);
        },
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Divider(height: 1, color: p.line),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SectionLabel('History'),
            Text(
                'Oldest first, by ring slot. Times are controller runtime '
                'and approximate.',
                style: t.caption),
          ]),
        ),
        const SizedBox(width: 12),
        FilledButton.icon(
          key: const Key('faults.readHistory'),
          onPressed: onRead,
          icon: const Icon(Icons.download_rounded, size: 22),
          label: Text(future == null ? 'Read' : 'Read again'),
        ),
      ]),
      const SizedBox(height: 10),
      body,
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
  const _HistoryRow(this.e);
  final FaultHistoryEntry e;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Padding(
      key: Key('faults.history.${e.alarm ? 'a' : 'f'}${e.order}'),
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Icon(
            e.alarm ? Icons.warning_amber_rounded : Icons.error_outline_rounded,
            size: 20,
            color: e.alarm ? p.warn : p.fault),
        const SizedBox(width: 8),
        Expanded(
          child: Text(faultDisplayName(e.name),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.small.copyWith(color: p.text)),
        ),
        // Fixed time column with a gap, so a long name never runs into it.
        const SizedBox(width: 12),
        SizedBox(
          width: 168,
          child: Text(e.approxRuntime,
              textAlign: TextAlign.right,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: t.caption),
        ),
      ]),
    );
  }
}
