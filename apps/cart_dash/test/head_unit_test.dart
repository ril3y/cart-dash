import 'dart:ui' show Size;

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/control/panel_brightness.dart';
import 'package:cart_dash/src/display/screen_brightness.dart';
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/head_unit/resolver.dart';
import 'package:cart_dash/src/head_unit/units/qf.dart';
import 'package:cart_dash/src/time/system_time.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The owner's K706 as `getprop` / `service check` showed it
/// (docs/head-units/k706.md).
const _k706Props = {
  'ro.product.model': 'K706',
  'ro.product.brand': 'ROCO',
  'ro.product.manufacturer': 'mid',
  'ro.build.fingerprint':
      'ROCO/K706/K706:10/QP1A.190711.020/55446:user/release-keys',
  'ro.build.display.id': 'QF001.20260720.114610',
  'ro.board.platform': 'ums512',
  'ro.boot.hardware.revision': 'QF001',
  'ro.qf.platform': '7862',
  'persist.sys.qf.product.name': 'jitu2',
};

HeadUnitIdentity _android(Map<String, String> props,
        {Set<String> services = const {}, Set<String> packages = const {}}) =>
    HeadUnitIdentity(
        host: HostPlatform.android,
        sdkInt: 29,
        props: props,
        services: services,
        packages: packages);

final _k706 = _android(_k706Props,
    services: {'mcu_service'}, packages: {'com.qf.framework'});

