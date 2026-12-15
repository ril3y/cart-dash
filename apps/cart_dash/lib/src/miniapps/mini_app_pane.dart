import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:rfw/rfw.dart';
import 'package:vehicle_bus/vehicle_bus.dart';

import '../bus_model.dart';
import '../dash_controller.dart';
import '../shell/pane.dart';
import 'catalog.dart';
import 'manifest.dart';
import 'vehicle_read_api.dart';

/// Library the decoded mini-app blob is registered under in the runtime.
const LibraryName _appLibrary = LibraryName(['app']);

/// Renders a mini-app's compiled `.rfw` UI blob with [RemoteWidget].
///
/// The read-only boundary lives here and is airtight by construction:
///
///  * the only data the RFW tree can see is what we place into
///    [DynamicContent], and that is built solely from [VehicleReadApi], whose
///    surface has no write methods and is scoped to the manifest's declared
///    capabilities — a value the app did not ask for is never in its content;
///  * the RFW format cannot execute Dart, define widgets, or reach any host
///    object; it can only emit named events, which [_onEvent] maps through a
///    tiny allowlist of host-safe navigation actions. No event reaches
///    `ChargerClient`, `cart_core`'s command/confirmed-intent gates, or any
///    setter — those are not wired to this widget at all.
class MiniAppPane extends StatefulWidget {
  const MiniAppPane({
    super.key,
    required this.manifest,
    required this.blob,
    required this.folder,
    required this.scopes,
  });

  final MiniAppManifest manifest;

  /// The decoded bytes of the entry `.rfw` file.
  final Uint8List blob;

  /// The mini-app's folder on disk (for bundled image assets).
  final String folder;

  /// Validated read scopes from the manifest's capabilities.
  final List<ReadScope> scopes;

  @override
  State<MiniAppPane> createState() => _MiniAppPaneState();
}

class _MiniAppPaneState extends State<MiniAppPane> {
  final Runtime _runtime = Runtime();
  final DynamicContent _content = DynamicContent();
  Object? _error;

  @override
  void initState() {
    super.initState();
    _runtime.update(kCoreLibrary, createCoreWidgets());
    _runtime.update(
        kCartDashLibrary, cartDashWidgets(assetFolder: widget.folder));
    try {
      _runtime.update(_appLibrary, decodeLibraryBlob(widget.blob));
    } on Object catch (e) {
      _error = e;
    }
    _content.update('host', <String, Object?>{
      'id': widget.manifest.id,
      'name': widget.manifest.name,
      'version': widget.manifest.version,
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind(context.bus); // registers the BusScope dependency and refreshes data
  }

  /// Rebuilds the mini-app's [DynamicContent] from the permitted bus values
  /// only. Scoped through [VehicleReadApi]; nothing else is exposed.
  void _bind(BusModel bus) {
    final api = VehicleReadApi(bus, widget.scopes);
    final tree = <String, Object?>{};
    for (final key in api.permittedKeys) {
      final v = api.read(key);
      if (v == null) continue;
      final ns = Namespace.of(key)!.name;
      final name = key.substring(ns.length + 1);
      final branch = (tree[ns] as Map<String, Object?>?) ??
          (tree[ns] = <String, Object?>{});
      branch[name] = <String, Object?>{
        // Numbers are normalised to double so RFW `data.*.value` typing (and
        // the gauges) always see a double, never an int.
        if (v.value != null)
          'value': v.value is num ? (v.value as num).toDouble() : v.value,
        'text': v.text,
        // RFW data cannot hold null: a key with no unit (accessory.*) or
        // no value leaves the field out (review 2026-12-14).
        if (v.unit != null) 'unit': v.unit,
        'stale': v.stale,
        'present': v.present,
      };
    }
    _content.update('bus', tree);
  }

  /// Host-safe actions only. Anything else is dropped and logged. There is no
  /// branch here that writes to the vehicle or charger — by design.
  void _onEvent(String name, DynamicMap arguments) {
    final dash = context.dashRead;
    switch (name) {
      case 'navigate':
      case 'openApp':
        final app = arguments['app'];
        if (app is String) dash.open(app);
      case 'goHome':
        dash.goHome();
      default:
        debugPrint('miniapp ${widget.manifest.id}: ignoring event "$name" '
            '($arguments)');
    }
  }

  @override
  void dispose() {
    _runtime.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PaneHeader(title: widget.manifest.name, back: true),
      Expanded(
        child: _error != null
            ? _BrokenMiniApp(manifest: widget.manifest, error: _error!)
            : SingleChildScrollView(
                child: RemoteWidget(
                  runtime: _runtime,
                  data: _content,
                  widget: const FullyQualifiedWidgetName(_appLibrary, 'root'),
                  onEvent: _onEvent,
                ),
              ),
      ),
    ]);
  }
}

class _BrokenMiniApp extends StatelessWidget {
  const _BrokenMiniApp({required this.manifest, required this.error});
  final MiniAppManifest manifest;
  final Object error;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = context.type;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.extension_off_rounded, size: 48, color: p.textDim),
        const SizedBox(height: 12),
        Text('“${manifest.name}” could not be rendered',
            textAlign: TextAlign.center,
            style: t.body.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text('$error',
            textAlign: TextAlign.center,
            style: t.caption.copyWith(color: p.textFaint)),
      ]),
    );
  }
}
