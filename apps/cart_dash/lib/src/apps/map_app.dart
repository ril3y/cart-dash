import 'dart:math' as math;

import 'package:cart_core/cart_core.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../bus_model.dart';
import '../dash_controller.dart';
import '../map/map_tiles.dart';
import '../map/offline/offline_layer.dart';
import '../map/offline/offline_view.dart';
import '../shell/pane.dart';

/// No fix for this long puts a GPS-off icon in the status bar (like the
/// link icons: only while something is down, and not for a cold start).
const Duration kGpsDownAfter = Duration(minutes: 2);

/// What the map needs from `gps.*`.
class GpsView {
  const GpsView(
      {this.pos,
      this.headingDeg,
      this.accuracyM,
      this.fix = false,
      this.since});

  /// Last known position (fresh or stale), null before the first fix.
  final LatLng? pos;

  /// Last known course (kept, greyed with the arrow, while there is no fix).
  final double? headingDeg;
  final double? accuracyM;

  /// A fresh fix right now.
  final bool fix;

  /// When `gps.fix` last changed.
  final DateTime? since;

  factory GpsView.of(BusModel bus) {
    final lat = bus.number(Keys.gpsLat), lon = bus.number(Keys.gpsLon);
    final f = bus[Keys.gpsFix];
    return GpsView(
      pos: lat == null || lon == null ? null : LatLng(lat, lon),
      headingDeg: bus.number(Keys.gpsHeadingDeg),
      accuracyM: bus.number(Keys.gpsAccuracyM),
      fix: (f?.asBool ?? false) && !bus.stale(Keys.gpsLat),
      since: f?.timestamp,
    );
  }

  String coordinateText({required bool full}) {
    final pos = this.pos;
    if (pos == null) return 'No GPS fix';
    final acc = !fix
        ? 'last known'
        : accuracyM == null
            ? ''
            : '±${accuracyM!.round()} m';
    if (!full) return acc.isEmpty ? 'GPS' : acc;
    String deg(double v, String pos, String neg) =>
        '${v.abs().toStringAsFixed(5)}° ${v < 0 ? neg : pos}';
    return [
      '${deg(pos.latitude, 'N', 'S')}  ${deg(pos.longitude, 'E', 'W')}',
      if (acc.isNotEmpty) acc,
    ].join('  ');
  }

  /// No fix for [kGpsDownAfter] (false when no GPS source is wired at
  /// all: nothing has published `gps.fix`).
  bool downAt(DateTime now) =>
      !fix && since != null && now.difference(since!) > kGpsDownAfter;
}

/// Status-bar widget: GPS off only after [kGpsDownAfter] without a fix.
Widget? mapStatus(BuildContext context) {
  final dash = context.dash;
  final gps = GpsView.of(context.bus);
  if (!gps.downAt(dash.now())) return null;
  return Padding(
    padding: const EdgeInsets.only(left: 14),
    // No visible label (owner): the icon says it, Semantics names it.
    child: Semantics(
      label: 'No GPS',
      child: Icon(Icons.location_disabled_rounded,
          key: const Key('status.gps'),
          size: 26,
          color: context.palette.textFaint),
    ),
  );
}

/// Map: the cart on raster tiles with this drive's trail. Follows the cart
/// until the map is panned (then "Re-centre"), north-up or heading-up,
/// zoom buttons, the required attribution, and a small lat/lon readout
/// (tap to show or hide). Without a fix the last position greys and the
/// pane says "No GPS" quietly.
class MapPane extends StatefulWidget {
  const MapPane({super.key});

  static const double initialZoom = 17;

  @override
  State<MapPane> createState() => _MapPaneState();
}

