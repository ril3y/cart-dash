import 'dart:async';

import 'package:cart_core/cart_core.dart'
    show MeshInbound, MeshMessage, MeshMessagePort, MessageDir, MessageView;
import 'package:flutter/foundation.dart';

import '../control/notice_center.dart';
import 'message_format.dart';
import 'message_settings.dart';
import 'message_speech.dart';

/// A banner is shown this long (a touch on it pauses the clock) ...
const Duration kBannerLife = Duration(seconds: 10);

/// ... a new one at most this often (relay spec §8); inside the window the
/// one up updates in place ...
const Duration kBannerEvery = Duration(seconds: 5);

/// ... and one that never got on screen (a weather warning was up) is
/// dropped after this.
const Duration kBannerStale = Duration(minutes: 2);

/// The chime at most this often, and once a minute per conversation.
const Duration kChimeEvery = Duration(seconds: 10);
const Duration kChimePerConversation = Duration(minutes: 1);

/// Hear speaks at most this many messages at a time.
const int kHearMax = 5;

/// The notice kind messages post under.
const String kMessageNoticeKind = 'message';

/// What the message banner shows (messages spec §7.3): always the text.
@immutable
class MessageBannerData {
  const MessageBannerData({
    required this.conv,
    required this.title,
    required this.at,
    required this.body,
    required this.count,
    required this.dm,
    this.peer,
    this.silent = false,
  });

  /// The conversation, or null when it covers several (opens the list).
  final String? conv;

  /// `Maria`, `5B20C4D1`, `Everyone`, or `2 people`.
  final String title;

  /// The sender's node (its short id goes beside a petname).
  final String? peer;
  final DateTime at;

  /// The newest message's text (two lines on the banner).
  final String body;

  /// Messages it stands for (`· 3 new` when more than one).
  final int count;
  final bool dm;

  /// A starred broadcaster: no chime.
  final bool silent;
}

/// The Messages alert policy (messages spec §7): one banner over the pane,
/// the DM chime, waking a dimmed screen, one Control Center notice per
/// conversation with unread messages (title only, never the text), and
/// Hear. Owned by `DashController` (built-in code only) and re-attached to
/// each backend's message port; no mini app can reach it.
///
/// | Message | Banner | Chime | Wakes |
/// |---|---|---|---|
/// | DM | yes | yes (setting) | yes (setting) |
/// | broadcast from a starred petname | yes, silent | no | no |
/// | any other broadcast | no (badge) | no | no |
/// | the conversation already on screen, screen awake | no | no | no |
class MessageAlerts extends ChangeNotifier {
  MessageAlerts({
    required this.settings,
    required this.notices,
    required this.speech,
    required DateTime Function() clock,
    required void Function(String? section) openMessages,
  })  : _now = clock,
        _open = openMessages;

  final MessageSettings settings;
  final NoticeCenter notices;
  final MessageSpeech speech;
  final DateTime Function() _now;
  final void Function(String? section) _open;

  MeshMessagePort? _port;
  int _hearGeneration = 0;
  StreamSubscription<MeshInbound>? _inboundSub;
  StreamSubscription<void>? _changesSub;
  final _wakes = StreamController<String>.broadcast(sync: true);

  /// The conversation the Messages pane shows now, or null.
  String? viewing;

  /// Messages is turned on (Apps › Edit). Off, a message alerts nothing:
  /// no banner, chime, wake or speech (its notices are hidden by the
  /// shell). Turning it off clears a banner and stops reading aloud.
  bool get appEnabled => _appEnabled;
  bool _appEnabled = true;
  set appEnabled(bool on) {
    if (on == _appEnabled) return;
    _appEnabled = on;
    if (!on) {
      _hearGeneration++;
      unawaited(speech.stop());
      _clearBanner();
    }
  }

  /// The screen is not dimmed (the dim layer keeps this current).
  bool screenAwake = true;

  MessageBannerData? _banner;
  final Set<String> _bannerConvs = {};
  DateTime? _bannerMade;

