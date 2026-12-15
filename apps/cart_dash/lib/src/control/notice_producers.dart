import 'dart:async';

import 'package:cart_core/cart_core.dart' show Keys, RelayStatus;
import 'package:cart_log/cart_log.dart';
import 'package:flutter/foundation.dart';
import 'package:media_source/media_source.dart';

import '../bus_model.dart';
import '../faults/expected_alarms.dart';
import '../faults/fault_log.dart';
import '../format.dart';
import '../log/session_log.dart';
import '../time/wall_clock.dart';
import '../weather/weather_alerts.dart';
import '../weather/weather_service.dart';
import '../wifi/wifi_source.dart';
import 'notice_center.dart';
import 'notice_route.dart';

const _selectionKey = 'setup.cableSelection';

/// A USB inventory match can explain why the link is disconnected.
void reportControllerCableSelection(NoticeCenter center, String? reason) {
  if (reason == null) {
    if (center.byKey(_selectionKey) != null) center.removeKey(_selectionKey);
    return;
  }
  if (center.byKey('setup.controllerLink') != null) {
    center.removeKey('setup.controllerLink');
  }
  center.post(
      kind: 'setup',
      severity: NoticeSeverity.attention,
      title: 'Controller not connected',
      body: reason,
      dedupeKey: _selectionKey,
      sticky: true,
      route: NoticeRoute.app('builtin.controller'));
}

/// Posts the dash's own events to the [NoticeCenter]
/// (docs/specs/2026-10-26-control-center.md, "Producers"):
///
/// - **Weather:** each watch, warning or advisory in force (safety, sticky
///   while active; an update of an alert keeps its row), and "Updated
///   alerts unavailable" while alert checks keep failing.
/// - **Faults:** a controller fault or alarm set (sticky while active) and
///   cleared. Expected alarms (expected_alarms.dart) stay quiet.
/// - **Charging:** started, complete (Ah in, time), link lost, ended by
///   unplugging; the charger released to the phone app.
/// - **Trips:** a trip saved (distance, Wh/mi).
/// - **Phone:** connected / disconnected (the media source's link).
/// - **Wi-Fi:** joined, switched to another network, dropped.
/// - **Relay box:** offline (sticky while it lasts) and back, another
///   device holding it, a box that is not this cart's, BLE open without a
///   PIN and an unknown remote controller on its allowlist (both sticky).
///
/// Everything posts on a change, never on the first value seen (an app
/// start is not news), except faults and weather alerts in force at start,
/// which post once (deduplicated against the saved ring).
class NoticeProducers {
  NoticeProducers(this.center);

  final NoticeCenter center;

  BusModel? _bus;
  bool _liveControllerCable = false;
  bool _hasChargerLink = true;
  WeatherService? _weather;
  FaultLog? _faultLog;
  SessionLog? _sessionLog;
  MediaSource? _media;
  WifiSource? _wifi;
  StreamSubscription<RecorderChange>? _rec;
  bool _disposed = false;

  /// Follows these sources; call again after a source switch (only the
  /// ones that changed are re-bound).
  void attach({
    required BusModel bus,
    bool liveControllerCable = false,
    bool hasChargerLink = true,
    required WeatherService weather,
    required FaultLog faultLog,
    required SessionLog sessionLog,
    required MediaSource media,
    WifiSource? wifi,
  }) {
    if (_disposed) return;
    _liveControllerCable = liveControllerCable;
    _hasChargerLink = hasChargerLink;
    if (!hasChargerLink) _link = null;
    if (!liveControllerCable) reportControllerCableSelection(center, null);
    if (!identical(bus, _bus)) {
      _bus?.removeListener(_onBus);
      _bus = bus;
      _faults = null;
      _alarms = null;
      _alarmCodes = null;
      _link = null;
      _cableUnavailable = null;
      _relay = null;
      bus.addListener(_onBus);
      _onBus();
    }
    if (!identical(faultLog, _faultLog)) {
      _faultLog?.removeListener(_onBus);
      _faultLog = faultLog;
      // The fault table (alarm names, expected alarms) loads after start.
      faultLog.addListener(_onBus);
    }
    if (!identical(weather, _weather)) {
      _weather?.removeListener(_onWeather);
      _weather = weather;
      weather.addListener(_onWeather);
      _onWeather();
    }
    if (!identical(sessionLog, _sessionLog)) {
      unawaited(_rec?.cancel());
      _sessionLog = sessionLog;
      _rec = sessionLog.recorder.changes.listen(handleRecorder);
    }
    if (!identical(media, _media)) {
      _media?.state.removeListener(_onMedia);
      _media = media;
      _phone = media.state.value.source;
      media.state.addListener(_onMedia);
    }
    if (!identical(wifi, _wifi)) {
      _wifi?.state.removeListener(_onWifi);
      _wifi = wifi;
      _ssid = wifi?.state.value.ssid;
      _wifiSeen = wifi != null;
      wifi?.state.addListener(_onWifi);
    }
  }

