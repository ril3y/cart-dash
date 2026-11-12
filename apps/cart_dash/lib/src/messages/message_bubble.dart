import 'package:cart_core/cart_core.dart'
    show MeshMessage, MessageDir, SendState;
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import 'message_format.dart';

/// One message (messages spec §4.1): inbound on the left on the surface
/// colour, ours on the right tinted with the accent. Every bubble has a
/// time; ours add the state word and its glyph, and a check appears only
/// for what a real receipt (or the box's own ack) earned (§4.4). Bodies are
/// plain text: nothing is detected or acted on.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    required this.maxWidth,
    this.onTap,
  });

  final MeshMessage message;

  /// 60 % of the thread column.
  final double maxWidth;

  /// Not sent: retry; Unknown: the "check before resending" view.
  final VoidCallback? onTap;

  static const double radius = CartMetrics.tileRadius;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final m = message;
    final out = m.dir == MessageDir.outbound;
    final state = m.state;
    final (Color fill, Color border) = switch (state) {
      _ when !out => (p.surface, p.line),
      SendState.unknown => (p.warn.withValues(alpha: .10), p.warn),
      SendState.notSent => (p.fault.withValues(alpha: .10), p.fault),
      _ => (p.accent.withValues(alpha: .14), p.accent.withValues(alpha: .45)),
    };
    final footer = Row(mainAxisSize: MainAxisSize.min, children: [
      if (out && state != null) ...[
        _StateGlyph(state: state),
        const SizedBox(width: 6),
        Flexible(
          child: Tooltip(
            message: stateLong(state, hint: m.hint),
            triggerMode: TooltipTriggerMode.longPress,
            child: Text(stateWord(state),
                key: Key('bubble.state.${m.id}'),
                style: t.caption.copyWith(
                    color: switch (state) {
                      SendState.unknown => p.warn,
                      SendState.notSent => p.fault,
                      SendState.read => p.accent,
                      _ => p.textDim,
                    },
                    fontWeight: FontWeight.w600)),
          ),
        ),
        const SizedBox(width: 10),
      ],
      Text(bubbleTime(m), key: Key('bubble.time.${m.id}'), style: t.caption),
    ]);
    final bubble = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, minWidth: 140),
      child: Container(
        key: Key('bubble.${m.id}'),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: BoxDecoration(
          color: fill,
          border: Border.all(color: border, width: 1.5),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(radius),
            topRight: const Radius.circular(radius),
            bottomLeft: Radius.circular(out ? radius : 6),
            bottomRight: Radius.circular(out ? 6 : radius),
          ),
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_breakable(m.body), style: t.body),
              const SizedBox(height: 4),
              Align(alignment: Alignment.centerRight, child: footer),
            ]),
      ),
    );
    return Align(
      alignment: out ? Alignment.centerRight : Alignment.centerLeft,
      child: onTap == null
          ? bubble
          : Semantics(
              button: true,
              child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: bubble)),
    );
  }

  /// Long unbroken runs (hex, links) may wrap anywhere.
  static String _breakable(String s) =>
      s.replaceAllMapped(RegExp(r'\S{24,}'), (m) => m[0]!.split('').join('​'));
}

/// The glyph before a state word: a pulse while waiting, one check for
/// Sent (our node transmitted), two for Delivered and Read (receipts).
class _StateGlyph extends StatelessWidget {
  const _StateGlyph({required this.state});
  final SendState state;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return switch (state) {
      SendState.sending || SendState.queued => Container(
          key: const Key('bubble.pulse'),
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: p.textDim, shape: BoxShape.circle)),
      SendState.sent => Icon(Icons.check_rounded,
          key: const Key('bubble.check1'), size: 18, color: p.textDim),
      SendState.delivered => Icon(Icons.done_all_rounded,
          key: const Key('bubble.check2'), size: 18, color: p.textDim),
      SendState.read => Icon(Icons.done_all_rounded,
          key: const Key('bubble.check2'), size: 18, color: p.accent),
      SendState.unknown =>
        Icon(Icons.help_outline_rounded, size: 18, color: p.warn),
      SendState.notSent =>
        Icon(Icons.error_outline_rounded, size: 18, color: p.fault),
    };
  }
}

/// A divider between days (`TODAY`), or the box's gap marker.
class ThreadDivider extends StatelessWidget {
  const ThreadDivider({super.key, required this.label, this.warn = false});
  final String label;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final c = warn ? p.warn : p.textDim;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(children: [
        Expanded(child: Container(height: 1, color: p.line)),
        Flexible(
          flex: warn ? 6 : 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(label,
                textAlign: TextAlign.center,
                style: t.caption.copyWith(
                    color: c,
                    letterSpacing: warn ? 0 : 1.6,
                    fontWeight: FontWeight.w700)),
          ),
        ),
        Expanded(child: Container(height: 1, color: p.line)),
      ]),
    );
  }
}
