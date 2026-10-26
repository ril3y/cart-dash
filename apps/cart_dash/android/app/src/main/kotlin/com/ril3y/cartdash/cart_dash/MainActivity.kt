package com.ril3y.cartdash.cart_dash

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        WifiChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        QfBluetoothChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        QfVolumeChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        NetChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        TimeChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        AdbChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }
}