class _MapPaneState extends State<MapPane> {
  final _map = MapController();
  bool _ready = false;
  bool _follow = true;
  bool _headingUp = false;
  bool _coords = false;
  bool _offline = false;
  double _rotation = 0;
  (LatLng, double)? _placed;

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  /// Keeps the cart centred (and the map turned, heading-up) while
  /// following.
  void _track(GpsView gps) {
    final pos = gps.pos;
    if (!_ready || !_follow || pos == null) return;
    if (_headingUp && gps.headingDeg != null) _rotation = -gps.headingDeg!;
    if (!_headingUp) _rotation = 0;
    final want = (pos, _rotation);
    if (_placed == want) return;
    _placed = want;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _map.moveAndRotate(pos, _map.camera.zoom, _rotation);
    });
  }

  void _recentre() {
    setState(() {
      _follow = true;
      _placed = null;
    });
  }

  void _zoom(double by) {
    final c = _map.camera;
    final z = (c.zoom + by).clamp(3.0, 19.0);
    _map.move(c.center, z);
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    if (_offline) {
      // A list and its own header: it keeps beside the HUD.
      return HudAvoid(
          child:
              OfflineMapsView(onBack: () => setState(() => _offline = false)));
    }
    return ListenableBuilder(
        listenable: dash.offlineMaps, builder: (context, _) => _pane(context));
  }

  Widget _pane(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final dash = context.dash;
    final gps = GpsView.of(context.bus);
    _track(gps);
    final pos = gps.pos;
    final areas = dash.offlineMaps.areas;
    // No position yet: open on the newest downloaded area.
    final centre = pos ?? (areas.isEmpty ? null : areas.last.center);
    final offlineButton = _MapButton(
      key: const Key('map.offline'),
      icon: Icons.download_for_offline_outlined,
      label: 'Offline maps',
      onTap: () => setState(() => _offline = true),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const PaneHeader(title: 'Map'),
      const SizedBox(height: 8),
      Expanded(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(CartMetrics.tileRadius),
          child: centre == null
              ? ColoredBox(
                  color: p.surface,
                  child: Stack(children: [
                    Center(
                      child: Text('No GPS',
                          key: const Key('map.noGps'),
                          style: t.body.copyWith(color: p.textDim)),
                    ),
                    Positioned(
                        top: 12,
                        left: 12,
                        child: HudAvoid(
                            mode: HudAvoidMode.below, child: offlineButton)),
                  ]),
                )
              : Stack(children: [
                  CartMap(
                    key: const Key('map.view'),
                    controller: _map,
                    gps: gps,
                    center: centre,
                    zoom: pos == null ? 14 : MapPane.initialZoom,
                    interactive: true,
                    onReady: () => setState(() => _ready = true),
                    onUserMoved: () {
                      if (_follow) setState(() => _follow = false);
                    },
                  ),
                  Positioned(
                      top: 12,
                      left: 12,
                      child: HudAvoid(
                          mode: HudAvoidMode.below, child: offlineButton)),
                  if (!gps.fix)
                    Positioned(
                      top: 16,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: _Chipless(
                          child: Text('No GPS',
                              key: const Key('map.noGps'),
                              style: t.small.copyWith(color: p.textDim)),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 12,
                    right: 12,
                    child: HudAvoid(
                      mode: HudAvoidMode.below,
                      child: Column(children: [
                        _MapButton(
                            key: const Key('map.zoomIn'),
                            icon: Icons.add_rounded,
                            label: 'Zoom in',
                            onTap: () => _zoom(1)),
                        const SizedBox(height: 10),
                        _MapButton(
                            key: const Key('map.zoomOut'),
                            icon: Icons.remove_rounded,
                            label: 'Zoom out',
                            onTap: () => _zoom(-1)),
                        const SizedBox(height: 10),
                        _MapButton(
                          key: const Key('map.orientation'),
                          icon: _headingUp
                              ? Icons.navigation_rounded
                              : Icons.explore_outlined,
                          label: _headingUp ? 'Heading up' : 'North up',
                          onTap: () => setState(() {
                            _headingUp = !_headingUp;
                            _placed = null;
                            if (!_headingUp) {
                              _rotation = 0;
                              if (!_follow) _map.rotate(0);
                            }
                          }),
                        ),
                      ]),
                    ),
                  ),
                  if (!_follow)
                    Positioned(
                      right: 12,
                      bottom: 12,
                      child: _MapButton(
                        key: const Key('map.recentre'),
                        icon: Icons.my_location_rounded,
                        label: 'Re-centre',
                        wide: true,
                        onTap: _recentre,
                      ),
                    ),
                  Positioned(
                    left: 12,
                    bottom: 8,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          GestureDetector(
                            key: const Key('map.coords'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() => _coords = !_coords),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                  minHeight: 48, minWidth: 64),
                              child: Align(
                                widthFactor: 1,
                                alignment: Alignment.bottomLeft,
                                child: _Chipless(
                                  child: Text(gps.coordinateText(full: _coords),
                                      key: const Key('map.readout'),
                                      style: t.caption.copyWith(
                                          color: p.text,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures()
                                          ])),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          _Chipless(
                            child: Text(dash.mapTiles.attribution,
                                key: const Key('map.attribution'),
                                style: t.caption.copyWith(fontSize: 12)),
                          ),
                        ]),
                  ),
                ]),
        ),
      ),
    ]);
  }
}

