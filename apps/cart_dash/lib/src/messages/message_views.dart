import 'dart:async';

import 'package:cart_core/cart_core.dart'
    show MeshMessagePort, MeshPeer, ReceiptPolicy, kMaxPetnameLength;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import 'ascii_keyboard.dart';
import 'message_format.dart';
import 'message_settings.dart';

/// The pieces of the Messages pane that replace the thread for a moment
/// (messages spec §3, §4.3, §5, §8.4): starting a conversation, this cart's
/// identity, naming a node, the quick-reply editor, Messages › Settings and
/// the "check before resending" view. Each has a back chevron to the
/// thread. Nothing here is limited while moving (owner decision 1).

/// A side view's title row: back to the thread, the title, an action.
class SideHeader extends StatelessWidget {
  const SideHeader(
      {super.key, required this.title, required this.onBack, this.trailing});
  final String title;
  final VoidCallback onBack;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return SizedBox(
      height: 64,
      child: Row(children: [
        Semantics(
          button: true,
          label: 'Back',
          child: GestureDetector(
            key: const Key('messages.side.back'),
            behavior: HitTestBehavior.opaque,
            onTap: onBack,
            child: SizedBox(
                width: 64,
                height: 64,
                child:
                    Icon(Icons.chevron_left_rounded, size: 40, color: p.text)),
          ),
        ),
        Expanded(
            child: Text(title,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: t.title)),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

/// A plain text button at least 64 px tall.
class MessagesButton extends StatelessWidget {
  const MessagesButton(
      {super.key,
      required this.label,
      this.icon,
      this.onTap,
      this.accent = false});
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final live = onTap != null;
    final fg = !live
        ? p.textFaint
        : accent
            ? Colors.white
            : p.text;
    return Semantics(
      button: true,
      enabled: live,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 64, minWidth: 64),
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: accent && live ? p.accent : p.surface,
            borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
            border: Border.all(color: p.line),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[
              Icon(icon, size: 26, color: fg),
              const SizedBox(width: 10),
            ],
            Text(label,
                style: t.label.copyWith(
                    color: fg, fontSize: 21, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }
}

/// The box is missing (relay off, or none bound) and there is no history
/// yet (messages spec §9, first run).
class MessagesSetupCard extends StatelessWidget {
  const MessagesSetupCard({super.key});

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final p = context.palette;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.chat_bubble_outline_rounded, size: 64, color: p.textDim),
          const SizedBox(height: 18),
          Text('Messages need the relay box. Set it up in Settings › Devices.',
              key: const Key('messages.setup'),
              textAlign: TextAlign.center,
              style: t.body),
          const SizedBox(height: 22),
          MessagesButton(
              key: const Key('messages.setup.open'),
              label: 'Open Devices',
              icon: Icons.settings_input_component_outlined,
              onTap: () => context.dashRead.openSettings(kRelayBoxPage)),
        ]),
      ),
    );
  }
}

/// + New (messages spec §3): Named, Heard recently, Enter an id.
class NewConversationView extends StatefulWidget {
  const NewConversationView(
      {super.key,
      required this.port,
      required this.onOpen,
      required this.onBack});
  final MeshMessagePort port;
  final void Function(String node) onOpen;
  final VoidCallback onBack;

  @override
  State<NewConversationView> createState() => _NewConversationViewState();
}

class _NewConversationViewState extends State<NewConversationView> {
  String _hex = '';

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final view = widget.port.view;
    final named = [...view.petnames]..sort((a, b) => a.starred == b.starred
        ? a.name.compareTo(b.name)
        : (a.starred ? -1 : 1));
    final now = context.dash.now();
    final heard = [
      for (final p in widget.port.peers)
        if (view.petname(p.node) == null) p
    ];
    Widget row(String node, String title, String sub, {bool star = false}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: CartTile(
            key: Key('messages.new.$node'),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            onTap: () => widget.onOpen(node),
            child: Row(children: [
              Avatar(label: title, unknown: view.petname(node) == null),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: t.body.copyWith(fontWeight: FontWeight.w700)),
                      Text(sub, style: t.caption),
                    ]),
              ),
              if (star) Icon(Icons.star_rounded, color: context.palette.accent),
            ]),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SideHeader(title: 'New conversation', onBack: widget.onBack),
      Expanded(
        child: ListView(key: const Key('messages.new.list'), children: [
          const _Eyebrow('NAMED'),
          if (named.isEmpty)
            Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text('No names yet.', style: t.small)),
          for (final n in named)
            row(n.node, n.name, groupedId(n.node), star: n.starred),
          const _Eyebrow('HEARD RECENTLY'),
          if (heard.isEmpty)
            Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text('No other nodes heard yet.', style: t.small)),
          for (final MeshPeer p in heard)
            row(
                p.node,
                shortId(p.node),
                'heard ${listTime(p.heardAt, now)}'
                '${p.rssi == null ? '' : ' · ${p.rssi} dBm'}'),
          const _Eyebrow('ENTER AN ID'),
          _HexPad(
              value: _hex,
              onChanged: (v) => setState(() => _hex = v),
              onOpen: _hex.length == 16 ? () => widget.onOpen(_hex) : null),
        ]),
      ),
    ]);
  }
}

