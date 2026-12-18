import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';

import '../log/session_log.dart';
import '../shell/pane.dart';
import 'trip_app.dart';
import 'trip_views.dart';

/// Which part of Trips is showing.
enum TripsView { now, history, trends }

/// Trips: every drive, key on to key off, logged with current, voltage,
/// speed, temperatures and the route (cart_log's trip detector; kept once
/// it passes the owner's minimum length, Settings › Trips).
///
/// - **Now:** this drive and since charge (the trip meter), then the trip
///   being recorded as a chart (between drives, the last trip).
/// - **History:** kept trips, newest first, under their day, in columns
///   (start, time, distance, Wh/mi, lowest voltage under load); a trip
///   opens its route, chart and figures.
/// - **Trends:** Wh/mi and lowest voltage per trip, one chart each.
///
/// Laid out for the 16:9 head unit: full width, columns side by side on
/// one screen; beside the stage (about 600 px) they stack and scroll.
///
/// Figures whose source the controller does not publish are named as
/// missing, never shown as zero.
class TripsPane extends StatefulWidget {
  const TripsPane({super.key});

  @override
  State<TripsPane> createState() => _TripsPaneState();
}

class _TripsPaneState extends State<TripsPane> {
  TripsView _view = TripsView.now;
  TripEntry? _detail;

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    if (detail != null) {
      return TripDetailView(
          entry: detail, onBack: () => setState(() => _detail = null));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(
        title: 'Trips',
        back: true,
        trailing: _ViewToggle(
            view: _view, onChanged: (v) => setState(() => _view = v)),
      ),
      Expanded(
        child: switch (_view) {
          TripsView.now =>
            TripNowView(onOpen: (e) => setState(() => _detail = e)),
          TripsView.history => Padding(
              padding: const EdgeInsets.only(top: 8),
              child:
                  TripHistoryList(onOpen: (e) => setState(() => _detail = e))),
          TripsView.trends => Padding(
              padding: const EdgeInsets.only(top: 8),
              child:
                  TripTrendsView(onOpen: (e) => setState(() => _detail = e))),
        },
      ),
    ]);
  }
}

/// Now | History | Trends, in the pane header.
class _ViewToggle extends StatelessWidget {
  const _ViewToggle({required this.view, required this.onChanged});
  final TripsView view;
  final ValueChanged<TripsView> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final reduce = MediaQuery.disableAnimationsOf(context);
    Widget seg(TripsView v, String label) {
      final on = v == view;
      return GestureDetector(
        key: Key('trips.view.${v.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(v),
        child: AnimatedContainer(
          duration: reduce ? Duration.zero : const Duration(milliseconds: 180),
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? p.surfaceHigh : p.surface,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Text(label,
              style: t.small.copyWith(
                  color: on ? p.text : p.textDim,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
          color: p.surface, borderRadius: BorderRadius.circular(28)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg(TripsView.now, 'Now'),
        seg(TripsView.history, 'History'),
        seg(TripsView.trends, 'Trends'),
      ]),
    );
  }
}
