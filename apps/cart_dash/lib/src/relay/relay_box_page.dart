import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';
import 'relay_ui.dart';

/// Settings › Relay box (docs/specs/relay-box-and-mesh-integration.md §8):
/// the status card, bind and forget (hold), the accessory map, the parked
/// click test, enrolled controllers, the unknown-speed override and the
/// diagnostics log. Gets the admin port from [BoxAdminScope]; nothing here
/// writes a relay except the click test.
class RelayBoxPage extends StatefulWidget {
  const RelayBoxPage({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  State<RelayBoxPage> createState() => _RelayBoxPageState();
}

class _RelayBoxPageState extends State<RelayBoxPage> {
  String? _editing;
  String? _note;
  bool _showLog = false;

  /// The hold in progress (bind, forget or disable), stamped by cart_core.
  AccessoryHold? _hold;

  void _say(String text) {
    if (mounted) setState(() => _note = text);
  }

  @override
  Widget build(BuildContext context) {
    final admin = BoxAdminScope.of(context);
    final t = context.type;
    final dash = context.dash;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Relay box', back: true, onBack: widget.onBack),
      if (_note != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(_note!,
              key: const Key('relay.note'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.small.copyWith(fontWeight: FontWeight.w600)),
        ),
      const SizedBox(height: 8),
      Expanded(
        child: admin == null
            ? Text('Not available here', style: t.small)
            : StreamBuilder<RelayStatus>(
                stream: admin.statusChanges,
                initialData: admin.status,
                builder: (context, snap) {
                  final s = snap.data ?? admin.status;
                  return ListView(key: const Key('relay.list'), children: [
                    _StatusCard(status: s),
                    const SizedBox(height: 16),
                    if (s.mode != 'off') ..._binding(context, admin, s),
                    if (s.unknownControllers.isNotEmpty ||
                        s.controllers.isNotEmpty)
                      ..._controllers(context, admin, s),
                    _section(context, 'Accessories'),
                    for (final role in kRelayRoles)
                      _ChannelRow(
                        key: Key('relay.channel.$role'),
                        role: role,
                        admin: admin,
                        status: s,
                        open: _editing == role,
                        onOpen: () => setState(
                            () => _editing = _editing == role ? null : role),
                        onNote: _say,
                      ),
                    const SizedBox(height: 16),
                    _section(context, 'Driving'),
                    ListenableBuilder(
                      listenable: dash.relayStore,
                      builder: (context, _) => _Toggle(
                        key: const Key('relay.unknownSpeed'),
                        title: 'No speed source counts as parked',
                        sub: 'Off (safe): with no live speed (EXCAR not '
                            'connected, no GPS fix) the cart counts as '
                            'moving, so headlights need a hold to turn off.',
                        value: dash.relayStore.unknownSpeedIsParked,
                        onChanged: (v) =>
                            dash.relayStore.unknownSpeedIsParked = v,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _section(context, 'Diagnostics'),
                    Row(children: [
                      OutlinedButton.icon(
                        key: const Key('relay.reprovision'),
                        onPressed: s.mode == 'off'
                            ? null
                            : () => unawaited(admin.reprovision()),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Re-provision'),
                      ),
                      const SizedBox(width: 12),
                      OutlinedButton.icon(
                        key: const Key('relay.showLog'),
                        onPressed: () => setState(() => _showLog = !_showLog),
                        icon: const Icon(Icons.terminal_rounded),
                        label: Text(_showLog ? 'Hide console' : 'Console'),
                      ),
                    ]),
                    if (_showLog) _ConsoleLog(lines: admin.consoleLog),
                    const SizedBox(height: 24),
                  ]);
                },
              ),
      ),
    ]);
  }

  Widget _section(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 8),
        child: Text(title,
            style: context.type.label.copyWith(fontWeight: FontWeight.w700)),
      );

  /// No hold to bind (owner, 2026-10-27): the first box on the cart's USB
  /// is bound on its own. A different box gets a plain "Use this box";
  /// Forget is a tap and a confirm.
  List<Widget> _binding(
      BuildContext context, BoxAdminPort admin, RelayStatus s) {
    final t = context.type;
    final attached = s.boxNodeId;
    final bound = s.binding;
    final other = attached != null && bound?.nodeId != attached;
    Future<void> use() async {
      try {
        final b = await admin.bind();
        _say('Using ${b.nodeId} (key ${b.fingerprint})');
      } on Object catch (e) {
        _say('Not bound: $e');
      }
    }

    Future<void> forget() async {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Forget this relay box?'),
          content: const Text('Nothing is switched until a box is bound '
              'again. This box is not bound again on its own.'),
          actions: [
            TextButton(
                key: const Key('relay.forget.cancel'),
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            FilledButton(
                key: const Key('relay.forget.confirm'),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Forget')),
          ],
        ),
      );
      if (ok != true) return;
      try {
        await admin.forget();
        _say('Forgotten. Nothing is switched until a box is bound.');
      } on Object catch (e) {
        _say('Not forgotten: $e');
      }
    }

    return [
      if (other) ...[
        Text(
            bound == null
                ? 'A relay box is attached (${s.boxFingerprint})'
                : 'A different relay box is attached (${s.boxFingerprint})',
            key: const Key('relay.other'),
            style: t.body.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            key: const Key('relay.bind'),
            onPressed: use,
            icon: const Icon(Icons.link_rounded),
            label: const Text('Use this box'),
          ),
        ),
        const SizedBox(height: 10),
      ],
      if (bound != null)
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('relay.forget'),
            onPressed: forget,
            icon: const Icon(Icons.link_off_rounded),
            label: const Text('Forget this relay box'),
          ),
        ),
      const SizedBox(height: 16),
    ];
  }

  List<Widget> _controllers(
      BuildContext context, BoxAdminPort admin, RelayStatus s) {
    final p = context.palette;
    final t = context.type;
    return [
      _section(context, 'Remote control'),
      for (final c in s.controllers)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Icon(c.ours ? Icons.verified_user_rounded : Icons.gpp_bad_rounded,
                color: c.ours ? p.textDim : p.fault),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                  '${c.id} · key ${c.fingerprint} · mask ${c.mask}'
                  '${c.enabled ? '' : ' · disabled'}'
                  '${c.ours ? '' : ' · not enrolled by Cart Dash'}',
                  style: t.small.copyWith(color: c.ours ? null : p.fault)),
            ),
            if (!c.ours && c.enabled)
              SizedBox(
                width: 260,
                child: HoldToConfirmButton(
                  key: Key('relay.disable.${c.id}'),
                  label: 'Disable',
                  icon: Icons.block_rounded,
                  tone: ChipTone.fault,
                  onHoldStart: () => _hold = admin.beginDisable(c.id),
                  onConfirmed: (_) async {
                    final h = _hold;
                    if (h == null) return;
                    try {
                      await admin.disableController(h);
                      _say('Disabled ${c.id}');
                    } on Object catch (e) {
                      _say('Not disabled: $e');
                    }
                  },
                ),
              ),
          ]),
        ),
      const SizedBox(height: 16),
    ];
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status});
  final RelayStatus status;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final s = status;
    final link = context.bus.text(Keys.relayLink) ?? s.link;
    String id(String? nodeId, String? fp) =>
        nodeId == null ? '—' : '$nodeId · key $fp';
    final (bleText, bleColor) = switch (s.ble) {
      // USB-only (owner, 2026-10-27): the box's BLE console should be off.
      BlePosture.off => ('Off', p.textDim),
      BlePosture.pinSet => ('On, PIN set (should be off)', p.warn),
      BlePosture.open => ('Open without a PIN', p.fault),
      _ => ('—', p.textDim),
    };
    Widget row(String label, String value, {Color? color, Key? key}) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            SizedBox(width: 170, child: Text(label, style: t.small)),
            Expanded(
              child: Text(value,
                  key: key,
                  style: t.small.copyWith(
                      color: color ?? p.text, fontWeight: FontWeight.w600)),
            ),
          ]),
        );
    return CartTile(
      key: const Key('relay.status'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(kRelayBoxIcon, size: 30, color: p.text),
          const SizedBox(width: 12),
          Text(_linkWords(link),
              key: const Key('relay.status.link'),
              style: t.label.copyWith(fontWeight: FontWeight.w700)),
          const Spacer(),
          Text(
              switch (s.mode) {
                'sim' => 'Simulated',
                'live' => 'Live',
                _ => 'Off',
              },
              style: t.small),
        ]),
        const SizedBox(height: 12),
        row('Link', s.transport == 'none' ? '—' : 'USB'),
        if (s.detail != null)
          row('Why', s.detail!,
              color: p.warn, key: const Key('relay.status.detail')),
        row(
            'Bound to',
            switch (s.binding) {
              final b? when b.automatic =>
                'Bound automatically · ${b.nodeId} · key ${b.fingerprint}',
              final b => id(b?.nodeId, b?.fingerprint),
            },
            key: const Key('relay.status.bound')),
        if (s.boxNodeId != null && s.boxNodeId != s.binding?.nodeId)
          row('Attached', id(s.boxNodeId, s.boxFingerprint), color: p.warn),
        row('BLE console', bleText,
            color: bleColor, key: const Key('relay.status.ble')),
        if (s.missingRoles.isNotEmpty)
          row('Not on this box', (s.missingRoles.toList()..sort()).join(', '),
              color: p.warn),
        row(
            'Since key-on',
            '${s.detaches} detaches · ${s.timeouts} timeouts · '
                '${s.reboots} box restarts'),
        if (s.bleOpen)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'Relay box BLE is open: turn the BLE console off over USB on '
                'the bench (the box is USB-only).',
                style: t.small
                    .copyWith(color: p.fault, fontWeight: FontWeight.w700)),
          ),
        if (s.detaches > 3)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'Frequent USB drops: fit a USB isolator and check the hub and '
                'cable.',
                style: t.small.copyWith(color: p.warn)),
          ),
      ]),
    );
  }

  static String _linkWords(String link) => switch (link) {
        'ready' => 'Ready',
        'yielded' => 'Another device has it',
        'unbound' => 'New relay box found',
        'wrong_box' => "Not this cart's box",
        'misconfigured' => 'Ready, some channels missing',
        'offline' => 'Offline',
        _ => 'Off',
      };
}

