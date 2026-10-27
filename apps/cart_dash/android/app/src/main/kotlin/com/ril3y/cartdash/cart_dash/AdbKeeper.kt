package com.ril3y.cartdash.cart_dash

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps adb switched on, for development on head units whose firmware turns it
 * off by itself.
 *
 * On the K706, QF Car Settings runs `CheckDevelopmentRunnable` on every key-on:
 * it sets `adb_enabled` to 0 unless `persist.sys.qf.usb.debug` is true, and that
 * flag also makes `/system/bin/boot_init.sh` put the USB port into device mode
 * (no hub, no controller cable). So the flag stays false and Cart Dash puts
 * `adb_enabled` back to 1 instead: at start-up, at boot, on key-on, and
 * whenever it sees the setting drop to 0.
 *
 * Writing `adb_enabled` needs WRITE_SECURE_SETTINGS, which a normal app only
 * gets over adb: `pm grant com.ril3y.cartdash.cart_dash
 * android.permission.WRITE_SECURE_SETTINGS`. Without it this does nothing. The
 * owner can turn it off in Settings (stored here, not in Flutter, so the boot
 * receiver can read it without starting Flutter).
 */
object AdbKeeper {
    private const val TAG = "AdbKeeper"
    private const val PREFS = "cartdash_adb"
    private const val KEY_ON = "keep_adb_on"
    private const val ACC_ON = "com.qf.action.ACC_ON"

    /** Re-assert at most this often, so a fight with the vendor can't spin. */
    private const val MIN_GAP_MS = 2000L

    /** The vendor's key-on check runs a little after ACC_ON; look again then. */
    private const val ACC_SETTLE_MS = 5000L

    private val main = Handler(Looper.getMainLooper())
    private var started = false
    private var lastWrite = 0L

    /** A throttled retry is already queued (at most one at a time). */
    private var retryPending = false

    fun granted(ctx: Context): Boolean =
        ctx.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) ==
            PackageManager.PERMISSION_GRANTED

    fun keepOn(ctx: Context): Boolean =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_ON, true)

    fun setKeepOn(ctx: Context, on: Boolean) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean(KEY_ON, on).apply()
        if (on) ensure(ctx, "setting")
    }

    fun adbOn(ctx: Context): Boolean =
        Settings.Global.getInt(ctx.contentResolver, Settings.Global.ADB_ENABLED, 0) == 1

    /** Switches adb back on if it is off, the setting is on and we may write. */
    fun ensure(ctx: Context, reason: String) {
        if (!keepOn(ctx) || !granted(ctx) || adbOn(ctx)) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastWrite < MIN_GAP_MS) {
            if (!retryPending) {
                retryPending = true
                main.postDelayed({
                    retryPending = false
                    ensure(ctx, reason)
                }, MIN_GAP_MS)
            }
            return
        }
        lastWrite = now
        try {
            Settings.Global.putInt(ctx.contentResolver, Settings.Global.ADB_ENABLED, 1)
            Log.i(TAG, "adb switched back on ($reason)")
        } catch (e: SecurityException) {
            Log.w(TAG, "cannot write adb_enabled ($reason): ${e.message}")
        }
    }

    /** Watches the setting and key-on for the life of the process. Idempotent. */
    fun start(ctx: Context) {
        val app = ctx.applicationContext
        if (started) {
            ensure(app, "start")
            return
        }
        started = true
        app.contentResolver.registerContentObserver(
            Settings.Global.getUriFor(Settings.Global.ADB_ENABLED), false,
            object : ContentObserver(main) {
                override fun onChange(selfChange: Boolean) = ensure(app, "setting changed")
            })
        // The vendor's check runs a little after key-on; look again after it.
        app.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                ensure(app, "acc on")
                main.postDelayed({ ensure(app, "acc on +5s") }, ACC_SETTLE_MS)
            }
        }, IntentFilter(ACC_ON))
        ensure(app, "start")
    }
}

/** Starts [AdbKeeper] at boot, before anything opens Cart Dash. */
class AdbBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) AdbKeeper.start(context)
    }
}

/**
 * `cartdash/adb`: Settings › Developer.
 *
 * - `status` -> {granted, keepOn, adbOn, tcpPort}
 * - `setKeepOn {on}` -> status after the change
 */
class AdbChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    init {
        MethodChannel(messenger, "cartdash/adb").setMethodCallHandler(this)
        AdbKeeper.start(context)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "setKeepOn" -> {
                AdbKeeper.setKeepOn(context, call.argument<Boolean>("on") ?: true)
                result.success(status())
            }
            else -> result.notImplemented()
        }
    }

    private fun status(): Map<String, Any?> = mapOf(
        "granted" to AdbKeeper.granted(context),
        "keepOn" to AdbKeeper.keepOn(context),
        "adbOn" to AdbKeeper.adbOn(context),
        "tcpPort" to tcpPort(),
    )

    private fun tcpPort(): String? =
        SysProps.get("persist.adb.tcp.port") ?: SysProps.get("service.adb.tcp.port")
}
