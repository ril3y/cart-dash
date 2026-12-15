package com.ril3y.cartdash.cart_dash

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.hardware.usb.UsbRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import androidx.annotation.RequiresApi
import java.nio.ByteBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeoutException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * `cartdash/usb`: USB serial ports for the relay box (CDC-ACM) and the
 * controller cable (FTDI FT232), with the Dart side in packages/cart_usb.
 *
 * Replaces the usb_serial plugin and felHR85 UsbSerial 6.1.0, whose
 * `USB_TIMEOUT = 0` let a bulk write or control transfer wait forever in the
 * kernel when the relay box stopped taking data (K706, 2026-10-28: a thread in
 * D state in usb_start_wait_urb, an ANR, a process Android could not kill),
 * and which ran setDTR/setRTS/close on the main thread.
 *
 * Rules here:
 * - **Every transfer has a finite timeout** (`bulkTransfer`/`controlTransfer`
 *   never get 0), so no thread can be stuck in the kernel for longer than it.
 *   The one exception is the reader's queued IN read: it stays queued while
 *   the line is quiet, and its thread wakes every [READ_MS] (a timed wait,
 *   not a cancel; see [Port.queuedReadLoop]).
 * - **No USB I/O on the main thread.** Each port has its own I/O thread
 *   (control transfers and writes, in order) and its own reader thread; close
 *   runs on a worker thread. The main thread only dispatches and posts
 *   results.
 * - A failed or timed-out write or control transfer fails the call; the Dart
 *   side then closes the port and its owner reconnects.
 * - **USB permission is asked one device at a time, and never waited on
 *   forever.** At boot the relay box and the controller cable both need it at
 *   once; on the K706 (2026-10-31) one of two concurrent requests got no
 *   answer at all, the old code never asked again for that device, and the
 *   controller stayed "Lost" until the cable was replugged. Now an unanswered
 *   request is given up after [PERMISSION_WAIT_MS] (its opens answer null, so
 *   the owner retries and asks again), and the next device is asked only once
 *   the current one has an answer.
 * - Lines are only ever changed when Dart asks (the relay box's
 *   `dtrHighRtsLow` discipline lives in Dart); open touches neither DTR nor
 *   RTS, and CDC refuses a 1200-baud line coding (it reboots an ESP32-S3 into
 *   its ROM loader).
 *
 * Methods: `devices` -> [{id, vid, pid, product}]; `open {id, kind: cdc|ftdi,
 * controlMs}` -> handle (null: refused); `lineCoding {h, baud}`; `lines {h,
 * dtr?, rts?}`; `write {h, data, timeoutMs}`; `close {h}`; `reset {h}` -> 0 or
 * -errno (a USB port reset, then the port is closed).
 * Events (`cartdash/usb/events`): {t: data, h, b}, {t: closed, h, why},
 * {t: attach|detach, id}.
 */
