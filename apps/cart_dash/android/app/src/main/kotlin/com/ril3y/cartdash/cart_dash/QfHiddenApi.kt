package com.ril3y.cartdash.cart_dash

import android.util.Log
import java.lang.reflect.Method

/**
 * Android 10 hides framework members that are not public SDK from apps;
 * the QF classes (`android.qf.*`, in the firmware's framework.jar) are such
 * members. Exempt only `Landroid/qf/` through VMRuntime (reached by
 * reflecting on reflection, which works up to Android 10). Harmless if
 * already allowed or if it fails; shared by the QF volume and audio
 * channels.
 */
object QfHiddenApi {
    private const val TAG = "cartdash.qf"

    @Volatile
    private var opened = false

    fun open() {
        if (opened) return
        try {
            val forName = Class::class.java.getDeclaredMethod("forName", String::class.java)
            val getDeclared = Class::class.java.getDeclaredMethod(
                "getDeclaredMethod", String::class.java, arrayOf<Class<*>>()::class.java
            )
            val vmRuntime = forName.invoke(null, "dalvik.system.VMRuntime") as Class<*>
            val getRuntime = getDeclared.invoke(vmRuntime, "getRuntime", null) as Method
            val exempt = getDeclared.invoke(
                vmRuntime, "setHiddenApiExemptions", arrayOf<Class<*>>(Array<String>::class.java)
            ) as Method
            exempt.invoke(getRuntime.invoke(null), arrayOf("Landroid/qf/") as Any)
            opened = true
        } catch (t: Throwable) {
            Log.w(TAG, "hidden-API exemption for android.qf failed", t)
        }
    }
}
