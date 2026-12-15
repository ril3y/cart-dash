import 'dart:async';

import 'package:cart_core/cart_core.dart' show ChargerConnector;
import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:lester_ble/lester_ble.dart';
import 'package:lester_protocol/lester_protocol.dart';

/// The Bluetooth adapter as the Charging screen explains it.
enum BleAdapter {
  /// Not reported yet (on macOS: usually the permission prompt is open).
  unknown,
  ready,
  off,

  /// The OS refused Bluetooth to this app (System Settings › Privacy).
  unauthorized,
  unsupported,

  /// Android: scanning needs location services on.
  locationOff;

  static BleAdapter of(BleStatus s) => switch (s) {
        BleStatus.ready => ready,
        BleStatus.poweredOff => off,
        BleStatus.unauthorized => unauthorized,
        BleStatus.unsupported => unsupported,
        BleStatus.locationServicesDisabled => locationOff,
        BleStatus.unknown => unknown,
      };
}

/// A device seen by [ChargerBle.scan].
@immutable
class NearbyDevice {
  const NearbyDevice({
    required this.id,
    required this.name,
    required this.rssi,
    required this.isCharger,
  });

  /// Platform id (a per-Mac UUID on macOS, the MAC address on Android).
  final String id;

  /// Advertised name, '' when it has none.
  final String name;
  final int rssi;

  /// Advertises the Lester charger service.
  final bool isCharger;

  String get label => name.isNotEmpty ? name : (isCharger ? 'Charger' : id);
}

/// Picks and finds the cart's charger over BLE. Cart Dash supplies its saved
/// target at startup and calls [activateCommittedTarget] after an edit.
/// With no target, a connection attempt lists nearby chargers and waits
/// for the owner to choose one in Connection.
///
/// Read-only by construction: the transport only carries what cart_core's
/// charger session sends (status polls; commands only through its
/// confirmed-intent gate), and lester_protocol's packet allowlist is checked
/// before every write.
class ChargerBle extends ChangeNotifier {
  ChargerBle({
    String? chosenId,
    String? chosenName,
    this.onChosen,
    FlutterReactiveBle? ble,
    this.autoScanTimeout = const Duration(seconds: 12),
  })  : _scanner = ReactiveBleScanner(ble),
        _chosenId = (chosenId == null || chosenId.isEmpty) ? null : chosenId,
        _chosenName = (chosenName == null || cleanBleName(chosenName).isEmpty)
            ? null
            : cleanBleName(chosenName);

  final ReactiveBleScanner _scanner;
  final Duration autoScanTimeout;

  /// Called with (id, name) when the chosen charger changes; (null, null)
  /// after [forget].
  final void Function(String? id, String? name)? onChosen;

  String? _chosenId;
  String? _chosenName;
  BleAdapter _adapter = BleAdapter.unknown;
  StreamSubscription<BleStatus>? _statusSub;
  StreamSubscription<List<BleAdvert>>? _scanSub;
  bool _scanning = false;
  List<NearbyDevice> _nearby = const [];
  List<BleAdvert> _lastAll = const [];
  String? _note;
  _DashTransport? _transport;
  bool _disposed = false;

  BleAdapter get adapter => _adapter;
  String? get chosenId => _chosenId;
  String? get chosenName => _chosenName;
  bool get scanning => _scanning;

  /// Everything seen by the last [scan], strongest first.
  List<NearbyDevice> get nearby => _nearby;

  /// The last thing worth telling the owner ("No charger found …").
  String? get note => _note;

  /// Starts following the adapter state (idempotent).
  void watchAdapter() {
    _statusSub ??= _scanner.status.listen((s) {
      _adapter = BleAdapter.of(s);
      _changed();
    }, onError: (Object e) => _setNote('Bluetooth: $e'));
  }

  /// For cart_core (charger `live`). One transport per [ChargerBle].
  /// The running [scan]'s wait; null when none is running.
  Completer<void>? _scanDone;

  ChargerConnector get connector =>
      ChargerConnector(() => _transport ??= _DashTransport(this));

