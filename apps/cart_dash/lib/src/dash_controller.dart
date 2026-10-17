import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/widgets.dart';

import 'backend.dart';
import 'bus_model.dart';
import 'cart_profile.dart';
import 'registry.dart';
import 'settings.dart';

/// Builds an UNSTARTED backend; the controller starts it once the previous
/// one has stopped.
typedef BackendFactory = DashBackend Function(SourceConfig config);

/// The one built-in app that receives the charger command port.
const String kChargingAppId = 'builtin.charging';

/// App state: the backend (one CartCore), its bus model, settings, the app
/// registry and which app is open.
class DashController extends ChangeNotifier {
  DashController({
    required DashBackend backend,
    required this.settings,
    required this.registry,
    required this.profile,
    this.backendFactory,
    DateTime Function()? clock,
    String? initialApp,
  })  : _backend = backend,
        _commands = backend.claimChargerCommands(),
        _bus = BusModel(backend.bus),
        now = clock ?? DateTime.now {
    backend.start();
    _current = initialApp ?? registry.enabled.first.id;
    registry.addListener(_registryChanged);
    settings.addListener(notifyListeners);
  }

  final DashSettings settings;
  final AppRegistry registry;
  final CartProfile profile;
  final BackendFactory? backendFactory;
  final DateTime Function() now;

  DashBackend _backend;

  /// Claimed from the backend; only [AppHost] hands it on, and only to the
  /// built-in Charging screen (through [ChargerCommandScope]).
  ChargerCommandPort _commands;
  BusModel _bus;
  bool _switching = false;
  late String _current;
  String? _sourceError;

  DashBackend get backend => _backend;
  BusModel get bus => _bus;
  String get currentApp => _current;
  String? get sourceError => _sourceError;

  void open(String id) {
    if (registry[id] == null || !registry.isEnabled(id)) return;
    if (id == _current) return;
    _current = id;
    notifyListeners();
  }

  void _registryChanged() {
    if (!registry.isEnabled(_current)) _current = registry.enabled.first.id;
    notifyListeners();
  }

  /// Rebuilds the backend for [config] (Settings > Sources). On failure the
  /// running backend stays and [sourceError] says why.
  ///
  /// The old backend is stopped BEFORE the new one starts (the EXCAR bridge
  /// serves one client, and two charger sessions must never overlap), and
  /// "Release charger" carries over: a released charger stays released.
  Future<void> applySources(SourceConfig config) async {
    final make = backendFactory;
    if (make == null) {
      _sourceError = 'Source switching is not available here';
      notifyListeners();
      return;
    }
    if (_switching) return;
    final DashBackend next;
    try {
      next = make(config);
    } on Object catch (e) {
      _sourceError = '$e'.replaceFirst('Unsupported operation: ', '');
      notifyListeners();
      return;
    }
    _switching = true;
    try {
      final old = _backend, oldBus = _bus;
      final released = old.chargerReleased;
      final commands = next.claimChargerCommands();
      await old.dispose();
      if (released) await next.setChargerReleased(true);
      next.start();
      _backend = next;
      _commands = commands;
      _bus = BusModel(next.bus);
      _sourceError = null;
      settings.sources = config;
      notifyListeners();
      // Let dependents rebuild onto the new bus before the old one goes.
      WidgetsBinding.instance.addPostFrameCallback((_) => oldBus.dispose());
    } finally {
      _switching = false;
    }
  }

  @override
  void dispose() {
    registry.removeListener(_registryChanged);
    settings.removeListener(notifyListeners);
    _bus.dispose();
    unawaited(_backend.dispose());
    super.dispose();
  }
}

/// Provides the [DashController] (and its [BusModel] via [BusScope]).
class DashScope extends InheritedNotifier<DashController> {
  const DashScope(
      {super.key, required DashController controller, required super.child})
      : super(notifier: controller);

  static DashController of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<DashScope>();
    assert(s != null, 'no DashScope above this widget');
    return s!.notifier!;
  }

  /// Without subscribing to changes (for callbacks).
  static DashController read(BuildContext context) {
    final s = context.getInheritedWidgetOfExactType<DashScope>();
    assert(s != null, 'no DashScope above this widget');
    return s!.notifier!;
  }
}

extension DashContext on BuildContext {
  DashController get dash => DashScope.of(this);
  DashController get dashRead => DashScope.read(this);
}

/// Builds the registry entry [appId] for the app pane. The built-in Charging
/// screen (and nothing else) gets the charger command port through a
/// [ChargerCommandScope]; every other pane, and later every mini app, sees
/// the bus and read-only views only.
class AppHost extends StatelessWidget {
  const AppHost({super.key, required this.appId});
  final String appId;

  @override
  Widget build(BuildContext context) {
    final dash = context.dash;
    final app = dash.registry[appId]!;
    final child = app.builder(context);
    if (app.id != kChargingAppId) return child;
    return ChargerCommandScope._(port: dash._commands, child: child);
  }
}

/// The charger command port, provided only around the built-in Charging
/// screen by [AppHost].
class ChargerCommandScope extends InheritedWidget {
  const ChargerCommandScope._({required this.port, required super.child});

  final ChargerCommandPort port;

  /// Null outside the Charging screen.
  static ChargerCommandPort? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChargerCommandScope>()?.port;

  @override
  bool updateShouldNotify(ChargerCommandScope old) =>
      !identical(port, old.port);
}
