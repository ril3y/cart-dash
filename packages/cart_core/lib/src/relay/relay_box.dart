import 'dart:async';
import 'dart:convert';

import 'package:bm2_client/bm2_client.dart' show CommandError, NodeTransport;
import 'package:bm2_client/testing.dart' show FakeNode;
import 'package:vehicle_bus/vehicle_bus.dart';

import '../lights.dart';
import '../source_mode.dart' show RelayMode;
import 'accessory_map.dart';
import 'accessory_service.dart';
import 'box_binding.dart';
import 'console_guard.dart';
import 'mesh_node_session.dart';
import 'mesh_service.dart';
import 'message_store.dart';
import 'motion.dart';
import 'ports.dart';

/// Opens the transport to the relay box: its USB serial port, the only
/// link (owner, 2026-10-27: USB-only, never BLE). Opaque: `cart_mesh`
/// builds one for the app, and nothing outside cart_core can get the
/// transport back out of it.
final class MeshConnector {
  const MeshConnector(NodeTransport Function() open) : _open = open;

  final NodeTransport Function() _open;
}

/// What the relay box keeps between runs: Cart Dash's own settings (the
/// binding, the accessory map, which channels were on, which controllers
/// it enrolled). The app persists it; [MemoryRelayBoxStore] for tests.
abstract interface class RelayBoxStore implements LastOnStore {
  BoxBinding? get binding;
  void setBinding(BoxBinding? binding);
  AccessoryMap get accessoryMap;
  void setAccessoryMap(AccessoryMap map);

  /// Controller ids Cart Dash enrolled (anything else on the box is
  /// flagged).
  Set<String> get enrolledControllers;

  /// Owner override (open question Q4): no live speed counts as parked.
  bool get unknownSpeedIsParked;
}

class _SimMesh implements SimMeshKnobs {
  _SimMesh(this._n);
  final FakeNode _n;
  @override
  void receive(String from, String text, {bool dm = false}) =>
      _n.receive(from, text, dm: dm);
  @override
  void receipt(String peer, int seq, {bool read = false}) =>
      _n.receipt(peer, seq, read: read);
  @override
  void queueFor(String peer) => _n.keyExchangeWith.add(peer.toUpperCase());
  @override
  void flushPending({bool dropped = false}) =>
      _n.flushPending(dropped: dropped);
  @override
  void restart() => _n.restart();
  @override
  void detach() => _n.detach();
  @override
  void attach() => _n.attach();
}

class MemoryRelayBoxStore implements RelayBoxStore {
  MemoryRelayBoxStore({
    this.binding,
    AccessoryMap? map,
    Set<String> lastOn = const {},
    this.unknownSpeedIsParked = false,
  })  : accessoryMap = map ?? AccessoryMap.defaults,
        _lastOn = {...lastOn};

  @override
  BoxBinding? binding;
  @override
  AccessoryMap accessoryMap;
  Set<String> _lastOn;
  @override
  final Set<String> enrolledControllers = {};
  @override
  bool unknownSpeedIsParked;

  @override
  void setBinding(BoxBinding? b) => binding = b;
  @override
  void setAccessoryMap(AccessoryMap map) => accessoryMap = map;
  @override
  Set<String> get lastOn => _lastOn;
  @override
  void setLastOn(Set<String> ids) => _lastOn = {...ids};
}

final class _AdminHold implements AccessoryHold {
  _AdminHold(this.id, this.startedAt, this.owner);
  @override
  final String id;
  @override
  bool get on => true;
  final DateTime startedAt;
  final Object owner;
  bool released = false;
}

/// The relay box as one object: the console session, the binding check,
/// the BLE and allowlist audits, `relay.*`, and the three services and
/// ports on top (docs/specs/relay-box-and-mesh-integration.md §6.1).
class RelayBox implements RelayBoxGate, BoxAdminPort {
  RelayBox._({
    required this.mode,
    required this.transport,
    required MeshNodeSession? session,
    required BusWriter writer,
    required VehicleBus bus,
    required RelayBoxStore store,
    required MessageStore messages,
    required SignalQuality quality,
    required DateTime Function() clock,
    BoxBinding? simBinding,
  })  : _session = session,
        _writer = writer,
        _bus = bus,
        _store = store,
        _quality = quality,
        _now = clock,
        _simBinding = simBinding {
    guard = ConsoleGuard(() => _store.accessoryMap);
    motion = MotionRule(bus,
        clock: clock, unknownIsParked: () => _store.unknownSpeedIsParked);
    accessories = AccessoryService(
        box: this,
        guard: guard,
        writer: writer,
        map: () => _store.accessoryMap,
        motion: motion,
        store: store,
        quality: quality,
        clock: clock,
        illStillOn: () {
          final s = bus.latest(Keys.bodyLights);
          return s != null &&
              s.isFresh &&
              s.source != 'relay' &&
              (s.asBool ?? false);
        });
    mesh = MeshService(
        box: this,
        guard: guard,
        writer: writer,
        store: messages,
        quality: quality,
        clock: clock,
        boxId: () => _facts?.nodeId ?? '',
        relayLink: () => _link,
        self: () => switch (binding) {
              final b? => MeshSelf(b.nodeId, b.fingerprint),
              null => null,
            });
  }

