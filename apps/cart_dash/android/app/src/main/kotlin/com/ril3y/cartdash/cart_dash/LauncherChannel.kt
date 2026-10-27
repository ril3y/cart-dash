package com.ril3y.cartdash.cart_dash

import android.app.Activity
import android.app.role.RoleManager
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `cartdash/launcher`: lets the owner make Cart Dash the home screen without
 * adb (Settings › Data sources).
 *
 * Cart Dash cannot set the launcher itself — the QF firmware keeps the choice
 * in a privileged `config_service` entry (`launcher_default_app`) and a raw
 * `setprop persist.sys.qf.launcher` is reverted from it on the next boot. So
 * this only opens the platform's own chooser, which runs privileged and does
 * the persisting:
 *  - QF firmware: com.qf.carsettings' launcher picker, used only when that
 *    activity actually resolves on this device (so a non-QF unit never
 *    references it).
 *  - Stock Android: the Home-role dialog (API 29+), else the Home settings
 *    screen.
 *
 * - `status` -> {isDefault, canPrompt, mechanism}
 * - `prompt`  -> true if a chooser was opened
 */
class LauncherChannel(private val activity: Activity, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    init {
        MethodChannel(messenger, "cartdash/launcher").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "prompt" -> result.success(prompt())
            else -> result.notImplemented()
        }
    }

    /** The QF firmware launcher picker, when it resolves on this device. */
    private fun qfPicker(): Intent? {
        val i = Intent(Intent.ACTION_VIEW).setComponent(
            ComponentName(
                "com.qf.carsettings",
                "com.qf.carsettings.activity.FactoryLauncherSelectActivity"))
        return if (i.resolveActivity(activity.packageManager) != null) i else null
    }

    /** How a prompt would be made here, or null if none is possible. */
    private fun mechanism(): String? {
        if (qfPicker() != null) return "qf"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = activity.getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_HOME)) return "role"
        }
        if (Intent(Settings.ACTION_HOME_SETTINGS)
                .resolveActivity(activity.packageManager) != null) return "settings"
        return null
    }

    /** Whether Cart Dash is the home the system would launch now. */
    private fun isDefault(): Boolean {
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val r = activity.packageManager.resolveActivity(home, 0)
        return r?.activityInfo?.packageName == activity.packageName
    }

    private fun status(): Map<String, Any?> {
        val mech = mechanism()
        return mapOf(
            "isDefault" to isDefault(),
            "canPrompt" to (mech != null),
            "mechanism" to mech,
        )
    }

    private fun prompt(): Boolean {
        qfPicker()?.let { return start(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = activity.getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_HOME)) {
                return start(rm.createRequestRoleIntent(RoleManager.ROLE_HOME))
            }
        }
        val home = Intent(Settings.ACTION_HOME_SETTINGS)
        if (home.resolveActivity(activity.packageManager) != null) return start(home)
        return false
    }

    private fun start(intent: Intent): Boolean = try {
        activity.startActivity(intent)
        true
    } catch (e: Exception) {
        Log.w("LauncherChannel", "cannot open launcher chooser: ${e.message}")
        false
    }
}
