import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../bluetooth/phone_bluetooth.dart';

/// The PIN the QF Bluetooth app gives the module when none was set
/// (TechBTConfiguration.restartSettingsConfig; `bt_password` in its
/// BTLocalData prefs, 0000 on the K706). Changing it is only possible in
/// that app, and Cart Dash cannot read the app's prefs, so this stands
/// until the module repeats its PIN (`MN…`) while a pairing is followed.
const kQfDefaultPin = '0000';

/// The phone's Bluetooth on a QF unit (docs/head-units/k706.md, "Phone
/// Bluetooth: pairing"): an external module (SuDing RTL8761) run by the
/// `gocsdk_zj` daemon and the system app com.qf.bluetooth, not Android's
/// stack. Read through QfPhoneChannel.kt (`cartdash/qfbt/phone`):
///
/// - each second, the props the vendor app keeps: `sys.qf.bt.is.open`,
///   `sys.qf.bt.is.connect`, `persist.sys.qf.bt.connect.addr`,
///   `persist.sys.qf.bt.local.name`, `persist.sys.qf.bt_auto_connect`,
///   and the connected phone's name from the vendor's `btBinderPool`
///   service (a getter);
/// - while a pairing page is open ([watchPairing]), the module's own
///   replies as the vendor app logs them: `RP<6 digits>` the code of a
///   pairing in progress, `RN<name>` the phone pairing, `MN<pin>` the PIN,
///   `IJ` pairing mode over. The vendor app logs them but drops RP and RN;
///   reading them needs READ_LOGS (`pm grant … android.permission.READ_LOGS`),
///   without which nothing arrives and the pages fall back to the PIN.
///
/// Write actions (rename, PIN, connect, disconnect, forget, on/off) are not
/// here yet. TODO(bt): the only external write path in this firmware is
/// `btBinderPool` → `btSettingBinder` transaction 1024 (setBtEnable); the
/// vendor's CommonBTBinderServer (setExtraBTName, connectExtraBt,
/// disConnectExtraBt, upPairExtraDevice) and SupportAndroidApi broadcasts
/// (com.qf.action.bt.bond / discovery) exist in the APK but are never
/// registered, and writing AT# commands to /dev/goc_serial would race the
/// vendor app. Verify one live before wiring any.
class QfPhoneBluetooth extends PhoneBluetooth {
  QfPhoneBluetooth({
    Stream<Object?>? events,
    Future<void> Function(bool on)? setWatching,
    this.codeTimeout = const Duration(minutes: 2),
  }) : _setWatching = setWatching ?? _invokeWatch {
    _sub = (events ?? _events.receiveBroadcastStream())
        .listen(_onEvent, onError: (Object e) => debugPrint('qfbt phone: $e'));
  }

  static const _methods = MethodChannel('cartdash/qfbt/phone');
  static const _events = EventChannel('cartdash/qfbt/phone/events');

  static Future<void> _invokeWatch(bool on) =>
      _methods.invokeMethod('watchPairing', {'on': on});

  /// A pairing code nobody confirmed is dropped after this long.
  final Duration codeTimeout;

  final Future<void> Function(bool on) _setWatching;
  final _state = ValueNotifier(const PhoneBtState(pin: kQfDefaultPin));
  late final StreamSubscription<Object?> _sub;
  int _watchers = 0;
  Timer? _codeTimer;

  @override
  ValueListenable<PhoneBtState> get state => _state;

  @override
  PhonePairing get pairing => PhonePairing.pin;

  @override
  void watchPairing() {
    if (_watchers++ == 0) _watch(true);
  }

  @override
  void unwatchPairing() {
    if (_watchers == 0) return;
    if (--_watchers == 0) _watch(false);
  }

  void _watch(bool on) => unawaited(
      _setWatching(on).catchError((Object e) => debugPrint('qfbt phone: $e')));

  void _onEvent(Object? e) {
    if (e is! Map) return;
    final m = e.cast<String, Object?>();
    final s = _state.value;
    switch (m['type']) {
      case 'props':
        final connected = m['connected'] as bool? ?? s.connected;
        final address = _text(m['address']);
        _state.value = PhoneBtState(
          enabled: m['open'] as bool? ?? s.enabled,
          unitName: _text(m['unitName']) ?? s.unitName,
          pin: s.pin,
          connected: connected,
          // A name read for an older phone never labels a new one.
          phoneName: connected
              ? _text(m['phoneName']) ??
                  (address == s.phoneAddress ? s.phoneName : null)
              : null,
          phoneAddress: address,
          autoConnect: m['autoConnect'] as bool? ?? s.autoConnect,
          pairingCode: connected ? null : s.pairingCode,
          pairingPhone: s.pairingPhone,
        );
        if (connected) _codeTimer?.cancel();
      case 'module':
        _module(m['cmd'] as String? ?? '');
    }
  }

  /// One reply from the module (as the vendor app logged it).
  void _module(String cmd) {
    final s = _state.value;
    if (RegExp(r'^RP(\d{4,6})$').firstMatch(cmd) case final m?) {
      _state.value = s.copyWith(pairingCode: () => m[1]);
      _codeTimer?.cancel();
      _codeTimer = Timer(codeTimeout,
          () => _state.value = _state.value.copyWith(pairingCode: () => null));
    } else if (cmd.startsWith('RN') && cmd.length > 2) {
      _state.value = s.copyWith(pairingPhone: () => cmd.substring(2).trim());
    } else if (cmd.startsWith('MN') && cmd.length > 2) {
      _state.value = s.copyWith(pin: cmd.substring(2).trim());
    } else if (cmd.startsWith('MM') && cmd.length > 2) {
      _state.value = s.copyWith(unitName: cmd.substring(2).trim());
    } else if (cmd == 'IJ') {
      _codeTimer?.cancel();
      _state.value = s.copyWith(pairingCode: () => null);
    }
  }

  static String? _text(Object? v) {
    final s = (v as String?)?.trim();
    return s == null || s.isEmpty ? null : s;
  }

  @override
  void dispose() {
    _codeTimer?.cancel();
    if (_watchers > 0) _watch(false);
    unawaited(_sub.cancel());
    _state.dispose();
  }
}
