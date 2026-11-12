import 'dart:async';

import 'package:cart_core/cart_core.dart'
    show
        Conversation,
        MeshMessage,
        MeshMessagePort,
        MeshSendBlocked,
        MessageDir,
        MessageView,
        SendState,
        dmConversation,
        kEveryone;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../info_side.dart';
import '../shell/pane.dart';
import 'ascii_keyboard.dart';
import 'message_alerts.dart';
import 'message_bubble.dart';
import 'message_format.dart';
import 'message_views.dart';

/// The longest text one message may carry (relay spec §5).
const int kMessageBytes = 120;

/// The byte counter shows from here ...
const int kCounterFrom = 90;

/// ... and turns to the warning colour here.
const int kCounterWarn = 105;

/// A key exchange quiet this long says so (messages spec §4.2).
const Duration kKeyExchangeStall = Duration(seconds: 45);

/// How wide the conversation list is beside the thread.
const double kConversationListWidth = 380;

/// The Messages pane's section for its settings (`dash.open(.., section:)`).
const String kMessagesSettingsSection = 'settings';

enum _Side { thread, newChat, identity, name, quickReplies, settings, unknown }

/// Messages (docs/specs/2026-10-27-messages-app.md): a chat with the mesh
/// through the relay box. Full width: the thread beside the conversation
/// list, the list on the driving HUD's side so the HUD costs the list a row
/// and the thread nothing (§2.1). Beside the stage: one column, list then
/// thread (§2.4). The same parked or moving: no lockout of any kind (owner
/// decision 1, 2026-10-27).
///
/// Reads history through the message port's read-only view; every write
/// (send, read, names, drafts) goes through the port.
class MessagesPane extends StatefulWidget {
  const MessagesPane({super.key});

  @override
  State<MessagesPane> createState() => _MessagesPaneState();
}

