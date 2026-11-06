package com.ril3y.cartdash.cart_dash

import android.app.Activity
import android.content.Context
import android.provider.Settings
import android.util.Log
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `cartdash/screen`: the backlight, for the Control Center's slider and the
 * idle dimmer (burn-in / image-retention protection while the dash sits
 * parked or charging).
 *
 * - `dim {level}` lowers the backlight to min(level, the level before), so
 *   it never brightens a screen the head unit has already dimmed (the
 *   K706's headlight night mode). Returns the value applied.
 * - `restore` goes back to the level before the dim (or the owner's level,
 *   below).
 * - `level` / `set {level}` (the Control Center's slider): the owner's
 *   level. `dim` never goes above it and `restore` returns to it.
 *
 * The level is the system brightness (`Settings.System.SCREEN_BRIGHTNESS`,
 * written with the WRITE_SECURE_SETTINGS grant): the K706's firmware ignores
 * a window's `screenBrightness` (2026-11-06: the window asked for 1.0, the
 * backlight stayed at 59/255, dim in the sun). Without the grant the window
 * override is still set, for units that honour it.
 *
 * The level before a dim is kept in prefs until `restore`, so a dash killed
 * while dimmed puts the screen back at its next start. [restore] is also
 * called from MainActivity.onPause.
 */
class ScreenChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    /** The owner's level from the Control Center; null = the system's. */
    private var userLevel: Float? = null

    private val prefs = activity.getSharedPreferences("cartdash.screen", Context.MODE_PRIVATE)

    init {
        MethodChannel(messenger, "cartdash/screen").setMethodCallHandler(this)
        // Killed while dimmed: back to the level before.
        if (prefs.contains(BEFORE_DIM)) restore()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "dim" -> {
                val level = (call.argument<Double>("level") ?: 0.2).toFloat().coerceIn(0.01f, 1f)
                val before = beforeDim ?: (userLevel ?: systemFraction()).also { beforeDim = it }
                val applied = minOf(level, before)
                set(applied)
                result.success(applied.toDouble())
            }
            "restore" -> {
                restore()
                result.success(true)
            }
            "level" -> result.success((userLevel ?: beforeDim ?: systemFraction()).toDouble())
            "set" -> {
                val level = (call.argument<Double>("level") ?: 1.0).toFloat().coerceIn(0.02f, 1f)
                userLevel = level
                beforeDim = null
                set(level)
                result.success(level.toDouble())
            }
            else -> result.notImplemented()
        }
    }

    fun restore() {
        val back = userLevel ?: beforeDim
        beforeDim = null
        if (back != null) set(back)
    }

    /** The level before the dim now on; null while not dimmed. */
    private var beforeDim: Float?
        get() = if (prefs.contains(BEFORE_DIM)) prefs.getFloat(BEFORE_DIM, 1f) else null
        set(v) {
            prefs.edit().apply { if (v == null) remove(BEFORE_DIM) else putFloat(BEFORE_DIM, v) }.apply()
        }

    private fun set(value: Float) {
        if (!writeSystem(value)) setWindow(value)
    }

    /** The system brightness (0..255); false without the grant. */
    private fun writeSystem(value: Float): Boolean = try {
        val r = activity.contentResolver
        if (Settings.System.getInt(r, Settings.System.SCREEN_BRIGHTNESS_MODE, 0) !=
            Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL
        ) {
            Settings.System.putInt(r, Settings.System.SCREEN_BRIGHTNESS_MODE,
                Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
        }
        Settings.System.putInt(r, Settings.System.SCREEN_BRIGHTNESS,
            Math.round(value * 255).coerceIn(1, 255))
        true
    } catch (e: Exception) {
        Log.w("CartDash", "screen: system brightness not writable ($e)")
        false
    }

    private fun setWindow(value: Float) {
        activity.runOnUiThread {
            val w = activity.window ?: return@runOnUiThread
            val lp = w.attributes
            if (lp.screenBrightness == value) return@runOnUiThread
            lp.screenBrightness = value
            w.attributes = lp
        }
    }

    /** The system brightness as 0..1 (1 when unreadable). */
    private fun systemFraction(): Float = try {
        Settings.System.getInt(activity.contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255f
    } catch (_: Throwable) {
        1f
    }.coerceIn(0.01f, 1f)

    private companion object {
        const val BEFORE_DIM = "before_dim"
    }
}
