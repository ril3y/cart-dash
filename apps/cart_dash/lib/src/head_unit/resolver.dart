import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'head_unit.dart';
import 'units/generic_android.dart';
import 'units/mac_dev.dart';
import 'units/qf.dart';

/// Bench override, developer-only: `--dart-define=HEAD_UNIT=<id>` (an id
/// from [kHeadUnitIds]). Applies on Android; never offered in the UI.
const _override = String.fromEnvironment('HEAD_UNIT');

/// One thing about an identity that points at a platform, worth [weight].
class UnitMatcher {
  const UnitMatcher(this.weight, this.describe, this.test);

  final int weight;
  final String describe;
  final bool Function(HeadUnitIdentity id) test;
}

/// A platform's matchers: it wins when their summed weight reaches
/// [threshold] (and beats any other platform's).
class UnitSignature {
  const UnitSignature(this.id, this.threshold, this.matchers);

  final String id;
  final int threshold;
  final List<UnitMatcher> matchers;

  int score(HeadUnitIdentity id) =>
      matchers.fold(0, (s, m) => m.test(id) ? s + m.weight : s);
}

/// The head-unit platforms Cart Dash knows by their identity. A platform
/// is a vendor firmware that ships under many brands; which model it is
/// comes after (units/qf.dart: [qfModelFor]). A firmware revision can drop
/// or rename a property, so each needs several signals, not one. Generic
/// Android and the Mac dev host are not here: they are the fallbacks.
final List<UnitSignature> kPlatformSignatures = [
  UnitSignature('qf', 3, [
    // Any QF property is the firmware itself; the model, brand and
    // manufacturer vary by seller (the K706 reads "mid"), so none is used.
    UnitMatcher(3, 'a ro.qf.* / persist.sys.qf.* property',
        (id) => id.props.keys.any(_isQfProp)),
    UnitMatcher(3, 'mcu_service', (id) => id.services.contains('mcu_service')),
    UnitMatcher(2, 'com.qf.framework',
        (id) => id.packages.contains('com.qf.framework')),
    UnitMatcher(2, 'ro.boot.hardware.revision = QF…',
        (id) => (id.prop('ro.boot.hardware.revision') ?? '').startsWith('QF')),
  ]),
];

bool _isQfProp(String key) =>
    key.startsWith('ro.qf.') || key.startsWith('persist.sys.qf.');

/// Every platform id, for the bench override.
const kHeadUnitIds = ['qf', 'generic-android', 'mac-dev'];

/// Which platform [identity] is: pure, no device needed. Off Android it is
/// always the Mac dev host; an Android device nothing recognises is Generic
/// Android, never QF (an unknown tablet must not open the FTDI cable or
/// fire QF broadcasts by default).
String matchHeadUnit(HeadUnitIdentity identity,
    {List<UnitSignature>? signatures}) {
  if (identity.host != HostPlatform.android) return 'mac-dev';
  String? best;
  var bestScore = 0;
  for (final s in signatures ?? kPlatformSignatures) {
    final score = s.score(identity);
    if (score >= s.threshold && score > bestScore) {
      best = s.id;
      bestScore = score;
    }
  }
  return best ?? 'generic-android';
}

/// The unit for platform [id] (one of [kHeadUnitIds]; a QF unit then picks
/// its model from [identity]); null for an unknown id.
HeadUnit? headUnitFor(String id, HeadUnitIdentity identity) => switch (id) {
      'qf' => QfHeadUnit(identity),
      'generic-android' => GenericAndroidHeadUnit(identity),
      'mac-dev' => MacDevHeadUnit(identity),
      _ => null,
    };

/// Resolves the head unit once, at start-up: off Android straight to the
/// Mac dev host (no channel call), on Android from the identity
/// HeadUnitChannel.kt reports. The `HEAD_UNIT` bench override wins when it
/// names a unit; an unknown one is ignored. [host] is detected from the
/// platform; tests pass it to exercise the Android path off a device.
Future<HeadUnit> resolveHeadUnit(
    {MethodChannel channel = const MethodChannel('cartdash/headunit'),
    String override = _override,
    @visibleForTesting HostPlatform? host}) async {
  host ??= kIsWeb
      ? HostPlatform.web
      : Platform.isAndroid
          ? HostPlatform.android
          : Platform.isMacOS
              ? HostPlatform.macOS
              : HostPlatform.other;
  if (host != HostPlatform.android) {
    return MacDevHeadUnit(HeadUnitIdentity(host: host));
  }
  var identity = const HeadUnitIdentity(host: HostPlatform.android);
  try {
    identity =
        HeadUnitIdentity.fromChannel(await channel.invokeMethod('identity'));
  } on Object catch (e) {
    debugPrint('head unit: no identity ($e)');
  }
  final forced = override.isEmpty ? null : headUnitFor(override, identity);
  if (override.isNotEmpty && forced == null) {
    debugPrint('head unit: unknown HEAD_UNIT=$override, detecting');
  }
  final unit = forced ?? headUnitFor(matchHeadUnit(identity), identity)!;
  debugPrint('head unit: ${unit.displayName}'
      '${forced != null ? ' (HEAD_UNIT)' : ''}');
  return unit;
}