/// Home tile: a live mini-map (north-up, following, not interactive) with
/// the cart; "No GPS" quietly when there is no fix.
class MapTile extends StatelessWidget {
  const MapTile({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    final gps = GpsView.of(context.bus);
    return ClipRRect(
      borderRadius: BorderRadius.circular(CartMetrics.tileRadius - 8),
      child: Stack(fit: StackFit.expand, children: [
        if (gps.pos == null)
          ColoredBox(color: p.surfaceHigh)
        else
          IgnorePointer(
            child: _FollowingMap(key: const Key('map.tile.view'), gps: gps),
          ),
        Positioned(
          left: 10,
          bottom: 8,
          child: _Chipless(
            child: Text(gps.fix ? 'Map' : 'Map · No GPS',
                key: const Key('map.tile.label'),
                style: t.caption
                    .copyWith(color: p.text, fontWeight: FontWeight.w600)),
          ),
        ),
      ]),
    );
  }
}

/// A non-interactive map that keeps the cart centred.
class _FollowingMap extends StatefulWidget {
  const _FollowingMap({super.key, required this.gps});
  final GpsView gps;

  @override
  State<_FollowingMap> createState() => _FollowingMapState();
}

class _FollowingMapState extends State<_FollowingMap> {
  final _map = MapController();
  bool _ready = false;

  @override
  void didUpdateWidget(_FollowingMap old) {
    super.didUpdateWidget(old);
    final pos = widget.gps.pos;
    if (_ready && pos != null && pos != old.gps.pos) {
      _map.move(pos, _map.camera.zoom);
    }
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CartMap(
        controller: _map,
        gps: widget.gps,
        zoom: 16,
        interactive: false,
        markerSize: 28,
        onReady: () => _ready = true,
      );
}

/// Tiles (Atlas-filtered), this drive's trail and the cart arrow.
class CartMap extends StatelessWidget {
  const CartMap({
    super.key,
    required this.controller,
    required this.gps,
    required this.zoom,
    required this.interactive,
    this.center,
    this.markerSize = 40,
    this.onReady,
    this.onUserMoved,
  });

  final MapController controller;
  final GpsView gps;

  /// Where to open when there is no position ([gps] wins when it has one).
  final LatLng? center;
  final double zoom;
  final bool interactive;
  final double markerSize;
  final VoidCallback? onReady;
  final VoidCallback? onUserMoved;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final dash = context.dash;
    final pos = gps.pos;
    return FlutterMap(
      mapController: controller,
      options: MapOptions(
        initialCenter: pos ?? center!,
        initialZoom: zoom,
        minZoom: 3,
        maxZoom: 19,
        backgroundColor: p.surface,
        interactionOptions: InteractionOptions(
          flags: interactive
              ? InteractiveFlag.all & ~InteractiveFlag.rotate
              : InteractiveFlag.none,
        ),
        onMapReady: onReady,
        onPositionChanged: (_, hasGesture) {
          if (hasGesture) onUserMoved?.call();
        },
      ),
      children: [
        DashTileLayer(tiles: dash.mapTiles, filter: mapTileFilter(p)),
        if (dash.offlineMaps.areas.isNotEmpty)
          OfflineMapLayer(maps: dash.offlineMaps, night: p.isNight),
        ListenableBuilder(
          listenable: dash.trail,
          builder: (context, _) => PolylineLayer(polylines: [
            if (dash.trail.points.length > 1)
              Polyline(
                points: dash.trail.points,
                strokeWidth: 5,
                color:
                    (gps.fix ? p.accent : p.textFaint).withValues(alpha: .55),
                strokeCap: StrokeCap.round,
                strokeJoin: StrokeJoin.round,
              ),
          ]),
        ),
        MarkerLayer(markers: [
          if (pos != null)
            Marker(
              point: pos,
              width: markerSize,
              height: markerSize,
              child: CartArrow(
                  key: const Key('map.cart'),
                  headingDeg: gps.headingDeg ?? 0,
                  color: gps.fix ? p.accent : p.textFaint,
                  outline: p.isNight ? p.background : Colors.white),
            ),
        ]),
      ],
    );
  }
}

/// The tile layer, owning its provider (a [TileLayer] disposes it).
/// The dash's raster tiles under [filter] (the Atlas look); also the
/// Trips app's route map.
class DashTileLayer extends StatefulWidget {
  const DashTileLayer({super.key, required this.tiles, required this.filter});
  final MapTiles tiles;
  final ColorFilter filter;