  /// Scans for [timeout]; [nearby] fills in as devices are seen.
  Future<void> scan({Duration timeout = const Duration(seconds: 10)}) async {
    watchAdapter();
    await stopScan();
    _scanning = true;
    _nearby = const [];
    _setNote(null);
    final done = _scanDone = Completer<void>();
    _scanSub = _scanner.scanAll(timeout: timeout).listen(
          (all) {
            _lastAll = all;
            _nearby = _nearbyFrom(all);
            _changed();
          },
          onError: (Object e) => _setNote(_describe(e)),
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
        );
    await done.future;
    // Stopped (stopScan, dispose, or a newer scan): that path already
    // cleaned up, and the newer scan owns the state now.
    if (!identical(_scanDone, done)) return;
    _scanDone = null;
    _scanSub = null;
    _scanning = false;
    // Every advertiser to the log, so a charger that advertises
    // differently can be spotted (owner, 2026-10-18).
    for (final a in _lastAll) {
      debugPrint('ble scan: ${a.name.isEmpty ? '(no name)' : a.name} '
          '${a.deviceId} ${a.rssi} dBm services=${a.serviceUuids} '
          'mfr=${a.manufacturerData.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}'
          '${a.isCharger ? ' CHARGER' : ''}');
    }
    if (!_nearby.any((d) => d.isCharger) && _note == null) {
      _note = _noChargerNote(_nearby.length, timeout);
    }
    _changed();
  }

  Future<void> stopScan() async {
    await _scanSub?.cancel();
    _scanSub = null;
    _endScanWait();
    if (_scanning) {
      _scanning = false;
      _changed();
    }
  }

  /// Adopt an already committed selection. A different target is installed
  /// only after the caller stops the previous charger session and this
  /// transport releases its old device. A label edit leaves the link alone.
  Future<void> activateCommittedTarget(String? id, String? name) async {
    final label = name == null ? null : cleanBleName(name);
    if (_chosenId == id && _chosenName == label) return;
    if (_chosenId != id) await _transport?.retarget();
    _chosenId = id;
    _chosenName = label;
    _note = null;
    _changed();
  }

  /// Use [d] as the cart's charger from now on, and connect to it.
  void choose(NearbyDevice d) {
    _chosenId = d.id;
    _chosenName = d.label;
    _note = null;
    onChosen?.call(_chosenId, _chosenName);
    _changed();
    unawaited(_transport?.retarget());
  }

  /// Forget the chosen charger; the next connect scans again.
  void forget() {
    _chosenId = null;
    _chosenName = null;
    onChosen?.call(null, null);
    _changed();
    unawaited(_transport?.retarget());
  }

  /// Called by the transport's scan when no charger is chosen: shows what it
  /// heard (Charging › Connection lists them) and asks the owner to choose.
  void _offer(List<BleAdvert> all) {
    _lastAll = all;
    _nearby = _nearbyFrom(all);
    final n = _nearby.where((d) => d.isCharger).length;
    _setNote('Choose your charger in Connection '
        '($n charger${n == 1 ? '' : 's'} nearby)');
  }

  /// A cancelled subscription never calls onDone: release whoever awaits
  /// [scan] so its future does not hang.
  void _endScanWait() {
    final d = _scanDone;
    _scanDone = null;
    if (d != null && !d.isCompleted) d.complete();
  }

  /// What Connection lists from a scan's adverts (OTA bootloaders left out).
  static List<NearbyDevice> _nearbyFrom(List<BleAdvert> all) => [
        for (final a in all)
          if (!a.isOta)
            NearbyDevice(
                id: a.deviceId,
                name: cleanBleName(a.name),
                rssi: a.rssi,
                isCharger: a.isCharger),
      ];

  void _setNote(String? n) {
    _note = n;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  static String _describe(Object e) {
    final s = '$e';
    if (s.contains('unauthorized')) {
      return 'Bluetooth permission is off for Cart Dash '
          '(System Settings › Privacy & Security › Bluetooth).';
    }
    if (s.contains('poweredOff')) return 'Bluetooth is off.';
    if (s.contains('(unknown)')) {
      return 'Bluetooth did not start. If macOS is asking for permission, '
          'allow it.';
    }
    return s.replaceFirst('Bad state: ', '');
  }

  static String _noChargerNote(int seen, Duration t) =>
      'No charger found in ${t.inSeconds} s ($seen other Bluetooth '
      'device${seen == 1 ? '' : 's'} nearby). Is the charger plugged in, '
      'and is the phone app disconnected from it?';

  @override
  void dispose() {
    _disposed = true;
    unawaited(_statusSub?.cancel());
    unawaited(_scanSub?.cancel());
    _endScanWait();
    super.dispose();
  }
}

/// The transport cart_core's charger session drives. Follows the owner's
/// chosen device; with none chosen, scans and asks the owner to choose.
class _DashTransport implements ChargerTransport {
  _DashTransport(this._owner);

