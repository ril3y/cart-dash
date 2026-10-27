package com.ril3y.cartdash.cart_dash

import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var screen: ScreenChannel? = null
    private var location: LocationChannel? = null
    private var shade: ShadeChannel? = null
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
        WifiChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        QfBluetoothChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        QfPhoneChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        AndroidBtChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        QfVolumeChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        QfAudioChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        NetChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        TimeChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        AdbChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        screen = ScreenChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        location = LocationChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        HeadUnitChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        // Control Center: Android's shade is collapsed when it opens anyway.
        shade = ShadeChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        SystemBarsChannel(flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        // Coming back to the front: make sure the GPS request is still there
        // (only on a unit that drops it, see LocationChannel).
        location?.resumed()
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
