package com.ril3y.cartdash.cart_dash

import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.InputStreamReader

/**
 * The phone's Bluetooth on a QF unit, read for Settings › Bluetooth and Add
 * phone (docs/head-units/k706.md, "Phone Bluetooth: pairing"). The phone
 * is on an external module run by the `gocsdk_zj` daemon and
 * com.qf.bluetooth; nothing here writes to either.
 *
 * - Each second: the props that app keeps (`sys.qf.bt.is.open`,
 *   `sys.qf.bt.is.connect`, `persist.sys.qf.bt.connect.addr`,
 *   `persist.sys.qf.bt.local.name`, `persist.sys.qf.bt_auto_connect`), and
 *   when the connected phone changes, its name from the vendor's
 *   `btBinderPool` system service: transaction 512 ("btSettingBinder") gives
 *   TechBTSettingServer, whose transaction 2048 returns the connected name
 *   (both getters, no permission check).
 * - While `watchPairing` is on: the module's replies as the vendor app logs
 *   them (`SuDingBTModule8761: handleBTModuleCMD: read from ext bt module
 *   cmd = …`), only `RP` (pairing code), `RN` (pairing phone), `MN` (PIN),
 *   `MM` (name), `II`/`IJ` (pairing mode). Needs READ_LOGS, granted over adb
 *   (`pm grant com.ril3y.cartdash.cart_dash android.permission.READ_LOGS`);
 *   without it logcat shows only this app's own lines and nothing arrives.
 *
 * Methods (cartdash/qfbt/phone): watchPairing{on}. Events
 * (cartdash/qfbt/phone/events): {type: unavailable}, {type: props, open,
 * connected, address, unitName, autoConnect, phoneName}, {type: module, cmd}.
 */
class QfPhoneChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val TAG = "cartdash.qfphone"
        const val VENDOR_PACKAGE = "com.qf.bluetooth"
        const val POLL_MS = 1000L
        const val LOG_TAG = "SuDingBTModule8761"
        val CMD = Regex("read from ext bt module cmd = (\\S.*)$")
        val KEEP = Regex("^(RP|RN|MN|MM|II$|IJ$)")
    }

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null

    // The phone whose name was last read, and that name.
    private var namedAddress: String? = null
    private var phoneName: String? = null

    @Volatile
    private var logcat: Process? = null

    init {
        MethodChannel(messenger, "cartdash/qfbt/phone").setMethodCallHandler(this)
        EventChannel(messenger, "cartdash/qfbt/phone/events").setStreamHandler(this)
    }

    private val available: Boolean by lazy {
        try {
            context.packageManager.getPackageInfo(VENDOR_PACKAGE, 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    private val poll = object : Runnable {
        override fun run() {
            sendProps()
            main.postDelayed(this, POLL_MS)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        if (!available) {
            events.success(mapOf("type" to "unavailable"))
            return
        }
        main.post(poll)
    }

    override fun onCancel(arguments: Any?) {
        main.removeCallbacks(poll)
        stopLog()
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "watchPairing" -> {
                if (call.argument<Boolean>("on") == true) startLog() else stopLog()
                result.success(available)
            }
            else -> result.notImplemented()
        }
    }

    private fun sendProps() {
        val s = sink ?: return
        val connected = prop("sys.qf.bt.is.connect")?.let { it == "true" }
        val address = prop("persist.sys.qf.bt.connect.addr")
        if (connected == true && (address != namedAddress || phoneName == null)) {
            namedAddress = address
            phoneName = connectedName()
        } else if (connected == false) {
            namedAddress = null
            phoneName = null
        }
        s.success(
            mapOf(
                "type" to "props",
                "open" to prop("sys.qf.bt.is.open")?.let { it == "true" },
                "connected" to connected,
                "address" to address,
                "unitName" to prop("persist.sys.qf.bt.local.name"),
                "autoConnect" to prop("persist.sys.qf.bt_auto_connect")?.let { it == "true" },
                "phoneName" to if (connected == true) phoneName else null,
            )
        )
    }

    /** The connected phone's name from btBinderPool › btSettingBinder (2048). */
    private fun connectedName(): String? {
        val pool = try {
            Class.forName("android.os.ServiceManager")
                .getMethod("getService", String::class.java)
                .invoke(null, "btBinderPool") as IBinder?
        } catch (t: Throwable) {
            null
        } ?: return null
        val setting = transact(pool, 512, "com.qf.btsdk.IBTBinderPool") {
            it.writeString("btSettingBinder")
        }?.let { r -> r.use { it.readStrongBinder() } } ?: return null
        return transact(setting, 2048, "com.qf.btsdk.IBTSettingBinderServer") {}
            ?.let { r -> r.use { it.readString() } }
            ?.trim()?.takeIf { it.isNotEmpty() }
    }

    /** One call; the reply after its exception header, or null. */
    private fun transact(b: IBinder, code: Int, descriptor: String, write: (Parcel) -> Unit): Parcel? {
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        return try {
            data.writeInterfaceToken(descriptor)
            write(data)
            if (!b.transact(code, data, reply, 0)) {
                reply.recycle()
                return null
            }
            reply.readException()
            reply
        } catch (t: Throwable) {
            Log.w(TAG, "btBinderPool $code failed", t)
            reply.recycle()
            null
        } finally {
            data.recycle()
        }
    }

    private inline fun <T> Parcel.use(f: (Parcel) -> T): T = try {
        f(this)
    } finally {
        recycle()
    }

    private fun startLog() {
        if (!available || logcat != null) return
        val p = try {
            // -T 1: from now on, so an old pairing code never shows.
            Runtime.getRuntime().exec(arrayOf("logcat", "-v", "raw", "-T", "1", "-s", "$LOG_TAG:D"))
        } catch (t: Throwable) {
            Log.w(TAG, "logcat failed", t)
            return
        }
        logcat = p
        Thread {
            try {
                BufferedReader(InputStreamReader(p.inputStream)).useLines { lines ->
                    for (line in lines) {
                        if (logcat !== p) break
                        val cmd = CMD.find(line)?.groupValues?.get(1)?.trim() ?: continue
                        if (!KEEP.containsMatchIn(cmd)) continue
                        main.post { sink?.success(mapOf("type" to "module", "cmd" to cmd)) }
                    }
                }
            } catch (_: Throwable) {
            }
        }.apply { isDaemon = true; name = "qfphone-logcat" }.start()
    }

    private fun stopLog() {
        val p = logcat ?: return
        logcat = null
        p.destroy()
    }

    /** android.os.SystemProperties.get (hidden API); null if unset or unreadable. */
    private fun prop(key: String): String? = try {
        val v = Class.forName("android.os.SystemProperties")
            .getMethod("get", String::class.java, String::class.java)
            .invoke(null, key, "") as String?
        if (v.isNullOrEmpty()) null else v
    } catch (_: Throwable) {
        null
    }
}
