package com.ril3y.cartdash.cart_dash

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

private const val ACC_ON = "com.qf.action.ACC_ON"
private const val ACC_OFF = "com.qf.action.ACC_OFF"

/** QF changes the property before its broadcast. Reading it on either edge also
 * handles delayed broadcasts after resume and ignores a fabricated intent's state. */
class QfAccChannel(context: Context, messenger: BinaryMessenger) : EventChannel.StreamHandler {
    private val channel = EventChannel(messenger, "cartdash/qfacc/events")
    private val observer = QfAccObserver(
        read = { SysProps.get("sys.qf.is.acc.on") },
        subscribe = { changed ->
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(c: Context, intent: Intent) {
                    changed(intent.action)
                }
            }
            val filter = IntentFilter().apply {
                addAction(ACC_ON)
                addAction(ACC_OFF)
            }
            // The sender is a separate vendor process. All observations,
            // including resume refreshes, run on the Android main looper.
            if (Build.VERSION.SDK_INT >= 33) {
                context.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                context.registerReceiver(receiver, filter)
            }
            val unsubscribe: () -> Unit = {
                try {
                    context.unregisterReceiver(receiver)
                } catch (_: IllegalArgumentException) {
                    // Already unregistered by this context.
                }
            }
            unsubscribe
        }
    )

    init { channel.setStreamHandler(this) }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) =
        observer.listen { events.success(it) }

    override fun onCancel(arguments: Any?) = observer.stop()

    fun resumed() = observer.refresh()

    fun dispose() {
        observer.stop()
        channel.setStreamHandler(null)
    }
}

/** One registration for the current Flutter stream. Stop invalidates queued
 * callbacks immediately; a new stream always gets its own first observation. */
internal class QfAccObserver(
    private val read: () -> String?,
    private val subscribe: ((String?) -> Unit) -> (() -> Unit),
) {
    private var emit: ((Boolean?) -> Unit)? = null
    private var unsubscribe: (() -> Unit)? = null
    private var generation = 0L
    private var readNumber = 0L

    fun listen(send: (Boolean?) -> Unit) {
        stop()
        emit = send
        refresh()
    }

    fun refresh() {
        val listener = emit ?: return
        val current = generation
        if (unsubscribe == null) {
            try {
                unsubscribe = subscribe { action ->
                    if (action == ACC_ON || action == ACC_OFF) sample(current)
                }
            } catch (_: RuntimeException) {
                listener(null)
                return
            }
        }
        sample(current)
    }

    private fun sample(current: Long) {
        if (current != generation || emit == null) return
        val readId = ++readNumber
        val value = try {
            when (read()?.trim()?.lowercase()) {
                "true", "1" -> true
                "false", "0" -> false
                else -> null
            }
        } catch (_: RuntimeException) {
            null
        }
        if (current == generation && readId == readNumber) emit?.invoke(value)
    }

    fun stop() {
        generation++
        emit = null
        val cancel = unsubscribe
        unsubscribe = null
        cancel?.invoke()
    }
}
