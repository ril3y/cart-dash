import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:media_source/media_source.dart';

import '../apps/weather_app.dart' show kWeatherAppId;
import '../bus_model.dart';
import '../dash_controller.dart';
import '../format.dart';
import '../relay/relay_ui.dart' show kRelayBoxIcon;
import '../time/wall_clock.dart';
import '../weather/weather_alerts.dart';
import '../weather/weather_art.dart';
import 'control_center.dart';
import 'control_tiles.dart';
import 'notice_center.dart';
import 'notice_route.dart';
import 'panel_brightness.dart';

/// The Control Center's content: the glance row (weather and the alert in
/// force, the date and time), the quick tiles, the brightness and volume
/// sliders, and Cart Dash's notifications.
///
/// **Driving mode** ([BusModel.moving]): only volume, mute, brightness and
/// the notifications respond; every other tile is dimmed with "Parked
/// only"; nothing scrolls; every target is at least
/// [CartMetrics.touch] (64 px) tall. It switches in place: an open panel
/// stays open.
class ControlPanel extends StatelessWidget {
  const ControlPanel({super.key, this.brightness, required this.onClose});

  final BrightnessDimmer? brightness;
  final VoidCallback onClose;

  static const double tileHeight = 92;
  static const double sliderHeight = CartMetrics.touch;
  static const double noticeHeight = CartMetrics.touch;

  /// From this inner width the notifications sit beside the controls,
  /// which keep [controlsWidth].
  static const double wideWidth = 1000, controlsWidth = 720;

