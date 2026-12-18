import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../apps/weather_app.dart';
import '../bus_model.dart';
import '../dash_controller.dart';
import '../weather/weather_alerts.dart';

/// A new warning-level weather alert over the content pane, by the
/// driving-safety rule ([alertSurface]):
///
/// - **Moving:** a banner across the top of the pane. Large (every text
///   24 px or more), high contrast, never modal: the pane under it still
///   works and the car stage is never covered. Tap for the full text, ×
///   to dismiss.
/// - **Parked:** a takeover of the whole pane (never the stage or the
///   status bar) with Details and Dismiss.
///
/// Dismissing or opening it is the owner having seen it: it is not shown
/// again unless NWS upgrades it. The status-bar icon and the Weather app
/// keep showing it while it is in force.
///
/// Sits over the pane in a `Positioned.fill`; with nothing to show, or
/// around the banner, touches go through to the pane.
class WeatherAlertLayer extends StatelessWidget {
  const WeatherAlertLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final w = dash.weather;
    final moving = context.bus.moving;
    return ListenableBuilder(
      listenable: w,
      builder: (context, _) {
        // Weather turned off: no banner or takeover (off is off).
        if (!dash.registry.isEnabled(kWeatherAppId)) {
          return const SizedBox.shrink();
        }
        final a = w.pending;
        void details() {
          w.requestAlert(a!.id);
          dash.open(kWeatherAppId);
        }

        return switch (alertSurface(moving: moving, pending: a?.level)) {
          AlertSurface.none => const SizedBox.shrink(),
          AlertSurface.banner => Align(
              alignment: Alignment.topCenter,
              child: _Banner(
                  alert: a!,
                  onTap: details,
                  onDismiss: () => w.acknowledge(a.id))),
          AlertSurface.takeover => _Takeover(
              alert: a!,
              onDetails: details,
              onDismiss: () => w.acknowledge(a.id)),
        };
      },
    );
  }
}

/// The colours of an announced warning: red with white text in both
/// palettes (contrast over anything under it).
Color _bannerColor(CartPalette p) => p.fault;

class _Banner extends StatelessWidget {
  const _Banner(
      {required this.alert, required this.onTap, required this.onDismiss});
  final WeatherAlert alert;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Semantics(
      liveRegion: true,
      label: '${alert.event}. ${untilText(alert)}',
      child: Container(
        key: const Key('weather.banner'),
        height: 96,
        decoration: BoxDecoration(
          color: _bannerColor(p),
          borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
          boxShadow: [
            BoxShadow(
                color: p.shadow.withValues(alpha: .35),
                blurRadius: 18,
                offset: const Offset(0, 6)),
          ],
        ),
        child: Row(children: [
          Expanded(
            child: GestureDetector(
              key: const Key('weather.banner.open'),
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.only(left: 18),
                child: Row(children: [
                  Icon(alertIcon(alert), size: 44, color: Colors.white),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(alert.event,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.title.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800)),
                        Text(untilText(alert),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.label.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ]),
              ),
            ),
          ),
          Semantics(
            button: true,
            label: 'Dismiss',
            child: GestureDetector(
              key: const Key('weather.banner.dismiss'),
              behavior: HitTestBehavior.opaque,
              onTap: onDismiss,
              child: const SizedBox(
                width: 72,
                height: 96,
                child: Icon(Icons.close_rounded, size: 34, color: Colors.white),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Takeover extends StatelessWidget {
  const _Takeover(
      {required this.alert, required this.onDetails, required this.onDismiss});
  final WeatherAlert alert;
  final VoidCallback onDetails;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final c = _bannerColor(p);
    String flat(String s) => s.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
    // What to do first: it is what matters while parked in a warning.
    final text = [
      if (alert.instruction.isNotEmpty) flat(alert.instruction),
      if (alert.description.isNotEmpty) flat(alert.description),
    ].join('\n\n');
    return Container(
      key: const Key('weather.takeover'),
      decoration: BoxDecoration(
        color: p.background,
        borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
        border: Border.all(color: c, width: 4),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: c,
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
          child: Row(children: [
            Icon(alertIcon(alert), size: 56, color: Colors.white),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(alert.event,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.title.copyWith(
                            color: Colors.white,
                            fontSize: 32,
                            fontWeight: FontWeight.w800)),
                    Text(untilText(alert),
                        style: t.label.copyWith(
                            color: Colors.white, fontWeight: FontWeight.w600)),
                  ]),
            ),
          ]),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 16, 22, 0),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (alert.area.isNotEmpty)
                Text(alert.area,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.small.copyWith(color: p.text)),
              const SizedBox(height: 10),
              Expanded(
                child: Text(text, overflow: TextOverflow.fade, style: t.body),
              ),
              Text('National Weather Service', style: t.caption),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Expanded(
              child: FilledButton(
                key: const Key('weather.takeover.dismiss'),
                onPressed: onDismiss,
                child: const Text('Dismiss'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                key: const Key('weather.takeover.details'),
                style: FilledButton.styleFrom(
                    backgroundColor: c, foregroundColor: Colors.white),
                onPressed: onDetails,
                child: const Text('Details'),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}