class _MessagesPaneState extends State<MessagesPane>
    with WidgetsBindingObserver {
  MeshMessagePort? _port;
  MessageAlerts? _alerts;
  StreamSubscription<void>? _sub;
  String _conv = kEveryone;
  _Side _side = _Side.thread;
  String? _nameNode;
  int? _unknownId;
  bool _keyboard = false;
  bool _narrowThread = false;

  /// The side view open now was opened from the list (beside the stage,
  /// its back goes to the list, not the thread).
  bool _sideFromList = false;
  bool _wide = true;
  String? _error;
  bool _resumed = true;
  Timer? _tick;
  late final AsciiEditor _editor = AsciiEditor(maxBytes: kMessageBytes)
    ..addListener(_draftChanged);
  bool _settingDraft = false;

  /// Read state already sent, per conversation.
  final Map<String, DateTime> _readThrough = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _alerts = context.dash.messageAlerts;
    final port = MeshMessageScope.of(context);
    if (identical(port, _port)) return;
    unawaited(_sub?.cancel());
    _port = port;
    _sub = port?.view.changes.listen((_) {
      if (mounted) setState(() {});
    });
    if (port != null) _landOn(context.dashRead.section, port.view);
  }

  /// Where to start: a link's section (`<conv>` or `<conv>|reply`, or
  /// [kMessagesSettingsSection]), else the newest unread DM, else Everyone.
  void _landOn(String? section, MessageView v) {
    if (section == kMessagesSettingsSection) {
      _side = _Side.settings;
      _narrowThread = true;
      return;
    }
    if (section != null && section.isNotEmpty) {
      final parts = section.split('|');
      _open(parts.first, reply: parts.length > 1 && parts[1] == 'reply');
      return;
    }
    final unread = v.conversations().where((c) => c.unread > 0).toList();
    final dm = unread.where((c) => c.conv.startsWith('dm:')).firstOrNull;
    _open((dm ?? unread.firstOrNull)?.conv ?? kEveryone, narrow: false);
  }

  void _open(String conv, {bool reply = false, bool narrow = true}) {
    final port = _port;
    _conv = conv;
    _side = _Side.thread;
    _error = null;
    _narrowThread = narrow;
    _settingDraft = true;
    _editor.set(port?.view
            .conversations()
            .where((c) => c.conv == conv)
            .firstOrNull
            ?.draft ??
        '');
    _settingDraft = false;
    _keyboard = reply;
  }

  void _fromList(_Side side) {
    _side = side;
    _narrowThread = true;
    _sideFromList = true;
  }

  void _draftChanged() {
    if (_settingDraft) return;
    _port?.setDraft(_conv, _editor.value.isEmpty ? null : _editor.value);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _resumed = state == AppLifecycleState.resumed;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    _tick?.cancel();
    final alerts = _alerts;
    if (alerts != null && alerts.viewing == _conv) alerts.viewing = null;
    _editor.dispose();
    super.dispose();
  }

  // ---- read state ---------------------------------------------------------

  /// The thread on screen, the screen awake and Cart Dash in front: what
  /// it shows is read (messages spec §8.4).
  void _afterFrame() {
    if (!mounted) return;
    final dash = context.dashRead;
    final alerts = dash.messageAlerts;
    final showing = _side == _Side.thread && (_wide || _narrowThread);
    alerts.viewing = showing ? _conv : null;
    final port = _port;
    if (port == null || !showing || !alerts.screenAwake || !_resumed) return;
    final newest = port.view
        .thread(_conv, limit: 50)
        .where((m) => m.dir == MessageDir.inbound)
        .lastOrNull;
    if (newest == null) return;
    final c = port.view.conversations().where((c) => c.conv == _conv);
    final last = c.firstOrNull?.lastReadAt;
    if (last != null && !newest.at.isAfter(last)) return;
    final sent = _readThrough[_conv];
    if (sent != null && !newest.at.isAfter(sent)) return;
    _readThrough[_conv] = newest.at;
    unawaited(port.markRead(_conv, newest.at));
  }

  // ---- sending ------------------------------------------------------------

  Future<void> _send() async {
    final port = _port;
    final text = _editor.value.trim();
    if (port == null || text.isEmpty) return;
    final blocked = port.sendBlockedReason;
    if (blocked != null) {
      setState(() => _error = blocked);
      return;
    }
    setState(() => _error = null);
    try {
      _settingDraft = true;
      _editor.clear();
      _settingDraft = false;
      port.setDraft(_conv, null);
      _hideKeyboard();
      await port.send(_conv, text);
    } on MeshSendBlocked catch (e) {
      _editor.set(text);
      if (mounted) setState(() => _error = e.reason);
    }
  }

  Future<void> _retry(MeshMessage m) async {
    final port = _port;
    if (port == null) return;
    try {
      await port.resend(m.id, confirmed: m.state == SendState.unknown);
      if (mounted) setState(() => _side = _Side.thread);
    } on MeshSendBlocked catch (e) {
      if (mounted) setState(() => _error = e.reason);
    }
  }

  void _showKeyboard() {
    setState(() => _keyboard = true);
    if (!_wide) context.dashRead.setComposeWide(true);
  }

  void _hideKeyboard() {
    if (!mounted) return;
    setState(() => _keyboard = false);
    context.dashRead.setComposeWide(false);
  }

  void _quickReply(String q) {
    _editor.set(q);
    setState(() => _error = null);
  }

  // ---- layout -------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final port = _port;
    if (port == null) {
      return const Center(child: Text('Messages are not available here'));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _afterFrame());
    final view = port.view;
    final link = port.link;
    final convs = view.conversations();
    if ((link == 'off' || link == 'unbound' || port.self == null) &&
        convs.isEmpty) {
      return const MessagesSetupCard();
    }
    return LayoutBuilder(builder: (context, box) {
      _wide = box.maxWidth >= kWidePane;
      // Beside the stage the keyboard needs the full width (a Reply link
      // can arrive with it up).
      if (!_wide && _keyboard) {
        WidgetsBinding.instance.addPostFrameCallback(
            (_) => mounted ? context.dashRead.setComposeWide(true) : null);
      }
      final list = _ConversationList(
        port: port,
        conversations: convs,
        selected: _wide && _side == _Side.thread ? _conv : null,
        onSelect: (c) => setState(() => _open(c)),
        onNew: () => setState(() => _fromList(_Side.newChat)),
        onIdentity: () => setState(() => _fromList(_Side.identity)),
        onSettings: () => setState(() => _fromList(_Side.settings)),
      );
      final right = HudInsets(
        area: HudArea.none,
        child: Padding(
          padding: EdgeInsets.only(
              left: _wide ? 16 : 0, right: _wide ? 16 : 0, bottom: 0),
          child: _sideView(context, port, view, link),
        ),
      );
      if (!_wide) {
        return KeyedSubtree(
            key: const Key('messages.narrow'),
            child: _narrowThread ? right : list);
      }
      final divider = Container(
          width: 1,
          margin: const EdgeInsets.symmetric(vertical: 8),
          color: context.palette.line);
      final listBox = SizedBox(width: kConversationListWidth, child: list);
      return Row(
          key: const Key('messages.wide'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: switch (context.dash.settings.infoSide) {
            InfoSide.right => [Expanded(child: right), divider, listBox],
            InfoSide.left => [listBox, divider, Expanded(child: right)],
          });
    });
  }

  Widget _sideView(BuildContext context, MeshMessagePort port, MessageView view,
      String link) {
    void back() => setState(() {
          _side = _Side.thread;
          // Beside the stage: back to where it was opened from.
          if (_sideFromList) _narrowThread = false;
          _sideFromList = false;
        });
    return switch (_side) {
      _Side.newChat => NewConversationView(
          port: port,
          onBack: back,
          onOpen: (node) => setState(() => _open(dmConversation(node)))),
      _Side.identity => IdentityView(port: port, onBack: back),
      _Side.name =>
        NameEditorView(port: port, node: _nameNode ?? '', onBack: back),
      _Side.quickReplies => QuickRepliesView(
          settings: context.dash.messageSettings,
          onBack: () => setState(() => _side = _Side.settings)),
      _Side.settings => MessageSettingsView(
          port: port,
          settings: context.dash.messageSettings,
          onQuickReplies: () => setState(() => _side = _Side.quickReplies),
          onBack: back),
      _Side.unknown => UnknownSendView(
          title: conversationTitle(view, _conv),
          onBack: back,
          onSendAgain: () {
            final m = view.message(_unknownId ?? -1);
            if (m != null) unawaited(_retry(m));
          }),
      _Side.thread => _thread(context, port, view, link),
    };
  }

  // ---- the thread ---------------------------------------------------------

  Widget _thread(BuildContext context, MeshMessagePort port, MessageView view,
      String link) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final rows = view.thread(_conv, limit: 200);
    final peer = peerOf(_conv);
    final queued = [
      for (final m in rows)
        if (m.dir == MessageDir.outbound && m.state == SendState.queued) m
    ];
    _syncTicker(queued.isNotEmpty);
    final hasInbound = rows.any((m) => m.dir == MessageDir.inbound);
    final canHear = dash.speech.available.value && hasInbound;
    final strip = _linkStrip(context, link);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _ThreadHeader(
        view: view,
        conv: _conv,
        compact: !_wide,
        back: _wide
            ? null
            : () => setState(() {
                  _narrowThread = false;
                  _hideKeyboard();
                }),
        onHear:
            canHear ? () => unawaited(dash.messageAlerts.hear(_conv)) : null,
        onName: peer == null
            ? null
            : () => setState(() {
                  _nameNode = peer;
                  _side = _Side.name;
                }),
      ),
      if (strip != null) strip,
      if (queued.isNotEmpty)
        _KeyExchangeStrip(
            name: conversationTitle(view, _conv),
            since: queued.first.at,
            now: dash.now()),
      Expanded(
        child: rows.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                      key: const Key('messages.thread.empty'),
                      _conv == kEveryone
                          ? 'No broadcasts yet. Anything sent here can be '
                              'read by every node in range.'
                          : 'No messages yet. The first message sets up '
                              'encryption with this node, which can take a '
                              'minute.',
                      textAlign: TextAlign.center,
                      style: t.body.copyWith(color: p.textDim)),
                ),
              )
            : LayoutBuilder(
                builder: (context, box) => _MessageList(
                    key: ValueKey('messages.list.$_conv'),
                    view: view,
                    rows: rows,
                    now: dash.now(),
                    maxBubble: box.maxWidth * .6,
                    onTap: (m) => switch (m.state) {
                          SendState.notSent => unawaited(_retry(m)),
                          SendState.unknown => setState(() {
                              _unknownId = m.id;
                              _side = _Side.unknown;
                            }),
                          _ => null,
                        }),
              ),
      ),
      _composer(context, port, view),
    ]);
  }

  void _syncTicker(bool want) {
    if (want && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!want && _tick != null) {
      _tick?.cancel();
      _tick = null;
    }
  }

  Widget? _linkStrip(BuildContext context, String link) {
    final s = switch (link) {
      'offline' => (
          "Relay box offline. Messages can't be sent or received.",
          false
        ),
      'yielded' => (
          'Another device has the relay box. Messages resume when it '
              'disconnects.',
          false
        ),
      'wrong_box' || 'misconfigured' => (
          "This isn't the cart's relay box.",
          true
        ),
      'off' || 'unbound' => ('No relay box: showing history only.', true),
      _ => null,
    };
    if (s == null) return null;
    final p = context.palette;
    final t = context.type;
    return Container(
      key: const Key('messages.strip'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
          color: p.warn.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.warn.withValues(alpha: .5))),
      child: Row(children: [
        Icon(Icons.link_off_rounded, color: p.warn),
        const SizedBox(width: 10),
        Expanded(child: Text(s.$1, style: t.small.copyWith(color: p.text))),
        if (s.$2)
          MessagesButton(
              key: const Key('messages.strip.devices'),
              label: 'Open Devices',
              onTap: () => context.dashRead.openSettings(kRelayBoxPage)),
      ]),
    );
  }

  // ---- the composer -------------------------------------------------------

  Widget _composer(BuildContext context, MeshMessagePort port, MessageView v) {
    final p = context.palette;
    final t = context.type;
    final settings = context.dash.messageSettings;
    final blocked = port.sendBlockedReason;
    return ValueListenableBuilder<String>(
      valueListenable: _editor,
      builder: (context, text, _) {
        final bytes = text.length;
        final canSend = blocked == null && text.trim().isNotEmpty;
        final hint = _conv == kEveryone
            ? 'Message everyone (not encrypted)…'
            : 'Message ${conversationTitle(v, _conv)}…';
        final field = Expanded(
          child: Semantics(
            textField: true,
            label: hint,
            child: GestureDetector(
              key: const Key('messages.field'),
              behavior: HitTestBehavior.opaque,
              onTap: _showKeyboard,
              child: Container(
                constraints: const BoxConstraints(minHeight: 64),
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
                    border: Border.all(
                        color: _keyboard ? p.accent : p.line,
                        width: _keyboard ? 1.5 : 1)),
                child: Row(children: [
                  Icon(
                      _conv == kEveryone
                          ? Icons.campaign_outlined
                          : Icons.lock_outline_rounded,
                      size: 22,
                      color: p.textDim),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                        text.isEmpty ? hint : (_keyboard ? '${text}_' : text),
                        key: const Key('messages.field.text'),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: t.body.copyWith(
                            color: text.isEmpty ? p.textFaint : p.text)),
                  ),
                  if (bytes >= kCounterFrom)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text('$bytes/$kMessageBytes',
                          key: const Key('messages.counter'),
                          style: t.caption.copyWith(
                              color: bytes >= kCounterWarn ? p.warn : null,
                              fontWeight: FontWeight.w700)),
                    ),
                ]),
              ),
            ),
          ),
        );
        final send = MessagesButton(
            key: const Key('messages.send'),
            label: 'Send',
            icon: Icons.send_rounded,
            accent: true,
            onTap: canSend ? () => unawaited(_send()) : null);
        final note = _error ?? blocked;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (note != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 4),
                  child: Text(note,
                      key: const Key('messages.note'),
                      style: t.small.copyWith(color: p.warn)),
                ),
              if (!_keyboard)
                SizedBox(
                  height: 64,
                  child: Row(children: [
                    Expanded(
                      child: ListView(
                        key: const Key('messages.chips'),
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (final q in settings.quickReplies.take(5))
                            Padding(
                              padding: const EdgeInsets.only(
                                  right: 8, top: 4, bottom: 4),
                              child: _Chip(
                                  key: Key('messages.chip.$q'),
                                  label: q,
                                  onTap: () => _quickReply(q)),
                            ),
                        ],
                      ),
                    ),
                    _HeaderIcon(
                        key: const Key('messages.chip.edit'),
                        icon: Icons.edit_note_rounded,
                        label: 'Edit quick replies',
                        onTap: () => setState(() {
                              _side = _Side.quickReplies;
                              _narrowThread = true;
                            })),
                  ]),
                ),
              const SizedBox(height: 8),
              Row(children: [field, const SizedBox(width: 10), send]),
              if (_keyboard)
                AsciiKeyboard(
                    key: const Key('messages.keyboard'),
                    editor: _editor,
                    onSend: canSend ? () => unawaited(_send()) : null,
                    onHide: _hideKeyboard),
            ]);
      },
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.center,
          decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: p.line)),
          child: Text(label, style: t.small.copyWith(color: p.text)),
        ),
      ),
    );
  }
}