  @override
  State<DashTileLayer> createState() => _DashTileLayerState();
}

class _DashTileLayerState extends State<DashTileLayer> {
  late final TileProvider _provider = widget.tiles.provider();

  @override
  Widget build(BuildContext context) => ColorFiltered(
        colorFilter: widget.filter,
        child: TileLayer(
          urlTemplate: widget.tiles.urlTemplate,
          userAgentPackageName: kMapUserAgentPackage,
          tileProvider: _provider,
          maxNativeZoom: widget.tiles.maxNativeZoom,
          tileDisplay: widget.tiles.fadeIn
              ? const TileDisplay.fadeIn()
              : const TileDisplay.instantaneous(),
        ),
      );
}

/// The cart: an arrow along [headingDeg] (map-relative, so it points up in
/// heading-up mode as the map turns under it).
class CartArrow extends StatelessWidget {
  const CartArrow(
      {super.key,
      required this.headingDeg,
      required this.color,
      required this.outline});
  final double headingDeg;
  final Color color;
  final Color outline;

  @override
  Widget build(BuildContext context) => Transform.rotate(
        angle: headingDeg * math.pi / 180,
        child: CustomPaint(painter: _ArrowPainter(color, outline)),
      );
}

class _ArrowPainter extends CustomPainter {
  _ArrowPainter(this.color, this.outline);
  final Color color, outline;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final path = Path()
      ..moveTo(w * .5, h * .08)
      ..lineTo(w * .86, h * .88)
      ..lineTo(w * .5, h * .70)
      ..lineTo(w * .14, h * .88)
      ..close();
    canvas.drawShadow(path, Colors.black, 3, false);
    canvas.drawPath(
        path,
        Paint()
          ..color = outline
          ..style = PaintingStyle.stroke
          ..strokeWidth = w * .1
          ..strokeJoin = StrokeJoin.round);
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ArrowPainter old) =>
      old.color != color || old.outline != outline;
}

/// A 64 px round map control (pill with its label when [wide]).
class _MapButton extends StatelessWidget {
  const _MapButton(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap,
      this.wide = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 64,
          constraints: const BoxConstraints(minWidth: 64),
          padding: wide ? const EdgeInsets.symmetric(horizontal: 20) : null,
          decoration: BoxDecoration(
            color: p.background.withValues(alpha: .94),
            borderRadius: BorderRadius.circular(32),
            boxShadow: [
              BoxShadow(
                  color: p.shadow.withValues(alpha: p.isNight ? .4 : .14),
                  blurRadius: 10,
                  offset: const Offset(0, 2)),
            ],
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
                width: wide ? null : 64,
                child: Icon(icon, size: 30, color: p.text)),
            if (wide) ...[
              const SizedBox(width: 10),
              Text(label,
                  style: context.type.small
                      .copyWith(color: p.text, fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      ),
    );
  }
}

/// Text legible over tiles: a soft wash behind it, no border.
class _Chipless extends StatelessWidget {
  const _Chipless({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          color: context.palette.background.withValues(alpha: .78),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: child,
        ),
      );
}
