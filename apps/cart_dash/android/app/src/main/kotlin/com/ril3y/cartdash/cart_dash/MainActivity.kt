package com.ril3y.cartdash.cart_dash

import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var speech: SpeechChannel? = null
    private var screen: ScreenChannel? = null
    private var acc: QfAccChannel? = null
    private var location: LocationChannel? = null
    private var shade: ShadeChannel? = null
    private var home: MethodChannel? = null
    private var usb: UsbChannel? = null
    private var resumed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Control Center: keep the whole glass when the system status bar is
        // moved off screen with a negative top overscan (SystemBarsChannel);
        // no effect without overscan.
        @Suppress("DEPRECATION")
        window.addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_OVERSCAN)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // Channels that need no Activity get the application context, so a
        // poll or receiver they leave running cannot hold a dead Activity.
        // Screen (window), shade (status bar service), Bluetooth
        // (discoverable dialog) and time (date settings) need the Activity.
        val app = applicationContext
        WifiChannel(app, messenger)
        QfBluetoothChannel(app, messenger)
        QfPhoneChannel(app, messenger)
        AndroidBtChannel(this, messenger)
        QfVolumeChannel(app, messenger)
        QfAudioChannel(app, messenger)
        NetChannel(app, messenger)
        TimeChannel(this, messenger)
        AdbChannel(app, messenger)
        // Messages: Hear (text to speech) and the DM chime.
        speech = SpeechChannel(app, messenger)
        // Needs the Activity: it starts the launcher chooser (QF picker or
        // the Home-role dialog) for the owner.
        LauncherChannel(this, messenger)
        screen = ScreenChannel(this, messenger)
        location = LocationChannel(app, messenger)
        acc = QfAccChannel(app, messenger)
        HeadUnitChannel(app, messenger)
        // The relay box and the controller cable (packages/cart_usb).
        usb = UsbChannel(app, messenger)
        // Control Center: Android's shade is collapsed when it opens anyway.
        shade = ShadeChannel(this, messenger)
        SystemBarsChannel(messenger)
        // The head unit's Home key (see onNewIntent).
        home = MethodChannel(messenger, "cartdash/home")
    }

    // The engine is going: release its USB ports (never blocks; the device
    // is released on UsbChannel's own threads).
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        acc?.dispose()
        acc = null
        speech?.dispose()
        speech = null
        usb?.dispose()
        usb = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // Cart Dash is the home screen: the Home key while it is in front comes
    // here as a new home intent (singleTop). Flutter treats it like the
    // rail's Home icon. Only CATEGORY_HOME: an `am start` after an install
    // (MAIN/LAUNCHER) is not a Home press.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.hasCategory(Intent.CATEGORY_HOME)) home?.invokeMethod("home", null)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        // Coming back to the front: make sure the GPS request is still there
        // (only on a unit that drops it, see LocationChannel).
        location?.resumed()
        acc?.resumed()
    }

    // Control Center: focus lost while in front = the system shade (or
    // another system window) came down over Cart Dash.
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus && resumed) shade?.focusLost()
    }

    override fun onPause() {
        resumed = false
        // The idle dimmer's backlight override never outlives the foreground.
        screen?.restore()
        super.onPause()
    }
}