/// The thread's title row: the kind, who, the full id, Hear and naming.
class _ThreadHeader extends StatelessWidget {
  const _ThreadHeader({
    required this.view,
    required this.conv,
    this.back,
    this.onHear,
    this.onName,
    this.compact = false,
  });
  final MessageView view;
  final String conv;

  /// Beside the stage: icon buttons, so the name keeps its room.
  final bool compact;
  final VoidCallback? back;
  final VoidCallback? onHear;
  final VoidCallback? onName;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final peer = peerOf(conv);
    final name = petnameOf(view, peer);
    final everyone = conv == kEveryone;
    return SizedBox(
      height: 72,
      child: Row(children: [
        if (back != null)
          Semantics(
            button: true,
            label: 'Back',
            child: GestureDetector(
              key: const Key('messages.thread.back'),
              behavior: HitTestBehavior.opaque,
              onTap: back,
              child: SizedBox(
                  width: 64,
                  height: 64,
                  child: Icon(Icons.chevron_left_rounded,
                      size: 40, color: p.text)),
            ),
          ),
        Icon(everyone ? Icons.campaign_outlined : Icons.lock_outline_rounded,
            size: 28, color: p.textDim),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: everyone
                            ? 'Everyone'
                            : (name ?? shortId(peer ?? ''))),
                    if (name != null)
                      TextSpan(
                          text: '  ${shortId(peer!)}',
                          style: t.small.copyWith(fontFeatures: const [
                            FontFeature.tabularFigures()
                          ])),
                  ]),
                  key: const Key('messages.thread.title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.title.copyWith(fontSize: 26),
                ),
                Text(
                    everyone
                        ? 'Every node in range can read this'
                        : '${peer ?? ''} · encrypted',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.caption),
              ]),
        ),
        if (onHear != null)
          compact
              ? _HeaderIcon(
                  key: const Key('messages.hear'),
                  icon: Icons.volume_up_rounded,
                  label: 'Hear',
                  onTap: onHear!)
              : MessagesButton(
                  key: const Key('messages.hear'),
                  label: 'Hear',
                  icon: Icons.volume_up_rounded,
                  onTap: onHear),
        if (onName != null) ...[
          const SizedBox(width: 8),
          compact
              ? _HeaderIcon(
                  key: const Key('messages.name'),
                  icon: Icons.edit_outlined,
                  label: name == null ? 'Add name' : 'Rename',
                  onTap: onName!)
              : MessagesButton(
                  key: const Key('messages.name'),
                  label: name == null ? 'Add name' : 'Rename',
                  icon: Icons.edit_outlined,
                  onTap: onName),
        ],
      ]),
    );
  }
}

