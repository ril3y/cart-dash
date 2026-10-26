package com.ril3y.cartdash.cart_dash

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Is there internet, and does it cost by the byte? Used before optional
 * online lookups (album art), so they run only on a validated, unmetered
 * network.
 *
 * Methods (cartdash/net): status → {online, metered}.
 */
class NetChannel(context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {

    private val connectivity =
        context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    init {
        MethodChannel(messenger, "cartdash/net").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> {
                val caps = connectivity.activeNetwork?.let { connectivity.getNetworkCapabilities(it) }
                val online = caps != null &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                result.success(
                    mapOf(
                        "online" to online,
                        "metered" to connectivity.isActiveNetworkMetered,
                    )
                )
            }
            else -> result.notImplemented()
        }
    }
}