  // --- Faults and the charger link (bus) ---------------------------------

  Set<int>? _faults;
  Set<int>? _alarms;
  Set<int>? _alarmCodes;
  String? _link;
  bool? _cableUnavailable;
  String? _relay;

  void _onBus() {
    final bus = _bus;
    if (bus == null || _disposed) return;
    final catalog = _faultLog?.catalog;
    String name(int c) {
      final n = catalog?[c]?.name;
      return n == null ? 'code $c' : faultDisplayName(n);
    }

    if (bus[Keys.faultCodes] != null && !bus.stale(Keys.faultCodes)) {
      final now = {for (final c in bus.list(Keys.faultCodes)) c as int};
      final was = _faults;
      _faults = now;
      if (was == null) _settleSticky('fault.f', now);
      for (final c in now.difference(was ?? const {})) {
        center.post(
            kind: 'fault',
            severity: NoticeSeverity.attention,
            title: 'Controller fault: ${name(c)}',
            body: catalog?[c]?.effect == null
                ? 'Active now. Settings › Faults has what to check.'
                : 'Active now: ${catalog![c]!.effect}',
            route: NoticeRoute.settings('faults'),
            sticky: true,
            dedupeKey: 'fault.f$c');
      }
      for (final c in (was ?? const <int>{}).difference(now)) {
        center.unstick('fault.f$c');
        center.post(
            kind: 'fault',
            title: 'Fault cleared: ${name(c)}',
            route: NoticeRoute.settings('faults'),
            dedupeKey: 'fault.f$c.cleared');
      }
    }
    if (bus[Keys.alarmCodes] != null && !bus.stale(Keys.alarmCodes)) {
      final codes = {for (final c in bus.list(Keys.alarmCodes)) c as int};
      final now = unexpectedAlarms(bus, catalog).toSet();
      final was = _alarms;
      final wasCodes = _alarmCodes;
      _alarms = now;
      _alarmCodes = codes;
      if (was == null) _settleSticky('fault.a', now);
      for (final c in now.difference(was ?? const {})) {
        center.post(
            kind: 'fault',
            severity: NoticeSeverity.attention,
            title: 'Controller alarm: ${name(c)}',
            body: 'Active now. Settings › Faults has what to check.',
            route: NoticeRoute.settings('faults'),
            sticky: true,
            dedupeKey: 'fault.a$c');
      }
      for (final c in (was ?? const <int>{}).difference(now)) {
        center.unstick('fault.a$c');
        // Gone, not just expected now (charging): say it cleared.
        if (!codes.contains(c)) {
          center.post(
              kind: 'fault',
              title: 'Alarm cleared: ${name(c)}',
              route: NoticeRoute.settings('faults'),
              dedupeKey: 'fault.a$c.cleared');
        }
      }
      // An expected alarm that went away cleared quietly too.
      for (final c in (wasCodes ?? const <int>{}).difference(codes)) {
        center.unstick('fault.a$c');
      }
    }

    final ctrlLink = bus.text(Keys.ctrlLink);
    final unavailable =
        _liveControllerCable && (ctrlLink == 'none' || ctrlLink == 'lost');
    if (unavailable != _cableUnavailable) {
      _cableUnavailable = unavailable;
      const key = 'setup.controllerLink';
      if (unavailable && center.byKey(_selectionKey) == null) {
        center.post(
            kind: 'setup',
            severity: NoticeSeverity.attention,
            title: 'Controller not connected',
            body: 'Check the controller cable and its USB connection.',
            route: NoticeRoute.app('builtin.controller'),
            dedupeKey: key,
            sticky: true);
      } else if (center.byKey(key) != null) {
        center.removeKey(key);
      }
    }

    // The charger handed to the phone app (Charging › Release).
    final link = bus.text(Keys.chargerLink);
    if (_hasChargerLink && link != null && !bus.stale(Keys.chargerLink)) {
      final was = _link;
      _link = link;
      if (was != null && was != link && link == 'released') {
        center.post(
            kind: 'charge',
            title: 'Charger released',
            body: 'The phone app can connect to the charger now.',
            route: NoticeRoute.app('builtin.charging'),
            dedupeKey: 'charge.released');
      }
    }
    _onRelayLink(bus);
  }

