import 'dart:async';
import 'dart:convert';

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';
import 'relay_ui.dart';

/// Settings › Relay box (docs/specs/relay-box-and-mesh-integration.md §8):
/// the status card, bind and forget, the accessory map, the parked click
/// test, enrolled controllers, the unknown-speed override and the
/// diagnostics log. Gets the admin port from [BoxAdminScope]; nothing here
/// writes a relay except the click test.
///
/// **One draft for the whole map** (owner, 2026-10-30): editing a channel
/// changes only the draft; changed rows say "Edited"; a bar at the bottom
/// ("N changes · Discard · Save") saves everything in one
/// `setAccessoryMap`, reads it back, and says so ("Saved ✓"). Picking a
/// function that is on another channel offers to move it there (its
/// settings go with it). Leaving with unsaved changes asks first
/// ([DashController.leaveGuard]).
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

  /// The hold in progress (disable), stamped by cart_core.
  AccessoryHold? _hold;

  /// The map being edited; null = no edits (the saved map).
  AccessoryMap? _draft;
  bool _saving = false;
  String? _saved;
  String? _saveError;
  Timer? _savedTimer;
  BoxAdminPort? _admin;
  DashController? _dash;
  late final bool Function(VoidCallback) _guard = _onLeave;

  void _say(String text) {
    if (mounted) setState(() => _note = text);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dash = context.dashRead;
  }

  @override
  void dispose() {
    _savedTimer?.cancel();
    final dash = _dash;
    if (dash != null && identical(dash.leaveGuard, _guard)) {
      dash.leaveGuard = null;
    }
    super.dispose();
  }

  static String _key(AccessoryConfig? a) => jsonEncode(a?.toJson());

  static bool _same(AccessoryMap a, AccessoryMap b) =>
      jsonEncode(a.toJson()) == jsonEncode(b.toJson());

  AccessoryMap _current(BoxAdminPort admin) => _draft ?? admin.accessoryMap;

  /// The channels whose draft differs from the saved map.
  List<String> _changed(BoxAdminPort admin) {
    final d = _draft;
    if (d == null) return const [];
    final saved = admin.accessoryMap;
    return [
      for (final role in kRelayRoles)
        if (_key(d.byRole(role)) != _key(saved.byRole(role))) role,
    ];
  }

  /// Puts [a] (or nothing) on [role] in the draft; [a] leaves any other
  /// channel it was on.
  void _put(BoxAdminPort admin, String role, AccessoryConfig? a) {
    final list = [
      for (final x in _current(admin).accessories)
        if (x.role != role && (a == null || x.id != a.id)) x,
      if (a != null) a,
    ]..sort((x, y) => (x.role ?? '').compareTo(y.role ?? ''));
    setState(() {
      _draft = AccessoryMap(list);
      _saveError = null;
    });
  }

  /// The function picker: a new function starts from its catalog defaults;
  /// one on another channel moves here, with its settings, after a yes.
  Future<void> _pick(BoxAdminPort admin, String role, String? id) async {
    if (id == null) return _put(admin, role, null);
    final there = _current(admin)[id];
    if (there?.role == role) return;
    final from = there?.role;
    if (there == null || from == null) {
      return _put(admin, role, AccessoryCatalog.config(id, RelayChannel(role)));
    }
    final move = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${there.label} is on ${channelName(from)}'),
        content: Text(
          'Move it to ${channelName(role)}? '
          '${channelName(from)} is left with nothing.',
        ),
        actions: [
          TextButton(
            key: const Key('relay.move.cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('relay.move.confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Move'),
          ),
        ],
      ),
    );
    if ((move ?? false) && mounted) {
      _put(admin, role, there.copyWith(provider: RelayChannel(role)));
    }
  }

  /// The draft as saved: a blank label falls back to the catalog's.
  AccessoryMap _cleaned(AccessoryMap d) => AccessoryMap([
        for (final a in d.accessories)
          a.label.trim().isEmpty
              ? a.copyWith(label: AccessoryCatalog.labelOf(a.id).$1)
              : a.copyWith(label: a.label.trim()),
      ]);

  /// Saves the whole draft in one go and reads it back. True when saved.
  Future<bool> _save(BoxAdminPort admin) async {
    final d = _draft;
    if (d == null || _saving) return d == null;
    final next = _cleaned(d);
    setState(() {
      _saving = true;
      _saved = null;
      _saveError = null;
    });
    try {
      await admin.setAccessoryMap(next);
      if (!_same(admin.accessoryMap, next)) {
        throw StateError('the map read back is not the one sent');
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveError = 'Not saved: $e';
        });
      }
      return false;
    }
    if (!mounted) return true;
    setState(() {
      _saving = false;
      _draft = null;
      _saved = admin.status.link == 'ready'
          ? 'Saved ✓ · relay box updated'
          : 'Saved ✓ · applies when the relay box connects';
    });
    _savedTimer?.cancel();
    _savedTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _saved = null);
    });
    return true;
  }

  void _discard() => setState(() {
        _draft = null;
        _saveError = null;
      });

  /// [DashController.leaveGuard]: with unsaved changes, ask first.
  bool _onLeave(VoidCallback proceed) {
    final admin = _admin;
    if (!mounted || admin == null || _changed(admin).isEmpty) return true;
    unawaited(_askLeave(admin, proceed));
    return false;
  }

  Future<void> _askLeave(BoxAdminPort admin, VoidCallback proceed) async {
    final n = _changed(admin).length;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save changes?'),
        content: Text(
          n == 1
              ? '1 relay channel was changed.'
              : '$n relay channels were changed.',
        ),
        actions: [
          TextButton(
            key: const Key('relay.leave.discard'),
            onPressed: () => Navigator.pop(context, 'discard'),
            child: const Text('Discard'),
          ),
          TextButton(
            key: const Key('relay.leave.keep'),
            onPressed: () => Navigator.pop(context, 'keep'),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            key: const Key('relay.leave.save'),
            onPressed: () => Navigator.pop(context, 'save'),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (choice) {
      case 'discard':
        _discard();
        proceed();
      case 'save':
        if (await _save(admin)) proceed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = _admin = BoxAdminScope.of(context);
    final t = context.type;
    final dash = context.dash;
    // Re-armed after a navigation it let through.
    dash.leaveGuard ??= _guard;
    final changed = admin == null ? const <String>[] : _changed(admin);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PaneHeader(title: 'Relay box', back: true, onBack: widget.onBack),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _note!,
              key: const Key('relay.note'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.small.copyWith(fontWeight: FontWeight.w600),
            ),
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
                    final map = _current(admin);
                    return ListView(
                      key: const Key('relay.list'),
                      children: [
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
                            map: map,
                            edited: changed.contains(role),
                            open: _editing == role,
                            onOpen: () => setState(
                              () => _editing = _editing == role ? null : role,
                            ),
                            onNote: _say,
                            onChanged: (a) => _put(admin, role, a),
                            onPick: (id) => unawaited(_pick(admin, role, id)),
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
                                'moving, so headlights need a hold to turn off. '
                                'With the cart off or the parking brake on it '
                                'counts as parked anyway.',
                            value: dash.relayStore.unknownSpeedIsParked,
                            onChanged: (v) =>
                                dash.relayStore.unknownSpeedIsParked = v,
                          ),
                        ),
                        const SizedBox(height: 16),
                        _section(context, 'Diagnostics'),
                        Row(
                          children: [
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
                              onPressed: () =>
                                  setState(() => _showLog = !_showLog),
                              icon: const Icon(Icons.terminal_rounded),
                              label: Text(
                                _showLog ? 'Hide console' : 'Console',
                              ),
                            ),
                          ],
                        ),
                        if (_showLog) _ConsoleLog(lines: admin.consoleLog),
                        const SizedBox(height: 24),
                      ],
                    );
                  },
                ),
        ),
        if (admin != null &&
            (changed.isNotEmpty ||
                _saving ||
                _saved != null ||
                _saveError != null))
          _SaveBar(
            changes: changed.length,
            saving: _saving,
            saved: _saved,
            error: _saveError,
            onDiscard: _discard,
            onSave: () => unawaited(_save(admin)),
          ),
      ],
    );
  }

  Widget _section(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 8),
        child: Text(
          title,
          style: context.type.label.copyWith(fontWeight: FontWeight.w700),
        ),
      );

  /// No hold to bind (owner, 2026-10-27): the first box on the cart's USB
  /// is bound on its own. A different box gets a plain "Use this box";
  /// Forget is a tap and a confirm.
  List<Widget> _binding(
    BuildContext context,
    BoxAdminPort admin,
    RelayStatus s,
  ) {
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
          content: const Text(
            'Nothing is switched until a box is bound '
            'again. This box is not bound again on its own.',
          ),
          actions: [
            TextButton(
              key: const Key('relay.forget.cancel'),
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('relay.forget.confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Forget'),
            ),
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
          bound == null ? 'Relay box not in use' : 'Different relay box',
          key: const Key('relay.other'),
          style: t.body.copyWith(fontWeight: FontWeight.w600),
        ),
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
    BuildContext context,
    BoxAdminPort admin,
    RelayStatus s,
  ) {
    final p = context.palette;
    final t = context.type;
    return [
      _section(context, 'Remote control'),
      for (final c in s.controllers)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Icon(
                c.ours ? Icons.verified_user_rounded : Icons.gpp_bad_rounded,
                color: c.ours ? p.textDim : p.fault,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${c.id} · key ${c.fingerprint} · mask ${c.mask}'
                  '${c.enabled ? '' : ' · disabled'}'
                  '${c.ours ? '' : ' · not enrolled by Cart Dash'}',
                  style: t.small.copyWith(color: c.ours ? null : p.fault),
                ),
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
            ],
          ),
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
    final (bleText, bleColor) = switch (s.ble) {
      // USB-only (owner, 2026-10-27): the box's BLE console should be off.
      BlePosture.off => ('Off', p.textDim),
      BlePosture.pinSet => ('On, PIN set (should be off)', p.warn),
      BlePosture.open => ('Open without a PIN', p.fault),
      _ => ('—', p.textDim),
    };
    Widget row(String label, String value, {Color? color, Key? key}) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              SizedBox(width: 170, child: Text(label, style: t.small)),
              Expanded(
                child: Text(
                  value,
                  key: key,
                  style: t.small.copyWith(
                    color: color ?? p.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
    return CartTile(
      key: const Key('relay.status'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(kRelayBoxIcon, size: 30, color: p.text),
              const SizedBox(width: 12),
              Text(
                _linkWords(link),
                key: const Key('relay.status.link'),
                style: t.label.copyWith(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Text(
                  switch (s.mode) {
                    'sim' => 'Simulated',
                    'live' => 'Live',
                    _ => 'Off',
                  },
                  style: t.small),
            ],
          ),
          const SizedBox(height: 12),
          // Minimal copy (owner, 2026-10-27): "Connected" says it; the node
          // is a detail, and anything else shows only when it matters.
          if (s.detail != null)
            row(
              'Why',
              s.detail!,
              color: p.warn,
              key: const Key('relay.status.detail'),
            ),
          row(
            'Node',
            s.binding?.nodeId ?? s.boxNodeId ?? '—',
            key: const Key('relay.status.bound'),
          ),
          if (s.ble != null && s.ble != BlePosture.off)
            row(
              'BLE',
              bleText,
              color: bleColor,
              key: const Key('relay.status.ble'),
            ),
          if (s.missingRoles.isNotEmpty)
            row(
              'Not on this box',
              (s.missingRoles.toList()..sort()).join(', '),
              color: p.warn,
            ),
          if (s.detaches + s.timeouts + s.reboots + s.stalls + s.usbResets > 0)
            row(
              'Since key-on',
              [
                _count(s.detaches, 'drop'),
                _count(s.timeouts, 'timeout'),
                _count(s.reboots, 'restart'),
                if (s.stalls > 0) _count(s.stalls, 'stall'),
                if (s.usbResets > 0) _count(s.usbResets, 'USB reset'),
              ].join(' · '),
            ),
          if (s.bleOpen)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Relay box BLE is open: turn the BLE console off over USB on '
                'the bench (the box is USB-only).',
                style: t.small.copyWith(
                  color: p.fault,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          if (s.detaches > 3)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Frequent USB drops: fit a USB isolator and check the hub and '
                'cable.',
                style: t.small.copyWith(color: p.warn),
              ),
            ),
        ],
      ),
    );
  }

  static String _linkWords(String link) => switch (link) {
        'ready' => 'Connected',
        'yielded' => 'Another device has it',
        'unbound' => 'Not in use',
        'wrong_box' => 'Different relay box',
        'misconfigured' => 'Connected',
        'offline' => 'Not connected',
        _ => 'Off',
      };
}