class UsbChannel(private val context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val manager = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val main = Handler(Looper.getMainLooper())
    // Opens and releases: off the main thread, and never queued behind a
    // release that is waiting out a transfer timeout.
    private val worker: ExecutorService = Executors.newCachedThreadPool { r ->
        Thread(r, "usb-open-close").apply { isDaemon = true }
    }
    private val ports = HashMap<Int, Port>()
    private val nextHandle = AtomicInteger(1)
    private var sink: EventChannel.EventSink? = null
    // Opens waiting for a device's USB permission, by device id, in the
    // order asked; [asking] is the one request out with Android right now.
    private val asks = LinkedHashMap<Int, PermissionAsk>()
    private var asking: PermissionAsk? = null

    private class PermissionAsk(val device: UsbDevice) {
        val waiters = mutableListOf<() -> Unit>()
    }

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, intent: Intent) {
            @Suppress("DEPRECATION")
            val device = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE)
            when (intent.action) {
                UsbManager.ACTION_USB_DEVICE_ATTACHED ->
                    device?.let { emit(mapOf("t" to "attach", "id" to it.deviceId)) }
                UsbManager.ACTION_USB_DEVICE_DETACHED -> device?.let { d ->
                    for (p in ports.values.filter { it.device.deviceId == d.deviceId }) {
                        closePort(p, "detached")
                    }
                    asks[d.deviceId]?.let { finishAsk(it) }
                    emit(mapOf("t" to "detach", "id" to d.deviceId))
                }
                ACTION_PERMISSION -> device?.let { d ->
                    val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                    Log.i(TAG, "USB permission for ${d.deviceName}: " +
                        if (granted) "granted" else "refused")
                    asks[d.deviceId]?.let { finishAsk(it) }
                }
            }
        }
    }

    init {
        MethodChannel(messenger, "cartdash/usb").setMethodCallHandler(this)
        EventChannel(messenger, "cartdash/usb/events").setStreamHandler(this)
        context.registerReceiver(receiver, IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
            addAction(ACTION_PERMISSION)
        })
    }

    /** The engine is going away: release every port (never block here). */
    fun dispose() {
        for (p in ports.values.toList()) closePort(p, "app closing")
        try {
            context.unregisterReceiver(receiver)
        } catch (_: IllegalArgumentException) {
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    private fun emit(event: Map<String, Any?>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            sink?.success(event)
        } else {
            main.post { sink?.success(event) }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "devices" -> result.success(devices())
            "open" -> open(
                call.argument<Int>("id") ?: -1,
                call.argument<String>("kind") ?: "cdc",
                call.argument<Int>("controlMs") ?: 500,
                result,
            )
            else -> {
                val p = ports[call.argument<Int>("h") ?: -1]
                if (p == null) {
                    if (call.method == "close") {
                        // Still being released: answer when it is.
                        val waiting = releasing[call.argument<Int>("h") ?: -1]
                        if (waiting != null) waiting.add(result) else result.success(null)
                    } else {
                        result.error("closed", "port not open", null)
                    }
                    return
                }
                when (call.method) {
                    "lineCoding" -> p.io(result) { p.lineCoding(call.argument<Int>("baud") ?: 0) }
                    "lines" -> p.io(result) {
                        p.lines(call.argument<Boolean>("dtr"), call.argument<Boolean>("rts"))
                    }
                    "write" -> {
                        val data = call.argument<ByteArray>("data") ?: ByteArray(0)
                        val ms = (call.argument<Int>("timeoutMs") ?: 1000).coerceIn(50, 10_000)
                        p.io(result) { p.write(data, ms) }
                    }
                    // Answered once the device is released, not before.
                    "close" -> closePort(p, "closed", result)
                    "reset" -> resetPort(p, result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun devices(): List<Map<String, Any?>> = manager.deviceList.values.map { d ->
        val product = try {
            d.productName
        } catch (_: SecurityException) {
            null
        }
        val serial = visibleUsbSerial(
            hasPermission = { manager.hasPermission(d) },
            readSerial = { d.serialNumber },
        )
        // Interface classes need no permission (the product name does): they
        // tell the relay box from the ESP32-S3 ROM loader (which adds a
        // vendor-class JTAG interface) before the permission is granted.
        val classes = (0 until d.interfaceCount).map { d.getInterface(it).interfaceClass }
        mapOf("id" to d.deviceId, "vid" to d.vendorId, "pid" to d.productId,
            "product" to product, "serial" to serial, "classes" to classes)
    }

    private fun open(id: Int, kind: String, controlMs: Int, result: MethodChannel.Result) {
        val device = manager.deviceList.values.firstOrNull { it.deviceId == id }
        if (device == null) {
            result.success(null)
            return
        }
        val go = {
            if (!manager.hasPermission(device)) {
                result.success(null)
            } else if (manager.deviceList.values.none { it.deviceId == device.deviceId }) {
                // Unplugged while the permission was being asked.
                result.success(null)
            } else {
                // Opening and claiming touch the device: off the main thread.
                worker.execute {
                    val p = try {
                        Port.open(this, manager, device, kind, nextHandle.getAndIncrement(),
                            controlMs.coerceIn(50, 5_000))
                    } catch (e: Exception) {
                        Log.w(TAG, "open ${device.deviceName} failed", e)
                        null
                    }
                    main.post {
                        if (p != null) {
                            ports[p.handle] = p
                            p.startReading()
                        }
                        result.success(p?.handle)
                    }
                }
            }
        }
        if (manager.hasPermission(device)) {
            go()
            return
        }
        asks.getOrPut(device.deviceId) { PermissionAsk(device) }.waiters.add(go)
        nextAsk()
    }

    /** Sends the next permission request, if none is out (main thread). */
    private fun nextAsk() {
        if (asking != null) return
        val ask = asks.values.firstOrNull() ?: return
        asking = ask
        val d = ask.device
        Log.i(TAG, "asking USB permission for ${d.deviceName} " +
            "(%04x:%04x)".format(d.vendorId, d.productId))
        val intent = Intent(ACTION_PERMISSION).setPackage(context.packageName)
        val pi = PendingIntent.getBroadcast(context, d.deviceId, intent,
            PendingIntent.FLAG_UPDATE_CURRENT)
        try {
            manager.requestPermission(d, pi)
        } catch (e: Exception) {
            Log.w(TAG, "USB permission request for ${d.deviceName} failed", e)
            finishAsk(ask)
            return
        }
        main.postDelayed({
            if (asking === ask) {
                Log.w(TAG, "no answer to the USB permission request for ${d.deviceName} " +
                    "in ${PERMISSION_WAIT_MS / 1000} s; the next open asks again")
                finishAsk(ask)
            }
        }, PERMISSION_WAIT_MS)
    }

    /** Answers [ask]'s opens (each checks the permission itself: null when
     *  still not granted) and moves on to the next device (main thread). */
    private fun finishAsk(ask: PermissionAsk) {
        if (asks[ask.device.deviceId] === ask) asks.remove(ask.device.deviceId)
        if (asking === ask) asking = null
        ask.waiters.forEach { it() }
        ask.waiters.clear()
        nextAsk()
    }

    /** Ends [p] now for Dart, and releases the device on a worker thread. */
    /**
     * Ports stopped but not yet released (main thread only), with the close
     * calls waiting on each: a close answers when its device is free, so a
     * port the owner believes closed really is.
     */
    private val releasing = HashMap<Int, MutableList<MethodChannel.Result>>()

    private fun closePort(p: Port, why: String, result: MethodChannel.Result? = null) {
        if (ports.remove(p.handle) == null) {
            result?.success(null)
            return
        }
        // Only the unusual closes (a detach, the app closing): the owner's
        // own closes come every few seconds while the key is off.
        if (why != "closed") Log.i(TAG, "port ${p.handle} (${p.device.deviceName}): $why")
        p.stop()
        emit(mapOf("t" to "closed", "h" to p.handle, "why" to why))
        val waiting = mutableListOf<MethodChannel.Result>()
        if (result != null) waiting.add(result)
        releasing[p.handle] = waiting
        worker.execute {
            p.release()
            main.post { releasing.remove(p.handle)?.forEach { it.success(null) } }
        }
    }

    /**
     * A USB port reset of [p]'s device (`USBDEVFS_RESET`, [UsbReset]), then
     * the port is closed (`why: usb reset`): the reset drops every interface
     * claim, so the owner reopens. Answers 0 or a negative errno. The
     * device re-enumerates in place and its firmware keeps running (the
     * relay box keeps its relays).
     */
    private fun resetPort(p: Port, result: MethodChannel.Result) {
        if (ports.remove(p.handle) == null) {
            result.success(-1)
            return
        }
        p.stop()
        releasing[p.handle] = mutableListOf()
        worker.execute {
            var rc = -1
            p.release {
                rc = try {
                    UsbReset.reset(it)
                } catch (e: Throwable) {
                    Log.w(TAG, "USB reset of ${p.device.deviceName} failed", e)
                    -1
                }
            }
            Log.i(TAG, "port ${p.handle} (${p.device.deviceName}): USB reset rc=$rc")
            main.post {
                emit(mapOf("t" to "closed", "h" to p.handle, "why" to "usb reset"))
                releasing.remove(p.handle)?.forEach { it.success(null) }
                result.success(rc)
            }
        }
    }

    internal fun data(p: Port, bytes: ByteArray) =
        emit(mapOf("t" to "data", "h" to p.handle, "b" to bytes))

    internal fun post(r: () -> Unit) {
        main.post(r)
    }

    /** One claimed device: an I/O thread, a reader thread. */
    internal class Port private constructor(
        private val channel: UsbChannel,
        val device: UsbDevice,
        val handle: Int,
        private val conn: UsbDeviceConnection,
        private val claimed: List<UsbInterface>,
        private val inEp: UsbEndpoint,
        private val outEp: UsbEndpoint,
        private val ftdi: Boolean,
        private val controlIndex: Int,
        private val controlMs: Int,
    ) {
        private val ioThread: ExecutorService = Executors.newSingleThreadExecutor { r ->
            Thread(r, "usb-io-$handle").apply { isDaemon = true }
        }
        @Volatile private var stopped = false
        private var reader: Thread? = null
        private var dtr = false
        private var rts = false

        /** Runs [work] on the I/O thread; the result goes back on main. */
        fun io(result: MethodChannel.Result, work: () -> Unit) {
            try {
                ioThread.execute {
                    val error = try {
                        if (stopped) throw UsbFailure("closed", "port closed")
                        work()
                        null
                    } catch (e: UsbFailure) {
                        e
                    } catch (e: Exception) {
                        UsbFailure("io", e.toString())
                    }
                    channel.post {
                        if (error == null) result.success(null)
                        else result.error(error.code, error.message, null)
                    }
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                result.error("closed", "port closed", null)
            }
        }

        fun lineCoding(baud: Int) {
            if (baud <= 0) throw UsbFailure("io", "bad baud $baud")
            if (ftdi) {
                val (value, index) = ftdiBaud(baud)
                ftdiControl(SIO_SET_BAUD_RATE, value, index)
                ftdiControl(SIO_SET_DATA, 8, 0) // 8N1
            } else {
                if (baud == 1200) throw UsbFailure("io", "1200 baud reboots the box")
                val b = byteArrayOf(
                    (baud and 0xff).toByte(), (baud shr 8 and 0xff).toByte(),
                    (baud shr 16 and 0xff).toByte(), (baud shr 24 and 0xff).toByte(),
                    0, 0, 8,
                )
                control(0x21, CDC_SET_LINE_CODING, 0, controlIndex, b)
            }
        }

        fun lines(newDtr: Boolean?, newRts: Boolean?) {
            if (ftdi) {
                newDtr?.let { ftdiControl(SIO_MODEM_CTRL, if (it) 0x0101 else 0x0100, 0) }
                newRts?.let { ftdiControl(SIO_MODEM_CTRL, if (it) 0x0202 else 0x0200, 0) }
            } else {
                val d = newDtr ?: dtr
                val r = newRts ?: rts
                control(0x21, CDC_SET_CONTROL_LINE_STATE, (if (d) 1 else 0) or (if (r) 2 else 0),
                    controlIndex, null)
            }
            newDtr?.let { dtr = it }
            newRts?.let { rts = it }
        }

        fun write(data: ByteArray, timeoutMs: Int) {
            var off = 0
            while (off < data.size && !stopped) {
                val n = minOf(data.size - off, outEp.maxPacketSize.coerceAtLeast(64) * 8)
                val sent = conn.bulkTransfer(outEp, data, off, n, timeoutMs)
                if (sent <= 0) {
                    throw UsbFailure("timeout", "bulk write got no answer in $timeoutMs ms")
                }
                off += sent
            }
            if (off < data.size) throw UsbFailure("closed", "port closed")
        }

        private fun control(type: Int, request: Int, value: Int, index: Int, data: ByteArray?) {
            val n = conn.controlTransfer(type, request, value, index, data, data?.size ?: 0,
                controlMs)
            if (n < 0) throw UsbFailure("timeout", "control 0x${request.toString(16)} failed")
        }

        private fun ftdiControl(request: Int, value: Int, index: Int) =
            control(0x40, request, value, index, null)

        fun startReading() {
            reader = Thread({ readLoop() }, "usb-read-$handle").apply {
                isDaemon = true
                start()
            }
        }

        private fun readLoop() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) queuedReadLoop() else pollingReadLoop()
        }

        /**
         * One IN read always queued in the kernel; [READ_MS] is only how often
         * the thread looks at [stopped]. A quiet line leaves the read queued:
         * nothing is cancelled. The old loop's `bulkTransfer(.., READ_MS)`
         * cancelled a read every 200 ms on an idle box (~18,000 an hour), and
         * each cancel made the K706's USB host (musb-hdrc, DMA) abort a
         * transfer ("dma interrupt clear channel" in dmesg every 204 ms, gone
         * while the app was paused). 45 to 70 minutes in, the box's input
         * stopped coming through until the head unit restarted (2026-11-23
         * and 24: a box reboot did not help; the controller cable, whose
         * reads always return data, never stopped).
         */
        @RequiresApi(Build.VERSION_CODES.O)
        private fun queuedReadLoop() {
            val size = inEp.maxPacketSize.coerceAtLeast(64)
            val buf = ByteBuffer.allocate(size * 4)
            val req = UsbRequest()
            if (!req.initialize(conn, inEp)) {
                pollingReadLoop()
                return
            }
            var queued = false
            try {
                while (!stopped) {
                    if (!queued) {
                        buf.clear()
                        if (!req.queue(buf)) {
                            SystemClock.sleep(20)
                            continue
                        }
                        queued = true
                    }
                    val done = try {
                        conn.requestWait(READ_MS.toLong())
                    } catch (_: TimeoutException) {
                        continue // quiet line: the read stays queued
                    }
                    if (stopped) break
                    if (done == null) {
                        // The wait failed (device gone, port closing): drop the
                        // read and don't spin.
                        req.cancel()
                        queued = false
                        SystemClock.sleep(20)
                        continue
                    }
                    queued = false
                    val n = buf.position()
                    if (n <= 0) continue
                    val raw = ByteArray(n)
                    buf.flip()
                    buf.get(raw)
                    val bytes = if (ftdi) stripFtdiStatus(raw, n, size) else raw
                    if (bytes.isNotEmpty()) channel.data(this, bytes)
                }
            } finally {
                if (queued) {
                    // The one cancel, at close; reap it so the request is free.
                    req.cancel()
                    try {
                        conn.requestWait(READ_MS.toLong())
                    } catch (_: Exception) {
                    }
                }
                req.close()
            }
        }

        /** Before Android 8 there is no timed wait on a queued read. */
        private fun pollingReadLoop() {
            val size = inEp.maxPacketSize.coerceAtLeast(64)
            val buf = ByteArray(size * 4)
            while (!stopped) {
                val t0 = SystemClock.uptimeMillis()
                val n = conn.bulkTransfer(inEp, buf, buf.size, READ_MS)
                if (stopped) break
                if (n > 0) {
                    val bytes = if (ftdi) stripFtdiStatus(buf, n, size) else buf.copyOf(n)
                    if (bytes.isNotEmpty()) channel.data(this, bytes)
                } else if (SystemClock.uptimeMillis() - t0 < READ_MS / 2) {
                    // An immediate failure (not a quiet line): don't spin.
                    SystemClock.sleep(20)
                }
            }
        }

        /** Stops both threads taking new work (main thread; never blocks). */
        fun stop() {
            stopped = true
            ioThread.shutdown()
        }

        /** Waits out the threads (each bounded by its transfer timeout), runs
         *  [beforeClose] with the connection's file descriptor (the USB
         *  reset), then releases the device. Worker thread only. */
        fun release(beforeClose: ((Int) -> Unit)? = null) {
            try {
                reader?.join((READ_MS * 3).toLong())
                ioThread.awaitTermination(15, TimeUnit.SECONDS)
            } catch (_: InterruptedException) {
            }
            try {
                beforeClose?.invoke(conn.fileDescriptor)
                for (i in claimed) {
                    try {
                        conn.releaseInterface(i)
                    } catch (_: Exception) {
                    }
                }
            } finally {
                // Always reached: a waiting close is told only after this.
                conn.close()
            }
        }

        companion object {
            fun open(
                channel: UsbChannel,
                manager: UsbManager,
                device: UsbDevice,
                kind: String,
                handle: Int,
                controlMs: Int,
            ): Port? {
                val conn = manager.openDevice(device) ?: return null
                try {
                    val ftdi = kind == "ftdi"
                    val claimed = mutableListOf<UsbInterface>()
                    var data: UsbInterface? = null
                    var controlIndex = 0
                    for (i in 0 until device.interfaceCount) {
                        val itf = device.getInterface(i)
                        if (ftdi) {
                            if (data == null) data = itf
                        } else if (itf.interfaceClass == UsbConstants.USB_CLASS_COMM) {
                            controlIndex = itf.id
                            if (conn.claimInterface(itf, true)) claimed.add(itf)
                        } else if (itf.interfaceClass == UsbConstants.USB_CLASS_CDC_DATA &&
                            data == null) {
                            data = itf
                        }
                    }
                    if (data == null || !conn.claimInterface(data, true)) {
                        throw UsbFailure("io", "no data interface to claim")
                    }
                    claimed.add(data)
                    var inEp: UsbEndpoint? = null
                    var outEp: UsbEndpoint? = null
                    for (e in 0 until data.endpointCount) {
                        val ep = data.getEndpoint(e)
                        if (ep.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
                        if (ep.direction == UsbConstants.USB_DIR_IN) inEp = ep else outEp = ep
                    }
                    if (inEp == null || outEp == null) throw UsbFailure("io", "no bulk endpoints")
                    val p = Port(channel, device, handle, conn, claimed, inEp, outEp, ftdi,
                        controlIndex, controlMs)
                    if (ftdi) {
                        // Reset, no flow control; the line coding and lines
                        // come from Dart.
                        p.ftdiControl(SIO_RESET, 0, 0)
                        p.ftdiControl(SIO_SET_FLOW_CTRL, 0, 0)
                    }
                    return p
                } catch (e: Exception) {
                    conn.close()
                    throw e
                }
            }

            /** FT232R/BM: the divisor of 3 MHz in eighths, as (wValue, wIndex):
             *  the whole part and the fraction code's low 2 bits in wValue, its
             *  high bit in wIndex (38400 -> 0xC04E, 0). */
            fun ftdiBaud(baud: Int): Pair<Int, Int> {
                val div8 = (3_000_000 * 8 + baud / 2) / baud
                val whole = div8 / 8
                val frac = intArrayOf(0, 3, 2, 4, 1, 5, 6, 7)[div8 % 8]
                return Pair((whole and 0x3fff) or ((frac and 0x3) shl 14), frac shr 2)
            }

            /** Drops the 2 modem-status bytes at the start of each packet. */
            fun stripFtdiStatus(buf: ByteArray, n: Int, packet: Int): ByteArray {
                val out = java.io.ByteArrayOutputStream(n)
                var off = 0
                while (off < n) {
                    val end = minOf(off + packet, n)
                    if (end - off > 2) out.write(buf, off + 2, end - off - 2)
                    off = end
                }
                return out.toByteArray()
            }
        }
    }

    internal class UsbFailure(val code: String, message: String) : Exception(message)

    companion object {
        private const val TAG = "CartUsb"
        private const val ACTION_PERMISSION = "com.ril3y.cartdash.USB_PERMISSION"
        private const val READ_MS = 200
        private const val PERMISSION_WAIT_MS = 20_000L
        private const val CDC_SET_LINE_CODING = 0x20
        private const val CDC_SET_CONTROL_LINE_STATE = 0x22
        private const val SIO_RESET = 0
        private const val SIO_MODEM_CTRL = 1
        private const val SIO_SET_FLOW_CTRL = 2
        private const val SIO_SET_BAUD_RATE = 3
        private const val SIO_SET_DATA = 4
    }
}
