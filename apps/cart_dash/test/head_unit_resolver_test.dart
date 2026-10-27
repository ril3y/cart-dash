// resolveHeadUnit end to end over a mocked `cartdash/headunit` channel:
// what the identity reply resolves to, a failing channel, and the
// HEAD_UNIT bench override (known and unknown).
import 'package:cart_dash/src/head_unit/head_unit.dart';
import 'package:cart_dash/src/head_unit/resolver.dart';
import 'package:cart_dash/src/head_unit/units/qf.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('test/headunit');

/// The K706's identity reply, as HeadUnitChannel.kt sends it.
const _k706Reply = {
  'sdkInt': 29,
  'props': {
    'ro.product.model': 'K706',
    'ro.boot.hardware.revision': 'QF001',
    'ro.qf.platform': '7862',
  },
  'services': ['mcu_service'],
  'packages': ['com.qf.framework'],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var calls = 0;

  void reply(Object? Function() answer) {
    calls = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls++;
      expect(call.method, 'identity');
      return answer();
    });
  }

  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  test('off Android: the Mac dev host, without asking the channel', () async {
    reply(() => _k706Reply);
    for (final host in [
      HostPlatform.macOS,
      HostPlatform.web,
      HostPlatform.other
    ]) {
      final u =
          await resolveHeadUnit(channel: _channel, override: '', host: host);
      expect(u.id, 'mac-dev', reason: '$host');
      expect(u.identity.host, host);
    }
    expect(calls, 0);
  });

  test('Android with the K706 identity: QF, model K706', () async {
    reply(() => _k706Reply);
    final u = await resolveHeadUnit(
        channel: _channel, override: '', host: HostPlatform.android);
    expect(u, isA<QfHeadUnit>());
    expect((u as QfHeadUnit).model.id, 'k706');
    expect(u.identity.sdkInt, 29);
    expect(calls, 1);
  });

  test('Android with an unknown identity: Generic Android', () async {
    reply(() => {
          'sdkInt': 33,
          'props': {'ro.product.model': 'Tab'}
        });
    final u = await resolveHeadUnit(
        channel: _channel, override: '', host: HostPlatform.android);
    expect(u.id, 'generic-android');
  });

  test('the channel failing is Generic Android, never QF', () async {
    reply(() => throw PlatformException(code: 'boom'));
    final u = await resolveHeadUnit(
        channel: _channel, override: '', host: HostPlatform.android);
    expect(u.id, 'generic-android');
    expect(u.identity.props, isEmpty);
  });

  test('no handler at all (MissingPluginException): Generic Android', () async {
    final u = await resolveHeadUnit(
        channel: const MethodChannel('test/nothing-here'),
        override: '',
        host: HostPlatform.android);
    expect(u.id, 'generic-android');
  });

  test('HEAD_UNIT names a unit: it wins over the identity', () async {
    reply(() => _k706Reply);
    final u = await resolveHeadUnit(
        channel: _channel,
        override: 'generic-android',
        host: HostPlatform.android);
    expect(u.id, 'generic-android');
    // ... and the identity still comes from the device.
    expect(u.identity.prop('ro.qf.platform'), '7862');
  });

  test('HEAD_UNIT names nothing known: ignored, detected as usual', () async {
    reply(() => _k706Reply);
    final u = await resolveHeadUnit(
        channel: _channel, override: 'k9000', host: HostPlatform.android);
    expect(u.id, 'qf');
  });

  test('every bench id resolves to a unit with that id', () {
    const id = HeadUnitIdentity(host: HostPlatform.android);
    for (final k in kHeadUnitIds) {
      expect(headUnitFor(k, id)!.id, k);
    }
    expect(headUnitFor('nope', id), isNull);
  });

  test('a signature below its threshold does not win', () {
    const weak = [
      UnitSignature('weak', 5, [
        UnitMatcher(3, 'a prop', _hasX),
      ]),
    ];
    const id = HeadUnitIdentity(host: HostPlatform.android, props: {'x': '1'});
    expect(weak.single.score(id), 3);
    expect(matchHeadUnit(id, signatures: weak), 'generic-android');
    const strong = [
      UnitSignature('strong', 3, [UnitMatcher(3, 'a prop', _hasX)]),
    ];
    expect(matchHeadUnit(id, signatures: strong), 'strong');
  });
}

bool _hasX(HeadUnitIdentity id) => id.props.containsKey('x');