/// "CH 1" for `RELAY_1`.
String channelName(String role) => role.replaceFirst('RELAY_', 'CH ');

/// One relay channel: what the draft puts on it ("Edited" when that differs
/// from the saved map), the click test (on what the box has now), and its
/// editor.
class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    super.key,
    required this.role,
    required this.admin,
    required this.map,
    required this.edited,
    required this.open,
    required this.onOpen,
    required this.onNote,
    required this.onChanged,
    required this.onPick,
  });

  final String role;
  final BoxAdminPort admin;

  /// The draft (or the saved map when there are no edits).
  final AccessoryMap map;
  final bool edited;
  final bool open;
  final VoidCallback onOpen;
  final void Function(String) onNote;
  final void Function(AccessoryConfig?) onChanged;
  final void Function(String?) onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final a = map.byRole(role);
    final blocked = admin.clickTestBlocked;
    final summary = a == null
        ? 'Nothing wired'
        : [
            a.kind == AccessoryKind.momentary
                ? 'Momentary ${a.maxOn.inMilliseconds} ms'
                : 'Latching',
            if (a.activeLow) 'Inverted (NC)',
            if (a.tier == AccessoryTier.guarded) 'Guarded',
            if (a.lockWhileMoving) 'Locked on while moving',
            if (a.restore != RestorePolicy.never) 'Restores',
            if (a.showOnHome) 'On Home',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CartTile(
            padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
            onTap: onOpen,
            child: Row(
              children: [
                SizedBox(
                  width: 92,
                  child: Text(
                    channelName(role),
                    style: t.small.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (a != null) ...[
                  accessoryIcon(a.icon, size: 26, color: p.text),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              a == null
                                  ? '—'
                                  : a.label.trim().isEmpty
                                      ? AccessoryCatalog.labelOf(a.id).$1
                                      : a.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.body.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (edited) ...[
                            const SizedBox(width: 10),
                            Text(
                              'Edited',
                              key: Key('relay.edited.$role'),
                              style: t.caption.copyWith(
                                color: p.warn,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                      Text(summary, style: t.caption),
                    ],
                  ),
                ),
                // The click test pulses the channel as the box has it now; the
                // reason it is off sits under it.
                SizedBox(
                  width: 200,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        key: Key('relay.click.$role'),
                        onPressed: blocked == null
                            ? () async {
                                try {
                                  final r = await admin.clickTest(role);
                                  onNote(
                                    '${channelName(role)}: '
                                    '${r.split('\n').first}',
                                  );
                                } on Object catch (e) {
                                  onNote('Click test: $e');
                                }
                              }
                            : null,
                        child: const Text('Click test'),
                      ),
                      if (blocked != null)
                        Text(
                          blocked,
                          key: Key('relay.click.$role.why'),
                          textAlign: TextAlign.end,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.caption,
                        ),
                    ],
                  ),
                ),
                Icon(
                  open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  color: p.textFaint,
                ),
              ],
            ),
          ),
          if (open)
            _ChannelEditor(
              role: role,
              current: a,
              map: map,
              onChanged: onChanged,
              onPick: onPick,
            ),
        ],
      ),
    );
  }
}

