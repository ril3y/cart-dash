import 'dart:async';

import 'package:cart_core/cart_core.dart';
import 'package:flutter/widgets.dart';

import 'backend.dart';
import 'bus_model.dart';
import 'cart_profile.dart';
import 'registry.dart';
import 'settings.dart';

typedef BackendFactory = DashBackend Function(SourceConfig config);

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
        _bus = BusModel(backend.bus),
        now = clock ?? DateTime.now {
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
  BusModel _bus;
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
  Future<void> applySources(SourceConfig config) async {
    final make = backendFactory;
    if (make == null) {
      _sourceError = 'Source switching is not available here';
      notifyListeners();
      return;
    }
    final DashBackend next;
    try {
      next = make(config);
    } on Object catch (e) {
      _sourceError = '$e'.replaceFirst('Unsupported operation: ', '');
      notifyListeners();
      return;
    }
    final old = _backend, oldBus = _bus;
    _backend = next;
    _bus = BusModel(next.bus);
    _sourceError = null;
    settings.sources = config;
    notifyListeners();
    // Let dependents rebuild onto the new bus before the old one goes.
    WidgetsBinding.instance.addPostFrameCallback((_) => oldBus.dispose());
    unawaited(old.dispose());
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