void main() {
  group('matchHeadUnit', () {
    test('the real K706 is the QF platform, model K706', () {
      expect(matchHeadUnit(_k706), 'qf');
      expect(qfModelFor(_k706).id, 'k706');
      expect(qfModelFor(_k706).screenSize, const Size(1280, 720));
    });

    test('a K706 firmware with only one QF prop left is still QF', () {
      expect(matchHeadUnit(_android(const {'ro.qf.platform': '7862'})), 'qf');
      expect(
          matchHeadUnit(_android(const {}, services: {'mcu_service'})), 'qf');
    });

    test('another brand on the QF firmware is QF, model unknown', () {
      final other = _android(const {
        'ro.product.model': 'T10 Pro',
        'ro.product.brand': 'SomeBrand',
        'ro.boot.hardware.revision': 'QF005',
        'persist.sys.qf.product.name': 'other',
      });
      expect(matchHeadUnit(other), 'qf');
      final unit = headUnitFor('qf', other)! as QfHeadUnit;
      expect(unit.model.id, 'unknown');
      expect(unit.model.screenSize, isNull);
      // Still the whole platform.
      expect(unit.defaultSources.excar, SourceMode.live);
      expect(unit.locationSourceFactory(), isNotNull);
    });

    test('a K706 model name without the QF firmware is not QF', () {
      expect(
          matchHeadUnit(_android(const {
            'ro.product.model': 'K706',
            'ro.board.platform': 'ums512',
          })),
          'generic-android');
    });

    test('an unknown Android device is Generic Android', () {
      expect(
          matchHeadUnit(_android(const {
            'ro.product.model': 'Pixel 7',
            'ro.product.manufacturer': 'Google',
            'ro.board.platform': 'gs201',
          })),
          'generic-android');
      expect(matchHeadUnit(_android(const {})), 'generic-android');
    });

    test('off Android it is always the Mac dev host', () {
      expect(matchHeadUnit(const HeadUnitIdentity(host: HostPlatform.macOS)),
          'mac-dev');
      // Even with QF-looking data: no hardware off Android.
      expect(
          matchHeadUnit(const HeadUnitIdentity(
              host: HostPlatform.web, props: _k706Props)),
          'mac-dev');
    });
  });

  group('units', () {
    test('ids round-trip and an unknown id is null', () {
      for (final u in kHeadUnitIds) {
        expect(headUnitFor(u, _k706)!.id, u);
      }
      expect(headUnitFor('k706', _k706), isNull);
    });

    test('QF: live sources, the controller cable, GPS re-requests', () {
      final unit = headUnitFor('qf', _k706)!;
      expect(unit, isA<QfHeadUnit>());
      expect(unit.displayName, 'ROCO K706 (QF platform 7862)');
      expect(unit.defaultSources.excar, SourceMode.live);
      expect(unit.defaultSources.charger, SourceMode.live);
      // The relay box: live on the cart, never the sim.
      expect(unit.defaultSources.relay, RelayMode.live);
      expect(unit.controllerTransport(), isNotNull);
      expect(unit.accInput(), isNotNull);
      expect(unit.locationSourceFactory(), isNotNull);
      expect(QfHeadUnit.gpsRerequestAfter, const Duration(seconds: 10));
    });

    test('Generic Android: simulator by default, no QF media or Wi-Fi', () {
      final unit = headUnitFor('generic-android', _android(const {}))!;
      expect(unit.defaultSources.excar, SourceMode.sim);
      expect(unit.defaultSources.charger, SourceMode.sim);
      expect(unit.defaultSources.relay, RelayMode.off);
      expect(unit.accInput(), isNull);
      expect(unit.mediaSource(), isNull);
      expect(unit.volume(), isNull);
      expect(unit.wifi(), isNull);
      expect(unit.locationSourceFactory(), isNotNull);
    });

    test('Mac dev host: no hardware at all', () {
      final unit = headUnitFor(
          'mac-dev', const HeadUnitIdentity(host: HostPlatform.macOS))!;
      expect(unit.defaultSources.excar, SourceMode.sim);
      expect(unit.controllerTransport(), isNull);
      expect(unit.locationSourceFactory(), isNull);
      expect(unit.mediaSource(), isNull);
      expect(unit.wifi(), isNull);
    });

    test('identity line: QF adds its platform, others do not', () {
      expect(headUnitFor('qf', _k706)!.identityLine,
          'K706 · QF001.20260720.114610 · QF 7862 · SDK 29');
      expect(headUnitFor('generic-android', _k706)!.identityLine,
          'K706 · QF001.20260720.114610 · SDK 29');
      expect(
          headUnitFor(
                  'mac-dev', const HeadUnitIdentity(host: HostPlatform.macOS))!
              .identityLine,
          isNull);
    });

    test('Android system pieces come from Android units only', () {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      for (final id in ['qf', 'generic-android']) {
        final unit = headUnitFor(id, _k706)!;
        expect(unit.systemTime(), isA<AndroidSystemTime>(), reason: id);
        expect(unit.screenBrightness(), isA<ChannelScreenBrightness>(),
            reason: id);
        expect(unit.panelBrightness(), isA<ChannelPanelBrightness>(),
            reason: id);
        expect(unit.shadeGuard(), isNotNull, reason: id);
        expect(unit.systemBars(), isNotNull, reason: id);
        expect(unit.adbKeeper(), isNotNull, reason: id);
      }
      final mac = headUnitFor(
          'mac-dev', const HeadUnitIdentity(host: HostPlatform.macOS))!;
      expect(mac.systemTime(), isNull);
      expect(mac.screenBrightness(), isA<NoScreenBrightness>());
      expect(mac.panelBrightness(), isNull);
      expect(mac.shadeGuard(), isNull);
      expect(mac.systemBars(), isNull);
      expect(mac.adbKeeper(), isNull);
    });
  });

  test('identity from the channel reply drops what it cannot read', () {
    final id = HeadUnitIdentity.fromChannel({
      'sdkInt': 29,
      'props': {'ro.qf.platform': '7862', 'ro.x': '', 'ro.y': 3},
      'services': ['mcu_service', 4],
      'packages': 'com.qf.framework',
    });
    expect(id.host, HostPlatform.android);
    expect(id.sdkInt, 29);
    expect(id.props, {'ro.qf.platform': '7862'});
    expect(id.services, {'mcu_service'});
    expect(id.packages, isEmpty);
    expect(HeadUnitIdentity.fromChannel(null).props, isEmpty);
  });
}