/// A DM queued on the box while it sets up encryption with the peer
/// (messages spec §4.2): how long, and after [kKeyExchangeStall] that
/// nothing has moved. No percentage: the box publishes none.
class _KeyExchangeStrip extends StatelessWidget {
  const _KeyExchangeStrip(
      {required this.name, required this.since, required this.now});
  final String name;
  final DateTime since;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final d = now.difference(since);
    final stalled = d >= kKeyExchangeStall;
    final c = stalled ? p.warn : p.accent;
    final secs = d.inSeconds < 0 ? 0 : d.inSeconds;
    final elapsed = secs < 60
        ? '${secs}s'
        : '${secs ~/ 60}m ${(secs % 60).toString().padLeft(2, '0')}s';
    return Container(
      key: const Key('messages.keyx'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
          color: c.withValues(alpha: .08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.withValues(alpha: .4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.lock_clock_outlined, color: c),
          const SizedBox(width: 10),
          Expanded(
              child: Text("Setting up encryption with $name's node",
                  style: t.small.copyWith(color: p.text))),
          Text(elapsed, style: t.caption),
        ]),
        if (stalled)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
                "No answer yet. $name's node may be out of range or asleep. "
                'Your message stays queued on the relay box.',
                key: const Key('messages.keyx.stalled'),
                style: t.caption),
          ),
      ]),
    );
  }
}

