import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../apps/weather_app.dart' show kWeatherAppId;
import '../bus_model.dart';
import '../control/control_center.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';
import '../weather/weather_alerts.dart';
import 'message_alerts.dart';
import 'message_format.dart';
import 'message_views.dart';

/// The message banner over the content pane (messages spec §7.3): sender,
/// time, two lines of the text, Reply, Hear and ×, the same parked or
/// moving (owner decisions 1 and 12: text is never hidden). It sits inside
/// the pane, so it never covers the stage, the rail or the top bar, and
/// stops short of the driving HUD ([HudClear]).
///
/// A weather warning outranks it: while one is up the banner waits (and is
/// dropped if it waits [kBannerStale]). With the Control Center open there
/// is no banner; the notice is already in its list.
class MessageBannerLayer extends StatelessWidget {
  const MessageBannerLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final alerts = dash.messageAlerts;
    final cc = ControlCenterScope.maybeOf(context)?.center;
    return ListenableBuilder(
      listenable:
          Listenable.merge([alerts, dash.weather, alerts.speech.available]),
      builder: (context, _) {
        final b = alerts.banner;
        if (b == null) return const SizedBox.shrink();
        if (cc != null && cc.isOpen) {
          WidgetsBinding.instance.addPostFrameCallback((_) => alerts.dismiss());
          return const SizedBox.shrink();
        }
        // Yields to a weather alert on screen (none while Weather is off).
        final weather = dash.registry.isEnabled(kWeatherAppId)
            ? alertSurface(
                moving: context.bus.moving,
                pending: dash.weather.pending?.level)
            : AlertSurface.none;
        if (weather != AlertSurface.none) return const SizedBox.shrink();
        WidgetsBinding.instance
            .addPostFrameCallback((_) => alerts.bannerShown());
        return Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: HudClear(child: MessageBanner(data: b, alerts: alerts)),
          ),
        );
      },
    );
  }
}

/// The banner itself.
class MessageBanner extends StatelessWidget {
  const MessageBanner({super.key, required this.data, required this.alerts});
  final MessageBannerData data;
  final MessageAlerts alerts;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final conv = data.conv;
    final view = alerts.view;
    final name = data.title;
    final hasPet = view != null && petnameOf(view, data.peer) != null;
    final canHear = conv != null && alerts.speech.available.value;
    final who = Text.rich(
      TextSpan(children: [
        TextSpan(text: name),
        if (hasPet && data.dm)
          TextSpan(
              text: '  ${shortId(data.peer!)}',
              style: t.small.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()])),
        TextSpan(
            text: data.dm ? '  ·  DM' : '  ·  Everyone',
            style: t.small.copyWith(fontWeight: FontWeight.w700)),
        if (data.count > 1)
          TextSpan(
              text: '  ·  ${data.count} new',
              style: t.small.copyWith(color: p.accent)),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: t.body.copyWith(fontWeight: FontWeight.w800, fontSize: 24),
    );
    final text = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(children: [
            Expanded(child: who),
            const SizedBox(width: 8),
            Text(listTime(data.at, context.dash.now()), style: t.caption),
          ]),
          const SizedBox(height: 4),
          Text(data.body,
              key: const Key('messages.banner.body'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: t.body.copyWith(fontSize: 24)),
        ]);
    final buttons = [
      if (conv != null)
        MessagesButton(
            key: const Key('messages.banner.reply'),
            label: 'Reply',
            icon: Icons.reply_rounded,
            onTap: () => alerts.reply(conv)),
      if (canHear) ...[
        const SizedBox(width: 8),
        MessagesButton(
            key: const Key('messages.banner.hear'),
            label: 'Hear',
            icon: Icons.volume_up_rounded,
            onTap: () => alerts.hear(conv)),
      ],
      const SizedBox(width: 4),
      Semantics(
        button: true,
        label: 'Dismiss',
        child: GestureDetector(
          key: const Key('messages.banner.dismiss'),
          behavior: HitTestBehavior.opaque,
          onTap: alerts.dismiss,
          child: SizedBox(
              width: 64,
              height: 64,
              child: Icon(Icons.close_rounded, size: 34, color: p.textDim)),
        ),
      ),
    ];
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 760;
      final body = GestureDetector(
        key: const Key('messages.banner.open'),
        behavior: HitTestBehavior.opaque,
        onTap: alerts.openBanner,
        child: Row(children: [
          Avatar(
              label: name,
              everyone: !data.dm || conv == null,
              unknown: data.dm && !hasPet),
          const SizedBox(width: 14),
          Expanded(child: text),
        ]),
      );
      return Listener(
        onPointerDown: (_) => alerts.hold(),
        onPointerUp: (_) => alerts.release(),
        onPointerCancel: (_) => alerts.release(),
        child: GestureDetector(
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < -150) alerts.dismiss();
          },
          child: Semantics(
            liveRegion: true,
            label: 'Message from $name',
            child: Container(
              key: const Key('messages.banner'),
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
              decoration: BoxDecoration(
                color: p.surfaceHigh,
                borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
                border: Border.all(color: p.accent, width: 2),
                boxShadow: [
                  BoxShadow(
                      color: p.shadow.withValues(alpha: .35),
                      blurRadius: 18,
                      offset: const Offset(0, 6)),
                ],
              ),
              child: wide
                  ? SizedBox(
                      height: 112,
                      child: Row(children: [
                        Expanded(child: body),
                        const SizedBox(width: 12),
                        ...buttons,
                      ]),
                    )
                  : Column(mainAxisSize: MainAxisSize.min, children: [
                      body,
                      const SizedBox(height: 10),
                      Row(children: [const Spacer(), ...buttons]),
                    ]),
            ),
          ),
        ),
      );
    });
  }
}