class _Eyebrow extends StatelessWidget {
  const _Eyebrow(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 0, 8),
        child: Text(text,
            style: context.type.caption
                .copyWith(letterSpacing: 1.6, fontWeight: FontWeight.w700)),
      );
}

/// 16 hex digits on a 0-9 / A-F pad.
class _HexPad extends StatelessWidget {
  const _HexPad(
      {required this.value, required this.onChanged, required this.onOpen});
  final String value;
  final ValueChanged<String> onChanged;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    Widget key(String k) => Expanded(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: GestureDetector(
              key: Key('messages.hex.$k'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (k == '<') {
                  if (value.isNotEmpty) {
                    onChanged(value.substring(0, value.length - 1));
                  }
                } else if (value.length < 16) {
                  onChanged(value + k);
                }
              },
              child: Container(
                height: 64,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.line)),
                child: k == '<'
                    ? Icon(Icons.backspace_outlined, color: p.text)
                    : Text(k, style: t.label.copyWith(color: p.text)),
              ),
            ),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(value.isEmpty ? '16 hex digits' : groupedId(value),
              key: const Key('messages.hex.value'),
              style: t.numberM.copyWith(
                  color: value.isEmpty ? p.textFaint : p.text,
                  fontFeatures: const [FontFeature.tabularFigures()])),
        ),
        MessagesButton(
            key: const Key('messages.hex.open'),
            label: 'Open',
            accent: true,
            onTap: onOpen),
      ]),
      const SizedBox(height: 8),
      for (final r in ['0123456789', 'ABCDEF<'])
        Row(children: [for (final k in r.split('')) key(k)]),
    ]);
  }
}

/// This cart on the mesh (messages spec §3).
class IdentityView extends StatelessWidget {
  const IdentityView({super.key, required this.port, required this.onBack});
  final MeshMessagePort port;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final self = port.self;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SideHeader(title: 'This cart', onBack: onBack),
      if (self == null)
        Text('No relay box is bound.', style: t.body)
      else ...[
        Text(groupedId(self.nodeId),
            key: const Key('messages.identity.id'),
            style: t.numberL
                .copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(height: 6),
        Text('Key fingerprint ${self.fingerprint}', style: t.small),
        const SizedBox(height: 22),
        Text('On the mesh only while the key is on.', style: t.body),
        const SizedBox(height: 14),
        Text(
            "To message this cart from your phone, add it on the phone's node:",
            style: t.body),
        const SizedBox(height: 8),
        Text('fav add ${self.nodeId} Cart',
            style: t.label
                .copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ],
    ]);
  }
}

/// Naming a node (messages spec §3): 1-19 printable ASCII on the dash's
/// keyboard, a star (its broadcasts may banner), or no name.
class NameEditorView extends StatefulWidget {
  const NameEditorView(
      {super.key,
      required this.port,
      required this.node,
      required this.onBack});
  final MeshMessagePort port;
  final String node;
  final VoidCallback onBack;

  @override
  State<NameEditorView> createState() => _NameEditorViewState();
}

class _NameEditorViewState extends State<NameEditorView> {
  late final AsciiEditor _e = AsciiEditor(
      text: widget.port.view.petname(widget.node)?.name ?? '',
      maxBytes: kMaxPetnameLength);
  late bool _star = widget.port.view.petname(widget.node)?.starred ?? false;
  String? _error;