  /// Builds the box for [mode]. `live` needs a [connector] (from
  /// `cart_mesh`); `sim` runs a [FakeNode] (or [simNode]).
  factory RelayBox.create({
    required RelayMode mode,
    required BusWriter writer,
    required VehicleBus bus,
    required RelayBoxStore store,
    MessageStore? messages,
    MeshConnector? connector,
    FakeNode? simNode,
    DateTime Function()? clock,
  }) {
    final now = clock ?? DateTime.now;
    switch (mode) {
      case RelayMode.off:
        return RelayBox._(
            mode: mode,
            transport: 'none',
            session: null,
            writer: writer,
            bus: bus,
            store: store,
            messages: messages ?? MemoryMessageStore(),
            quality: SignalQuality.live,
            clock: now);
      case RelayMode.sim:
        final node =
            simNode ?? FakeNode(replyDelay: const Duration(milliseconds: 60));
        return RelayBox._(
            mode: mode,
            transport: 'usb',
            session: MeshNodeSession(transport: node, now: now),
            writer: writer,
            bus: bus,
            store: store,
            messages: messages ?? MemoryMessageStore(),
            quality: SignalQuality.sim,
            clock: now,
            // The simulated box is bound to itself, in memory only: a sim
            // never touches the real binding.
            simBinding:
                BoxBinding(nodeId: node.nodeId, publicKey: node.publicKey))
          .._simNode = node;
      case RelayMode.live:
        final c = connector ??
            (throw ArgumentError('relay live needs a MeshConnector '
                '(cart_mesh: usbMeshConnector)'));
        return RelayBox._(
            mode: mode,
            transport: 'usb',
            session: MeshNodeSession(transport: c._open(), now: now),
            writer: writer,
            bus: bus,
            store: store,
            messages: messages ?? MemoryMessageStore(),
            quality: SignalQuality.live,
            clock: now);
    }
  }

  final RelayMode mode;

  /// `usb` or `none`.
  final String transport;
  final MeshNodeSession? _session;
  final BusWriter _writer;
  final VehicleBus _bus;
  final RelayBoxStore _store;
  final SignalQuality _quality;
  final DateTime Function() _now;
  BoxBinding? _simBinding;
  FakeNode? _simNode;

  late final ConsoleGuard guard;
  late final MotionRule motion;
  late final AccessoryService accessories;
  late final MeshService mesh;

  final _status = StreamController<RelayStatus>.broadcast(sync: true);
  StreamSubscription<MeshSessionEvent>? _sub;
  BoxFacts? _facts;
  String _link = 'off';
  DateTime? _linkSince;
  List<BoxController> _controllers = const [];
  bool _started = false;

  /// The simulated box (sim mode only), for the developer's fault knobs.
  FakeNode? get simNode => _simNode;

  /// Its mesh traffic as a narrow seam for the app (sim mode only).
  SimMeshKnobs? get simMesh => switch (_simNode) {
        final n? => _SimMesh(n),
        null => null,
      };

  static const String _source = 'relay.link';

  BoxBinding? get binding =>
      mode == RelayMode.sim ? _simBinding : _store.binding;

  void _setBinding(BoxBinding? b) {
    if (mode == RelayMode.sim) {
      _simBinding = b;
    } else {
      _store.setBinding(b);
    }
  }

  // ---- lifecycle ---------------------------------------------------------

