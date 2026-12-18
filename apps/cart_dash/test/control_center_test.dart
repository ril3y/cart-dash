// Control Center (docs/specs/2026-10-26-control-center.md): the notice
// model, its producers, the pull-down gesture, the info-side guard, driving
// mode, the tiles and sliders, the top-bar badge and the shade guard.
import 'package:cart_core/cart_core.dart';
import 'package:cart_dash/src/apps/weather_app.dart';
import 'package:cart_dash/src/bus_model.dart';
import 'package:cart_dash/src/control/control_center.dart';
import 'package:cart_dash/src/control/notice_center.dart';
import 'package:cart_dash/src/control/notice_dot.dart';
import 'package:cart_dash/src/control/notice_producers.dart';
import 'package:cart_dash/src/control/panel_brightness.dart';
import 'package:cart_dash/src/control/shade_guard.dart';
import 'package:cart_dash/src/control/system_bars.dart';
import 'package:cart_dash/src/dash_controller.dart';
import 'package:cart_dash/src/faults/fault_log.dart';
import 'package:cart_dash/src/head_unit/audio/sim_audio.dart';
import 'package:cart_dash/src/head_unit/audio/sound_page.dart' show kSoundAppId;
import 'package:cart_dash/src/head_unit/audio/sound_sync.dart';
import 'package:cart_dash/src/info_side.dart';
import 'package:cart_dash/src/log/session_log.dart';
import 'package:cart_dash/src/settings.dart';
import 'package:cart_dash/src/system/home_key.dart';
import 'package:cart_dash/src/weather/weather_service.dart';
import 'package:cart_dash/src/wifi/wifi_source.dart';
import 'package:cart_log/cart_log.dart';
import 'package:cart_ui/cart_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:location_source/location_source.dart' show simLoop;
import 'package:media_source/media_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';
import 'weather_helpers.dart';