/// One relay channel: what is wired to it, the click test, and its editor.
class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    super.key,
    required this.role,
    required this.admin,
    required this.status,
    required this.open,
    required this.onOpen,
    required this.onNote,
  });

  final String role;
  final BoxAdminPort admin;
  final RelayStatus status;
  final bool open;
  final VoidCallback onOpen;
  final void Function(String) onNote;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final map = admin.accessoryMap;
    final a = map.byRole(role);
    final blocked = admin.clickTestBlocked;
    final summary = a == null
        ? 'Nothing wired'
        : [
            a.kind == AccessoryKind.momentary
                ? 'Momentary ${a.maxOn.inMilliseconds} ms'
                : 'Latching',
            if (a.tier == AccessoryTier.guarded) 'Guarded',
            if (a.lockWhileMoving) 'Locked on while moving',
            if (a.restore != RestorePolicy.never) 'Restores',
            if (a.showOnHome) 'On Home',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CartTile(
          padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
          onTap: onOpen,
          child: Row(children: [
            SizedBox(
                width: 92,
                child: Text(role.replaceFirst('RELAY_', 'CH '),
                    style: t.small.copyWith(fontWeight: FontWeight.w700))),
            if (a != null) ...[
              accessoryIcon(a.icon, size: 26, color: p.text),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(a?.label ?? '—',
                        style: t.body.copyWith(fontWeight: FontWeight.w600)),
                    Text(summary, style: t.caption),
                  ]),
            ),
            TextButton(
              key: Key('relay.click.$role'),
              onPressed: blocked == null
                  ? () async {
                      try {
                        final r = await admin.clickTest(role);
                        onNote('$role: ${r.split('\n').first}');
                      } on Object catch (e) {
                        onNote('Click test: $e');
                      }
                    }
                  : null,
              child: Text(blocked == 'Only when parked'
                  ? 'Click (parked)'
                  : 'Click test'),
            ),
            Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                color: p.textFaint),
          ]),
        ),
        if (open)
          _ChannelEditor(
            role: role,
            current: a,
            map: map,
            onSave: (next) async {
              try {
                await admin.setAccessoryMap(next);
                onNote('Saved $role');
              } on Object catch (e) {
                onNote('Not saved: $e');
              }
            },
          ),
      ]),
    );
  }
}