  void start() {
    if (_started) return;
    _started = true;
    motion.start();
    accessories.start();
    mesh.start();
    _writer.put(Keys.relayTransport, transport,
        quality: _quality, source: _source, at: _now());
    final s = _session;
    if (s == null) {
      _setLink('off');
      mesh.onLost(off: true);
      return;
    }
    _setLink('offline');
    mesh.onLost(off: false);
    _sub = s.events.listen(_onEvent);
    s.start();
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    // Never await a subscription cancel here (see NodeSession.disconnect).
    unawaited(_sub?.cancel());
    await _session?.stop();
    motion.stop();
    await accessories.stop();
    await mesh.stop();
    await _simNode?.dispose();
    unawaited(_status.close());
  }

  void _onEvent(MeshSessionEvent e) {
    switch (e) {
      case SessionReady(:final facts):
        _facts = facts;
        unawaited(_evaluate(fresh: true));
      case SessionLost():
        _setLink('offline');
        accessories.onLost();
        mesh.onLost(off: false);
      case YieldChanged(:final yielded):
        if (yielded) {
          _setLink('yielded');
          accessories.onLost();
        } else if (_session?.ready ?? false) {
          unawaited(_evaluate(fresh: false));
        }
      default:
        if (_bound) mesh.onEvent(e);
    }
  }

  bool get _bound {
    final f = _facts, b = binding;
    return f != null && b != null && b.matches(f.nodeId, f.publicKey);
  }

  /// The READY checks (spec §6.1): binding, roles, BLE posture, the
  /// controller audit. Then the services start on the box.
  Future<void> _evaluate({required bool fresh}) async {
    final f = _facts;
    if (f == null || !(_session?.ready ?? false)) return;
    final b = binding;
    if (b == null) {
      _setLink('unbound');
      return;
    }
    if (!b.matches(f.nodeId, f.publicKey)) {
      _setLink('wrong_box');
      return;
    }
    await _audit();
    _setLink(missingRoles.isEmpty ? 'ready' : 'misconfigured');
    if (fresh) {
      await accessories.onReady();
      await mesh.onReady();
    } else {
      await accessories.onResumed();
      await mesh.drain();
    }
  }

  /// `control auth list` against the controllers Cart Dash enrolled: an
  /// entry made over another console is flagged red (spec §6.1).
  Future<void> _audit() async {
    try {
      final r = await _session!.run(guard.session('control auth list'));
      for (final l in r.lines) {
        if (!l.trim().startsWith('{')) continue;
        final j = jsonDecode(l);
        if (j is! Map<String, Object?> || j['controllers'] is! List) continue;
        _controllers = [
          for (final c in j['controllers']! as List)
            if (c is Map<String, Object?>)
              BoxController(
                id: '${c['id']}',
                fingerprint: '${c['fingerprint']}',
                mask: (c['mask'] as num?)?.toInt() ?? 0,
                enabled: c['enabled'] == true,
                ours: _store.enrolledControllers.contains('${c['id']}'),
              ),
        ];
      }
    } on SessionNotReady {
      return;
    } on CommandError {
      return;
    } on FormatException {
      return;
    }
    _emitStatus();
  }

  Set<String> get missingRoles {
    final f = _facts;
    if (f == null) return const {};
    return {..._store.accessoryMap.roles}.difference(f.roles);
  }

  void _setLink(String link) {
    if (link != _link) {
      _link = link;
      _linkSince = _now();
    }
    _writer.put(Keys.relayLink, link,
        quality: _quality, source: _source, at: _now());
    _emitStatus();
  }

  void _emitStatus() {
    if (!_status.isClosed) _status.add(status);
  }

  // ---- RelayBoxGate ------------------------------------------------------

  @override
  MeshNodeSession? get session => _session;

  @override
  bool get canCommand =>
      (_link == 'ready' || _link == 'misconfigured') &&
      (_session?.ready ?? false) &&
      !(_session?.yielded ?? true);

  @override
  String? get offlineReason => switch (_link) {
        'ready' || 'misconfigured' => canCommand ? null : 'Relay box offline',
        'off' => 'No relay box (Settings › Data sources)',
        'yielded' => 'Another device has the relay box',
        'unbound' => 'Relay box not bound (Settings › Devices)',
        'wrong_box' => "Not this cart's relay box",
        _ => 'Relay box offline',
      };

  @override
  Set<String> get boxRoles => _facts?.roles ?? const {};

  // ---- the headlight fallback --------------------------------------------

  /// `body.lights` from the low-beam relay's readback, for when the head
  /// unit's ILL input is not live (spec §8, "Theme and caption").
  LightsInput get headlightsInput => _RelayHeadlights(_bus, _quality);

  // ---- BoxAdminPort ------------------------------------------------------

