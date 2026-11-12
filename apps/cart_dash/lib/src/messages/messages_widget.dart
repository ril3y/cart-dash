import 'dart:async';

import 'package:cart_core/cart_core.dart'
    show Conversation, MeshMessagePort, kEveryone;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../dash_controller.dart';
import '../widgets/widget_spec.dart';
import 'message_format.dart';
import 'messages_app.dart' show UnreadBadge;

/// The Messages Home widget (`builtin.messages.summary`, messages spec
/// §2.5): unread DMs as the one figure, the newest conversations with one
/// line of text each (always shown, parked or moving: owner decision 12),
/// and Hear. No send controls: a message is neither harmless nor instant
/// (Home-widget rule 5); Hear is both. Tapping it opens Messages (the grid).
class MessagesWidget extends StatefulWidget {
  const MessagesWidget({super.key, required this.span});
  final GridSpan span;

  @override
  State<MessagesWidget> createState() => _MessagesWidgetState();
}

class _MessagesWidgetState extends State<MessagesWidget> {
  MeshMessagePort? _port;
  StreamSubscription<void>? _sub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final port = MeshMessageScope.of(context);
    if (identical(port, _port)) return;
    unawaited(_sub?.cancel());
    _port = port;
    _sub = port?.view.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final port = _port;
    final dash = context.dash;
    final link = port?.link ?? 'off';
    final view = port?.view;
    final convs = view?.conversations() ?? const <Conversation>[];
    if (port == null ||
        view == null ||
        ((link == 'off' || link == 'unbound') && convs.isEmpty)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Messages', style: t.label.copyWith(fontWeight: FontWeight.w700)),
        const Spacer(),
        Text('—', style: t.numberL.copyWith(color: p.textFaint)),
        Text('Set up the relay box in Settings › Devices',
            key: const Key('widget.messages.setup'), style: t.small),
      ]);
    }
    final stale = link != 'ready' && link != 'sim';
    final unread = view.unreadDms;
    final bc = view.unreadBroadcast;
    final now = dash.now();
    // Newest unread DM first, then the rest by activity.
    final order = [
      ...convs.where((c) => c.unread > 0 && c.conv != kEveryone),
      ...convs.where((c) => !(c.unread > 0 && c.conv != kEveryone)),
    ];
    final rowsFit = switch ((widget.span.cols, widget.span.rows)) {
      (_, 1) => 1,
      (1, _) => 3,
      _ => 5,
    };
    final newestDm = order.where((c) => c.conv != kEveryone).firstOrNull;
    final hearConv =
        newestDm?.unread != null && newestDm!.unread > 0 ? newestDm.conv : null;
    final canHear = hearConv != null && dash.speech.available.value;
    final header = Row(children: [
      Text('Messages', style: t.label.copyWith(fontWeight: FontWeight.w700)),
      const Spacer(),
      Text(unread == 0 ? 'No new' : '$unread new',
          key: const Key('widget.messages.count'),
          style: t.label.copyWith(
              color: stale ? p.textFaint : (unread > 0 ? p.accent : p.textDim),
              fontWeight: FontWeight.w700)),
    ]);
    Widget row(Conversation c) {
      final last = view.thread(c.conv, limit: 1).lastOrNull;
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(conversationTitle(view, c.conv),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.small.copyWith(
                      color: stale ? p.textFaint : p.text,
                      fontWeight: FontWeight.w700)),
            ),
            if (c.unread > 0) ...[
              UnreadBadge(count: c.unread, size: 24),
              const SizedBox(width: 6),
            ],
            Text(listTime(c.lastAt, now), style: t.caption),
          ]),
          if (last != null)
            Text(previewLine(view, last),
                key: Key('widget.messages.text.${c.conv}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.caption.copyWith(color: stale ? p.textFaint : null)),
        ]),
      );
    }

    final hear = canHear
        ? Align(
            alignment: Alignment.bottomRight,
            child: Semantics(
              button: true,
              label: 'Hear',
              child: GestureDetector(
                key: const Key('widget.messages.hear'),
                behavior: HitTestBehavior.opaque,
                onTap: () => unawaited(dash.messageAlerts.hear(hearConv)),
                child: Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                      color: p.surfaceHigh,
                      borderRadius: BorderRadius.circular(28)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.volume_up_rounded, color: p.text),
                    const SizedBox(width: 8),
                    Text('Hear', style: t.small.copyWith(color: p.text)),
                  ]),
                ),
              ),
            ),
          )
        : null;
    if (widget.span == GridSpan.small) {
      final c = newestDm;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Messages', style: t.label.copyWith(fontWeight: FontWeight.w700)),
        Text(unread == 0 ? 'No new' : '$unread new',
            key: const Key('widget.messages.count'),
            style: t.numberL.copyWith(
                color: stale ? p.textFaint : (unread > 0 ? p.accent : p.text))),
        const Spacer(),
        if (c != null)
          Text(
              '${conversationTitle(view, c.conv)}  '
              '${listTime(c.lastAt, now)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.small.copyWith(fontWeight: FontWeight.w700)),
        if (c != null && petnameOf(view, peerOf(c.conv)) != null)
          Text(shortId(peerOf(c.conv)!), style: t.caption),
        if (bc > 0) Text('Everyone · $bc new', style: t.caption),
        if (stale) Text('Relay box offline', style: t.caption),
      ]);
    }
    return Stack(children: [
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        if (stale)
          Text('Relay box offline',
              key: const Key('widget.messages.offline'), style: t.caption),
        for (final c in order.take(rowsFit)) row(c),
        if (rowsFit == 1 && bc > 0 && order.first.conv != kEveryone)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Everyone · $bc new', style: t.caption),
          ),
      ]),
      if (hear != null) Positioned(right: 0, bottom: 0, child: hear),
    ]);
  }
}