/// The thread's rows, newest at the bottom: day dividers, the box's gap
/// markers, sender labels on each run in Everyone, the bubbles.
class _MessageList extends StatelessWidget {
  const _MessageList({
    super.key,
    required this.view,
    required this.rows,
    required this.now,
    required this.maxBubble,
    required this.onTap,
  });
  final MessageView view;
  final List<MeshMessage> rows;
  final DateTime now;
  final double maxBubble;
  final void Function(MeshMessage m) onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final items = <Widget>[];
    MeshMessage? prev;
    for (final m in rows) {
      if (prev == null || !sameDay(prev.at, m.at)) {
        items.add(ThreadDivider(
            key: Key('messages.day.${m.id}'), label: dayLabel(m.at, now)));
        prev = null;
      }
      if (m.dir == MessageDir.gap) {
        items.add(ThreadDivider(
            key: Key('messages.gap.${m.id}'), label: m.body, warn: true));
        prev = m;
        continue;
      }
      // Everyone: a label on the first bubble of each sender's run.
      if (m.conv == kEveryone) {
        final run = prev != null &&
            prev.dir == m.dir &&
            prev.peer == m.peer &&
            m.at.difference(prev.at) < const Duration(minutes: 5);
        if (!run) {
          final out = m.dir == MessageDir.outbound;
          final name = petnameOf(view, m.peer);
          items.add(Align(
            alignment: out ? Alignment.centerRight : Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
              child: Text(
                  out
                      ? 'You'
                      : name == null
                          ? '${shortId(m.peer ?? '')} (no name)'
                          : '$name  ${shortId(m.peer!)}',
                  key: Key('messages.sender.${m.id}'),
                  style: t.caption.copyWith(fontWeight: FontWeight.w700)),
            ),
          ));
        }
      }
      final tappable =
          m.state == SendState.notSent || m.state == SendState.unknown;
      items.add(MessageBubble(
          key: ValueKey('bubble.w.${m.id}'),
          message: m,
          maxWidth: maxBubble,
          onTap: tappable ? () => onTap(m) : null));
      prev = m;
    }
    return ListView.builder(
      key: const Key('messages.thread'),
      reverse: true,
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: items.length,
      itemBuilder: (context, i) => items[items.length - 1 - i],
    );
  }
}