/// Bus batches reach widgets on the next fake-async turn.
Future<void> tick(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A phone link and volume the test drives, recording what the panel asks.
class FakeMedia extends MediaSource {
  FakeMedia({MediaPhone? phone, int volume = 12})
      : _s = ValueNotifier(
            MediaState(phones: [if (phone != null) phone], volume: volume));
  final ValueNotifier<MediaState> _s;
  final volumes = <int>[];
  int mutes = 0;

  @override
  ValueListenable<MediaState> get state => _s;
  @override
  int get maxVolume => 32;
  void link(MediaPhone? p) =>
      _s.value = _s.value.copyWith(phones: [if (p != null) p]);
  @override
  void play() {}
  @override
  void pause() {}
  @override
  void next() {}
  @override
  void previous() {}
  @override
  void setVolume(int volume) {
    volumes.add(volume);
    _s.value = _s.value.copyWith(volume: volume);
  }

  @override
  void toggleMute() {
    mutes++;
    _s.value = _s.value.copyWith(muted: !_s.value.muted);
  }

  @override
  Future<String> addPhone() async => '';
  @override
  void dispose() => _s.dispose();
}

class FakeBars implements SystemBars {
  bool isSupported = true;
  String? refuse;
  final calls = <bool>[];
  @override
  Future<bool> supported() async => isSupported;
  @override
  Future<String?> hideStatusBar(bool hide) async {
    calls.add(hide);
    return refuse;
  }
}

class FakeBrightness implements PanelBrightness {
  final _l = ValueNotifier<double?>(.5);

  /// Every level put on the backlight, saved or not.
  final sets = <double>[];

  /// Only the levels saved as the owner's choice ([set]).
  final saved = <double>[];
  final loads = <bool>[];
  @override
  ValueListenable<double?> get level => _l;
  @override
  Future<void> load({bool restoreSaved = true}) async =>
      loads.add(restoreSaved);
  @override
  void set(double level) {
    saved.add(level);
    apply(level);
  }

  @override
  void apply(double level) {
    sets.add(level);
    _l.value = level;
  }

  @override
  void dispose() {}
}

const kIphone = MediaPhone(id: 'a', name: 'iPhone', connected: true);

Finder byKey(String k) => find.byKey(Key(k));

/// Pulls the Control Center down from the top bar (above the content side).
Future<void> pullOpen(WidgetTester tester) async {
  await tester.timedDragFrom(const Offset(900, 28), const Offset(0, 320),
      const Duration(milliseconds: 300));
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

bool panelOpen(WidgetTester tester) =>
    byKey('control.panel').evaluate().isNotEmpty;

void main() {
  test(
      "a turned-off app's notices are hidden until it is back on, safety "
      'ones too; Settings ones always show; Clear all and seen leave the '
      'hidden ones alone', () {
    final c = controllerFor(FakeBackend(values: parked()));
    final n = c.notices;
    n.post(kind: 'charge', title: 'Charge done', route: 'app:$kChargingAppId');
    n.post(
        kind: 'weather',
        title: 'Tornado warning',
        severity: NoticeSeverity.safety,
        route: 'weather:a1');
    n.post(kind: 'weather', title: 'Rain soon', route: 'weather:a2');
    n.post(kind: 'setup', title: 'Finish setup', route: 'settings:cart');
    expect(n.shown, hasLength(4));
    var told = 0;
    n.addListener(() => told++);
    c.registry.setEnabled(kChargingAppId, false);
    c.registry.setEnabled(kWeatherAppId, false);
    expect(told, greaterThan(0), reason: 'the Control Center redraws');
    expect(n.shown.map((x) => x.title), ['Finish setup']);
    expect(n.notices, hasLength(4), reason: 'kept, only hidden');
    expect(n.unseenCount, 1);
    n.markAllSeen();
    n.clearAll();
    expect(n.shown, isEmpty);
    c.registry.setEnabled(kChargingAppId, true);
    c.registry.setEnabled(kWeatherAppId, true);
    expect(n.shown.map((x) => x.title),
        unorderedEquals(['Charge done', 'Tornado warning', 'Rain soon']));
    expect(n.shown.every((x) => !x.seen), isTrue,
        reason: 'still new when turned back on');
    expect(n.badge, NoticeBadge.safety);
    c.dispose();
  });

  late FakeBrightness brightness;
  setUp(() {
    brightness = FakeBrightness();
    panelBrightnessFactory = () => brightness;
    shadeGuardFactory = () => null;
    systemBarsFactory = () => null;
  });

  group('notice model', () {
    test('posts newest first; a dedupe key replaces its row', () {
      final c = NoticeCenter.memory(clock: () => kNow);
      c.post(kind: 'trip', title: 'Trip saved');
      c.post(kind: 'wifi', title: 'Wi-Fi: joined Garage', dedupeKey: 'wifi');
      expect(c.notices.map((n) => n.title),
          ['Wi-Fi: joined Garage', 'Trip saved']);
      final first = c.byKey('wifi')!;
      c.post(
          kind: 'wifi', title: 'Wi-Fi: switched to Hotspot', dedupeKey: 'wifi');
      expect(c.notices, hasLength(2));
      expect(c.notices.first.title, 'Wi-Fi: switched to Hotspot');
      expect(c.notices.first.id, first.id, reason: 'same row');
    });

    test('an identical re-post changes nothing; seen stays seen', () {
      final c = NoticeCenter.memory(clock: () => kNow);
      var changes = 0;
      c.addListener(() => changes++);
      c.post(kind: 'weather', title: 'Tornado Warning', dedupeKey: 'w');
      c.markAllSeen();
      changes = 0;
      c.post(kind: 'weather', title: 'Tornado Warning', dedupeKey: 'w');
      expect(changes, 0);
      expect(c.badge, NoticeBadge.none);
      // A new body only (the end time moved): still seen.
      c.post(
          kind: 'weather',
          title: 'Tornado Warning',
          body: 'Until 9 PM',
          dedupeKey: 'w');
      expect(c.badge, NoticeBadge.none);
      // Escalated: news again.
      c.post(
          kind: 'weather',
          title: 'Tornado Warning',
          severity: NoticeSeverity.safety,
          dedupeKey: 'w');
      expect(c.badge, NoticeBadge.safety);
    });

    test('sticky: no swipe, Clear all keeps it, unstick frees it', () {
      final c = NoticeCenter.memory(clock: () => kNow);
      final w = c.post(
          kind: 'weather',
          title: 'Small Craft Advisory',
          severity: NoticeSeverity.safety,
          sticky: true,
          dedupeKey: 'weather.a');
      final t = c.post(kind: 'trip', title: 'Trip saved');
      expect(c.dismiss(w.id), isFalse);
      c.clearAll();
      expect(c.notices.map((n) => n.id), [w.id]);
      expect(c.dismiss(t.id), isFalse, reason: 'already cleared');
      c.unstick('weather.a');
      expect(c.dismiss(w.id), isTrue);
      expect(c.notices, isEmpty);
    });

    test('a ring: the oldest non-sticky go first', () {
      final c = NoticeCenter.memory(clock: () => kNow, capacity: 5);
      c.post(kind: 'weather', title: 'Old alert', sticky: true);
      for (var i = 0; i < 10; i++) {
        c.post(kind: 'trip', title: 'Trip $i');
      }
      expect(c.notices, hasLength(5));
      expect(c.notices.map((n) => n.title),
          ['Trip 9', 'Trip 8', 'Trip 7', 'Trip 6', 'Old alert']);
      expect(kNoticeCapacity, 100);
    });

    test('persisted: saved on change, read back with every field', () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final a = await NoticeCenter.load(prefs, clock: () => kNow);
      a.post(
          kind: 'weather',
          title: 'Tornado Warning',
          body: 'Until Mon 8:15',
          severity: NoticeSeverity.safety,
          route: 'weather:t',
          sticky: true,
          dedupeKey: 'weather.t');
      a.post(kind: 'trip', title: 'Trip saved', body: '3.4 mi');
      a.markAllSeen();
      await Future<void>.delayed(Duration.zero);
      final b = await NoticeCenter.load(prefs);
      expect(b.notices, hasLength(2));
      final w = b.notices.last;
      expect((
        w.kind,
        w.title,
        w.body,
        w.severity,
        w.route,
        w.sticky,
        w.dedupeKey,
        w.seen,
        w.at
      ), (
        'weather',
        'Tornado Warning',
        'Until Mon 8:15',
        NoticeSeverity.safety,
        'weather:t',
        true,
        'weather.t',
        true,
        kNow
      ));
      expect(b.notices.first.title, 'Trip saved');
      // Unreadable: starts empty.
      await prefs.setString(NoticeCenter.key, '{oops');
      expect((await NoticeCenter.load(prefs)).notices, isEmpty);
    });

    test('badge: none, unseen, safety; seen once the panel opens', () {
      final c = NoticeCenter.memory(clock: () => kNow);
      expect(c.badge, NoticeBadge.none);
      c.post(kind: 'trip', title: 'Trip saved');
      expect(c.badge, NoticeBadge.unseen);
      c.post(
          kind: 'weather',
          title: 'Tornado Warning',
          severity: NoticeSeverity.safety);
      expect(c.badge, NoticeBadge.safety);
      c.markAllSeen();
      expect(c.badge, NoticeBadge.none);
      expect(c.unseenCount, 0);
    });
  });

  group('producers', () {
    testWidgets(
        'faults and alarms: set (sticky) and cleared; expected '
        'alarms stay quiet', (tester) async {
      final b = FakeBackend(values: parked());
      final c = controllerFor(b);
      await tick(tester);
      await tester.runAsync(() async {}); // the fault table loads
      await tick(tester);
      final n = c.notices;
      expect(n.notices, isEmpty);
      b.put({
        Keys.faultCodes: [17],
        Keys.alarmCodes: [68],
      });
      await tick(tester);
      final f = n.byKey('fault.f17')!;
      expect((
        f.title,
        f.sticky,
        f.severity,
        f.route
      ), (
        'Controller fault: Under voltage',
        true,
        NoticeSeverity.attention,
        'settings:faults'
      ));
      expect(n.byKey('fault.a68')!.title, 'Controller alarm: Gear fault');
      b.put({Keys.faultCodes: <int>[], Keys.alarmCodes: <int>[]});
      await tick(tester);
      expect(n.byKey('fault.f17')!.sticky, isFalse);
      expect(
          n.byKey('fault.f17.cleared')!.title, 'Fault cleared: Under voltage');
      expect(n.byKey('fault.a68.cleared')!.title, 'Alarm cleared: Gear fault');
      // Over-voltage cutback while charging is expected: nothing.
      int faults() => n.notices.where((x) => x.kind == 'fault').length;
      final before = faults();
      b.put({
        Keys.chargerCharging: true,
        Keys.chargerAcPresent: true,
        Keys.alarmCodes: [24],
      });
      await tick(tester);
      expect(faults(), before);
      expect(n.byKey('fault.a24'), isNull);
      // Stale (link lost): no "cleared".
      b.put({Keys.faultCodes: <int>[]}, stale: {Keys.faultCodes});
      await tick(tester);
      expect(faults(), before);
      c.dispose();
    });

    testWidgets('a fault saved sticky that cleared while off is freed',
        (tester) async {
      final b = FakeBackend(values: parked());
      final saved = NoticeCenter.memory(clock: () => kNow)
        ..post(
            kind: 'fault',
            title: 'Controller fault: Under voltage',
            sticky: true,
            dedupeKey: 'fault.f17');
      final p = NoticeProducers(saved);
      final c = controllerFor(b);
      p.attach(
          bus: c.bus,
          weather: c.weather,
          faultLog: c.faultLog,
          sessionLog: c.sessionLog,
          media: c.media);
      await tick(tester);
      expect(saved.byKey('fault.f17')!.sticky, isFalse);
      expect(saved.byKey('fault.f17.cleared'), isNull,
          reason: 'not seen clearing');
      p.dispose();
      c.dispose();
    });

    testWidgets(
        'weather alerts: safety, sticky while active, one row per '
        'alert thread', (tester) async {
      final provider = FakeWeatherProvider(alertList: [
        wxAlert('Small Craft Advisory',
            id: 'sca', ends: kWxNow.add(const Duration(hours: 20))),
        wxAlert('Special Weather Statement', id: 'sps'),
      ]);
      // Alerts for where the bus says the cart is (the sim loop).
      final (lat, lon) = simLoop()[4];
      final w = fakeWeather(clock: () => kWxNow, primary: provider)
        ..setFix(lat, lon);
      await w.tick();
      final c = controllerFor(FakeBackend(values: parked()),
          weather: w, clock: () => kWxNow);
      final n = c.notices;
      final sca = n.byKey('weather.sca')!;
      expect((sca.title, sca.severity, sca.sticky, sca.route),
          ('Small Craft Advisory', NoticeSeverity.safety, true, 'weather:sca'));
      expect(n.notices.where((x) => x.kind == 'weather'), hasLength(1),
          reason: 'a statement is not posted');
      // An update replaces the advisory: the same row.
      provider.alertList = [
        wxAlert('Small Craft Advisory',
            id: 'sca2',
            references: ['sca'],
            ends: kWxNow.add(const Duration(hours: 22))),
      ];
      w.alertsTrack.reset();
      await w.tick();
      expect(n.notices.where((x) => x.kind == 'weather'), hasLength(1));
      expect(n.byKey('weather.sca')!.route, 'weather:sca2');
      // Over: dismissable.
      provider.alertList = [];
      w.alertsTrack.reset();
      await w.tick();
      expect(n.byKey('weather.sca')!.sticky, isFalse);
      c.dispose();
    });

    test(
        'charges and trips: started, complete, interrupted, link lost, '
        'trip saved', () {
      final center = NoticeCenter.memory(clock: () => kNow);
      final log = SessionLog.memory(clock: () => kNow);
      final p = NoticeProducers(center);
      final bus = BusModel(VehicleBus());
      p.attach(
          bus: bus,
          weather: WeatherService.none(),
          faultLog: FaultLog.memory(),
          sessionLog: log,
          media: FakeMedia());
      SessionRecord rec(String type, {String? reason, int minutes = 164}) {
        final start = kNow.subtract(Duration(minutes: minutes));
        return log.store.insertSession(SessionRecord(
            type: type,
            sim: false,
            startedAt: start,
            lastSeenAt: kNow,
            endedAt: reason == null ? null : kNow,
            endReason: reason,
            startSoc: 41));
      }

      final open = rec(SessionTypes.charge);
      p.handleRecorder(RecorderChange(events: [SessionOpened(open)]));
      expect(center.notices.first.title, 'Charging started');
      expect(center.notices.first.body, 'From 41%');
      // A BMS with no charger or terminal-outcome channel stops delivering
      // current. Follow the real detector result through the notice producer.
      final detector = ChargeDetector(MemoryLogStore());
      void observe(String state, int seconds) {
        final at = kNow.add(Duration(seconds: seconds));
        final signal = Signal(
            key: Keys.batteryState,
            value: state,
            quality: SignalQuality.live,
            timestamp: at,
            source: 'bms');
        final events =
            detector.update((k) => k == Keys.batteryState ? signal : null, at);
        p.handleRecorder(RecorderChange(events: events));
      }

      observe('charging', 0);
      observe('resting', 30);
      observe('resting', 46);
      expect(center.notices.first.title, 'Charging stopped');
      expect(
          center.notices.where((n) => n.title == 'Charge complete'), isEmpty);
      final done = rec(SessionTypes.charge, reason: EndReasons.complete);
      log.store
          .putMetrics(done.id!, {ChargeMetrics.ahCharger: 26.3}, version: 1);
      p.handleRecorder(RecorderChange(events: [SessionClosed(done)]));
      expect((center.notices.first.title, center.notices.first.body),
          ('Charge complete', '26.3 Ah in · 2 h 44 m'));
      p.handleRecorder(RecorderChange(events: [
        SessionClosed(rec(SessionTypes.charge, reason: EndReasons.unplugged))
      ]));
      expect(center.notices.first.title, 'Charge interrupted: unplugged');
      p.handleRecorder(RecorderChange(events: [
        SessionClosed(rec(SessionTypes.charge, reason: EndReasons.lost))
      ]));
      expect(center.notices.first.title, 'Charger link lost');
      for (final (reason, title, severity) in [
        (
          EndReasons.interrupted,
          'Charge interrupted',
          NoticeSeverity.attention
        ),
        (EndReasons.fault, 'Charger fault', NoticeSeverity.attention),
        (EndReasons.stopped, 'Charging stopped', NoticeSeverity.info),
      ]) {
        final charge = rec(SessionTypes.charge, reason: reason);
        p.handleRecorder(RecorderChange(events: [SessionClosed(charge)]));
        expect((center.notices.first.title, center.notices.first.severity),
            (title, severity));
      }
      final trip = rec(SessionTypes.trip, reason: EndReasons.keyOff);
      log.store.putMetrics(
          trip.id!, {TripMetrics.distanceM: 5471.8, TripMetrics.whPerMi: 139.2},
          version: 1);
      p.handleRecorder(RecorderChange(events: [SessionClosed(trip)]));
      expect((
        center.notices.first.title,
        center.notices.first.body,
        center.notices.first.route
      ), (
        'Trip saved',
        '3.4 mi · 139 Wh/mi',
        'app:builtin.trip'
      ));
      // A short key-on (discarded) and a resume say nothing.
      final n = center.notices.length;
      p.handleRecorder(RecorderChange(events: [
        SessionDiscarded(rec(SessionTypes.trip, reason: EndReasons.keyOff)),
        SessionResumed(rec(SessionTypes.charge)),
      ]));
      expect(center.notices.length, n);
      p.dispose();
      bus.dispose();
      log.dispose();
    });

    testWidgets('ACC health changes update and clear the hardware notice',
        (tester) async {
      final issues = <String>[];
      final backend = FakeBackend(values: parked(), compositionIssues: issues);
      final dash = controllerFor(backend);
      await tick(tester);
      expect(dash.notices.byKey('setup.devices'), isNull);
      issues.add('ACC unavailable');
      backend.put({Keys.bodyAcc: null});
      await tick(tester);
      expect(dash.notices.byKey('setup.devices')!.body, contains('ACC'));
      issues.clear();
      backend.put({Keys.bodyAcc: true});
      await tick(tester);
      expect(dash.notices.byKey('setup.devices'), isNull);
      dash.dispose();
    });

    testWidgets('an unavailable controller cable posts once until it returns',
        (tester) async {
      final backend = FakeBackend(
          config: const SourceConfig(excar: SourceMode.live),
          values: {...parked(), Keys.ctrlLink: 'none'});
      final dash = controllerFor(backend);
      await tick(tester);
      final notice = dash.notices.byKey('setup.controllerLink')!;
      expect(notice.sticky, isTrue);
      backend.put({Keys.ctrlLink: 'lost'});
      await tick(tester);
      expect(dash.notices.byKey('setup.controllerLink')!.id, notice.id);
      reportControllerCableSelection(
          dash.notices, 'Multiple cables match. Unplug one.');
      expect(dash.notices.byKey('setup.controllerLink'), isNull);
      final selection = dash.notices.byKey('setup.cableSelection')!;
      expect(selection.sticky, isTrue);
      expect(selection.body, contains('Multiple cables'));
      reportControllerCableSelection(dash.notices, null);
      expect(dash.notices.byKey('setup.cableSelection'), isNull);
      backend.put({Keys.ctrlLink: 'connected'});
      await tick(tester);
      expect(dash.notices.byKey('setup.controllerLink'), isNull);
      dash.dispose();
      final sim = controllerFor(
          FakeBackend(values: {...parked(), Keys.ctrlLink: 'none'}));
      await tick(tester);
      expect(sim.notices.byKey('setup.controllerLink'), isNull);
      sim.dispose();
    });

    testWidgets('charger released, phone and Wi-Fi changes', (tester) async {
      final media = FakeMedia(phone: kIphone);
      final wifi = SimWifiSource();
      final b = FakeBackend(values: parked());
      final c = controllerFor(b, media: media, wifi: wifi);
      await tick(tester);
      final n = c.notices;
      expect(n.notices, isEmpty, reason: 'start-up is not news');
      await b.setChargerReleased(true);
      await tick(tester);
      expect(n.byKey('charge.released')!.title, 'Charger released');
      media.link(null);
      expect(n.byKey('phone')!.title, 'iPhone disconnected');
      media.link(kIphone);
      expect(n.byKey('phone')!.title, 'iPhone connected');
      expect(n.notices.where((x) => x.kind == 'phone'), hasLength(1));
      await wifi.connect('Clubhouse Guest');
      expect(n.byKey('wifi')!.title, 'Wi-Fi: switched to Clubhouse Guest');
      await wifi.forget('Clubhouse Guest');
      expect(n.byKey('wifi')!.title, 'Wi-Fi: left Clubhouse Guest');
      c.dispose();
    });
  });

  group('panel', () {
    testWidgets(
        'a pull on the top bar opens it; a push up, a tap outside '
        'and opening a page close it', (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      expect(panelOpen(tester), isFalse);
      // A short pull without a fling springs back.
      await tester.timedDragFrom(const Offset(900, 28), const Offset(0, 60),
          const Duration(milliseconds: 600));
      await tick(tester);
      expect(panelOpen(tester), isFalse);
      await pullOpen(tester);
      expect(panelOpen(tester), isTrue);
      // Push up on the panel.
      await tester.timedDragFrom(const Offset(900, 300), const Offset(0, -300),
          const Duration(milliseconds: 300));
      await tick(tester);
      expect(panelOpen(tester), isFalse);
      // A fling from the bar opens it too.
      await tester.flingFrom(const Offset(900, 28), const Offset(0, 80), 1500);
      await tick(tester);
      expect(panelOpen(tester), isTrue);
      // A tap below the panel, on the content side.
      await tester.tapAt(const Offset(900, 700));
      await tick(tester);
      expect(panelOpen(tester), isFalse);
      // Opening a page (the rail) closes it.
      await pullOpen(tester);
      c.open(kWeatherAppId);
      await tick(tester);
      expect(panelOpen(tester), isFalse);
      c.dispose();
    });

    testWidgets('an overlay across the whole screen, below the top bar',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      for (final app in [null, 'builtin.trip']) {
        if (app != null) {
          c.open(app);
          await tick(tester);
        }
        await pullOpen(tester);
        final r = tester.getRect(byKey('control.panel'));
        expect(r.left, kPanelMargin, reason: '$app');
        expect(r.right, 1280 - kPanelMargin, reason: '$app');
        expect(r.top, greaterThanOrEqualTo(56), reason: 'the top bar stays');
        final scrim = tester.getRect(byKey('control.scrim'));
        expect(scrim.left, 0);
        expect(scrim.right, 1280);
        // Wide: the notifications sit beside the tiles.
        expect(tester.getRect(byKey('control.tile.daynight')).right,
            lessThan(tester.getTopLeft(find.text('NOTIFICATIONS')).dx));
        // A tap over the stage (outside the panel) closes it.
        await tester.tapAt(const Offset(1100, 700));
        await tick(tester);
        expect(panelOpen(tester), isFalse);
      }
      c.dispose();
    });

    test('the panel spans the area less its margins', () {
      final r = controlCenterPanelRect(const Size(1280, 664), 600);
      expect(r.left, kPanelMargin);
      expect(r.width, 1280 - 2 * kPanelMargin);
      expect(r.height, 600);
      expect(controlCenterPanelRect(const Size(1280, 300), 600).height, 300);
    });

    testWidgets('every tile acts on tap or opens its page', (tester) async {
      final media = FakeMedia(phone: kIphone);
      final settings = DashSettings.memory();
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              media: media,
              wifi: SimWifiSource(),
              settings: settings,
              sound: SoundSync(SimHeadUnitAudio(), settings,
                  reapplyAfter: const [])));
      await pullOpen(tester);
      final tiles = [
        for (final e in find
            .byWidgetPredicate((w) =>
                w.key is ValueKey<String> &&
                RegExp(r'^control\.tile\.[a-z]+$')
                    .hasMatch((w.key as ValueKey<String>).value))
            .evaluate())
          (e.widget.key as ValueKey<String>).value.substring(13)
      ];
      expect(tiles, [
        'wifi', 'phone', 'daynight', 'theme', 'dim', //
        'sound', 'mute', 'charger', 'gps', 'settings',
      ]);
      // What a tap does: an action (state) or a page (route).
      final pages = {
        'wifi': (kSettingsAppId, 'wifi'),
        'phone': (kSettingsAppId, 'bluetooth'),
        'charger': (kChargingAppId, null),
        'gps': ('builtin.map', null),
        'settings': (kSettingsAppId, null),
      };
      Object snapshot() => (
            settings.theme,
            settings.themePack.id,
            settings.soundProfile.preset,
            media.state.value.muted,
            brightness.sets.length,
          );
      for (final id in tiles) {
        c.goHome();
        await tick(tester);
        if (!panelOpen(tester)) await pullOpen(tester);
        final before = snapshot();
        await tester.tap(byKey('control.tile.$id'));
        await tick(tester);
        final page = pages[id];
        if (page != null) {
          expect(c.currentApp, page.$1, reason: id);
          if (page.$1 == kSettingsAppId) {
            expect(c.settingsPage, page.$2, reason: id);
          }
          expect(panelOpen(tester), isFalse, reason: '$id closes');
        } else {
          expect(snapshot(), isNot(before), reason: '$id acts');
        }
      }
      // Long-press opens the page.
      final longPages = {
        'daynight': (kSettingsAppId, 'display'),
        'theme': (kSettingsAppId, 'display'),
        'dim': (kSettingsAppId, 'display'),
        'sound': (kSoundAppId, null),
        'mute': (kSoundAppId, null),
        ...pages,
      };
      for (final MapEntry(key: id, value: page) in longPages.entries) {
        c.goHome();
        await tick(tester);
        await pullOpen(tester);
        await tester.longPress(byKey('control.tile.$id'));
        await tick(tester);
        expect(c.currentApp, page.$1, reason: '$id long');
        if (page.$1 == kSettingsAppId) {
          expect(c.settingsPage, page.$2, reason: '$id long');
        }
      }
      c.dispose();
    });

    testWidgets('a missing capability has no tile', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: {...parked(), Keys.gpsFix: null}),
              media: NoMediaSource()));
      await pullOpen(tester);
      for (final id in ['wifi', 'phone', 'sound', 'mute', 'gps']) {
        expect(byKey('control.tile.$id'), findsNothing, reason: id);
      }
      expect(byKey('control.slider.volume'), findsNothing);
      expect(byKey('control.tile.settings'), findsOneWidget);
      c.dispose();
    });

    testWidgets('sliders: the head unit volume and the backlight',
        (tester) async {
      final media = FakeMedia(volume: 12);
      final c = await pumpDash(
          tester, controllerFor(FakeBackend(values: parked()), media: media));
      await pullOpen(tester);
      final vol = find.descendant(
          of: byKey('control.slider.volume'), matching: find.byType(Slider));
      final r = tester.getRect(vol);
      await tester.tapAt(Offset(r.right - 12, r.center.dy));
      await tick(tester);
      expect(media.volumes, isNotEmpty);
      expect(media.volumes.last, greaterThan(28));
      final br = find.descendant(
          of: byKey('control.slider.brightness'),
          matching: find.byType(Slider));
      final b = tester.getRect(br);
      await tester.tapAt(Offset(b.left + 30, b.center.dy));
      await tick(tester);
      expect(brightness.sets, isNotEmpty);
      expect(brightness.sets.last, lessThan(.3));
      c.dispose();
    });

    testWidgets('no backlight control: no brightness slider', (tester) async {
      panelBrightnessFactory = () => null;
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      await pullOpen(tester);
      expect(byKey('control.slider.brightness'), findsNothing);
      expect(byKey('control.slider.volume'), findsOneWidget);
      c.dispose();
    });

    testWidgets(
        'notices: swipe to dismiss, Clear all keeps sticky, tap '
        'routes', (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      final n = c.notices;
      final alert = n.post(
          kind: 'weather',
          title: 'Small Craft Advisory',
          severity: NoticeSeverity.safety,
          sticky: true,
          route: 'weather:sca',
          dedupeKey: 'weather.sca');
      final trip =
          n.post(kind: 'trip', title: 'Trip saved', route: 'app:builtin.trip');
      n.post(kind: 'phone', title: 'iPhone connected');
      await pullOpen(tester);
      // Sticky: the swipe does nothing.
      await tester.drag(
          byKey('control.notice.${alert.id}'), const Offset(-600, 0));
      await tick(tester);
      expect(n.notices, hasLength(3));
      await tester.drag(
          byKey('control.notice.${trip.id}'), const Offset(-600, 0));
      await tick(tester);
      expect(n.notices.map((x) => x.title),
          ['iPhone connected', 'Small Craft Advisory']);
      await tester.tap(byKey('control.clearAll'));
      await tick(tester);
      expect(n.notices.map((x) => x.title), ['Small Craft Advisory']);
      await tester.tap(byKey('control.notice.${alert.id}'));
      await tick(tester);
      expect(c.currentApp, kWeatherAppId);
      expect(panelOpen(tester), isFalse);
      c.dispose();
    });

    testWidgets(
        'driving mode: only volume, mute, brightness and the '
        'notices respond; nothing scrolls; 64 px targets; it stays open',
        (tester) async {
      final media = FakeMedia(phone: kIphone);
      final settings = DashSettings.memory();
      final b = FakeBackend(values: parked());
      final c = await pumpDash(
          tester,
          controllerFor(b,
              media: media, settings: settings, wifi: SimWifiSource()));
      for (var i = 0; i < 6; i++) {
        c.notices
            .post(kind: 'trip', title: 'Trip $i', route: 'app:builtin.trip');
      }
      await pullOpen(tester);
      expect(byKey('control.parked'), findsOneWidget);
      b.put(cruising());
      await tick(tester);
      expect(panelOpen(tester), isTrue, reason: 'stays open');
      expect(byKey('control.driving'), findsOneWidget);
      // Parked-only tiles: dimmed, a note, no effect.
      final theme = settings.themePack.id;
      await tester.tap(byKey('control.tile.theme'));
      await tester.longPress(byKey('control.tile.wifi'));
      await tick(tester);
      expect(settings.themePack.id, theme);
      expect(c.currentApp, kHomeAppId);
      expect(tester.widget<Text>(byKey('control.tile.theme.state')).data,
          'Parked only');
      // Mute and the sliders work.
      await tester.tap(byKey('control.tile.mute'));
      await tick(tester);
      expect(media.mutes, 1);
      final vol = find.descendant(
          of: byKey('control.slider.volume'), matching: find.byType(Slider));
      final r = tester.getRect(vol);
      await tester.tapAt(Offset(r.left + 20, r.center.dy));
      await tick(tester);
      expect(media.volumes, isNotEmpty);
      // No scrolling: three notices and a note.
      final list = tester.widget<ListView>(byKey('control.notices'));
      expect(list.physics, isA<NeverScrollableScrollPhysics>());
      expect(byKey('control.notices.more'), findsOneWidget);
      // Targets.
      for (final k in [
        'control.tile.mute',
        'control.slider.volume',
        'control.slider.brightness',
      ]) {
        expect(tester.getSize(byKey(k)).height,
            greaterThanOrEqualTo(CartMetrics.touch),
            reason: k);
      }
      final row = find.byWidgetPredicate((w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('control.notice.'));
      expect(tester.getSize(row.first).height,
          greaterThanOrEqualTo(CartMetrics.touch));
      // Notices still route.
      await tester.tap(row.first);
      await tick(tester);
      expect(c.currentApp, 'builtin.trip');
      c.dispose();
    });

    testWidgets('the top-bar badge: unseen, safety, gone once seen',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      expect(find.byKey(const Key('status.notices.unseen')), findsNothing);
      expect(find.byKey(const Key('status.notices.safety')), findsNothing);
      c.notices.post(kind: 'trip', title: 'Trip saved');
      await tick(tester);
      expect(find.byKey(const Key('status.notices.unseen')), findsOneWidget);
      c.notices.post(
          kind: 'weather',
          title: 'Tornado Warning',
          severity: NoticeSeverity.safety);
      await tick(tester);
      expect(find.byKey(const Key('status.notices.safety')), findsOneWidget);
      await pullOpen(tester);
      expect(c.notices.badge, NoticeBadge.none);
      expect(find.byKey(const Key('status.notices.safety')), findsNothing);
      c.dispose();
    });

    testWidgets('the badge sits in the gap: clear of the clock and battery',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      c.notices.post(
          kind: 'weather',
          title: 'Tornado Warning',
          severity: NoticeSeverity.safety);
      for (final side in InfoSide.values) {
        c.settings.infoSide = side;
        await tick(tester);
        final dot = tester.getRect(find.descendant(
            of: find.byKey(const Key('status.notices.safety')),
            matching: find.byType(Container)));
        expect(dot.width, NoticeDot.size);
        for (final other in const ['status.clock', 'status.battery']) {
          final r = tester.getRect(find.byKey(Key(other)));
          final gap =
              dot.left >= r.right ? dot.left - r.right : r.left - dot.right;
          expect(gap, greaterThanOrEqualTo(3),
              reason: '$side: the dot meets $other ($dot vs $r)');
        }
      }
      c.dispose();
    });

    testWidgets('Dim: the lowest backlight and back; the slider overrides',
        (tester) async {
      // The owner's own level (brightness by the sun off).
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              media: FakeMedia(),
              settings: DashSettings.memory(brightnessBySun: false)));
      await pullOpen(tester);
      brightness.set(.7);
      String state() =>
          tester.widget<Text>(byKey('control.tile.dim.state')).data!;
      expect(state(), 'Off');
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, BrightnessDimmer.dimLevel);
      expect(BrightnessDimmer.dimLevel, greaterThan(0), reason: 'never off');
      expect(state(), 'On');
      expect(panelOpen(tester), isTrue, reason: 'no screen saver');
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, .7, reason: 'back to before');
      expect(state(), 'Off');
      // Dimmed, then the slider: its level wins and Dim is off.
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      final br = find.descendant(
          of: byKey('control.slider.brightness'),
          matching: find.byType(Slider));
      final r = tester.getRect(br);
      await tester.tapAt(Offset(r.center.dx, r.center.dy));
      await tick(tester);
      final slid = brightness.sets.last;
      expect(slid, closeTo(.5, .1));
      expect(state(), 'Off');
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, slid);
      expect(brightness.saved, isNot(contains(BrightnessDimmer.dimLevel)),
          reason: 'a restart never comes back dim');
      c.dispose();
    });

    testWidgets('Dim works while moving', (tester) async {
      final b = FakeBackend(values: cruising());
      final c = await pumpDash(tester, controllerFor(b, media: FakeMedia()));
      await pullOpen(tester);
      expect(byKey('control.driving'), findsOneWidget);
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, BrightnessDimmer.dimLevel);
      c.dispose();
    });
  });

  group('brightness by the sun', () {
    // America/New_York: noon and 11 pm on 2026-10-26 (EDT). No GPS fix in
    // these tests, so day and night come from the fixed schedule.
    final noon = DateTime.utc(2026, 10, 26, 16);
    final late = DateTime.utc(2026, 10, 27, 3);

    Future<(DashController, DashSettings)> pump(
        WidgetTester tester, DateTime Function() clock,
        {bool moving = false}) async {
      final s = DashSettings.memory(timeZone: 'America/New_York');
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: moving ? cruising() : parked()),
              media: FakeMedia(), settings: s, clock: clock));
      await tick(tester);
      return (c, s);
    }

    testWidgets('by day: full brightness at start, the saved level unused',
        (tester) async {
      final (c, _) = await pump(tester, () => noon);
      expect(brightness.loads, [false], reason: 'saved level not restored');
      expect(brightness.sets.last, 1.0);
      expect(brightness.saved, isEmpty, reason: 'the sun is never saved');
      c.dispose();
    });

    testWidgets('at night: the night level; the slider after dark sets it',
        (tester) async {
      final (c, s) = await pump(tester, () => late);
      expect(brightness.sets.last, kNightBrightnessDefault);
      await pullOpen(tester);
      final r = tester.getRect(find.descendant(
          of: byKey('control.slider.brightness'),
          matching: find.byType(Slider)));
      await tester.tapAt(Offset(r.left + r.width * .75, r.center.dy));
      await tick(tester);
      expect(s.nightBrightness, closeTo(brightness.sets.last, 1e-9));
      expect(s.nightBrightness, greaterThan(kNightBrightnessDefault));
      expect(brightness.saved, isEmpty);
      c.dispose();
    });

    testWidgets('Dim by day (a tunnel): 5 % until tapped off, then full',
        (tester) async {
      final (c, _) = await pump(tester, () => noon, moving: true);
      await pullOpen(tester);
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, BrightnessDimmer.dimLevel);
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, 1.0);
      expect(brightness.saved, isEmpty);
      c.dispose();
    });

    testWidgets('dusk and dawn: the level follows and a Dim ends',
        (tester) async {
      var t = noon;
      final (c, _) = await pump(tester, () => t);
      await pullOpen(tester);
      await tester.tap(byKey('control.tile.dim'));
      await tick(tester);
      expect(brightness.sets.last, BrightnessDimmer.dimLevel);
      t = late;
      c.sky.update();
      await tick(tester);
      expect(brightness.sets.last, kNightBrightnessDefault);
      expect(tester.widget<Text>(byKey('control.tile.dim.state')).data, 'Off');
      t = noon.add(const Duration(days: 1));
      c.sky.update();
      await tick(tester);
      expect(brightness.sets.last, 1.0);
      c.dispose();
    });

    testWidgets("turned off: back to the owner's saved level", (tester) async {
      final (c, s) = await pump(tester, () => noon);
      s.brightnessBySun = false;
      await tick(tester);
      expect(brightness.loads, [false, true]);
      c.dispose();
    });
  });

  group('pull follows the finger', () {
    late ControlCenter center;
    setUp(() {
      center = ControlCenter(vsync: const TestVSync())..panelHeight = 600;
    });
    tearDown(() => center.dispose());

    test('progress follows the drag deltas 1:1', () {
      center.dragUpdate(1);
      expect(center.reveal, 1, reason: 'from the first pixel');
      center.dragUpdate(149);
      expect(center.reveal, 150);
      expect(center.progress, .25);
      center.dragUpdate(-50);
      expect(center.reveal, 100);
      center.dragUpdate(-500);
      expect(center.reveal, 0, reason: 'never above closed');
    });

    test('a rubber band past fully open', () {
      center.dragUpdate(600);
      expect(center.reveal, 600);
      center.dragUpdate(10);
      expect(center.reveal, greaterThan(606));
      expect(center.reveal, lessThan(610));
      center.dragUpdate(1000);
      expect(center.reveal, lessThan(600 + ControlCenter.rubberMax));
      expect(center.progress, 1);
    });

    testWidgets('half way: open past it, closed short of it', (tester) async {
      center.dragUpdate(310);
      center.dragEnd(0);
      expect(center.isOpen, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(center.anim.value, 600);
      center.dragUpdate(-320);
      center.dragEnd(0);
      expect(center.isOpen, isFalse, reason: '280 of 600 left');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(center.reveal, 0);
    });

    testWidgets('a flick decides, both ways', (tester) async {
      center.dragUpdate(40);
      center.dragEnd(900);
      expect(center.isOpen, isTrue, reason: 'a short pull flicked down');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(center.reveal, 600);
      center.dragUpdate(-30);
      center.dragEnd(-900);
      expect(center.isOpen, isFalse, reason: 'a short push flicked up');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(center.reveal, 0);
      // Slow drags go by position.
      center.dragUpdate(500);
      center.dragEnd(-200);
      expect(center.isOpen, isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    });

    testWidgets('it eases out over about 250 ms', (tester) async {
      center.dragUpdate(300);
      center.dragEnd(0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 125));
      final mid = center.reveal;
      expect(mid, greaterThan(450), reason: 'ease-out: most of it early');
      expect(mid, lessThan(600));
      await tester.pump(const Duration(milliseconds: 130));
      expect(center.reveal, 600);
    });

    testWidgets('reduced motion: at once', (tester) async {
      center.reduceMotion = true;
      center.open();
      expect(center.reveal, 600);
      center.dragUpdate(-100);
      center.dragEnd(0);
      expect(center.reveal, 600);
      center.close();
      expect(center.reveal, 0);
    });

    testWidgets('on the dash: the panel bottom tracks the finger',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      final g = await tester.startGesture(const Offset(900, 20));
      await g.moveBy(const Offset(0, 10));
      await tester.pump();
      await g.moveBy(const Offset(0, 110));
      await tester.pump();
      await tester.pump();
      // 120 px down from where the finger went down: 120 px of panel,
      // its bottom 120 px below the top bar.
      final r = tester.getRect(byKey('control.panel'));
      expect(r.bottom, closeTo(56 + 120, 1));
      await g.moveBy(const Offset(0, 30));
      await tester.pump();
      expect(
          tester.getRect(byKey('control.panel')).bottom, closeTo(56 + 150, 1));
      // Let go slowly short of half way: back up.
      await g.up();
      await tick(tester);
      expect(panelOpen(tester), isFalse);
      c.dispose();
    });

    testWidgets('a drag anywhere on the panel moves it (not just the handle)',
        (tester) async {
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      await pullOpen(tester);
      final before = tester.getRect(byKey('control.panel')).bottom;
      // On a tile.
      final g = await tester
          .startGesture(tester.getCenter(byKey('control.tile.theme')));
      await g.moveBy(const Offset(0, -10));
      await tester.pump();
      await g.moveBy(const Offset(0, -90));
      await tester.pump();
      expect(tester.getRect(byKey('control.panel')).bottom,
          closeTo(before - 100, 1));
      await g.moveBy(const Offset(0, -400));
      await g.up();
      await tick(tester);
      expect(panelOpen(tester), isFalse);
      c.dispose();
    });
  });

  group("Android's status bar", () {
    late FakeBars bars;
    setUp(() {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      bars = FakeBars();
    });

    test('off by default; on moves it, off brings it back, saved', () async {
      final h = StatusBarHider(bars);
      await h.load();
      expect((h.supported, h.on), (true, false));
      expect(bars.calls, isEmpty);
      await h.set(true);
      expect(bars.calls, [true]);
      final again = StatusBarHider(bars);
      await again.load();
      expect(again.on, isTrue);
      expect(bars.calls, [true, true], reason: 'applied at start');
      await again.set(false);
      expect(bars.calls.last, isFalse);
      expect(again.error, isNull);
    });

    test('unsupported (not Android 10): nothing is sent', () async {
      bars.isSupported = false;
      final h = StatusBarHider(bars);
      await h.load();
      await h.set(true);
      expect(bars.calls, isEmpty);
    });

    test('a refusal is shown', () async {
      bars.refuse = 'SecurityException';
      final h = StatusBarHider(bars);
      await h.load();
      await h.set(true);
      expect(h.error, 'SecurityException');
    });

    testWidgets('Settings › Display has the switch where supported',
        (tester) async {
      systemBarsFactory = () => bars;
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: kSettingsAppId, page: 'display', media: FakeMedia()));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tick(tester);
      final sw = byKey('settings.hideStatusBar');
      await tester.ensureVisible(sw);
      await tick(tester);
      await tester.tap(sw);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tick(tester);
      expect(bars.calls, [true]);
      c.dispose();
    });

    test('the channel: supported and hideStatusBar', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const ch = MethodChannel('cartdash/systembars');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
        calls.add(call);
        return call.method == 'supported'
            ? true
            : {'ok': false, 'top': -72, 'error': 'nope'};
      });
      final b = ChannelSystemBars();
      expect(await b.supported(), isTrue);
      expect(await b.hideStatusBar(true), 'nope');
      expect(calls.last.arguments, {'hide': true});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, null);
    });
  });

  group('shade guard', () {
    const channel = MethodChannel(ShadeGuard.channelName);
    late List<String> calls;
    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    Future<void> focusLost() =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
                ShadeGuard.channelName,
                const StandardMethodCodec()
                    .encodeMethodCall(const MethodCall('focusLost')),
                (_) {});

    testWidgets('focus lost while resumed: collapse', (tester) async {
      final g = ShadeGuard()..start();
      await focusLost();
      await tester.pump();
      expect(calls, ['collapse']);
      expect(g.collapses, 1);
      g.stop();
      await focusLost();
      expect(calls, ['collapse'], reason: 'stopped');
    });

    testWidgets('a refusal is logged once, never thrown', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'nope');
      });
      final logs = <String?>[];
      final old = debugPrint;
      debugPrint = (m, {wrapWidth}) => logs.add(m);
      final g = ShadeGuard()..start();
      try {
        await g.collapse();
        await g.collapse();
      } finally {
        debugPrint = old;
      }
      expect(g.collapses, 2);
      expect(logs.where((m) => m!.contains('shade')), hasLength(1));
      g.stop();
    });

    testWidgets('the shell starts it', (tester) async {
      final g = ShadeGuard();
      shadeGuardFactory = () => g;
      final c = await pumpDash(tester,
          controllerFor(FakeBackend(values: parked()), media: FakeMedia()));
      await focusLost();
      await tester.pump();
      expect(calls, ['collapse']);
      c.dispose();
    });
  });

  group("the head unit's Home key", () {
    testWidgets('from an app, goes Home like the rail icon', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              app: kMediaAppId, homeKey: HomeKey.instance.presses));
      expect(c.currentApp, kMediaAppId);
      HomeKey.instance.press();
      await tick(tester);
      expect(c.currentApp, kHomeAppId);
      c.dispose();
    });

    testWidgets('closes an open Control Center, on Home too', (tester) async {
      final c = await pumpDash(
          tester,
          controllerFor(FakeBackend(values: parked()),
              homeKey: HomeKey.instance.presses));
      await pullOpen(tester);
      expect(panelOpen(tester), isTrue);
      HomeKey.instance.press();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(panelOpen(tester), isFalse);
      expect(c.currentApp, kHomeAppId);
      c.dispose();
    });
  });
}
