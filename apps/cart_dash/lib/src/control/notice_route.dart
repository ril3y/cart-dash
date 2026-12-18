import '../apps/weather_app.dart' show kWeatherAppId;
import '../dash_controller.dart';

/// Where a notice (or a Control Center tile) goes, as a string so it
/// persists with the notice: `app:<id>`, `settings`, `settings:<page>`,
/// `weather:<alert id>` (Weather, opened on that alert), `messages:<conv>`
/// (Messages, opened on that conversation).
abstract final class NoticeRoute {
  static String app(String id) => 'app:$id';
  static String settings([String? page]) =>
      page == null ? 'settings' : 'settings:$page';
  static String weather(String alertId) => 'weather:$alertId';

  /// The app [route] opens, or null (Settings, or one it cannot read).
  static String? appOf(String route) {
    final i = route.indexOf(':');
    final kind = i < 0 ? route : route.substring(0, i);
    final arg = i < 0 ? null : route.substring(i + 1);
    return switch (kind) {
      'app' when arg != null && arg != kSettingsAppId => arg,
      'weather' => kWeatherAppId,
      'messages' => kMessagesAppId,
      _ => null,
    };
  }

  /// Opens [route] on [dash]. Returns false for one it cannot read, or
  /// one whose app is turned off (nothing opens, nothing is requested).
  static bool open(DashController dash, String route) {
    if (appOf(route) case final id?
        when dash.registry[id] != null && !dash.registry.isEnabled(id)) {
      return false;
    }
    final i = route.indexOf(':');
    final kind = i < 0 ? route : route.substring(0, i);
    final arg = i < 0 ? null : route.substring(i + 1);
    switch (kind) {
      case 'app' when arg != null:
        if (arg == kSettingsAppId) {
          dash.openSettings();
        } else {
          dash.open(arg);
        }
        return true;
      case 'settings':
        dash.openSettings(arg);
        return true;
      case 'weather':
        if (arg != null) dash.weather.requestAlert(arg);
        dash.open(kWeatherAppId);
        return true;
      case 'messages':
        dash.open(kMessagesAppId, section: arg ?? '');
        return true;
    }
    return false;
  }
}
