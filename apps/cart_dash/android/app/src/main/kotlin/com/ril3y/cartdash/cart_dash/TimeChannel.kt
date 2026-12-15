package com.ril3y.cartdash.cart_dash

import android.app.AlarmManager
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.TimeZone
import java.util.concurrent.TimeUnit

/**
 * `cartdash/time`: the head unit's system time zone, for Settings › Time & date.
 *
 * - `status` -> {zone, utcMillis, rtcMillis, elapsedMillis, autoTime,
 *   autoTimeZone}. `rtcMillis` is the hardware clock (`rtc0` since_epoch,
 *   world-readable; null where unreadable): it keeps time while the cart is
 *   off, when the K706's system clock freezes. `elapsedMillis` is
 *   SystemClock.elapsedRealtime(), read with it. `zone` is read from
 *   `persist.sys.timezone` (the source of truth), not `TimeZone.getDefault()`,
 *   which this process caches from launch.
 * - `setSystemZone {id}` -> {ok, method, zone, error}. Tries
 *   `AlarmManager.setTimeZone` (needs SET_TIME_ZONE, signature|privileged: refused
 *   for a normal app, kept for a privileged build), then writes
 *   `persist.sys.timezone` through the property service. That works on units
 *   whose SELinux is permissive (the K706): native code, including the Dart
 *   clock, follows at once; Java apps and the system status bar only after a
 *   restart, because the TIMEZONE_CHANGED broadcast is system-only.
 * - `openDateSettings` opens Android's own date & time screen.
 *
 * There is no `setTime`: SET_TIME is signature|privileged and the kernel needs
 * CAP_SYS_TIME, so a normal app cannot move the clock (the K706's UTC is right).
 */
class TimeChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    init {
        MethodChannel(messenger, "cartdash/time").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "setSystemZone" -> result.success(setSystemZone(call.argument<String>("id")))
            "openDateSettings" -> result.success(openDateSettings())
            else -> result.notImplemented()
        }
    }

    private fun status(): Map<String, Any?> {
        val r = context.contentResolver
        return mapOf(
            "zone" to (SysProps.get(ZONE_PROP) ?: TimeZone.getDefault().id),
            "utcMillis" to System.currentTimeMillis(),
            "rtcMillis" to rtcMillis(),
            "elapsedMillis" to SystemClock.elapsedRealtime(),
            "autoTime" to globalInt(r, Settings.Global.AUTO_TIME),
            "autoTimeZone" to globalInt(r, Settings.Global.AUTO_TIME_ZONE),
        )
    }

    /** The hardware clock, in ms (whole seconds); null when unreadable. */
    private fun rtcMillis(): Long? = try {
        File(RTC_PATH).readText().trim().toLongOrNull()?.let { it * 1000 }
    } catch (e: Throwable) {
        null
    }

    private fun setSystemZone(id: String?): Map<String, Any?> {
        if (id == null || id !in TimeZone.getAvailableIDs()) {
            return mapOf("ok" to false, "error" to "Unknown time zone: $id")
        }
        val errors = mutableListOf<String>()
        // 1. The proper API (works only if this build is ever privileged).
        try {
            (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).setTimeZone(id)
            return done(id, "alarm")
        } catch (e: Throwable) {
            errors += "AlarmManager: ${e.javaClass.simpleName}"
        }
        // 2. The property AlarmManagerService itself writes (and re-applies at boot).
        try {
            SysProps.set(ZONE_PROP, id)
            if (SysProps.get(ZONE_PROP) == id) return done(id, "property")
        } catch (e: Throwable) {
            errors += "SystemProperties: ${e.javaClass.simpleName}"
        }
        // 3. The same write through the setprop tool (no hidden-API reflection).
        try {
            val p = ProcessBuilder("setprop", ZONE_PROP, id).redirectErrorStream(true).start()
            p.waitFor(3, TimeUnit.SECONDS)
            if (SysProps.get(ZONE_PROP) == id) return done(id, "setprop")
            errors += "setprop: exit ${runCatching { p.exitValue() }.getOrNull()}"
        } catch (e: Throwable) {
            errors += "setprop: ${e.javaClass.simpleName}"
        }
        return mapOf(
            "ok" to false,
            "zone" to SysProps.get(ZONE_PROP),
            "error" to "The system refused the change (${errors.joinToString("; ")})",
        )
    }

    private fun done(id: String, method: String): Map<String, Any?> {
        // This process caches its zone from launch; follow the change here too.
        TimeZone.setDefault(TimeZone.getTimeZone(id))
        return mapOf("ok" to true, "method" to method, "zone" to (SysProps.get(ZONE_PROP) ?: id))
    }

    private fun openDateSettings(): Boolean = try {
        context.startActivity(
            Intent(Settings.ACTION_DATE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        true
    } catch (_: Throwable) {
        false
    }

    private fun globalInt(r: android.content.ContentResolver, key: String): Boolean? = try {
        Settings.Global.getInt(r, key) != 0
    } catch (_: Throwable) {
        null
    }

    private companion object {
        const val ZONE_PROP = "persist.sys.timezone"
        const val RTC_PATH = "/sys/class/rtc/rtc0/since_epoch"
    }
}