/// The conversation list: Everyone pinned first, then DMs by last activity
/// (messages spec §3). On the HUD's side its header sits beside the HUD
/// and its rows start below it.
class _ConversationList extends StatelessWidget {
  const _ConversationList({
    required this.port,
    required this.conversations,
    required this.selected,
    required this.onSelect,
    required this.onNew,
    required this.onIdentity,
    required this.onSettings,
  });
  final MeshMessagePort port;
  final List<Conversation> conversations;
  final String? selected;
  final ValueChanged<String> onSelect;
  final VoidCallback onNew;
  final VoidCallback onIdentity;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final hud = HudInsets.of(context);
    final view = port.view;
    final now = context.dash.now();
    final self = port.self;
    final everyone = conversations.where((c) => c.conv == kEveryone);
    final dms = conversations.where((c) => c.conv != kEveryone).toList();
    final ordered = [
      everyone.firstOrNull ??
          Conversation(
              conv: kEveryone, lastAt: DateTime.fromMillisecondsSinceEpoch(0)),
      ...dms,
    ];
    final compact = hud.active;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(children: [
          Expanded(
              child: Text('Messages',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.title)),
          if (!compact) ...[
            _HeaderIcon(
                key: const Key('messages.settingsButton'),
                icon: Icons.tune_rounded,
                label: 'Messages settings',
                onTap: onSettings),
            const SizedBox(width: 6),
            MessagesButton(
                key: const Key('messages.newButton'),
                label: 'New',
                icon: Icons.add_rounded,
                onTap: onNew),
          ],
        ]),
        GestureDetector(
          key: const Key('messages.self'),
          behavior: HitTestBehavior.opaque,
          onTap: onIdentity,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
                self == null
                    ? 'This cart: no relay box'
                    : compact
                        ? 'This cart\n${shortId(self.nodeId)}'
                        : 'This cart  ${groupedId(self.nodeId)}',
                style: t.caption.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ),
        ),
        if (compact)
          Row(children: [
            _HeaderIcon(
                key: const Key('messages.newButton'),
                icon: Icons.add_comment_outlined,
                label: 'New conversation',
                onTap: onNew),
            _HeaderIcon(
                key: const Key('messages.settingsButton'),
                icon: Icons.tune_rounded,
                label: 'Messages settings',
                onTap: onSettings),
          ]),
      ],
    );
    final list = ListView(
      key: const Key('messages.conversations'),
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        for (final c in ordered)
          _ConversationRow(
              key: Key('messages.row.${c.conv}'),
              view: view,
              conversation: c,
              now: now,
              selected: c.conv == selected,
              onTap: () => onSelect(c.conv)),
      ],
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (compact)
        SizedBox(
            height: hud.bottom,
            child: HudClear(
                child: Padding(
                    padding: const EdgeInsets.only(left: 8, right: 8),
                    child: header)))
      else
        Padding(padding: const EdgeInsets.only(bottom: 8), child: header),
      Expanded(child: HudInsets(area: HudArea.none, child: list)),
      if (dms.isEmpty && everyone.isEmpty)
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
              'No messages yet. Messages to this cart arrive while the key '
              'is on.',
              key: const Key('messages.list.empty'),
              style: t.small.copyWith(color: p.textDim)),
        ),
    ]);
  }
}

