package com.ril3y.cartdash.cart_dash

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Method

/**
 * The head unit's own volume (QF / Unisoc firmware, e.g. the ROCO K706).
 * Kept apart from the music channel so it can move behind the HeadUnit
 * audio capability later (docs/specs/head-unit-abstraction.md).
 *
 * How the firmware does volume (docs/head-units/k706.md, "Volume"):
 * - the level of the current volume type lives in a system property:
 *   `sys.current.vol.type` names the type (media_type, btcall_type,
 *   aux_type, radio_type) and `sys.media.vol` / `sys.call.vol` /
 *   `sys.aux.vol` / `sys.radio.vol` hold 0..32; mute is `sys.mute.state`;
 * - every vendor control (hardware keys via com.qf.framework MiscService,
 *   QF Car Settings, the canbus app) changes it with the framework class
 *   `android.qf.os.VolumeManager.getInstance().getCurrentVolumeState()
 *   .setVolumeVal(v)` / `.setVolumeStateMute(m)`: that writes the property,
 *   calls mcu_service `RPC_SetVolume` (the MCU's amplifier level) and, with
 *   Dual BT, the Android music stream; mcu_service then broadcasts
 *   `com.qf.action.VOLUME_CHANGED` (int `EXTRA_VOLUME_VALUE`), and mute
 *   broadcasts `com.qf.action.MUTE_EQ` (boolean `extra_mute_status`).
 *
 * This channel calls that same framework class in our process (reflection;
 * hidden-API access is opened for `Landroid/qf/` only), so the hardware
 * keys, the vendor volume bar and Cart Dash agree. It listens to both
 * broadcasts and also polls the properties each second (cheap) so a change
 * from anywhere shows up.
 *
 * Methods (cartdash/qfvolume): set{volume}, setMuted{muted}.
 * Events (cartdash/qfvolume/events): {available: false} while the firmware
 * has no volume (not yet, early in a boot, or never), else {available, canSet, volume, max, muted, type} on change.
 */
class QfVolumeChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val TAG = "cartdash.qfvolume"
        const val ACTION_VOLUME_CHANGED = "com.qf.action.VOLUME_CHANGED"
        const val ACTION_MUTE = "com.qf.action.MUTE_EQ"
        const val MAX = 32
        const val POLL_MS = 1000L

        /** Volume type → (level property, default property). */
        val TYPE_PROPS = mapOf(
            "media_type" to ("sys.media.vol" to "persist.sys.main_volume"),
            "btcall_type" to ("sys.call.vol" to "persist.sys.phone_volume"),
            "aux_type" to ("sys.aux.vol" to "persist.sys.aux_volume"),
            "radio_type" to ("sys.radio.vol" to "persist.sys.radio_volume"),
        )
    }

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var registered = false
    private var last: Map<String, Any?>? = null

    init {
        MethodChannel(messenger, "cartdash/qfvolume").setMethodCallHandler(this)
        EventChannel(messenger, "cartdash/qfvolume/events").setStreamHandler(this)
    }

    /**
     * The firmware keeps its volume here (absent on any other device).
     * Read each time, not once: Cart Dash is Home and starts about 20 s
     * into a cold boot, before the firmware has set it (2026-11-06: the
     * rail read 0 all drive while the keys worked).
     */
    private val available: Boolean get() = SysProps.get("sys.media.vol") != null

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) = send(force = false)
    }

    private val poll = object : Runnable {
        override fun run() {
            send(force = false)
            main.postDelayed(this, POLL_MS)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        last = null
        val f = IntentFilter().apply {
            addAction(ACTION_VOLUME_CHANGED)
            addAction(ACTION_MUTE)
        }
        context.registerReceiver(receiver, f)
        registered = true
        main.post(poll)
    }

    override fun onCancel(arguments: Any?) {
        main.removeCallbacks(poll)
        if (registered) {
            try {
                context.unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {
            }
            registered = false
        }
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "set" -> {
                val v = call.argument<Int>("volume")
                if (v == null || v !in 0..MAX) {
                    result.error("qfvolume", "volume must be 0..$MAX", null)
                    return
                }
                result.success(vendor { st -> st.javaClass.getMethod("setVolumeVal", Int::class.javaPrimitiveType).invoke(st, v) })
                send(force = true)
            }
            "setMuted" -> {
                val m = call.argument<Boolean>("muted")
                if (m == null) {
                    result.error("qfvolume", "muted is required", null)
                    return
                }
                result.success(vendor { st -> st.javaClass.getMethod("setVolumeStateMute", Boolean::class.javaPrimitiveType).invoke(st, m) })
                send(force = true)
            }
            else -> result.notImplemented()
        }
    }

    // ---- reading -------------------------------------------------------

    private fun reading(): Map<String, Any?> {
        val type = SysProps.get("sys.current.vol.type") ?: "media_type"
        val (levelProp, defProp) = TYPE_PROPS[type] ?: TYPE_PROPS.getValue("media_type")
        val def = SysProps.get(defProp)?.toIntOrNull() ?: 12
        val volume = (SysProps.get(levelProp)?.toIntOrNull() ?: def).coerceIn(0, MAX)
        return mapOf(
            "available" to true,
            "canSet" to (manager != null || (!vendorFailed && state() != null)),
            "volume" to volume,
            "max" to MAX,
            "muted" to (SysProps.get("sys.mute.state") == "true"),
            "type" to type,
        )
    }

    private fun send(force: Boolean) {
        val s = sink ?: return
        // Until the firmware has set its volume: say so once, keep polling.
        val r = if (available) reading() else mapOf("available" to false)
        if (!force && r == last) return
        last = r
        s.success(r)
    }

    // ---- writing through the firmware's own VolumeState ----------------

    private var manager: Any? = null
    private var getState: Method? = null
    private var vendorFailed = false

    /** Runs [action] on the current android.qf.os.VolumeState; false if unreachable. */
    private fun vendor(action: (Any) -> Unit): Boolean {
        val st = state() ?: return false
        return try {
            action(st)
            true
        } catch (t: Throwable) {
            Log.w(TAG, "vendor volume call failed", t)
            false
        }
    }

    private fun state(): Any? {
        if (vendorFailed) return null
        try {
            if (manager == null) {
                QfHiddenApi.open()
                val cls = Class.forName("android.qf.os.VolumeManager")
                val m = cls.getMethod("getInstance").invoke(null)!!
                cls.getMethod("initVolumeManager", Context::class.java)
                    .invoke(m, context.applicationContext)
                getState = cls.getMethod("getCurrentVolumeState")
                manager = m
            }
            return getState!!.invoke(manager)
        } catch (t: Throwable) {
            Log.w(TAG, "android.qf.os.VolumeManager unavailable", t)
            vendorFailed = true
            return null
        }
    }
}
