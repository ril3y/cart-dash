package com.ril3y.cartdash.cart_dash

import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android's own Bluetooth as the phone link, for a head unit Cart Dash does
 * not know (lib/src/bluetooth/android_phone_bluetooth.dart). Read-only apart
 * from asking the system to make the device visible (its own dialog).
 *
 * Methods (cartdash/btphone): info → {enabled, name, phoneName,
 * phoneAddress} (the first paired device that is connected, through the
 * hidden BluetoothDevice.isConnected; null when none or unreadable);
 * requestVisible → starts ACTION_REQUEST_DISCOVERABLE.
 */
class AndroidBtChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    init {
        MethodChannel(messenger, "cartdash/btphone").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val adapter: BluetoothAdapter? =
            (activity.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
        when (call.method) {
            "info" -> {
                if (adapter == null) {
                    result.success(null)
                    return
                }
                try {
                    val phone = adapter.bondedDevices?.firstOrNull { connected(it) }
                    result.success(
                        mapOf(
                            "enabled" to adapter.isEnabled,
                            "name" to adapter.name,
                            "phoneName" to phone?.name,
                            "phoneAddress" to phone?.address,
                        )
                    )
                } catch (e: SecurityException) {
                    result.error("btphone", e.message, null)
                }
            }
            "requestVisible" -> {
                try {
                    activity.startActivity(Intent(BluetoothAdapter.ACTION_REQUEST_DISCOVERABLE))
                    result.success(true)
                } catch (e: Exception) {
                    result.error("btphone", e.message, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun connected(d: BluetoothDevice): Boolean = try {
        d.javaClass.getMethod("isConnected").invoke(d) as Boolean
    } catch (_: Throwable) {
        false
    }
}
