import 'package:cart_core/cart_core.dart'
    show MessageDir, MessageView, MeshMessage, SendState, kEveryone;

import '../time/wall_clock.dart';

/// Display grammar for Messages (docs/specs/2026-10-27-messages-app.md §0,
/// §3, §4): who, when, and the send-state words. One place, so the list,
/// the thread, the banner and the widget never disagree.

/// The first 8 hex digits of a node id (shown beside a petname, or alone
/// when there is none).
String shortId(String node) =>
    node.length <= 8 ? node.toUpperCase() : node.substring(0, 8).toUpperCase();

/// The full id in groups of four: `4C1D 9A02 51EE 77A0`.
String groupedId(String node) {
  final n = node.toUpperCase();
  return [
    for (var i = 0; i < n.length; i += 4)
      n.substring(i, i + 4 > n.length ? n.length : i + 4)
  ].join(' ');
}

/// The DM peer of [conv] (`dm:<16hex>`), or null for Everyone.
String? peerOf(String conv) =>
    conv.startsWith('dm:') ? conv.substring(3).toUpperCase() : null;

/// The owner's petname for [node], or null.
String? petnameOf(MessageView v, String? node) =>
    node == null ? null : v.petname(node)?.name;

/// A sender as one string: the petname, else the short id.
String senderName(MessageView v, String? node) =>
    node == null ? 'You' : (petnameOf(v, node) ?? shortId(node));

/// A conversation's title: `Everyone`, the petname, or the short id.
String conversationTitle(MessageView v, String conv) =>
    conv == kEveryone ? 'Everyone' : senderName(v, peerOf(conv));

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

int _dayDiff(DateTime at, DateTime now) {
  final a = displayClock.wall(at), n = displayClock.wall(now);
  return DateTime.utc(n.year, n.month, n.day)
      .difference(DateTime.utc(a.year, a.month, a.day))
      .inDays;
}

/// A list row's time (BM2 D15): today `9:41`, up to six days back `Tue`,
/// older `Oct 18`.
String listTime(DateTime at, DateTime now) {
  final d = _dayDiff(at, now);
  if (d <= 0) return displayClock.time(at);
  final w = displayClock.wall(at);
  if (d <= 6) return _weekdays[w.weekday - 1];
  return '${_months[w.month - 1]} ${w.day}';
}

/// A day divider: `TODAY`, `YESTERDAY`, `TUE OCT 21`.
String dayLabel(DateTime at, DateTime now) {
  final d = _dayDiff(at, now);
  if (d <= 0) return 'TODAY';
  if (d == 1) return 'YESTERDAY';
  final w = displayClock.wall(at);
  return '${_weekdays[w.weekday - 1]} ${_months[w.month - 1]} ${w.day}'
      .toUpperCase();
}

/// The same calendar day in the owner's zone.
bool sameDay(DateTime a, DateTime b) => _dayDiff(a, b) == 0;

/// A bubble's time: every bubble has one; an estimated one reads `~9:12`.
String bubbleTime(MeshMessage m) =>
    '${m.atApprox ? '~' : ''}${displayClock.time(m.at)}';

/// The one word a bubble's footer says for [s] (§4.4).
String stateWord(SendState s) => switch (s) {
      SendState.sending => 'Sending',
      SendState.queued => 'Queued',
      SendState.sent => 'Sent',
      SendState.delivered => 'Delivered',
      SendState.read => 'Read',
      SendState.unknown => 'Unknown · check before resending',
      SendState.notSent => 'Not sent · tap to retry',
    };

/// The honest long form behind each word (long-press).
String stateLong(SendState s, {String? hint}) => switch (s) {
      SendState.sending => 'Written to the relay box; waiting for its answer.',
      SendState.queued => 'Queued on the relay box while it sets up '
          'encryption with this node.',
      SendState.sent =>
        'The relay box transmitted it. Nothing has confirmed it arrived.',
      SendState.delivered =>
        'Their node confirmed it decrypted this, not that anyone read it.',
      SendState.read => 'They opened this message.',
      SendState.unknown => 'The link dropped before the relay box answered. '
          'It may already have gone out.',
      SendState.notSent => hint == null || hint.isEmpty
          ? 'The relay box did not send it. Tap to try again.'
          : 'Not sent: $hint. Tap to try again.',
    };

/// One line for a list row or the widget: `you: ` before our own text,
/// and in Everyone the sender before theirs.
String previewLine(MessageView v, MeshMessage? m) {
  if (m == null) return '';
  return switch (m.dir) {
    MessageDir.outbound => 'you: ${m.body}',
    MessageDir.gap => m.body,
    MessageDir.inbound when m.conv == kEveryone =>
      '${senderName(v, m.peer)}: ${m.body}',
    MessageDir.inbound => m.body,
  };
}