/// The editor of one channel, on the page's draft: every change goes
/// straight to it ([onChanged]); picking a function goes through the page
/// ([onPick]), which may ask to move it from another channel.
class _ChannelEditor extends StatefulWidget {
  const _ChannelEditor({
    required this.role,
    required this.current,
    required this.map,
    required this.onChanged,
    required this.onPick,
  });
  final String role;
  final AccessoryConfig? current;
  final AccessoryMap map;
  final void Function(AccessoryConfig?) onChanged;
  final void Function(String?) onPick;

  @override
  State<_ChannelEditor> createState() => _ChannelEditorState();
}

class _ChannelEditorState extends State<_ChannelEditor> {
  late final _label = TextEditingController(text: widget.current?.label ?? '');

  @override
  void didUpdateWidget(_ChannelEditor old) {
    super.didUpdateWidget(old);
    // A new function, a move, a discard or a save: show its label.
    final label = widget.current?.label ?? '';
    if (label != _label.text) _label.text = label;
  }

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  /// "Running lights — on CH 1" for a function on another channel.
  String _option(String id) {
    final name = AccessoryCatalog.labelOf(id).$1;
    final there = widget.map[id];
    if (there == null) return name;
    final role = there.role;
    if (role == widget.role) return name;
    return role == null ? name : '$name — on ${channelName(role)}';
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.current;
    final set = widget.onChanged;
    final sensing = context.dash.sensedLights.sensing;
    Widget seg<T extends Object>(
      String key,
      List<(T, String)> opts,
      T value,
      void Function(T) pick,
    ) =>
        SegmentedButton<T>(
          key: Key('relay.edit.$key'),
          showSelectedIcon: false,
          segments: [
            for (final (v, l) in opts) ButtonSegment(value: v, label: Text(l)),
          ],
          selected: {value},
          onSelectionChanged: (v) => pick(v.single),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButton<String?>(
                  key: const Key('relay.edit.id'),
                  isExpanded: true,
                  value: a?.id,
                  items: [
                    const DropdownMenuItem(value: null, child: Text('Nothing')),
                    for (final id in Keys.accessoryIds)
                      // Sensed lights are never switched: not offered (the
                      // low beams while Lighting settings senses them).
                      if (id == a?.id ||
                          !(widget.map[id]?.provider is SensedInput ||
                              (id == 'light.low_beam' && sensing)))
                        DropdownMenuItem(
                          key: Key('relay.edit.id.$id'),
                          value: id,
                          child: Text(
                            _option(id),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ],
                  onChanged: widget.onPick,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  key: const Key('relay.edit.label'),
                  controller: _label,
                  enabled: a != null,
                  decoration: const InputDecoration(labelText: 'Label'),
                  onChanged: (v) {
                    if (a != null) set(a.copyWith(label: v));
                  },
                ),
              ),
              const SizedBox(width: 12),
              DropdownButton<String>(
                key: const Key('relay.edit.icon'),
                value: kAccessoryIcons.contains(a?.icon) ? a!.icon : 'switch',
                items: [
                  for (final i in kAccessoryIcons)
                    DropdownMenuItem(
                      value: i,
                      child: accessoryIcon(i, size: 24),
                    ),
                ],
                onChanged: a == null ? null : (i) => set(a.copyWith(icon: i)),
              ),
            ],
          ),
          if (a != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                seg<AccessoryKind>(
                  'kind',
                  const [
                    (AccessoryKind.latching, 'Latching'),
                    (AccessoryKind.momentary, 'Momentary'),
                  ],
                  a.kind == AccessoryKind.trigger
                      ? AccessoryKind.latching
                      : a.kind,
                  (v) => set(a.copyWith(kind: v)),
                ),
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
                    (v) => set(a.copyWith(maxOn: Duration(milliseconds: v))),
                  ),
                seg<AccessoryTier>(
                  'tier',
                  const [
                    (AccessoryTier.comfort, 'Tap'),
                    (AccessoryTier.guarded, 'Hold (guarded)'),
                  ],
                  a.tier,
                  (v) => set(a.copyWith(tier: v)),
                ),
                seg<RestorePolicy>(
                  'restore',
                  const [
                    (RestorePolicy.never, 'Never restore'),
                    (RestorePolicy.afterBoxRestart, 'After box restart'),
                    (RestorePolicy.afterBoxRestartAndKeyOn, '…and key-on'),
                  ],
                  a.restore,
                  (v) => set(a.copyWith(restore: v)),
                ),
              ],
            ),
            _Toggle(
              key: const Key('relay.edit.lock'),
              title: 'Hold to turn off while moving',
              value: a.lockWhileMoving,
              onChanged: (v) => set(a.copyWith(lockWhileMoving: v)),
            ),
            _Toggle(
              key: const Key('relay.edit.home'),
              title: 'On the Lighting Home widget',
              sub: 'Tap accessories only',
              value: a.showOnHome,
              onChanged: a.tier == AccessoryTier.comfort
                  ? (v) => set(a.copyWith(showOnHome: v))
                  : null,
            ),
            _Toggle(
              key: const Key('relay.edit.activeLow'),
              title: 'Wired through NC (inverted)',
              sub: 'For lights that must stay on if the relay box or the head '
                  "unit is off (running lights): wire them to the relay's NC "
                  'contact and turn this on. The dash turns them off by '
                  'energising the relay.',
              value: a.activeLow,
              onChanged: (v) => set(a.copyWith(activeLow: v)),
            ),
          ],
        ],
      ),
    );
  }
}

