package com.ril3y.cartdash.cart_dash

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The phone's music on the head unit. The phone is not on Android's
 * Bluetooth stack: the firmware's own Bluetooth app (com.qf.bluetooth)
 * owns it, so there is no MediaSession to read. This talks to that app
 * through its public broadcasts and the system properties it keeps:
 *
 * - control: broadcast com.qf.action.BT.MUSIC.CONTROL, int "command"
 *   (1 previous, 2 next, 3 play/pause, 4 play, 5 pause);
 * - track: broadcast com.qf.action.BT.MUSIC.INFO, strings "songName",
 *   "songSinger", "songAlbum" (on a song change);
 * - link: broadcast com.qf.action.BT_STATE, int "state" (4 connected,
 *   5 disconnected, 3 disabled), boolean "value";
 * - properties, polled each second: sys.qf.bt.is.connect (true/false),
 *   persist.sys.qf.bt.connect.addr (the phone's address),
 *   sys.qf.bt.music.state (1 playing, 2 paused) and
 *   sys.qf.bt.music.progress ("positionMs,durationMs").
 *
 * Without that app (any other device) the source says "unavailable" once
 * and does nothing else.
 *
 * Methods (cartdash/qfbt): control{command}. Events (cartdash/qfbt/events):
 * {type: unavailable}, {type: info, title, artist, album},
 * {type: link, state, value} and {type: props, connected, address,
 * playState, positionMs, durationMs} (null where a property is unreadable).
 */
class QfBluetoothChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val VENDOR_PACKAGE = "com.qf.bluetooth"
        const val ACTION_CONTROL = "com.qf.action.BT.MUSIC.CONTROL"
        const val ACTION_INFO = "com.qf.action.BT.MUSIC.INFO"
        const val ACTION_STATE = "com.qf.action.BT_STATE"
        const val POLL_MS = 1000L
    }

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var registered = false

    init {
        MethodChannel(messenger, "cartdash/qfbt").setMethodCallHandler(this)
        EventChannel(messenger, "cartdash/qfbt/events").setStreamHandler(this)
    }

    private val available: Boolean by lazy {
        try {
            context.packageManager.getPackageInfo(VENDOR_PACKAGE, 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            val s = sink ?: return
            when (i.action) {
                ACTION_INFO -> s.success(
                    mapOf(
                        "type" to "info",
                        "title" to i.getStringExtra("songName"),
                        "artist" to i.getStringExtra("songSinger"),
                        "album" to i.getStringExtra("songAlbum"),
                    )
                )
                ACTION_STATE -> {
                    s.success(
                        mapOf(
                            "type" to "link",
                            "state" to i.getIntExtra("state", -1),
                            "value" to i.getBooleanExtra("value", false),
                        )
                    )
                    sendProps()
                }
            }
        }
    }

    private val poll = object : Runnable {
        override fun run() {
            sendProps()
            main.postDelayed(this, POLL_MS)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        if (!available) {
            events.success(mapOf("type" to "unavailable"))
            return
        }
        val f = IntentFilter().apply {
            addAction(ACTION_INFO)
            addAction(ACTION_STATE)
        }
        context.registerReceiver(receiver, f)
        registered = true
        main.post(poll)
    }

    override fun onCancel(arguments: Any?) {
        main.removeCallbacks(poll)
        if (registered) {
            try {
                context.unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {
            }
            registered = false
        }
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "control" -> {
                val command = call.argument<Int>("command")
                if (command == null || command !in 1..5) {
                    result.error("qfbt", "command must be 1..5", null)
                    return
                }
                if (available) {
                    context.sendBroadcast(Intent(ACTION_CONTROL).putExtra("command", command))
                }
                result.success(available)
            }
            else -> result.notImplemented()
        }
    }

    private fun sendProps() {
        val s = sink ?: return
        val connected = prop("sys.qf.bt.is.connect")
        val progress = prop("sys.qf.bt.music.progress")?.split(",")
        s.success(
            mapOf(
                "type" to "props",
                "connected" to connected?.let { it == "true" },
                "address" to prop("persist.sys.qf.bt.connect.addr"),
                "playState" to prop("sys.qf.bt.music.state")?.toIntOrNull(),
                "positionMs" to progress?.getOrNull(0)?.trim()?.toIntOrNull(),
                "durationMs" to progress?.getOrNull(1)?.trim()?.toIntOrNull(),
            )
        )
    }

    /** android.os.SystemProperties.get (hidden API); null if unset or unreadable. */
    private fun prop(key: String): String? = try {
        val v = Class.forName("android.os.SystemProperties")
            .getMethod("get", String::class.java, String::class.java)
            .invoke(null, key, "") as String?
        if (v.isNullOrEmpty()) null else v
    } catch (_: Throwable) {
        null
    }
}
