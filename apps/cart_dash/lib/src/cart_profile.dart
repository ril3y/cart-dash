import 'dart:convert';
import 'dart:ui';

import 'package:cart_core/cart_core.dart'
    show CartInputs, PackChemistry, PackModel;

import 'info_side.dart';

/// Per-cart config (`assets/cart/cart_profile.json`): the car-stage art
/// (one `stage` entry: swap the render by editing it), where the headlights
/// and the pack slab sit (fractions of the image), and the power range.
class CartProfile {
  const CartProfile({
    required this.name,
    required this.defaultColor,
    required this.stage,
    required this.side,
    this.wordmark = 'BINTELLI',
    this.maxDrawKw = 10,
    this.maxRegenKw = 5,
    this.invertPackCurrent = false,
    this.battery = const PackSpec(),
    this.map = const MapConfig(),
    this.inputs,
    this.infoSide = InfoSide.left,
  });

  factory CartProfile.fromJson(Map<String, dynamic> j) {
    final h = j['stage'] as Map<String, dynamic>;
    final s = j['side'] as Map<String, dynamic>;
    final pack = s['pack'] as Map<String, dynamic>;
    final limits = (j['limits'] as Map<String, dynamic>?) ?? const {};
    return CartProfile(
      name: j['name'] as String,
      defaultColor: parseHexColor(j['defaultColor'] as String? ?? '#FFFFFF'),
      wordmark: j['wordmark'] as String? ?? 'BINTELLI',
      stage: StageArt(
        image: h['image'] as String,
        mask: h['mask'] as String?,
        aspect: (h['width'] as num) / (h['height'] as num),
        headlights: [for (final p in h['headlights'] as List) _offset(p)],
        beamTo: h['beamTo'] == null ? null : _offset(h['beamTo']),
        beams: h['beams'] == null
            ? null
            : [for (final p in h['beams'] as List) _offset(p)],
      ),
      side: SideArt(
        image: s['image'] as String,
        mask: s['mask'] as String?,
        aspect: (s['width'] as num) / (s['height'] as num),
        pack: Rect.fromLTWH(
          (pack['left'] as num).toDouble(),
          (pack['top'] as num).toDouble(),
          (pack['width'] as num).toDouble(),
          (pack['height'] as num).toDouble(),
        ),
        chargePort: s['chargePort'] == null ? null : _offset(s['chargePort']),
      ),
      maxDrawKw: (limits['maxDrawKw'] as num?)?.toDouble() ?? 10,
      maxRegenKw: (limits['maxRegenKw'] as num?)?.toDouble() ?? 5,
      invertPackCurrent: limits['invertPackCurrent'] as bool? ?? false,
      battery: PackSpec.fromJson(
          (j['battery'] as Map<String, dynamic>?) ?? const {}),
      map: j['map'] == null
          ? const MapConfig()
          : MapConfig.fromJson(j['map'] as Map<String, dynamic>),
      inputs: _inputs(j),
      infoSide: InfoSide.parse(switch (j['layout']) {
        final Map<Object?, Object?> layout => layout['infoSide'],
        _ => null,
      }),
    );
  }

  /// `controller` (expected identity) + `inputs` (which variable carries
  /// each input), strictly parsed; null when the profile has neither. A
  /// malformed block throws [FormatException].
  static CartInputs? _inputs(Map<String, dynamic> j) {
    final c = j['controller'], i = j['inputs'];
    if (c == null && i == null) return null;
    if (c == null || i == null) {
      throw const FormatException(
          'cart profile: "controller" and "inputs" go together');
    }
    return CartInputs.fromProfile(
        name: j['name'] as String, controller: c, inputs: i);
  }

  factory CartProfile.parse(String json) =>
      CartProfile.fromJson(jsonDecode(json) as Map<String, dynamic>);

  static const assetPath = 'assets/cart/cart_profile.json';

  final String name;
  final Color defaultColor;

  /// This cart's controller inputs (park brake, ...) and the controller
  /// they apply to; passed to cart_core, which uses them only while the
  /// connected controller matches.
  final CartInputs? inputs;

  /// `layout.infoSide`: where this cart's driver info sits until the owner
  /// picks a side in Settings › Display (unknown or missing: left).
  final InfoSide infoSide;

  /// Status-bar wordmark (text; never a vendor logo).
  final String wordmark;

  /// The cart on the stage: a cut-out (transparent background), ideally a
  /// head-on front view.
  final StageArt stage;
  final SideArt side;

  /// Full scale of the stage power meter, draw and regen sides.
  final double maxDrawKw;
  final double maxRegenKw;

  /// The controller's DCCurrent sign is unverified while driving (every
  /// capture so far was parked). True flips pack current and pack power
  /// everywhere the dash shows them, so regen reads negative/green.
  final bool invertPackCurrent;

  /// Map app tiles.
  final MapConfig map;

  /// Pack current or pack power (`pack.current`, `drive.power_kw`) as
  /// shown: draw positive, regen negative. The one place the sign is set.
  double? packSign(double? v) => v == null || !invertPackCurrent ? v : -v;