  // --- The relay box (bus: relay.link; status: BLE and allowlist) -------

  static const _relayRoute = 'settings:relaybox';

  void _onRelayLink(BusModel bus) {
    final link = bus.text(Keys.relayLink);
    if (link == null) return;
    final was = _relay;
    _relay = link;
    if (was == link) return;
    final up = link == 'ready' || link == 'misconfigured';
    if (up) {
      center.unstick('relay.offline');
      center.removeKey('relay.offline');
      if (was == 'offline' || was == 'yielded') {
        center.post(
            kind: 'relay',
            title: 'Relay box back',
            route: NoticeRoute.app('builtin.lighting'),
            dedupeKey: 'relay.back');
      }
    }
    // An app start (or a box not yet seen) is not news.
    if (was == null || was == 'off') return;
    switch (link) {
      case 'offline' when was == 'ready' || was == 'misconfigured':
        center.post(
            kind: 'relay',
            severity: NoticeSeverity.attention,
            title: 'Relay box offline',
            body: 'Accessories are paused. The dash switch still works for '
                'headlights.',
            route: _relayRoute,
            sticky: true,
            dedupeKey: 'relay.offline');
      case 'yielded':
        center.post(
            kind: 'relay',
            title: 'Another device has the relay box',
            body: 'Lighting resumes when it disconnects.',
            route: NoticeRoute.app('builtin.lighting'),
            dedupeKey: 'relay.yielded');
      case 'wrong_box':
        center.post(
            kind: 'relay',
            severity: NoticeSeverity.attention,
            title: 'Different relay box',
            body: 'Use this box in Settings › Relay box.',
            route: _relayRoute,
            dedupeKey: 'relay.wrongbox');
    }
  }

  bool _bleOpen = false;
  Set<String> _unknownControllers = const {};

  /// The relay box's status changed (DashController follows the backend).
  void onRelayStatus(RelayStatus s) {
    if (_disposed) return;
    // USB is the only link, shared with the EXCAR cable through the hub: a
    // port flipped to device mode takes the box (and the cable) down.
    final noHost = s.detail?.startsWith('No USB host') ?? false;
    if (noHost) {
      center.post(
          kind: 'relay',
          severity: NoticeSeverity.attention,
          title: 'No USB host',
          body: "The head unit's USB port lists no devices, so the relay box "
              'and the controller cable are both unreachable. Check the USB '
              'debug setting (persist.sys.qf.usb.debug) and the hub.',
          route: _relayRoute,
          sticky: true,
          dedupeKey: 'relay.nousbhost');
    } else {
      center.unstick('relay.nousbhost');
    }
    // The box is attached but nothing comes back, even after USB resets:
    // the head unit's USB host (UsbNodeTransport says why).
    if (s.link == 'offline' && s.usbHostStuck) {
      center.post(
          kind: 'relay',
          severity: NoticeSeverity.attention,
          title: RelayStatus.headUnitUsbStuck,
          body: 'The relay box is connected but nothing comes back through '
              "the head unit's USB. Restart the head unit; the lights stay "
              'as they are meanwhile. If that does not help, turn the cart '
              'off and on.',
          route: _relayRoute,
          sticky: true,
          dedupeKey: 'relay.usbhoststuck');
    } else {
      center.unstick('relay.usbhoststuck');
    }
    if (s.bleOpen != _bleOpen) {
      _bleOpen = s.bleOpen;
      if (s.bleOpen) {
        center.post(
            kind: 'relay',
            severity: NoticeSeverity.safety,
            title: 'Relay box BLE is open',
            body: 'Anyone nearby can reach its console. Turn its BLE console '
                'off over USB on the bench (the box is USB-only).',
            route: _relayRoute,
            sticky: true,
            dedupeKey: 'relay.bleopen');
      } else {
        center.unstick('relay.bleopen');
      }
    }
    final unknown = {for (final c in s.unknownControllers) c.id};
    if (unknown.length != _unknownControllers.length ||
        !unknown.containsAll(_unknownControllers)) {
      _unknownControllers = unknown;
      if (unknown.isEmpty) {
        center.unstick('relay.controller');
      } else {
        center.post(
            kind: 'relay',
            severity: NoticeSeverity.safety,
            title: 'Unknown remote controller on the relay box',
            body: 'It can switch the relays over the mesh. Settings › Relay '
                'box to disable it.',
            route: _relayRoute,
            sticky: true,
            dedupeKey: 'relay.controller');
      }
    }
  }