  /// Notifications listed while moving (no scrolling).
  static const int drivingNotices = 3;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final bus = context.bus;
    final wifi = dash.wifi;
    final sound = dash.sound;
    return ListenableBuilder(
      listenable: Listenable.merge([
        dash.settings,
        dash.notices,
        dash.weather,
        dash.media.state,
        if (wifi != null) wifi.state,
        if (sound != null) sound,
        if (brightness case final b?) b.dimmed,
      ]),
      builder: (context, _) {
        final moving = bus.moving;
        final tiles = controlTiles(dash: dash, bus: bus, dimmer: brightness);
        final controls = [
          _Glance(moving: moving, onClose: onClose),
          const SizedBox(height: 12),
          _Tiles(tiles: tiles, moving: moving, onClose: onClose),
          const SizedBox(height: 12),
          _Sliders(brightness: brightness, media: dash.media),
        ];
        final notices = _Notices(moving: moving, onClose: onClose);
        return Padding(
          key: Key(moving ? 'control.driving' : 'control.parked'),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: LayoutBuilder(
            builder: (context, box) => box.maxWidth >= wideWidth
                // Across the screen: the controls on the left, the
                // notifications beside them, so the panel stays short.
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: controlsWidth,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [...controls, const SizedBox(height: 14)],
                        ),
                      ),
                      const SizedBox(width: 24),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [Flexible(child: notices)],
                        ),
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...controls,
                      const SizedBox(height: 6),
                      Flexible(child: notices),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

/// Weather now and the alert in force (tap: Weather), the time and date
/// (tap: Settings › Time & date; parked only).
class _Glance extends StatelessWidget {
  const _Glance({required this.moving, required this.onClose});
  final bool moving;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final w = dash.weather;
    // Weather turned off: the glance shows no weather and opens nothing.
    final weatherOn = dash.registry.isEnabled(kWeatherAppId);
    // Current weather only (a last report is not shown as now).
    final cur = weatherOn ? w.current : null;
    final report = cur != null && cur.live ? cur.now : null;
    final alerts = weatherOn
        ? w.active.where((a) => a.level >= AlertLevel.advisory)
        : const <WeatherAlert>[];
    final alert = alerts.isEmpty ? null : alerts.first;
    final now = dash.now();
    final wall = displayClock.wall(now);
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    void go(String route) {
      NoticeRoute.open(dash, route);
      onClose();
    }

    final weatherTap = alert != null
        ? () => go(NoticeRoute.weather(alert.id))
        : moving || !weatherOn
            ? null
            : () => go(NoticeRoute.app('builtin.weather'));
    return SizedBox(
      height: 56,
      child: Row(children: [
        Expanded(
          child: GestureDetector(
            key: const Key('control.glance.weather'),
            behavior: HitTestBehavior.opaque,
            onTap: weatherTap,
            child: Row(children: [
              if (report != null) ...[
                WeatherArt(
                    condition: report.condition, isDay: report.isDay, size: 40),
                const SizedBox(width: 10),
                Text(w.units.deg(report.tempC),
                    style: t.numberL.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(width: 12),
              ],
              Flexible(
                child: Text.rich(
                  TextSpan(children: [
                    if (report != null) TextSpan(text: report.text),
                    if (weatherOn && report == null && alert == null)
                      const TextSpan(text: 'Weather'),
                    if (alert != null) ...[
                      if (report != null) const TextSpan(text: '  ·  '),
                      TextSpan(
                          text: '${alert.event} ›',
                          style: TextStyle(
                              color: alert.level >= AlertLevel.warning
                                  ? p.fault
                                  : p.warn,
                              fontWeight: FontWeight.w700)),
                    ],
                  ]),
                  key: const Key('control.glance.text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.small
                      .copyWith(color: p.text, fontWeight: FontWeight.w600),
                ),
              ),
            ]),
          ),
        ),
        const SizedBox(width: 12),
        GestureDetector(
          key: const Key('control.glance.time'),
          behavior: HitTestBehavior.opaque,
          onTap: moving ? null : () => go(NoticeRoute.settings('time')),
          child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(displayClock.time(now),
                    style: t.numberM.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(width: 10),
                Text(
                    '${days[wall.weekday - 1]} ${months[wall.month - 1]} ${wall.day}',
                    style: t.small),
              ]),
        ),
      ]),
    );
  }
}

class _Tiles extends StatelessWidget {
  const _Tiles(
      {required this.tiles, required this.moving, required this.onClose});
  final List<ControlTile> tiles;
  final bool moving;
  final VoidCallback onClose;

  static const int perRow = 5;
  static const double gap = 10;

  @override
  Widget build(BuildContext context) {
    final rows = <List<ControlTile>>[
      for (var i = 0; i < tiles.length; i += perRow)
        tiles.sublist(i, (i + perRow).clamp(0, tiles.length)),
    ];
    return Column(children: [
      for (final (i, row) in rows.indexed) ...[
        if (i > 0) const SizedBox(height: gap),
        SizedBox(
          height: ControlPanel.tileHeight,
          child: Row(children: [
            for (var j = 0; j < perRow; j++) ...[
              if (j > 0) const SizedBox(width: gap),
              Expanded(
                child: j < row.length
                    ? _TileView(tile: row[j], moving: moving, onClose: onClose)
                    : const SizedBox.shrink(),
              ),
            ],
          ]),
        ),
      ],
    ]);
  }
}

class _TileView extends StatelessWidget {
  const _TileView(
      {required this.tile, required this.moving, required this.onClose});
  final ControlTile tile;
  final bool moving;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dashRead;
    final locked = moving && !tile.whileMoving;
    void open(String route) {
      NoticeRoute.open(dash, route);
      onClose();
    }

    final lit = tile.active && !locked;
    final fg = lit ? p.background : p.text;
    final face = AnimatedOpacity(
      opacity: locked ? .38 : 1,
      duration: const Duration(milliseconds: 200),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 8),
        decoration: BoxDecoration(
          color: lit ? p.accent : p.surfaceHigh,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(tile.icon, size: 28, color: lit ? fg : p.accent),
            const Spacer(),
            Text(tile.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.caption.copyWith(
                    color: fg, fontWeight: FontWeight.w700, height: 1.1)),
            const SizedBox(height: 2),
            Text(locked ? 'Parked only' : tile.state,
                key: Key('control.tile.${tile.id}.state'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.caption.copyWith(
                    fontSize: 14,
                    height: 1.1,
                    color: lit ? fg.withValues(alpha: .8) : p.textDim)),
          ],
        ),
      ),
    );
    VoidCallback? tap;
    VoidCallback? long;
    final holdStart = moving && !locked ? tile.onHoldStart : null;
    if (holdStart != null) {
      // A hold while moving (All lights off): down starts it, up ends it.
      return Semantics(
        button: true,
        label: '${tile.label}: hold',
        child: GestureDetector(
          key: Key('control.tile.${tile.id}'),
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => holdStart(),
          onTapUp: (_) => tile.onHoldEnd?.call(cancelled: false),
          onTapCancel: () => tile.onHoldEnd?.call(cancelled: true),
          child: face,
        ),
      );
    }
    if (!locked) {
      final action = tile.onTap;
      final page = tile.page;
      tap = action ?? (page == null ? null : () => open(page));
      // Pages are parked only, even from a tile that works while moving.
      long = moving ? null : (page != null ? () => open(page) : tap);
    }
    return Semantics(
      button: true,
      enabled: !locked,
      label: '${tile.label}: ${locked ? 'parked only' : tile.state}',
      child: GestureDetector(
        key: Key('control.tile.${tile.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: tap,
        onLongPress: long,
        child: face,
      ),
    );
  }
}