  final ChargerBle _owner;
  ChargerTransport? _inner;
  String? _innerId;
  final _subs = <StreamSubscription<Object?>>[];

  final _states = StreamController<LinkState>.broadcast();
  // The transport lives as long as its ChargerBle; listeners are never
  // told the streams are done (matches _states, which is not closed either).
  // ignore: close_sinks
  final _responses = StreamController<Uint8List>.broadcast();
  // ignore: close_sinks
  final _heartbeats = StreamController<Uint8List>.broadcast();

  @override
  String get deviceId => _innerId ?? _owner.chosenId ?? '';
  @override
  LinkState get linkState => _inner?.linkState ?? LinkState.disconnected;
  @override
  Stream<LinkState> get linkStates => _states.stream;
  @override
  Stream<Uint8List> get responses => _responses.stream;
  @override
  Stream<Uint8List> get heartbeats => _heartbeats.stream;

  @override
  Future<void> connect({Duration? timeout}) async {
    _owner.watchAdapter();
    final id = _owner.chosenId ?? await _autoFind();
    if (_innerId != id) await _drop();
    final inner = _inner ??= _attach(_owner._scanner.transportFor(id), id);
    try {
      await inner.connect(timeout: timeout);
      _owner._setNote(null);
    } on Object catch (e) {
      _owner._setNote('Could not connect to ${_owner.chosenName ?? id}: '
          '${ChargerBle._describe(e)}');
      rethrow;
    }
  }

  Future<String> _autoFind() async {
    // One scan at a time on the shared scanner: a manual scan from the
    // Charging screen wins, and the session retries after it.
    if (_owner.scanning) {
      throw StateError('waiting for the scan on the Charging screen');
    }
    _states.add(LinkState.connecting);
    final t = _owner.autoScanTimeout;
    var all = const <BleAdvert>[];
    try {
      await for (final seen in _owner._scanner.scanAll(timeout: t)) {
        all = seen;
        if (seen.any((a) => a.isCharger && !a.isOta)) break;
      }
    } on Object catch (e) {
      _owner._setNote(ChargerBle._describe(e));
      _states.add(LinkState.disconnected);
      rethrow;
    } finally {
      await _owner._scanner.stopScan();
    }
    final chargers = [
      for (final a in all)
        if (a.isCharger && !a.isOta) a
    ];
    if (chargers.isEmpty) {
      _owner._setNote(ChargerBle._noChargerNote(all.length, t));
      _states.add(LinkState.disconnected);
      throw StateError('no Lester charger advertising nearby');
    }
    // Never pick one by itself: a neighbour's charger may be the strongest.
    // List what was heard and wait for the owner to choose; the choice is
    // kept until Forget.
    _owner._offer(all);
    _states.add(LinkState.disconnected);
    throw StateError('no charger chosen yet');
  }

  ChargerTransport _attach(ChargerTransport t, String id) {
    _innerId = id;
    _subs
      ..add(t.linkStates.listen(_states.add))
      ..add(t.responses.listen(_responses.add))
      ..add(t.heartbeats.listen(_heartbeats.add));
    return t;
  }

  Future<void> _drop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final old = _inner;
    _inner = null;
    _innerId = null;
    await old?.disconnect();
  }

  /// The chosen device changed: drop the link; the session reconnects to
  /// the new one.
  Future<void> retarget() async {
    final wasUp = _inner != null;
    await _drop();
    if (wasUp) _states.add(LinkState.disconnected);
  }

  @override
  Future<void> disconnect() async => _inner?.disconnect();

  @override
  Future<void> write(Uint8List packet) {
    checkPacketAllowed(packet);
    final inner = _inner;
    if (inner == null) throw StateError('charger not connected');
    return inner.write(packet);
  }
}

/// An advertised BLE name without NUL padding or other control characters
/// (the Lester module pads its name), trimmed. Empty means "no name".
String cleanBleName(String name) =>
    name.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