  /// At the first reading: a saved sticky notice whose fault is no longer
  /// active (it cleared while the dash was off) can be dismissed again.
  void _settleSticky(String prefix, Set<int> active) {
    for (final n in center.notices) {
      final k = n.dedupeKey;
      if (!n.sticky || k == null || !k.startsWith(prefix)) continue;
      final code = int.tryParse(k.substring(prefix.length));
      if (code != null && !active.contains(code)) center.unstick(k);
    }
  }

  // --- Weather ------------------------------------------------------------

  /// Alert id -> its row's key (an update keeps the first id's key).
  final Map<String, String> _alertKey = {};

  void _onWeather() {
    final w = _weather;
    if (w == null || _disposed) return;
    final active = w.active;
    final live = <String>{};
    for (final a in active) {
      if (!(a.level >= AlertLevel.advisory)) continue;
      final key = _alertKey[a.id] ??
          a.references.map((r) => _alertKey[r]).nonNulls.firstOrNull ??
          'weather.${a.id}';
      _alertKey[a.id] = key;
      live.add(key);
      final until = a.until;
      center.post(
          kind: 'weather',
          severity: NoticeSeverity.safety,
          title: a.event,
          body: [
            if (until != null) 'Until ${_weekdayTime(until)}',
            if (a.area.isNotEmpty) a.area,
          ].join(' · '),
          route: NoticeRoute.weather(a.id),
          sticky: true,
          dedupeKey: key);
    }
    for (final n in center.notices) {
      final k = n.dedupeKey;
      if (n.kind == 'weather' &&
          n.sticky &&
          k != null &&
          k.startsWith('weather.') &&
          !live.contains(k)) {
        center.unstick(k);
      }
    }
    _alertKey.removeWhere((_, k) => !live.contains(k));
    // Alerts are supported here but checks keep failing.
    const unavailable = 'weather.alerts_unavailable';
    if (w.alertsSupported &&
        w.alertsCheckedAt != null &&
        w.alertsStale &&
        w.alertsTrack.failures > 0) {
      center.post(
          kind: 'weather',
          severity: NoticeSeverity.attention,
          title: 'Updated alerts unavailable',
          body: 'Weather alerts could not be checked lately.',
          route: NoticeRoute.app('builtin.weather'),
          dedupeKey: unavailable);
    } else if (!w.alertsStale) {
      center.removeKey(unavailable);
    }
  }

  // --- Charges and trips (cart_log) ----------------------------------------

  /// A recorder change (public for tests, which feed made-up sessions).
  @visibleForTesting
  void handleRecorder(RecorderChange ch) {
    if (_disposed) return;
    final log = _sessionLog;
    if (log == null) return;
    for (final e in ch.events) {
      final s = e.session;
      if (s.type == SessionTypes.charge) {
        _charge(e, s, log);
      } else if (s.type == SessionTypes.trip && e is SessionClosed) {
        _trip(s, log);
      }
    }
  }

