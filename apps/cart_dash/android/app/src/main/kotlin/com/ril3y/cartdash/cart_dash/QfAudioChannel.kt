package com.ril3y.cartdash.cart_dash

import android.content.Context
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Method

/**
 * `cartdash/qfaudio`: the head unit's sound settings on the QF platform's
 * generic MCU path (docs/specs/head-unit-audio-eq.md; frame layouts in
 * docs/head-units/k706.md, "Sound settings on the generic path").
 *
 * One method, `sendFrame{frame: byte[]}`, which hands the frame to
 * `mcu_service` RPC_SetEQData (transaction 18) through the firmware's own
 * `android.qf.mcu.McuManager`, exactly as the vendor Sound app does. Only
 * Cart Dash's two frames are accepted ([problem]): `0x80` EQ (12 bytes,
 * nibbles 0..12, Q bits 0, preset byte 0) and `0x81` balance/fader/loudness
 * (4 bytes, 0..24, 0..24, 0/1). Anything else is refused before the MCU
 * service is touched, so this is never a raw-MCU pipe. Returns true when
 * the call went out, false when McuManager is unreachable.
 */
class QfAudioChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    companion object {
        const val TAG = "cartdash.qfaudio"
        private const val CMD_EQ = 0x80
        private const val CMD_BALANCE = 0x81

        /** Why [f] may not be sent, or null (same rule as qf_audio.dart). */
        fun problem(f: ByteArray): String? {
            if (f.isEmpty()) return "empty frame"
            val b = { i: Int -> f[i].toInt() and 0xFF }
            return when (b(0)) {
                CMD_EQ -> when {
                    f.size != 12 -> "EQ frame must be 12 bytes"
                    (1..8).any { (b(it) and 0x0F) > 12 || (b(it) shr 4) > 12 } -> "EQ gain out of range"
                    b(9) != 0 || b(10) != 0 -> "Q bits must be 0"
                    b(11) != 0 -> "preset byte must be 0 (User)"
                    else -> null
                }
                CMD_BALANCE -> when {
                    f.size != 4 -> "balance frame must be 4 bytes"
                    b(1) > 24 || b(2) > 24 -> "balance/fader out of range"
                    b(3) > 1 -> "loudness must be 0 or 1"
                    else -> null
                }
                else -> "command 0x%02x is not allowed".format(b(0))
            }
        }
    }

    init {
        MethodChannel(messenger, "cartdash/qfaudio").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "sendFrame" -> {
                val f = call.argument<ByteArray>("frame")
                val why = if (f == null) "frame is required" else problem(f)
                if (why != null) {
                    result.error("qfaudio", why, null)
                    return
                }
                result.success(send(f!!))
            }
            else -> result.notImplemented()
        }
    }

    private var manager: Any? = null
    private var setEq: Method? = null
    private var failed = false

    private fun send(frame: ByteArray): Boolean {
        if (failed) return false
        return try {
            if (manager == null) {
                QfHiddenApi.open()
                val m = context.applicationContext.getSystemService("mcu_service")
                    ?: throw IllegalStateException("no mcu_service")
                setEq = m.javaClass.getMethod("RPC_SetEQData", ByteArray::class.java)
                manager = m
            }
            setEq!!.invoke(manager, frame)
            true
        } catch (t: Throwable) {
            Log.w(TAG, "RPC_SetEQData unavailable", t)
            if (manager == null) failed = true
            false
        }
    }
}
