package com.ril3y.cartdash.cart_dash

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var screen: ScreenChannel? = null
    private var location: LocationChannel? = null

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
    }

    override fun onResume() {
        super.onResume()
        // Coming back to the front: make sure the GPS request is still there
        // (only on a unit that drops it, see LocationChannel).
        location?.resumed()
    }

    override fun onPause() {
        // The idle dimmer's backlight override never outlives the foreground.
        screen?.restore()
        super.onPause()
    }
}