  @override
  void dispose() {
    _e.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    try {
      final n = _e.value.trim();
      await widget.port
          .setPetname(widget.node, n.isEmpty ? null : n, starred: _star);
      widget.onBack();
    } on Object catch (e) {
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final had = widget.port.view.petname(widget.node) != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SideHeader(
          title: had ? 'Rename' : 'Add name',
          onBack: widget.onBack,
          trailing: had
              ? MessagesButton(
                  key: const Key('messages.name.remove'),
                  label: 'Remove name',
                  onTap: () async {
                    await widget.port.setPetname(widget.node, null);
                    widget.onBack();
                  })
              : null),
      Text(groupedId(widget.node), style: t.small),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(
          child: Container(
            height: 64,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
                border: Border.all(color: p.accent, width: 1.5)),
            child: ValueListenableBuilder<String>(
              valueListenable: _e,
              builder: (_, v, __) => Text(v.isEmpty ? 'Name' : '${v}_',
                  key: const Key('messages.name.value'),
                  style:
                      t.body.copyWith(color: v.isEmpty ? p.textFaint : p.text)),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Semantics(
          button: true,
          label: _star ? 'Starred' : 'Not starred',
          child: GestureDetector(
            key: const Key('messages.name.star'),
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _star = !_star),
            child: SizedBox(
                width: 64,
                height: 64,
                child: Icon(
                    _star ? Icons.star_rounded : Icons.star_border_rounded,
                    size: 36,
                    color: _star ? p.accent : p.textDim)),
          ),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
            _error ??
                (_star
                    ? 'Starred: their broadcasts show a silent banner.'
                    : 'Star someone to see their broadcasts as a banner.'),
            style: t.caption.copyWith(color: _error == null ? null : p.fault)),
      ),
      const Spacer(),
      AsciiKeyboard(
          editor: _e, sendLabel: 'Save', onSend: _save, onHide: widget.onBack),
    ]);
  }
}

/// The quick-reply editor (messages spec §5): reorder, remove, add.
class QuickRepliesView extends StatefulWidget {
  const QuickRepliesView(
      {super.key, required this.settings, required this.onBack});
  final MessageSettings settings;
  final VoidCallback onBack;

  @override
  State<QuickRepliesView> createState() => _QuickRepliesViewState();
}

class _QuickRepliesViewState extends State<QuickRepliesView> {
  final AsciiEditor _e = AsciiEditor(maxBytes: kMaxQuickReplyBytes);
  bool _adding = false;

  @override
  void dispose() {
    _e.dispose();
    super.dispose();
  }

  void _set(List<String> r) => setState(() => widget.settings.quickReplies = r);

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final r = widget.settings.quickReplies;
    final full = r.length >= kMaxQuickReplies;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SideHeader(
          title: 'Quick replies',
          onBack: widget.onBack,
          trailing: _adding
              ? null
              : MessagesButton(
                  key: const Key('messages.quick.add'),
                  label: 'Add',
                  icon: Icons.add_rounded,
                  onTap: full ? null : () => setState(() => _adding = true))),
      if (_adding) ...[
        Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
              border: Border.all(color: p.accent, width: 1.5)),
          child: ValueListenableBuilder<String>(
              valueListenable: _e,
              builder: (_, v, __) => Text(
                  v.isEmpty ? 'New quick reply' : '${v}_',
                  key: const Key('messages.quick.value'),
                  style: t.body
                      .copyWith(color: v.isEmpty ? p.textFaint : p.text))),
        ),
        const Spacer(),
        AsciiKeyboard(
            editor: _e,
            sendLabel: 'Add',
            onSend: () {
              if (_e.isEmpty) return;
              _set([...r, _e.value]);
              _e.clear();
              setState(() => _adding = false);
            },
            onHide: () => setState(() => _adding = false)),
      ] else
        Expanded(
          child: ListView(key: const Key('messages.quick.list'), children: [
            for (var i = 0; i < r.length; i++)
              Container(
                key: Key('messages.quick.$i'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.only(left: 18),
                decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius:
                        BorderRadius.circular(CartMetrics.tileRadius)),
                child: Row(children: [
                  Expanded(child: Text(r[i], style: t.body)),
                  _IconTap(
                      key: Key('messages.quick.up.$i'),
                      icon: Icons.arrow_upward_rounded,
                      label: 'Move up',
                      onTap: i == 0
                          ? null
                          : () => _set([...r]
                            ..insert(i - 1, r[i])
                            ..removeAt(i + 1))),
                  _IconTap(
                      key: Key('messages.quick.remove.$i'),
                      icon: Icons.close_rounded,
                      label: 'Remove',
                      onTap: () => _set([...r]..removeAt(i))),
                ]),
              ),
            Text('The first five show above the message field.',
                style: t.caption),
          ]),
        ),
    ]);
  }
}

class _IconTap extends StatelessWidget {
  const _IconTap(
      {super.key, required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      label: label,
      enabled: onTap != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
            width: 64,
            height: 64,
            child: Icon(icon,
                size: 28, color: onTap == null ? p.textFaint : p.textDim)),
      ),
    );
  }
}

/// Messages › Settings (messages spec §5, §7.2, §8.4).
class MessageSettingsView extends StatefulWidget {
  const MessageSettingsView({
    super.key,
    required this.port,
    required this.settings,
    required this.onQuickReplies,
    required this.onBack,
  });
  final MeshMessagePort port;
  final MessageSettings settings;
  final VoidCallback onQuickReplies;
  final VoidCallback onBack;

