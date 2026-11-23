// The whole relay stack over a relay box that stops answering on USB (K706,
// 2026-10-28: felHR85's unbounded transfers froze Cart Dash). The real core,
// session and transport, a fake USB host whose port never answers: the box
// shows as not connected with a reason, the dash keeps working, and no port
// is left claimed.
import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/main.dart' show makeBackend;
import 'package:cart_dash/src/app.dart';
import 'package:cart_dash/src/backend.dart';
import 'package:cart_dash/src/builtins.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/map/map_tiles.dart';
import 'package:cart_dash/src/registry.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_mesh/cart_mesh.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// A box that enumerates but answers nothing: every call hangs.
class _DeadPort implements UsbBoxPort {
  bool closed = false;
  // ignore: close_sinks -- dropped with the test.
  final _in = StreamController<Uint8List>.broadcast();
  @override
  Stream<Uint8List> get input => _in.stream;
  Future<void> get _never => Completer<void>().future;
  @override
  Future<void> setLineCoding(int baud) => _never;
  @override
  Future<void> setDtr(bool on) => _never;
  @override
  Future<void> setRts(bool on) => _never;
  @override
  Future<void> write(Uint8List data) => _never;
  @override
  Future<void> close() {
    closed = true;
    return _never;
  }

  /// Even a USB reset gets no answer (a box frozen whole).
  @override
  Future<bool> reset() {
    closed = true;
    return Completer<bool>().future;
  }
}

class _DeadHost implements UsbBoxHost {
  final ports = <_DeadPort>[];
  @override
  Future<List<UsbBoxDevice>> devices() async => const [
        UsbBoxDevice(id: 7, vid: kRelayBoxVendorId, pid: kRelayBoxProductId),
      ];
  @override
  Stream<(int, bool)> get attachments => const Stream.empty();
  @override
  Future<UsbBoxPort?> open(UsbBoxDevice device) async =>
      _DeadPort()..let(ports.add);
}

extension<T> on T {
  void let(void Function(T) f) => f(this);
}

void main() {
  testWidgets('a hung relay box: not connected with a reason, dash responsive',
      (tester) async {
    final assets = (await tester.runAsync(() => CartAssets.fromReader(
        (p) => rootBundle.loadString('assets/excar/$p'))))!;
    final host = _DeadHost();
    late DashBackend backend;
    await tester.runAsync(() async {
      backend = makeBackend(const SourceConfig(relay: RelayMode.live), assets,
          mesh: MeshConnector(() => UsbNodeTransport(
              host: host,
              callTimeout: const Duration(milliseconds: 200),
              writeTimeout: const Duration(milliseconds: 200))))
        ..start();
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (backend.relayStatus.detail != 'Relay box not answering on USB') {
        if (DateTime.now().isAfter(end)) {
          fail('relay never reported the hang: ${backend.relayStatus.link} '
              '${backend.relayStatus.detail}');
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    expect(backend.bus.latest(Keys.relayLink)?.value, 'offline');
    expect(host.ports, isNotEmpty);
    expect(host.ports.where((p) => !p.closed), isEmpty,
        reason: 'every hung port was let go; none left claimed');

    final c = DashController(
      backend: backend,
      settings: DashSettings.memory(theme: ThemeChoice.day),
      registry: AppRegistry.memory(builtInApps()),
      profile: loadProfile(),
      clock: () => kNow,
      mapTiles: const MapTiles.grid(),
      initialApp: kSettingsAppId,
      initialSettingsPage: kRelayBoxPage,
    );
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DashApp(controller: c));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.widget<Text>(find.byKey(const Key('relay.status.link'))).data,
        'Not connected');
    expect(
        tester.widget<Text>(find.byKey(const Key('relay.status.detail'))).data,
        contains('not answering'));
    // The dash still does what it is asked.
    await tester.tap(find.byKey(const Key('rail.builtin.home')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const Key('relay.status')), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    await tester.runAsync(() async {
      c.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  });
}