class _ChannelEditor extends StatefulWidget {
  const _ChannelEditor(
      {required this.role,
      required this.current,
      required this.map,
      required this.onSave});
  final String role;
  final AccessoryConfig? current;
  final AccessoryMap map;
  final Future<void> Function(AccessoryMap) onSave;

  @override
  State<_ChannelEditor> createState() => _ChannelEditorState();
}

class _ChannelEditorState extends State<_ChannelEditor> {
  late AccessoryConfig? _a = widget.current;
  late final _label = TextEditingController(text: widget.current?.label ?? '');

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  AccessoryMap _next() {
    final others = [
      for (final x in widget.map.accessories)
        if (x.role != widget.role && x.id != _a?.id) x
    ];
    final a = _a;
    if (a == null) return AccessoryMap(others);
    final label = _label.text.trim();
    return AccessoryMap([
      ...others,
      a.copyWith(label: label.isEmpty ? a.label : label),
    ]..sort((x, y) => (x.role ?? '').compareTo(y.role ?? '')));
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    Widget seg<T extends Object>(String key, List<(T, String)> opts, T value,
            void Function(T) set) =>
        SegmentedButton<T>(
          key: Key('relay.edit.$key'),
          showSelectedIcon: false,
          segments: [
            for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l)),
          ],
          selected: {value},
          onSelectionChanged: (v) => setState(() => set(v.single)),
        );
    final used = {
      for (final x in widget.map.accessories)
        if (x.role != widget.role) x.id
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: DropdownButton<String?>(
              key: const Key('relay.edit.id'),
              isExpanded: true,
              value: a?.id,
              items: [
                const DropdownMenuItem(value: null, child: Text('Nothing')),
                for (final id in Keys.accessoryIds)
                  if (!used.contains(id))
                    DropdownMenuItem(
                        value: id,
                        child: Text(AccessoryCatalog.labelOf(id).$1)),
              ],
              onChanged: (id) => setState(() {
                if (id == null) {
                  _a = null;
                  return;
                }
                // A new function starts from its catalog defaults (label,
                // icon, kind, tier, lock-while-moving).
                _a = AccessoryCatalog.config(id, RelayChannel(widget.role));
                _label.text = _a!.label;
              }),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              key: const Key('relay.edit.label'),
              controller: _label,
              decoration: const InputDecoration(labelText: 'Label'),
            ),
          ),
          const SizedBox(width: 12),
          DropdownButton<String>(
            key: const Key('relay.edit.icon'),
            value: kAccessoryIcons.contains(a?.icon) ? a!.icon : 'switch',
            items: [
              for (final i in kAccessoryIcons)
                DropdownMenuItem(value: i, child: accessoryIcon(i, size: 24)),
            ],
            onChanged: a == null
                ? null
                : (i) => setState(() => _a = a.copyWith(icon: i)),
          ),
        ]),
        if (a != null) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 12, children: [
            seg<AccessoryKind>(
                'kind',
                const [
                  (AccessoryKind.latching, 'Latching'),
                  (AccessoryKind.momentary, 'Momentary'),
                ],
                a.kind == AccessoryKind.trigger
                    ? AccessoryKind.latching
                    : a.kind,
                (v) => _a = a.copyWith(kind: v)),
            if (a.kind == AccessoryKind.momentary)
              seg<int>(
                  'maxOn',
                  const [
                    (500, '0.5 s'),
                    (1000, '1 s'),
                    (1500, '1.5 s'),
                    (3000, '3 s'),
                  ],
                  a.maxOn.inMilliseconds,
                  (v) => _a = a.copyWith(maxOn: Duration(milliseconds: v))),
            seg<AccessoryTier>(
                'tier',
                const [
                  (AccessoryTier.comfort, 'Tap'),
                  (AccessoryTier.guarded, 'Hold (guarded)'),
                ],
                a.tier,
                (v) => _a = a.copyWith(tier: v)),
            seg<RestorePolicy>(
                'restore',
                const [
                  (RestorePolicy.never, 'Never restore'),
                  (RestorePolicy.afterBoxRestart, 'After box restart'),
                  (RestorePolicy.afterBoxRestartAndKeyOn, '…and key-on'),
                ],
                a.restore,
                (v) => _a = a.copyWith(restore: v)),
          ]),
          _Toggle(
            key: const Key('relay.edit.lock'),
            title: 'Hold to turn off while moving',
            value: a.lockWhileMoving,
            onChanged: (v) =>
                setState(() => _a = a.copyWith(lockWhileMoving: v)),
          ),
          _Toggle(
            key: const Key('relay.edit.home'),
            title: 'On the Lighting Home widget',
            sub: 'Tap accessories only',
            value: a.showOnHome,
            onChanged: a.tier == AccessoryTier.comfort
                ? (v) => setState(() => _a = a.copyWith(showOnHome: v))
                : null,
          ),
          _Toggle(
            key: const Key('relay.edit.activeLow'),
            title: 'Active low (inverting driver)',
            value: a.activeLow,
            onChanged: (v) => setState(() => _a = a.copyWith(activeLow: v)),
          ),
        ],
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            key: const Key('relay.edit.save'),
            onPressed: () => unawaited(widget.onSave(_next())),
            child: const Text('Save'),
          ),
        ),
      ]),
    );
  }
}

/// A label (and note) with its switch at the end.
class _Toggle extends StatelessWidget {
  const _Toggle(
      {super.key,
      required this.title,
      this.sub,
      required this.value,
      required this.onChanged});
  final String title;
  final String? sub;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: t.body.copyWith(fontWeight: FontWeight.w600)),
            if (sub != null) Text(sub!, style: t.caption),
          ]),
        ),
        const SizedBox(width: 12),
        Switch(value: value, onChanged: onChanged),
      ]),
    );
  }
}

class _ConsoleLog extends StatelessWidget {
  const _ConsoleLog({required this.lines});
  final List<ConsoleLogLine> lines;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final shown = lines.length > 80 ? lines.sublist(lines.length - 80) : lines;
    return Container(
      key: const Key('relay.console'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: p.surface, borderRadius: BorderRadius.circular(12)),
      child: SelectableText(
        shown.isEmpty
            ? '(nothing yet)'
            : shown
                .map((l) => '${l.outbound ? '> ' : '  '}${l.text}')
                .join('\n'),
        style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
      ),
    );
  }
}
