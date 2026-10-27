package com.ril3y.cartdash.cart_dash

import android.content.res.Resources
import android.os.Build
import android.os.IBinder
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `cartdash/systembars`: moves Android's status bar off the screen
 * (docs/specs/2026-10-26-control-center.md, "System status bar").
 *
 * In immersive-sticky mode an edge swipe still slides the system status bar
 * (and from it the white notification shade) over Cart Dash. The swipe is
 * detected by WindowManager for any touch that starts within the status
 * bar's height of the top (72 px on the K706, more than our 56 px top bar),
 * so the app cannot stop it. What it can do on Android 10 is a negative top
 * overscan: the status bar is laid out in the overscan-adjusted area, so with
 * a top overscan of minus its height it sits above the glass, and a swipe
 * shows it off screen. Cart Dash's own window keeps the whole glass through
 * FLAG_LAYOUT_IN_OVERSCAN (MainActivity).
 *
 * - `supported` -> true on Android 10 (API 29; overscan is gone in 11).
 * - `hideStatusBar {hide}` -> IWindowManager.setOverscan(0, 0, -h, 0, 0) or
 *   (0, 0, 0, 0, 0); h = the framework's landscape status bar height. Needs
 *   WRITE_SECURE_SETTINGS (granted over adb for AdbKeeper). Persisted by
 *   WindowManager across reboots (/data/system/display_settings.xml), the
 *   same as `adb shell wm overscan 0,-72,0,0`; `wm overscan reset` undoes it.
 *   Returns {ok, top, error}.
 */
class SystemBarsChannel(messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {

    init {
        MethodChannel(messenger, "cartdash/systembars").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> result.success(Build.VERSION.SDK_INT == 29)
            "hideStatusBar" -> {
                val hide = call.argument<Boolean>("hide") ?: true
                result.success(setTopOverscan(if (hide) -statusBarHeight() else 0))
            }
            else -> result.notImplemented()
        }
    }

    private fun statusBarHeight(): Int {
        val res = Resources.getSystem()
        for (name in listOf("status_bar_height_landscape", "status_bar_height")) {
            val id = res.getIdentifier(name, "dimen", "android")
            if (id != 0) {
                val px = res.getDimensionPixelSize(id)
                if (px > 0) return px
            }
        }
        return 72
    }

    private fun setTopOverscan(top: Int): Map<String, Any?> {
        if (Build.VERSION.SDK_INT != 29) {
            return mapOf("ok" to false, "top" to top, "error" to "needs Android 10")
        }
        return try {
            val sm = Class.forName("android.os.ServiceManager")
            val binder = sm.getMethod("getService", String::class.java)
                .invoke(null, "window") as IBinder
            val stub = Class.forName("android.view.IWindowManager\$Stub")
            val wm = stub.getMethod("asInterface", IBinder::class.java).invoke(null, binder)
            val i = Int::class.javaPrimitiveType
            wm!!.javaClass.getMethod("setOverscan", i, i, i, i, i)
                .invoke(wm, 0, 0, top, 0, 0)
            Log.i("CartDash", "systembars: top overscan $top")
            mapOf("ok" to true, "top" to top, "error" to null)
        } catch (t: Throwable) {
            val cause = (t as? java.lang.reflect.InvocationTargetException)?.targetException ?: t
            Log.w("CartDash", "systembars: setOverscan($top) failed ($cause)")
            mapOf("ok" to false, "top" to top, "error" to "$cause")
        }
    }
}