  @override
  RelayStatus get status {
    final s = _session, f = _facts;
    return RelayStatus(
      mode: mode.name,
      link: _link,
      transport: transport,
      binding: binding,
      boxNodeId: f?.nodeId,
      boxFingerprint:
          f?.publicKey == null ? null : BoxBinding.fingerprintOf(f!.publicKey!),
      ble: f?.ble,
      detail: _link == 'offline' ? s?.lastOpenError : null,
      missingRoles: missingRoles,
      controllers: _controllers,
      detaches: s?.detaches ?? 0,
      timeouts: s?.timeouts ?? 0,
      reboots: s?.reboots ?? 0,
      since: _linkSince,
    );
  }

  @override
  Stream<RelayStatus> get statusChanges => _status.stream;

  @override
  AccessoryMap get accessoryMap => _store.accessoryMap;

  @override
  Future<void> setAccessoryMap(AccessoryMap map) async {
    _store.setAccessoryMap(map);
    if (_session?.ready ?? false) await _evaluate(fresh: false);
    _emitStatus();
  }

  /// How long bind, forget and disable must be held.
  static const Duration adminHold = Duration(milliseconds: 1500);

  AccessoryHold _begin(String what) => _AdminHold(what, _now(), this);

  void _release(AccessoryHold hold, String what) {
    if (hold is! _AdminHold ||
        !identical(hold.owner, this) ||
        hold.released ||
        hold.id != what) {
      throw const ConsoleRefused('hold was not started here');
    }
    hold.released = true;
    if (_now().difference(hold.startedAt) < adminHold) {
      throw const ConsoleRefused('hold to confirm');
    }
  }

  @override
  AccessoryHold beginBind() => _begin('bind');

  @override
  Future<BoxBinding> bind(AccessoryHold hold) async {
    _release(hold, 'bind');
    final f = _facts;
    final pk = f?.publicKey;
    if (f == null || pk == null || !(_session?.ready ?? false)) {
      throw const ConsoleRefused('no relay box attached');
    }
    final b = BoxBinding(nodeId: f.nodeId, publicKey: pk);
    _setBinding(b);
    await _evaluate(fresh: true);
    return b;
  }

  @override
  AccessoryHold beginForget() => _begin('forget');

  @override
  Future<void> forget(AccessoryHold hold) async {
    _release(hold, 'forget');
    _setBinding(null);
    accessories.onLost();
    mesh.onLost(off: false);
    if (_session?.ready ?? false) {
      _setLink('unbound');
    } else {
      _emitStatus();
    }
  }

  @override
  String? get clickTestBlocked {
    if (!canCommand) return offlineReason;
    if (motion.moving) return 'Only when parked';
    return null;
  }

  @override
  Future<String> clickTest(String role) async {
    final blocked = clickTestBlocked;
    if (blocked != null) throw ConsoleRefused(blocked);
    final r = await _session!.run(guard.clickTest(role));
    return r.lines.join('\n');
  }

  @override
  AccessoryHold beginDisable(String controllerId) =>
      _begin('disable:$controllerId');

  @override
  Future<void> disableController(AccessoryHold hold) async {
    final id = hold.id.startsWith('disable:') ? hold.id.substring(8) : '';
    _release(hold, 'disable:$id');
    if (!canCommand) throw ConsoleRefused(offlineReason ?? 'offline');
    await _session!.run(guard.authSet(id, enabled: false));
    await _audit();
  }

  @override
  List<ConsoleLogLine> get consoleLog => _session?.log ?? const [];

  @override
  Future<void> reprovision() async => _session?.reprovision();
}

/// Mirrors `accessory.light.low_beam` onto [LightsInput].
class _RelayHeadlights implements LightsInput {
  _RelayHeadlights(this._bus, this.quality);

  final VehicleBus _bus;
  static final _key = Keys.accessory('light.low_beam');

  @override
  final SignalQuality quality;

  @override
  String get source => 'relay';

  @override
  bool? get current => _bus.latest(_key)?.asBool;

  @override
  Stream<bool> get changes {
    BusSubscription? sub;
    StreamSubscription<SignalBatch>? listen;
    late final StreamController<bool> c;
    c = StreamController<bool>(onListen: () {
      final s = sub = _bus.subscribe([_key], replayLatest: false);
      listen = s.batches.listen((b) {
        final v = b[_key]?.asBool;
        if (v != null) c.add(v);
      });
    }, onCancel: () async {
      await listen?.cancel();
      await sub?.cancel();
      await c.close();
    });
    return c.stream;
  }
}
