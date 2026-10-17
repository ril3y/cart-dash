import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../backend.dart';
import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';

/// Faults: active faults/alarms with name, effect and remedy from the
/// controller's fault table; the stored history on request, in ring-slot
/// order with approximate times. The history's analog snapshot (rpm,
/// currents, voltage, temperatures) is unverified and never shown.
class FaultsScreen extends StatefulWidget {
  const FaultsScreen({super.key});

  @override
  State<FaultsScreen> createState() => _FaultsScreenState();
}

class _FaultsScreenState extends State<FaultsScreen> {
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
    return FutureBuilder<FaultCatalog>(
      future: _catalog,
      builder: (context, snap) {
        final cat = snap.data;
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: _ActivePanel(
                faults: faults,
                alarms: alarms,
                catalog: cat,
                stale: bus.stale(Keys.faultCodes)),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: _HistoryPanel(
              future: _history,
              onRead: () {
                final f = dash.backend.readFaultHistory();
                setState(() {
                  _history = f;
                });
              },
            ),
          ),
        ]);
      },
    );
  }
}

class _ActivePanel extends StatelessWidget {
  const _ActivePanel({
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
    return CartPanel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('Active now', style: t.label),
          const Spacer(),
          if (stale) Text('last known', style: t.caption),
        ]),
        const SizedBox(height: 12),
        if (none)
          Expanded(
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.verified_rounded, size: 56, color: p.charge),
                const SizedBox(height: 10),
                Text('No active faults',
                    key: const Key('faults.none'), style: t.title),
                Text('or alarms', style: t.small),
              ]),
            ),
          )
        else
          Expanded(
            child: ListView(children: [
              for (final c in faults)
                _FaultCard(code: c, info: catalog?[c], alarm: false),
              for (final c in alarms)
                _FaultCard(code: c, info: catalog?[c], alarm: true),
            ]),
          ),
        if (catalog != null)
          Text('Fault table ${catalog!.table}',
              style: t.caption.copyWith(color: p.textFaint)),
      ]),
    );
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
    return Container(
      key: Key('faults.active.$code'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.withValues(alpha: .5)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(alarm ? Icons.warning_amber_rounded : Icons.error_rounded,
              color: c, size: 24),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
                info == null ? 'Code $code' : faultDisplayName(info!.name),
                style: t.body.copyWith(fontWeight: FontWeight.w600)),
          ),
          Text(alarm ? 'Alarm $code' : 'Fault $code', style: t.caption),
        ]),
        if (info?.effect != null) ...[
          const SizedBox(height: 4),
          Text(info!.effect!.replaceAll('\n', ' '), style: t.caption),
        ],
        if (info?.remedy != null) ...[
          const SizedBox(height: 6),
          Text(info!.remedy!, style: t.small.copyWith(color: p.text)),
        ],
      ]),
    );
  }
}

class _HistoryPanel extends StatelessWidget {
  const _HistoryPanel({required this.future, required this.onRead});
  final Future<FaultHistoryView>? future;
  final VoidCallback onRead;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return CartPanel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('History', style: t.label),
          const SizedBox(width: 10),
          const StatusChip(label: 'approx.', tone: ChipTone.neutral),
          const Spacer(),
          FilledButton.tonalIcon(
            key: const Key('faults.readHistory'),
            onPressed: onRead,
            icon: const Icon(Icons.download_rounded),
            label:
                Text(future == null ? 'Read' : 'Read again', style: t.caption),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
            'Oldest first, by ring slot. Times are controller runtime and '
            'approximate; stored analog values are unverified and hidden.',
            style: t.caption.copyWith(color: p.textFaint)),
        const SizedBox(height: 10),
        Expanded(
          child: future == null
              ? Center(
                  child: Text('Read the stored history from the controller',
                      textAlign: TextAlign.center, style: t.small))
              : FutureBuilder<FaultHistoryView>(
                  future: future,
                  builder: (context, snap) {
                    if (snap.hasError) {
                      return Center(
                        child: Text(
                            'Could not read the history: '
                            '${snap.error.toString().replaceFirst('Bad state: ', '')}',
                            textAlign: TextAlign.center,
                            style: t.small.copyWith(color: p.warn)),
                      );
                    }
                    final h = snap.data;
                    if (h == null) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (h.faults.isEmpty && h.alarms.isEmpty) {
                      return Center(
                          child: Text('History is empty', style: t.small));
                    }
                    return ListView(children: [
                      if (h.faults.isNotEmpty) const _Heading('Faults'),
                      for (final e in h.faults) _HistoryRow(e),
                      if (h.alarms.isNotEmpty) const _Heading('Alarms'),
                      for (final e in h.alarms) _HistoryRow(e),
                    ]);
                  },
                ),
        ),
      ]),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: Text(text, style: context.type.caption),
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
          width: 176,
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
