import 'dart:async';

import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../dash_controller.dart';
import '../../format.dart';
import '../../shell/pane.dart';
import 'offline_maps.dart';

/// Map › Offline maps: type a ZIP code, pick a radius, download; saved
/// areas with their size, and Delete. Downloads need Wi-Fi on the head
/// unit (any connection on the Mac).
class OfflineMapsView extends StatefulWidget {
  const OfflineMapsView({super.key, required this.onBack});
  final VoidCallback onBack;

  static const radii = [5.0, 10.0, 20.0];

  @override
  State<OfflineMapsView> createState() => _OfflineMapsViewState();
}

class _OfflineMapsViewState extends State<OfflineMapsView> {
  final _zip = TextEditingController();
  double _radius = OfflineMaps.defaultRadiusMiles;
  ZipCodes? _zips;
  bool _loadingZips = false;

  @override
  void initState() {
    super.initState();
    _zip.addListener(() => setState(() {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final maps = context.dash.offlineMaps;
    _zips = maps.zips;
    // Once per page: didChangeDependencies runs again on every inherited
    // change, and each run used to start another load of the 784 KB CSV.
    if (_zips == null && !_loadingZips) {
      _loadingZips = true;
      unawaited(rootBundle.loadString('assets/map/us_zip.csv').then((s) {
        maps.zips ??= ZipCodes.parse(s);
        if (mounted) setState(() => _zips = maps.zips);
      }, onError: (Object e) {
        debugPrint('offline maps: ZIP table unreadable ($e)');
      }));
    }
  }

  @override
  void dispose() {
    _zip.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final maps = dash.offlineMaps;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: 'Offline maps', back: true, onBack: widget.onBack),
      Expanded(
        // Under the HUD, full width.
        child: HudAvoid(
          mode: HudAvoidMode.below,
          child: ListenableBuilder(
            listenable: Listenable.merge([maps, dash.wifi?.state]),
            builder: (context, _) => _body(context, dash, maps),
          ),
        ),
      ),
    ]);
  }

  Widget _body(BuildContext context, DashController dash, OfflineMaps maps) {
    final p = context.palette;
    final t = context.type;
    final wifi = dash.wifi;
    final onWifi = wifi == null || wifi.state.value.connected;
    final zip = _zip.text.trim();
    final zips = _zips;
    final center = (zip.length == 5 && zips != null) ? zips[zip] : null;
    final prog = maps.progress;
    final canDownload = center != null && onWifi && prog == null;
    return ListView(children: [
      Text('Download the map around a ZIP code so it works without internet.',
          style: t.small),
      const SizedBox(height: 12),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 160,
          child: TextField(
            key: const Key('offline.zip'),
            controller: _zip,
            keyboardType: TextInputType.number,
            maxLength: 5,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'ZIP code'),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SegmentedButton<double>(
              key: const Key('offline.radius'),
              showSelectedIcon: false,
              segments: [
                for (final r in OfflineMapsView.radii)
                  ButtonSegment(value: r, label: Text('${r.round()} mi')),
              ],
              selected: {_radius},
              onSelectionChanged: (v) => setState(() => _radius = v.single),
            ),
          ),
        ),
      ]),
      if (zip.length == 5 && _zips != null && center == null)
        Text('Unknown ZIP code',
            key: const Key('offline.unknownZip'),
            style: t.small.copyWith(color: p.warn)),
      if (center != null)
        Text(
            '${center.latitude.toStringAsFixed(3)}, '
            '${center.longitude.toStringAsFixed(3)} · about '
            '${_count(OfflineMaps.tileCount(center, _radius))} map tiles',
            key: const Key('offline.estimate'),
            style: t.caption),
      const SizedBox(height: 12),
      if (prog == null)
        FilledButton.icon(
          key: const Key('offline.download'),
          onPressed: canDownload
              ? () => maps.download(zip, center, radiusMiles: _radius)
              : null,
          icon: const Icon(Icons.download_rounded),
          label: Text(onWifi ? 'Download' : 'Download (needs Wi-Fi)'),
        )
      else
        Row(children: [
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LinearProgressIndicator(
                      key: const Key('offline.progress'), value: prog.fraction),
                  const SizedBox(height: 6),
                  Text(
                      prog.phase == 'finding'
                          ? 'Finding tiles ${prog.done} of ${prog.total}'
                          : 'Downloading ${_mb(prog.done)} of '
                              '${_mb(prog.total)}',
                      style: t.caption),
                ]),
          ),
          const SizedBox(width: 12),
          TextButton(
            key: const Key('offline.cancel'),
            onPressed: maps.cancel,
            child: const Text('Cancel'),
          ),
        ]),
      if (maps.error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(maps.error!,
              key: const Key('offline.error'),
              style: t.small.copyWith(color: p.warn)),
        ),
      if (maps.areas.isNotEmpty) ...[
        const SizedBox(height: 20),
        const SectionLabel('Saved areas'),
        for (final a in maps.areas.reversed)
          SizedBox(
            key: Key('offline.area.${a.id}'),
            height: 64,
            child: Row(children: [
              Icon(Icons.map_outlined, color: p.textDim),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${a.zip} · ${a.radiusMiles.round()} mi',
                          style: t.body.copyWith(color: p.text)),
                      Text(
                          '${_count(a.tiles)} tiles · ${_mb(a.bytes)} · '
                          '${shortDateText(a.downloadedAt, dash.now())}',
                          style: t.caption),
                    ]),
              ),
              TextButton(
                key: Key('offline.area.${a.id}.delete'),
                onPressed: maps.downloading ? null : () => maps.remove(a),
                child: const Text('Delete'),
              ),
            ]),
          ),
      ],
      const SizedBox(height: 16),
      Text('Map data © OpenStreetMap contributors, via Protomaps.',
          style: t.caption.copyWith(fontSize: 12)),
    ]);
  }

  static String _mb(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(bytes < 10 << 20 ? 1 : 0)} MB';

  static String _count(int n) =>
      n < 1000 ? '$n' : '${n ~/ 1000},${(n % 1000).toString().padLeft(3, '0')}';
}