  /// Cool-downs run on timers (monotonic, and fake in tests), not the
  /// wall clock.
  Timer? _bannerCool, _chimeCool;
  final Map<String, Timer> _chimeCoolFor = {};
  bool _shown = false;
  bool _held = false;
  Timer? _life, _stale;

  /// Conversations with a notice posted.
  final Set<String> _noticed = {};

  /// Asks the dim layer to wake the screen (a DM).
  Stream<String> get wakes => _wakes.stream;

  /// What the banner layer shows, or null.
  MessageBannerData? get banner => _banner;

  MessageView? get view => _port?.view;

  /// Follows [port], or suspends playback and subscriptions during shutdown.
  void attach(MeshMessagePort? port) {
    if (identical(port, _port)) return;
    unawaited(_inboundSub?.cancel());
    unawaited(_changesSub?.cancel());
    if (_port != null) {
      _hearGeneration++;
      unawaited(speech.stop());
    }
    _port = port;
    _inboundSub = port?.inbound.listen(_onInbound);
    _changesSub = port?.view.changes.listen((_) => _syncNotices());
    _clearBanner();
    _syncNotices();
  }

  // ---- policy -------------------------------------------------------------

  void _onInbound(MeshInbound e) {
    final view = _port?.view;
    if (view == null) return;
    final m = view.message(e.id);
    if (m == null) return;
    if (!_appEnabled) return;
    final onScreen = viewing == e.conv && screenAwake;
    if (onScreen) return;
    if (!e.dm && !e.starred) return; // badge only
    final now = _now();
    if (e.dm) {
      if (settings.wake) _wakes.add('message');
      _maybeChime(e.conv);
    }
    _bannerFor(e, m, view, now);
  }

  static bool _cooling(Timer? t) => t != null && t.isActive;

  void _maybeChime(String conv) {
    if (!settings.chime) return;
    if (_cooling(_chimeCool) || _cooling(_chimeCoolFor[conv])) return;
    _chimeCool = Timer(kChimeEvery, () {});
    _chimeCoolFor[conv]?.cancel();
    _chimeCoolFor[conv] = Timer(kChimePerConversation, () {});
    unawaited(speech.chime());
  }

  void _bannerFor(
      MeshInbound e, MeshMessage m, MessageView view, DateTime now) {
    final b = _banner;
    if (b != null) {
      // Update the one up in place.
      _bannerConvs.add(e.conv);
      final same = _bannerConvs.length == 1;
      _banner = MessageBannerData(
          conv: same ? e.conv : null,
          title: same ? b.title : '${_bannerConvs.length} conversations',
          peer: same ? e.from : null,
          at: m.at,
          body: same ? m.body : '${senderName(view, e.from)}: ${m.body}',
          count: b.count + 1,
          dm: b.dm || e.dm,
          silent: b.silent && !e.dm);
      notifyListeners();
      return;
    }
    if (_cooling(_bannerCool)) return;
    _bannerCool = Timer(kBannerEvery, () {});
    _bannerMade = now;
    _bannerConvs
      ..clear()
      ..add(e.conv);
    _shown = false;
    _banner = MessageBannerData(
        conv: e.conv,
        title: e.dm ? senderName(view, e.from) : 'Everyone',
        peer: e.from,
        at: m.at,
        body: e.dm ? m.body : '${senderName(view, e.from)}: ${m.body}',
        count: 1,
        dm: e.dm,
        silent: !e.dm);
    _stale?.cancel();
    _stale = Timer(kBannerStale, () {
      if (!_shown) _clearBanner();
    });
    notifyListeners();
  }

  // ---- the banner layer ---------------------------------------------------

  /// The layer put the banner on screen: its clock starts.
  void bannerShown() {
    if (_banner == null || _shown) return;
    _shown = true;
    _restartLife();
  }

  /// A finger on the banner holds it ...
  void hold() {
    _held = true;
    _life?.cancel();
  }

  /// ... and lifting it starts the clock again.
  void release() {
    if (!_held) return;
    _held = false;
    if (_shown) _restartLife();
  }

  void _restartLife() {
    _life?.cancel();
    _life = Timer(kBannerLife, () {
      if (!_held) _clearBanner();
    });
  }