/// The bar under the page while the draft differs from the saved map:
/// "N changes · Discard · Save", a spinner while saving, then "Saved ✓"
/// for a few seconds, or why it was not saved (the draft stays).
class _SaveBar extends StatelessWidget {
  const _SaveBar({
    required this.changes,
    required this.saving,
    required this.saved,
    required this.error,
    required this.onDiscard,
    required this.onSave,
  });
  final int changes;
  final bool saving;
  final String? saved;
  final String? error;
  final VoidCallback onDiscard;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dirty = changes > 0;
    final String text;
    final Color color;
    final Key key;
    if (error case final e?) {
      (text, color, key) = (e, p.fault, const Key('relay.saveError'));
    } else if (saving) {
      (text, color, key) = ('Saving…', p.text, const Key('relay.saving'));
    } else if (!dirty && saved != null) {
      (text, color, key) = (saved!, p.charge, const Key('relay.saved'));
    } else {
      (text, color, key) = (
        changes == 1 ? '1 change' : '$changes changes',
        p.text,
        const Key('relay.changes'),
      );
    }
    return Container(
      key: const Key('relay.saveBar'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(18, 10, 12, 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: dirty ? p.warn : p.line),
      ),
      child: Row(
        children: [
          if (saving) ...[
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Text(
              text,
              key: key,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.body.copyWith(color: color, fontWeight: FontWeight.w600),
            ),
          ),
          if (dirty) ...[
            TextButton(
              key: const Key('relay.discard'),
              onPressed: saving ? null : onDiscard,
              child: const Text('Discard'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: const Key('relay.save'),
              onPressed: saving ? null : onSave,
              child: const Text('Save'),
            ),
          ],
        ],
      ),
    );
  }
}

/// A label (and note) with its switch at the end.
class _Toggle extends StatelessWidget {
  const _Toggle({
    super.key,
    required this.title,
    this.sub,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String? sub;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: t.body.copyWith(fontWeight: FontWeight.w600),
                ),
                if (sub != null) Text(sub!, style: t.caption),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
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
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
      ),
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

/// "1 drop", "2 drops".
String _count(int n, String what) => '$n $what${n == 1 ? '' : 's'}';