  void _charge(SessionEvent e, SessionRecord s, SessionLog log) {
    final route = NoticeRoute.app('builtin.charging');
    switch (e) {
      case SessionOpened():
        center.post(
            kind: 'charge',
            title: 'Charging started',
            body: s.startSoc == null ? null : 'From ${s.startSoc!.round()}%',
            route: route,
            dedupeKey: 'charge.${s.id}');
      case SessionClosed():
        final m = _metrics(log, s);
        final ah = chargeAhIn(m);
        final mins = s.endedAt?.difference(s.startedAt).inMinutes;
        final facts = [
          if (ah != null) '${ah.toStringAsFixed(1)} Ah in',
          if (durationText(mins) case final d?) d,
        ].join(' · ');
        switch (s.endReason) {
          case EndReasons.complete:
            center.post(
                kind: 'charge',
                title: 'Charge complete',
                body: facts.isEmpty ? null : facts,
                route: route,
                dedupeKey: 'charge.${s.id}');
          case EndReasons.interrupted || EndReasons.fault || EndReasons.stopped:
            center.post(
                kind: 'charge',
                severity: s.endReason == EndReasons.stopped
                    ? NoticeSeverity.info
                    : NoticeSeverity.attention,
                title: switch (s.endReason) {
                  EndReasons.interrupted => 'Charge interrupted',
                  EndReasons.fault => 'Charger fault',
                  _ => 'Charging stopped',
                },
                body: facts.isEmpty ? null : facts,
                route: route,
                dedupeKey: 'charge.${s.id}');
          case EndReasons.unplugged:
            center.post(
                kind: 'charge',
                severity: NoticeSeverity.attention,
                title: 'Charge interrupted: unplugged',
                body: facts.isEmpty ? null : facts,
                route: route,
                dedupeKey: 'charge.${s.id}');
          case EndReasons.lost:
            center.post(
                kind: 'charge',
                severity: NoticeSeverity.attention,
                title: 'Charger link lost',
                body: 'The charge may still be running. '
                        '${facts.isEmpty ? '' : 'So far: $facts'}'
                    .trim(),
                route: route,
                dedupeKey: 'charge.${s.id}');
          default:
        }
      default:
    }
  }

  void _trip(SessionRecord s, SessionLog log) {
    final m = _metrics(log, s);
    final meters = m[TripMetrics.distanceM];
    final whMi = m[TripMetrics.whPerMi];
    center.post(
        kind: 'trip',
        title: 'Trip saved',
        body: [
          if (meters != null) '${(meters / 1609.344).toStringAsFixed(1)} mi',
          if (whMi != null) '${whMi.round()} Wh/mi',
        ].join(' · '),
        route: NoticeRoute.app('builtin.trip'),
        dedupeKey: 'trip.${s.id}');
  }

  static Map<String, double> _metrics(SessionLog log, SessionRecord s) {
    final id = s.id;
    if (id == null) return const {};
    try {
      return log.store.metrics(id);
    } on Object catch (e) {
      debugPrint('notices: metrics of $s failed: $e');
      return const {};
    }
  }

  // --- Phone ---------------------------------------------------------------

  MediaPhone? _phone;

  void _onMedia() {
    final now = _media?.state.value.source;
    final was = _phone;
    _phone = now;
    if (_disposed || now?.id == was?.id) return;
    if (now != null) {
      center.post(
          kind: 'phone',
          title: '${now.name} connected',
          route: NoticeRoute.app('builtin.media'),
          dedupeKey: 'phone');
    } else if (was != null) {
      center.post(
          kind: 'phone', title: '${was.name} disconnected', dedupeKey: 'phone');
    }
  }

  // --- Wi-Fi ---------------------------------------------------------------

  String? _ssid;
  bool _wifiSeen = false;

  void _onWifi() {
    final s = _wifi?.state.value;
    if (s == null || _disposed) return;
    final was = _ssid;
    final now = s.ssid;
    _ssid = now;
    if (!_wifiSeen || now == was) return;
    if (now != null) {
      center.post(
          kind: 'wifi',
          title: was == null ? 'Wi-Fi: joined $now' : 'Wi-Fi: switched to $now',
          route: NoticeRoute.settings('wifi'),
          dedupeKey: 'wifi');
    } else {
      center.post(
          kind: 'wifi',
          title: 'Wi-Fi: left $was',
          body: s.enabled ? 'Not connected' : 'Wi-Fi is off',
          route: NoticeRoute.settings('wifi'),
          dedupeKey: 'wifi');
    }
  }

  void dispose() {
    _disposed = true;
    _bus?.removeListener(_onBus);
    _faultLog?.removeListener(_onBus);
    _weather?.removeListener(_onWeather);
    unawaited(_rec?.cancel());
    _media?.state.removeListener(_onMedia);
    _wifi?.state.removeListener(_onWifi);
  }
}

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Wed 8:00 PM" (or "Wed 20:00"), in the owner's zone: a time a day
/// ahead needs its AM/PM.
String _weekdayTime(DateTime t) {
  final w = displayClock.wall(t);
  final ampm = displayClock.use24h ? '' : (w.hour < 12 ? ' AM' : ' PM');
  return '${_days[w.weekday - 1]} ${displayClock.time(t)}$ampm';
}