  /// × or a swipe. Not reading: the message stays unread.
  void dismiss() => _clearBanner();

  /// Tap: Messages at the conversation (the list for several).
  void openBanner() {
    final conv = _banner?.conv;
    _clearBanner();
    _open(conv);
  }

  /// Reply: the conversation, keyboard up.
  void reply(String conv) {
    _clearBanner();
    _open('$conv|reply');
  }

  void _clearBanner() {
    _life?.cancel();
    _stale?.cancel();
    _held = false;
    _shown = false;
    if (_banner == null) return;
    _banner = null;
    _bannerMade = null;
    notifyListeners();
  }

  /// When the banner was made (tests).
  @visibleForTesting
  DateTime? get bannerMade => _bannerMade;

  // ---- Hear ---------------------------------------------------------------

  /// Speaks [conv]'s unread messages (at most [kHearMax], oldest first), or
  /// its newest one when nothing is unread, and marks what it spoke read.
  /// Unknown broadcasters are never read aloud. Returns how many it spoke.
  Future<int> hear(String conv) async {
    final port = _port;
    if (port == null || !_appEnabled || !speech.available.value) return 0;
    final view = port.view;
    final generation = ++_hearGeneration;
    final pick = [...view.unreadForHear(conv, limit: kHearMax)];
    if (pick.isEmpty) {
      final c = view.conversations().where((c) => c.conv == conv).firstOrNull;
      if (c == null || c.unread > 0) return 0;
      final last = view
          .thread(conv, limit: 200)
          .reversed
          .where((m) =>
              m.dir == MessageDir.inbound &&
              (m.isDm || view.petname(m.peer ?? '') != null))
          .firstOrNull;
      if (last == null) return 0;
      pick.add(last);
    }
    if (_banner?.conv == conv) _clearBanner();
    var heard = 0;
    for (final m in pick) {
      if (generation != _hearGeneration) break;
      final ok = await speech.speak('${_spoken(view, m.peer)} says: ${m.body}');
      // Stopped, turned off or detached while it spoke: not heard.
      if (!ok ||
          generation != _hearGeneration ||
          !_appEnabled ||
          !identical(port, _port)) {
        break;
      }
      heard++;
      if (view.isUnread(m)) await port.markHeard(m.id);
    }
    return heard;
  }

  static String _spoken(MessageView v, String? node) {
    final name = petnameOf(v, node);
    if (name != null) return name;
    if (node == null) return 'You';
    return 'a node ending ${node.substring(node.length - 4).split('').join(' ')}';
  }

  // ---- Control Center ----------------------------------------------------

  void _syncNotices() {
    final view = _port?.view;
    if (view == null) return;
    final open = <String>{};
    for (final c in view.conversations()) {
      if (c.unread <= 0) continue;
      open.add(c.conv);
      final title = conversationTitle(view, c.conv);
      notices.post(
          kind: kMessageNoticeKind,
          title: '$title · ${c.unread} new '
              'message${c.unread == 1 ? '' : 's'}',
          route: 'messages:${c.conv}',
          dedupeKey: 'msg:${c.conv}',
          at: c.lastAt);
    }
    for (final conv in _noticed.difference(open)) {
      notices.removeKey('msg:$conv');
    }
    // Notices from an earlier run whose conversation is read now.
    for (final n in notices.notices) {
      final k = n.dedupeKey;
      if (n.kind == kMessageNoticeKind &&
          k != null &&
          k.startsWith('msg:') &&
          !open.contains(k.substring(4))) {
        notices.removeKey(k);
      }
    }
    _noticed
      ..clear()
      ..addAll(open);
  }

  @override
  void dispose() {
    _hearGeneration++;
    _port = null;
    unawaited(speech.stop());
    _life?.cancel();
    _stale?.cancel();
    _bannerCool?.cancel();
    _chimeCool?.cancel();
    for (final t in _chimeCoolFor.values) {
      t.cancel();
    }
    unawaited(_inboundSub?.cancel());
    unawaited(_changesSub?.cancel());
    unawaited(_wakes.close());
    super.dispose();
  }
}
