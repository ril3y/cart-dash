package com.ril3y.cartdash.cart_dash

import android.annotation.SuppressLint
import android.app.Activity
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `cartdash/shade`: Cart Dash's Control Center replaces Android's
 * notification shade (docs/specs/2026-10-26-control-center.md).
 *
 * - MainActivity calls [focusLost] when the window loses focus while resumed
 *   (an edge swipe pulled the system shade down); this tells Dart
 *   (`focusLost`), whose ShadeGuard answers with `collapse`.
 * - `collapse` calls StatusBarManager.collapsePanels() through reflection
 *   (a hidden API; needs EXPAND_STATUS_BAR, a normal permission). Returns
 *   false, and logs once, when the unit refuses.
 *
 * Android-generic: nothing vendor-specific.
 */
class ShadeChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, "cartdash/shade")
    private var failed = false

    init {
        channel.setMethodCallHandler(this)
    }

    fun focusLost() {
        channel.invokeMethod("focusLost", null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "collapse" -> result.success(collapse())
            else -> result.notImplemented()
        }
    }

    @SuppressLint("WrongConstant")
    private fun collapse(): Boolean = try {
        val sbm = activity.getSystemService("statusbar")
        if (sbm == null) {
            logOnce("no statusbar service")
            false
        } else {
            sbm.javaClass.getMethod("collapsePanels").invoke(sbm)
            true
        }
    } catch (t: Throwable) {
        logOnce("$t")
        false
    }

    private fun logOnce(why: String) {
        if (failed) return
        failed = true
        Log.w("CartDash", "shade: collapsePanels failed ($why)")
    }
}