  @override
  State<MessageSettingsView> createState() => _MessageSettingsViewState();
}

class _MessageSettingsViewState extends State<MessageSettingsView> {
  ReceiptPolicy? _receipts;
  String? _imported;

  @override
  void initState() {
    super.initState();
    unawaited(widget.port.receiptPolicy().then((r) {
      if (mounted) setState(() => _receipts = r);
    }));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final s = widget.settings;
    final r = _receipts;
    Widget toggle(String key, String title, String sub, bool value,
            ValueChanged<bool>? onChanged) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: CartTile(
            key: Key(key),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            onTap: onChanged == null ? null : () => onChanged(!value),
            child: Row(children: [
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: t.body.copyWith(fontWeight: FontWeight.w700)),
                      Text(sub, style: t.caption),
                    ]),
              ),
              Switch(value: value, onChanged: onChanged),
            ]),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SideHeader(title: 'Messages settings', onBack: widget.onBack),
      Expanded(
        child: ListenableBuilder(
          listenable: s,
          builder: (context, _) =>
              ListView(key: const Key('messages.settings.list'), children: [
            toggle('messages.settings.chime', 'Chime for direct messages',
                'Broadcasts never chime.', s.chime, (v) => s.chime = v),
            toggle(
                'messages.settings.wake',
                'Wake the screen for direct messages',
                'Only when the screen has dimmed.',
                s.wake,
                (v) => s.wake = v),
            toggle(
                'messages.settings.receipts',
                'Send read receipts',
                r == null
                    ? 'Asking the relay box…'
                    : !r.supported
                        ? "This relay box's firmware doesn't say "
                            '(${r.error ?? 'no receipts'}).'
                        : "Tells the sender when you've opened their message. "
                            'Set on the relay box.',
                r?.read ?? false,
                r == null || !r.supported
                    ? null
                    : (v) async {
                        final next = await widget.port.setReadReceipts(v);
                        if (mounted) setState(() => _receipts = next);
                      }),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: CartTile(
                key: const Key('messages.settings.quick'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
                onTap: widget.onQuickReplies,
                child: Row(children: [
                  Expanded(
                      child: Text('Quick replies',
                          style: t.body.copyWith(fontWeight: FontWeight.w700))),
                  Text('${s.quickReplies.length}', style: t.small),
                  const Icon(Icons.chevron_right_rounded),
                ]),
              ),
            ),
            CartTile(
              key: const Key('messages.settings.import'),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              onTap: () async {
                final n = await widget.port.importPetnames();
                if (mounted) {
                  setState(() => _imported = n == 0
                      ? 'No new names on the relay box.'
                      : 'Added $n name${n == 1 ? '' : 's'} from the relay box.');
                }
              },
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Import the relay box's names",
                        style: t.body.copyWith(fontWeight: FontWeight.w700)),
                    Text(_imported ?? 'Names already saved on the box (fav).',
                        style: t.caption),
                  ]),
            ),
          ]),
        ),
      ),
    ]);
  }
}

/// "Unknown · check before resending" (messages spec §4.3): the link
/// dropped before the box answered, so it may already have gone out.
class UnknownSendView extends StatelessWidget {
  const UnknownSendView({
    super.key,
    required this.title,
    required this.onSendAgain,
    required this.onBack,
  });
  final String title;
  final VoidCallback onSendAgain;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SideHeader(title: 'Sent or not?', onBack: onBack),
      Text(
          'The relay box may already have sent this. Check with $title before '
          'sending it again.',
          style: t.body),
      const SizedBox(height: 22),
      Align(
        alignment: Alignment.centerLeft,
        child: HoldToConfirmButton(
          key: const Key('messages.unknown.again'),
          label: 'Hold to send again',
          icon: Icons.send_rounded,
          onConfirmed: (_) => onSendAgain(),
        ),
      ),
    ]);
  }
}

/// A conversation's round badge: `@` for Everyone, the petname's first
/// letter, or `?` for a node with no name.
class Avatar extends StatelessWidget {
  const Avatar(
      {super.key,
      required this.label,
      this.everyone = false,
      this.unknown = false,
      this.size = 48});
  final String label;
  final bool everyone;
  final bool unknown;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
          color: everyone || unknown
              ? p.surfaceHigh
              : p.accent.withValues(alpha: .16),
          shape: BoxShape.circle),
      child: everyone
          ? Icon(Icons.campaign_outlined, size: size * .55, color: p.text)
          : Text(unknown ? '?' : label.characters.first.toUpperCase(),
              style: t.label.copyWith(
                  color: unknown ? p.textDim : p.accent,
                  fontSize: size * .45,
                  fontWeight: FontWeight.w800)),
    );
  }
}
