// WifiConfiguration and friends are deprecated from API 29, but this app
// targets API 28 on purpose so it can join networks itself (see
// app/build.gradle.kts); file-level so the import is covered too.
@file:Suppress("DEPRECATION")

package com.ril3y.cartdash.cart_dash

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.SupplicantState
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Cart Dash's own Wi-Fi pane: on/off, scan, join, forget through
 * WifiManager. The app targets API 28, so the legacy calls that let an app
 * join a network for the whole device (addNetwork / enableNetwork /
 * setWifiEnabled) still work on newer Android.
 *
 * Methods (cartdash/wifi): setEnabled{on}, scan, connect{ssid,password,security},
 * forget{ssid}. Events (cartdash/wifi/events): {type: state, ...} and
 * {type: scan, results: [{ssid, rssi, caps, freq, saved}]}.
 */
class WifiChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val wifi =
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val connectivity =
        context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as ConnectivityManager
    private var sink: EventChannel.EventSink? = null
    private var connecting: String? = null
    private var error: String? = null

    init {
        MethodChannel(messenger, "cartdash/wifi").setMethodCallHandler(this)
        EventChannel(messenger, "cartdash/wifi/events").setStreamHandler(this)
    }

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            when (i.action) {
                WifiManager.SCAN_RESULTS_AVAILABLE_ACTION -> sendScan()
                WifiManager.SUPPLICANT_STATE_CHANGED_ACTION -> {
                    val err = i.getIntExtra(WifiManager.EXTRA_SUPPLICANT_ERROR, -1)
                    if (err == WifiManager.ERROR_AUTHENTICATING) {
                        error = "Wrong password for ${connecting ?: "this network"}"
                        connecting = null
                    }
                    sendState()
                }
                else -> sendState()
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        val f = IntentFilter().apply {
            addAction(WifiManager.WIFI_STATE_CHANGED_ACTION)
            addAction(WifiManager.NETWORK_STATE_CHANGED_ACTION)
            addAction(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION)
            addAction(WifiManager.SUPPLICANT_STATE_CHANGED_ACTION)
            addAction(WifiManager.RSSI_CHANGED_ACTION)
        }
        context.registerReceiver(receiver, f)
        sendState()
        sendScan()
    }

    override fun onCancel(arguments: Any?) {
        try {
            context.unregisterReceiver(receiver)
        } catch (_: IllegalArgumentException) {
        }
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "setEnabled" -> {
                    wifi.isWifiEnabled = call.argument<Boolean>("on") == true
                    result.success(null)
                }
                "scan" -> {
                    wifi.startScan()
                    result.success(null)
                }
                "connect" -> {
                    connect(
                        call.argument<String>("ssid")!!,
                        call.argument<String>("password"),
                        call.argument<String>("security") ?: "wpa",
                    )
                    result.success(null)
                }
                "forget" -> {
                    forget(call.argument<String>("ssid")!!)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("wifi", e.message, null)
        }
    }

    private fun quoted(s: String) = "\"" + s + "\""

    @SuppressLint("MissingPermission")
    private fun configured(ssid: String): WifiConfiguration? =
        wifi.configuredNetworks?.firstOrNull { it.SSID == quoted(ssid) }

    @SuppressLint("MissingPermission")
    private fun connect(ssid: String, password: String?, security: String) {
        error = null
        var id = configured(ssid)?.networkId ?: -1
        if (password != null || id == -1) {
            val conf = WifiConfiguration().apply {
                SSID = quoted(ssid)
                when (security) {
                    "open" -> allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
                    "wep" -> {
                        allowedKeyManagement.set(WifiConfiguration.KeyMgmt.NONE)
                        wepKeys[0] = quoted(password ?: "")
                        wepTxKeyIndex = 0
                    }
                    "sae" -> if (Build.VERSION.SDK_INT >= 29) {
                        allowedKeyManagement.set(WifiConfiguration.KeyMgmt.SAE)
                        // Android rejects an SAE network without PMF (addNetwork = -1);
                        // the field is hidden from the SDK on Android 10.
                        runCatching {
                            WifiConfiguration::class.java.getField("requirePMF")
                                .setBoolean(this, true)
                        }
                        preSharedKey = quoted(password ?: "")
                    } else {
                        preSharedKey = quoted(password ?: "")
                    }
                    else -> preSharedKey = quoted(password ?: "")
                }
            }
            if (id != -1) {
                conf.networkId = id
                id = wifi.updateNetwork(conf)
            } else {
                id = wifi.addNetwork(conf)
            }
        }
        if (id == -1) {
            error = "Could not add $ssid"
            sendState()
            return
        }
        connecting = ssid
        wifi.disconnect()
        wifi.enableNetwork(id, true)
        wifi.reconnect()
        sendState()
    }

    @SuppressLint("MissingPermission")
    private fun forget(ssid: String) {
        configured(ssid)?.let {
            wifi.removeNetwork(it.networkId)
            wifi.saveConfiguration()
        }
        sendState()
        sendScan()
    }

    @SuppressLint("MissingPermission")
    private fun sendState() {
        val s = sink ?: return
        val info = wifi.connectionInfo
        val net = connectivity.getNetworkInfo(ConnectivityManager.TYPE_WIFI)
        val up = net?.isConnected == true && info != null &&
            info.supplicantState == SupplicantState.COMPLETED
        val ssid = if (up) info!!.ssid.removeSurrounding("\"") else null
        if (up && ssid == connecting) connecting = null
        val caps = connectivity.activeNetwork?.let { connectivity.getNetworkCapabilities(it) }
        val internet = up && caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        s.success(
            mapOf(
                "type" to "state",
                "enabled" to wifi.isWifiEnabled,
                "ssid" to ssid,
                "rssi" to if (up) info!!.rssi else null,
                "linkMbps" to if (up) info!!.linkSpeed else null,
                "connecting" to connecting,
                "internet" to internet,
                "error" to error,
            )
        )
    }

    @SuppressLint("MissingPermission")
    private fun sendScan() {
        val s = sink ?: return
        val saved = wifi.configuredNetworks?.map { it.SSID.removeSurrounding("\"") }?.toSet()
            ?: emptySet()
        s.success(
            mapOf(
                "type" to "scan",
                "results" to wifi.scanResults.map {
                    mapOf(
                        "ssid" to it.SSID,
                        "rssi" to it.level,
                        "caps" to it.capabilities,
                        "freq" to it.frequency,
                        "saved" to saved.contains(it.SSID),
                    )
                },
            )
        )
    }
}
