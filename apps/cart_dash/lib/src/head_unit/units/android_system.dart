import '../../control/panel_brightness.dart';
import '../../control/shade_guard.dart';
import '../../control/system_bars.dart';
import '../../display/screen_brightness.dart';
import '../../system/adb_keeper.dart';
import '../../system/launcher_setup.dart';
import '../../time/system_time.dart';
import '../head_unit.dart';

/// The Android-generic pieces every Android head unit has, whatever its
/// firmware: the system clock (TimeChannel.kt), this window's backlight
/// (ScreenChannel.kt), the system shade (ShadeChannel.kt) and status bar
/// (SystemBarsChannel.kt), and adb (AdbKeeper.kt). Each is a channel to MainActivity, so any Android unit
/// mixes this in; the Mac dev host does not.
mixin AndroidSystem on HeadUnit {
  @override
  SystemTime? systemTime() => AndroidSystemTime();

  @override
  ScreenBrightness screenBrightness() => const ChannelScreenBrightness();

  @override
  PanelBrightness? panelBrightness() => ChannelPanelBrightness();

  @override
  ShadeGuard? shadeGuard() => ShadeGuard();

  @override
  SystemBars? systemBars() => ChannelSystemBars();

  @override
  AdbKeeper? adbKeeper() => const AdbKeeper();

  @override
  LauncherSetup? launcherSetup() => const LauncherSetup();
}
