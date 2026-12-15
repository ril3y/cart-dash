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
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.SupplicantState
import android.net.wifi.WifiConfiguration
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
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

    private val main = Handler(Looper.getMainLooper())

    // A DHCP renewal or a new address changes only the link properties; no
    // Wi-Fi broadcast follows, so watch the Wi-Fi networks themselves too.
    // Callbacks arrive on a connectivity thread; the event sink is main-only.
    private val netCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = post()
        override fun onLost(network: Network) = post()
        override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) = post()
        override fun onCapabilitiesChanged(network: Network, nc: NetworkCapabilities) = post()
        private fun post() {
            main.post { sendState() }
        }
    }
    private var netCallbackOn = false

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
        if (!netCallbackOn) {
            runCatching {
                connectivity.registerNetworkCallback(
                    NetworkRequest.Builder()
                        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                        .build(),
                    netCallback,
                )
                netCallbackOn = true
            }
        }
        sendState()
        sendScan()
    }

    override fun onCancel(arguments: Any?) {
        try {
            context.unregisterReceiver(receiver)
        } catch (_: IllegalArgumentException) {
        }
        if (netCallbackOn) {
            runCatching { connectivity.unregisterNetworkCallback(netCallback) }
            netCallbackOn = false
        }
        main.removeCallbacksAndMessages(null)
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
        // Enterprise (EAP) needs more than a password and Enhanced Open
        // (OWE) a key management API 28 lacks: only a profile Android
        // already has can join them.
        if (id == -1 && (security == "enterprise" || security == "owe")) {
            error = "$ssid needs settings Cart Dash can't make; join it in Android's Wi-Fi settings"
            sendState()
            return
        }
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
        // enableNetwork(id, true) itself moves the radio to this network;
        // nothing is disconnected until Android has accepted it, and a
        // refusal is reported instead of leaving "Connecting…" forever.
        if (!wifi.enableNetwork(id, true) || !wifi.reconnect()) {
            error = "Android refused to join $ssid"
            connecting = null
            sendState()
            return
        }
        connecting = ssid
        sendState()
    }

    @SuppressLint("MissingPermission")
    private fun forget(ssid: String) {
        configured(ssid)?.let {
            if (wifi.removeNetwork(it.networkId)) {
                wifi.saveConfiguration()
            } else {
                error = "Android refused to forget $ssid"
            }
        }
        sendState()
        sendScan()
    }

    // Called from the broadcast receiver and the network callback, outside
    // any try: a failed read is logged, never thrown into the main thread.
    private fun sendState() {
        try {
            sendStateOrThrow()
        } catch (e: Exception) {
            android.util.Log.w("WifiChannel", "state unavailable", e)
            sink?.success(mapOf("type" to "stateUnavailable"))
        }
    }

    @SuppressLint("MissingPermission")
    private fun sendStateOrThrow() {
        val s = sink ?: return
        val info = wifi.connectionInfo
        val net = connectivity.getNetworkInfo(ConnectivityManager.TYPE_WIFI)
        val up = net?.isConnected == true && info != null &&
            info.supplicantState == SupplicantState.COMPLETED
        val ssid = if (up) info!!.ssid.removeSurrounding("\"") else null
        if (up && ssid == connecting) connecting = null
        // The physical Wi-Fi network behind this association. A VPN running
        // over Wi-Fi also reports the Wi-Fi transport, with its own tunnel
        // address, routes and DNS: leave VPNs out. If more than one physical
        // Wi-Fi network is left, which one is this SSID's is unknown, so no
        // details are shown rather than possibly wrong ones.
        val wifiNets = if (!up) emptyList() else connectivity.allNetworks.mapNotNull { n ->
            val c = connectivity.getNetworkCapabilities(n) ?: return@mapNotNull null
            if (c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                !c.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
                c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            ) n to c else null
        }
        val wifiNet = wifiNets.singleOrNull()
        // Internet is this Wi-Fi network's own validation, whichever network
        // (Ethernet, say) happens to be the default.
        // Null (unknown) when connected but the network can't be told apart.
        val internet: Boolean? = when {
            !up -> false
            wifiNet == null -> null
            else -> wifiNet.second.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        }
        // Connection details for the Wi-Fi pane (Settings > Wi-Fi > tap the
        // connected network): that same network's link properties.
        val link: LinkProperties? = wifiNet?.let { connectivity.getLinkProperties(it.first) }
        val ipv4 = link?.linkAddresses
            ?.firstOrNull { it.address is java.net.Inet4Address }
        val gateway = link?.routes
            ?.firstOrNull { it.isDefaultRoute && it.gateway is java.net.Inet4Address }
            ?.gateway?.hostAddress
        val dns = link?.dnsServers?.mapNotNull { it.hostAddress } ?: emptyList()
        s.success(
            mapOf(
                "type" to "state",
                "enabled" to wifi.isWifiEnabled,
                "ssid" to ssid,
                "rssi" to if (up) info!!.rssi else null,
                "linkMbps" to if (up && info!!.linkSpeed > 0) info.linkSpeed else null,
                "connecting" to connecting,
                "internet" to internet,
                "error" to error,
                "ip" to ipv4?.address?.hostAddress,
                "prefix" to ipv4?.prefixLength,
                "gateway" to gateway,
                "dns" to dns,
                "frequencyMhz" to if (up) info!!.frequency else null,
                "bssid" to if (up) info!!.bssid else null,
                "mac" to if (up) info!!.macAddress else null,
            )
        )
    }

    @SuppressLint("MissingPermission")
    private fun sendScan() {
        val s = sink ?: return
        // Android 10 refuses scan results (SecurityException) without
        // location permission or with location services off. This runs from
        // the broadcast receiver, outside any try: report it, never throw.
        val results = try {
            val saved = wifi.configuredNetworks
                ?.map { it.SSID.removeSurrounding("\"") }?.toSet() ?: emptySet()
            wifi.scanResults.map {
                mapOf(
                    "ssid" to it.SSID,
                    "bssid" to it.BSSID,
                    "rssi" to it.level,
                    "caps" to it.capabilities,
                    "freq" to it.frequency,
                    "saved" to saved.contains(it.SSID),
                )
            }
        } catch (e: Exception) {
            s.success(
                mapOf(
                    "type" to "scan",
                    "results" to emptyList<Any>(),
                    "error" to "Scan results unavailable (${e.javaClass.simpleName})",
                )
            )
            return
        }
        s.success(mapOf("type" to "scan", "results" to results))
    }
}
