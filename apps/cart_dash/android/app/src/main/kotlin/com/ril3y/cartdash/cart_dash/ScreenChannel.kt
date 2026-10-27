package com.ril3y.cartdash.cart_dash

import android.app.Activity
import android.provider.Settings
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `cartdash/screen`: this window's backlight, for the idle dimmer (burn-in /
 * image-retention protection while the dash sits parked or charging).
 *
 * - `dim {level}` sets `WindowManager.LayoutParams.screenBrightness` to
 *   min(level, the system brightness now), so it never brightens a screen the
 *   head unit has already dimmed (the K706's headlight night mode). Returns
 *   the value applied.
 * - `restore` sets BRIGHTNESS_OVERRIDE_NONE: the system brightness again
 *   (or the owner's level, below).
 * - `level` / `set {level}` (the Control Center's slider): the owner's
 *   level for this window. `dim` never goes above it and `restore` returns
 *   to it.
 *
 * The override belongs to this window only: no permission, and it ends with
 * the activity. [restore] is also called from MainActivity.onPause.
 */
class ScreenChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    /** The owner's level from the Control Center; null = the system's. */
    private var userLevel: Float? = null

    init {
        MethodChannel(messenger, "cartdash/screen").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "dim" -> {
                val level = (call.argument<Double>("level") ?: 0.2).toFloat().coerceIn(0.01f, 1f)
                val applied = minOf(level, userLevel ?: systemFraction())
                set(applied)
                result.success(applied.toDouble())
            }
            "restore" -> {
                restore()
                result.success(true)
            }
            "level" -> result.success((userLevel ?: systemFraction()).toDouble())
            "set" -> {
                val level = (call.argument<Double>("level") ?: 1.0).toFloat().coerceIn(0.02f, 1f)
                userLevel = level
                set(level)
                result.success(level.toDouble())
            }
            else -> result.notImplemented()
        }
    }

    fun restore() = set(userLevel ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE)

    private fun set(value: Float) {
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
}
