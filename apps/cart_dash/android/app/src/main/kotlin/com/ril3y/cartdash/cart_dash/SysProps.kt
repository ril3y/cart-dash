package com.ril3y.cartdash.cart_dash

import android.content.Context
import android.os.IBinder
import java.lang.reflect.Method

/**
 * android.os.SystemProperties (hidden API, reachable by reflection on
 * Android 10). One place for every channel's property reads, the reflected
 * methods looked up once instead of on every 1 s poll.
 */
object SysProps {
    private val clazz: Class<*>? by lazy {
        try {
            Class.forName("android.os.SystemProperties")
        } catch (_: Throwable) {
            null
        }
    }

    private val getMethod: Method? by lazy {
        try {
            clazz?.getMethod("get", String::class.java, String::class.java)
        } catch (_: Throwable) {
            null
        }
    }

    private val setMethod: Method? by lazy {
        try {
            clazz?.getMethod("set", String::class.java, String::class.java)
        } catch (_: Throwable) {
            null
        }
    }

    /** The property's value; null if unset, empty or unreadable. */
    fun get(key: String): String? = try {
        val v = getMethod?.invoke(null, key, "") as String?
        if (v.isNullOrEmpty()) null else v
    } catch (_: Throwable) {
        null
    }

    /**
     * Writes [key]. Throws what the reflection or the write threw (callers
     * report it), [IllegalStateException] if the hidden API is not there.
     */
    fun set(key: String, value: String) {
        val m = setMethod ?: throw IllegalStateException("no SystemProperties.set")
        m.invoke(null, key, value)
    }
}

/** android.os.ServiceManager (hidden API): system services by name. */
object HiddenServices {
    /** checkService: whether [name] exists; looks, never binds. */
    fun has(name: String): Boolean = try {
        Class.forName("android.os.ServiceManager")
            .getMethod("checkService", String::class.java)
            .invoke(null, name) != null
    } catch (_: Throwable) {
        false
    }

    /** getService: the service's binder; null if absent or unreadable. */
    fun get(name: String): IBinder? = try {
        Class.forName("android.os.ServiceManager")
            .getMethod("getService", String::class.java)
            .invoke(null, name) as IBinder?
    } catch (_: Throwable) {
        null
    }
}

/** Whether the package [name] is installed. */
fun Context.hasPackage(name: String): Boolean = try {
    packageManager.getPackageInfo(name, 0)
    true
} catch (_: Throwable) {
    false
}