class _HeaderIcon extends StatelessWidget {
  const _HeaderIcon(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
              width: 64,
              height: 64,
              child: Icon(icon, size: 30, color: context.palette.textDim)),
        ),
      );
}

class _ConversationRow extends StatelessWidget {
  const _ConversationRow({
    super.key,
    required this.view,
    required this.conversation,
    required this.now,
    required this.selected,
    required this.onTap,
  });
  final MessageView view;
  final Conversation conversation;
  final DateTime now;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = conversation;
    final everyone = c.conv == kEveryone;
    final peer = peerOf(c.conv);
    final name = petnameOf(view, peer);
    final last = view.thread(c.conv, limit: 1).lastOrNull;
    final preview = last == null
        ? (everyone ? 'Message everyone on the mesh' : 'No messages yet')
        : (c.draft != null ? 'Draft: ${c.draft}' : previewLine(view, last));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: CartTile(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        selected: selected,
        onTap: onTap,
        semanticLabel: everyone ? 'Everyone' : (name ?? shortId(peer ?? '')),
        child: Row(children: [
          Avatar(
              label: name ?? '?',
              everyone: everyone,
              unknown: !everyone && name == null),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(
                          text: everyone
                              ? 'Everyone'
                              : (name ?? shortId(peer ?? ''))),
                      if (name != null)
                        TextSpan(
                            text: '  ${shortId(peer!)}',
                            style: t.caption.copyWith(
                                fontWeight: FontWeight.w500,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ])),
                    ]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.body.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                if (last != null)
                  Text(listTime(c.lastAt, now), style: t.caption),
              ]),
              const SizedBox(height: 2),
              Row(children: [
                Expanded(
                  child: Text(preview,
                      key: Key('messages.preview.${c.conv}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.small),
                ),
                if (c.unread > 0) UnreadBadge(count: c.unread),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// An unread count: a pill that is gone at 0, capped at `99+`.
class UnreadBadge extends StatelessWidget {
  const UnreadBadge({super.key, required this.count, this.size = 28});
  final int count;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
          color: p.accent, borderRadius: BorderRadius.circular(size / 2)),
      child: Text(count > 99 ? '99+' : '$count',
          style: t.caption.copyWith(
              color: Colors.white,
              fontSize: size * .55,
              fontWeight: FontWeight.w800)),
    );
  }
}