/// Brightness (the window's backlight) and volume (the head unit's),
/// side by side; each only where the unit has it.
class _Sliders extends StatelessWidget {
  const _Sliders({required this.brightness, required this.media});
  final PanelBrightness? brightness;
  final MediaSource media;

  @override
  Widget build(BuildContext context) {
    final b = brightness;
    final hasVolume = media is! NoMediaSource;
    if (b == null && !hasVolume) return const SizedBox.shrink();
    return SizedBox(
      height: ControlPanel.sliderHeight,
      child: Row(children: [
        if (b != null)
          Expanded(
            child: ValueListenableBuilder<double?>(
              valueListenable: b.level,
              builder: (context, v, _) => _SliderRow(
                  key: const Key('control.slider.brightness'),
                  icon: Icons.light_mode_rounded,
                  label: 'Brightness',
                  value: v ?? 1,
                  onChanged: b.set),
            ),
          ),
        if (b != null && hasVolume) const SizedBox(width: 16),
        if (hasVolume)
          Expanded(
            child: ValueListenableBuilder<MediaState>(
              valueListenable: media.state,
              builder: (context, s, _) {
                final max = media.maxVolume <= 0 ? 1 : media.maxVolume;
                return _SliderRow(
                    key: const Key('control.slider.volume'),
                    icon: s.muted || s.volume == 0
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    label: 'Volume',
                    value: s.volume.clamp(0, max) / max,
                    divisions: max,
                    onChanged: (v) => media.setVolume((v * max).round()));
              },
            ),
          ),
      ]),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow(
      {super.key,
      required this.icon,
      required this.label,
      required this.value,
      required this.onChanged,
      this.divisions});
  final IconData icon;
  final String label;
  final double value;
  final int? divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.only(left: 14),
      decoration: BoxDecoration(
          color: p.surfaceHigh, borderRadius: BorderRadius.circular(18)),
      child: Row(children: [
        Icon(icon, size: 26, color: p.accent, semanticLabel: label),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 10,
              activeTrackColor: p.accent,
              inactiveTrackColor: p.line,
              thumbColor: p.text,
              overlayColor: p.accent.withValues(alpha: .15),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 13),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 30),
              showValueIndicator: ShowValueIndicator.never,
              tickMarkShape: SliderTickMarkShape.noTickMark,
            ),
            child: Slider(
                value: value.clamp(0.0, 1.0),
                divisions: divisions,
                onChanged: onChanged),
          ),
        ),
      ]),
    );
  }
}