  /// The traction pack, for the Trip app's range estimate.
  final PackSpec battery;
}

/// `battery` in the profile: chemistry, rated capacity, nominal voltage,
/// how much of it is usable, the Wh/mi the range uses before the dash has
/// learned one, and what measures the pack ([monitor]). Defaults: the
/// owner's 8 x 6 V flooded lead-acid pack with no monitor
/// (docs/specs/2026-10-27-battery-sources.md).
class PackSpec {
  const PackSpec({
    this.chemistry = PackChemistry.flooded,
    this.nominalV = 48,
    this.ratedAh = 220,
    this.usableFraction = .5,
    this.defaultWhPerMile = 150,
    this.monitor = const BatteryMonitor(),
  });

  factory PackSpec.fromJson(Map<String, dynamic> j) {
    double d(String k, double or) => (j[k] as num?)?.toDouble() ?? or;
    return PackSpec(
      chemistry: PackChemistry.parse(j['chemistry'] as String?),
      nominalV: d('nominalV', 48),
      ratedAh: d('ratedAh', 220),
      usableFraction: d('usableFraction', .5),
      defaultWhPerMile: d('defaultWhPerMile', 150),
      monitor: BatteryMonitor.fromJson(j['monitor'] as Map<String, dynamic>?),
    );
  }

  final PackChemistry chemistry;
  final BatteryMonitor monitor;

  /// The pack for cart_core (the estimate and battery health).
  PackModel model({bool invertCurrent = false}) => PackModel(
      chemistry: chemistry,
      nominalV: nominalV,
      ratedAh: ratedAh,
      usableFraction: usableFraction,
      invertCurrent: invertCurrent);

  final double nominalV;

  /// Rated capacity (20 h rate).
  final double ratedAh;

  /// Share of the rated capacity treated as usable between 100 % and 0 %
  /// on the dash's SOC (flooded lead-acid: about half, to spare the pack).
  final double usableFraction;
  final double defaultWhPerMile;

  /// Usable energy at 100 % SOC.
  double get usableWh => ratedAh * nominalV * usableFraction;
}

/// `battery.monitor`: what measures the pack. `none` (the estimate),
/// `bms` (a battery's own BMS over Bluetooth) or `shunt`; [driver] and
/// [id] name the family and the device.
class BatteryMonitor {
  const BatteryMonitor({this.kind = 'none', this.driver, this.id});

  factory BatteryMonitor.fromJson(Map<String, dynamic>? j) => j == null
      ? const BatteryMonitor()
      : BatteryMonitor(
          kind: (j['kind'] as String?) ?? 'none',
          driver: j['driver'] as String?,
          id: j['id'] as String?);

  final String kind;
  final String? driver;
  final String? id;

  /// Kinds the dash can run; anything else falls back to the estimate.
  static const built = {'none'};

  /// The kind that actually runs.
  String get running => built.contains(kind) ? kind : 'none';
}

/// Where the Map app's raster tiles come from (`map` in the profile).
class MapConfig {
  const MapConfig({
    this.tileUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    this.attribution = '© OpenStreetMap contributors',
    this.maxNativeZoom = 19,
  });

  factory MapConfig.fromJson(Map<String, dynamic> j) => MapConfig(
        tileUrl: j['tileUrl'] as String? ?? const MapConfig().tileUrl,
        attribution:
            j['attribution'] as String? ?? const MapConfig().attribution,
        maxNativeZoom: (j['maxNativeZoom'] as num?)?.toInt() ?? 19,
      );

  /// XYZ template, `{z}/{x}/{y}`.
  final String tileUrl;

  /// Shown on the map (required by OSM and most providers).
  final String attribution;
  final int maxNativeZoom;
}

class StageArt {
  const StageArt({
    required this.image,
    required this.aspect,
    this.mask,
    this.headlights = const [],
    this.beamTo,
    this.beams,
  });

  /// Transparent-background render.
  final String image;

  /// PNG/WebP whose alpha marks the body paint (same size as [image]).
  final String? mask;
  final double aspect;
  final List<Offset> headlights;
  final Offset? beamTo;

  /// One beam end point per headlight (parallel beams); else [beamTo].
  final List<Offset>? beams;
}

class SideArt {
  const SideArt({
    required this.image,
    required this.aspect,
    required this.pack,
    this.chargePort,
    this.mask,
  });
  final String image;

  /// Body-paint mask for the side view (recolour), same size as [image].
  final String? mask;
  final double aspect;

  /// The generic pack slab under the middle bench, as fractions.
  final Rect pack;
  final Offset? chargePort;
}

Offset _offset(Object? p) {
  final l = p as List;
  return Offset((l[0] as num).toDouble(), (l[1] as num).toDouble());
}

Color parseHexColor(String s) {
  var h = s.trim().replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  return Color(int.parse(h, radix: 16));
}

String hexColor(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
