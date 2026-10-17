import 'dart:convert';
import 'dart:ui';

/// Per-cart config (`assets/cart/cart_profile.json`): which renders to use,
/// where the headlights and the pack slab sit (fractions of the image), and
/// the power bar range.
class CartProfile {
  const CartProfile({
    required this.name,
    required this.defaultColor,
    required this.hero,
    required this.side,
    this.maxDrawKw = 10,
    this.maxRegenKw = 5,
  });

  factory CartProfile.fromJson(Map<String, dynamic> j) {
    final h = j['hero'] as Map<String, dynamic>;
    final s = j['side'] as Map<String, dynamic>;
    final pack = s['pack'] as Map<String, dynamic>;
    final limits = (j['limits'] as Map<String, dynamic>?) ?? const {};
    return CartProfile(
      name: j['name'] as String,
      defaultColor: parseHexColor(j['defaultColor'] as String? ?? '#FFFFFF'),
      hero: HeroArt(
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
    );
  }

  factory CartProfile.parse(String json) =>
      CartProfile.fromJson(jsonDecode(json) as Map<String, dynamic>);

  static const assetPath = 'assets/cart/cart_profile.json';

  final String name;
  final Color defaultColor;
  final HeroArt hero;
  final SideArt side;
  final double maxDrawKw;
  final double maxRegenKw;
}

class HeroArt {
  const HeroArt({
    required this.image,
    required this.aspect,
    this.mask,
    this.headlights = const [],
    this.beamTo,
    this.beams,
  });
  final String image;

  /// PNG whose alpha marks the body paint (same size as [image]).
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