/// Cart Dash's notifications, the sticky ones first, then newest first:
/// swipe to dismiss (not the sticky ones), "Clear all" keeps the sticky
/// ones, tap opens its page.
class _Notices extends StatelessWidget {
  const _Notices({required this.moving, required this.onClose});
  final bool moving;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final center = dash.notices;
    // Sticky ones (an alert in force) pinned on top, then newest first.
    final all = [
      ...center.shown.where((n) => n.sticky),
      ...center.shown.where((n) => !n.sticky),
    ];
    final shown = moving ? all.take(ControlPanel.drivingNotices).toList() : all;
    final hidden = all.length - shown.length;
    final clearable = all.any((n) => !n.sticky);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 44,
          child: Row(children: [
            Text('NOTIFICATIONS',
                style: t.caption.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2,
                    color: p.textDim)),
            const Spacer(),
            if (clearable)
              GestureDetector(
                key: const Key('control.clearAll'),
                behavior: HitTestBehavior.opaque,
                onTap: center.clearAll,
                child: SizedBox(
                  height: 44,
                  child: Center(
                    child: Text('Clear all',
                        style: t.small.copyWith(
                            color: p.accent, fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
          ]),
        ),
        if (all.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text('Nothing new',
                key: const Key('control.notices.empty'),
                style: t.small.copyWith(color: p.textFaint)),
          )
        else
          Flexible(
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) => _handOff(context, n),
              child: ListView(
                key: const Key('control.notices'),
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 4),
                physics: moving
                    ? const NeverScrollableScrollPhysics()
                    : const ClampingScrollPhysics(),
                children: [
                  for (final n in shown)
                    _NoticeRow(notice: n, onClose: onClose),
                  if (hidden > 0)
                    SizedBox(
                      height: 36,
                      child: Center(
                        child: Text('+$hidden more when parked',
                            key: const Key('control.notices.more'),
                            style: t.caption.copyWith(color: p.textFaint)),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// A push up past the end of the list moves the panel (it closes like a
  /// drag anywhere else on it); the list scrolls first.
  bool _handOff(BuildContext context, ScrollNotification n) {
    final c = ControlCenterScope.maybeOf(context)?.center;
    if (c == null) return false;
    if (n is OverscrollNotification &&
        n.dragDetails != null &&
        n.overscroll > 0) {
      c.dragUpdate(-n.overscroll);
    } else if (n is ScrollEndNotification && c.dragging) {
      c.dragEnd(n.dragDetails?.velocity.pixelsPerSecond.dy ?? 0);
    }
    return false;
  }
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow({required this.notice, required this.onClose});
  final CartNotice notice;
  final VoidCallback onClose;

  static IconData iconFor(CartNotice n) => switch (n.kind) {
        'weather' => Icons.thunderstorm_rounded,
        'fault' => n.severity == NoticeSeverity.info
            ? Icons.check_circle_rounded
            : Icons.warning_rounded,
        'charge' => Icons.bolt_rounded,
        'trip' => Icons.route_rounded,
        'phone' => Icons.smartphone_rounded,
        'wifi' => Icons.wifi_rounded,
        'time' => Icons.schedule_rounded,
        'relay' => kRelayBoxIcon,
        _ => Icons.notifications_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dashRead;
    final n = notice;
    final tone = switch (n.severity) {
      NoticeSeverity.safety => p.fault,
      NoticeSeverity.attention => p.warn,
      NoticeSeverity.info => p.accent,
    };
    final route = n.route;
    final row = GestureDetector(
      key: Key('control.notice.${n.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: route == null
          ? null
          : () {
              NoticeRoute.open(dash, route);
              onClose();
            },
      child: SizedBox(
        height: ControlPanel.noticeHeight,
        child: Row(children: [
          Icon(iconFor(n), size: 26, color: tone),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(n.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.small.copyWith(
                        color: p.text,
                        fontWeight: FontWeight.w700,
                        height: 1.2)),
                if (n.body != null && n.body!.isNotEmpty)
                  Text(n.body!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.caption.copyWith(fontSize: 15, height: 1.2)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (n.sticky)
            Icon(Icons.push_pin_rounded, size: 18, color: p.textFaint)
          else
            Text(shortDateText(n.at, dash.now()),
                style: t.caption.copyWith(color: p.textFaint)),
          SizedBox(
            width: 22,
            child: route == null
                ? null
                : Icon(Icons.chevron_right_rounded,
                    size: 22, color: p.textFaint),
          ),
        ]),
      ),
    );
    return Dismissible(
      key: ValueKey('notice.${n.id}'),
      direction: n.sticky ? DismissDirection.none : DismissDirection.horizontal,
      onDismissed: (_) => dash.notices.dismiss(n.id),
      child: DecoratedBox(
        decoration: BoxDecoration(
            border: Border(top: BorderSide(color: p.line, width: .5))),
        child: row,
      ),
    );
  }
}
