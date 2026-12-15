package com.ril3y.cartdash.cart_dash

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.GnssStatus
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.SystemClock
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/** The live GPS keys expire five seconds after observation, including time asleep. */
internal fun liveFixAgeMs(observedNanos: Long, nowNanos: Long): Long? {
    if (observedNanos <= 0 || observedNanos > nowNanos) return null
    val ageMs = (nowNanos - observedNanos) / 1_000_000L
    return ageMs.takeIf { it < 5_000L }
}

/**
 * `cartdash/location`: the head unit's own GPS receiver, straight from
 * Android's LocationManager (GPS_PROVIDER, one fix a second), plus the
 * satellite count from GnssStatus. Standard Android, so it works the same on
 * any Android head unit.
 *
 * Replaces the geolocator plugin's position stream, whose location service
 * kept dropping its request on the K706 (Android showed the app's GPS request
 * active for 6 of 62 minutes while the receiver had an 11-satellite fix).
 * Here the request lives in the app process for as long as Dart listens.
 *
 * The listen argument is the head unit's setting: `{rerequestAfterMs: n}`
 * turns on the watchdog below (the K706 passes 10000); null or 0 makes one
 * plain request (any other Android unit).
 *
 * Events are maps: `{type: fix, lat, lon, speed?, bearing?, accuracy?,
 * altitude?, time, ageMs}`, `{type: sats, used, visible}`, `{type: lost}`,
 * `{type: error, message}`.
 */
class LocationChannel(context: Context, messenger: BinaryMessenger) :
    EventChannel.StreamHandler {

    private val app = context.applicationContext
    private val lm = app.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var lastFixNanos = 0L
    private var active = false // permission and receiver checked
    private var staleMs = 0L // 0 = no watchdog

    // The K706 location service has been seen dropping the app's request
    // right after a start (Android then shows it inactive with no
    // removeUpdates from us), so while Dart listens, a request that has
    // delivered nothing for [staleMs] (10 s there) is made again. Indoors,
    // with no fix at all, that is one cheap re-request every 10 s.
    private val watchdog = object : Runnable {
        override fun run() {
            if (sink == null || staleMs <= 0) return
            if (SystemClock.elapsedRealtime() - lastFixNanos / 1_000_000L > staleMs) request()
            main.postDelayed(this, staleMs)
        }
    }

    private val listener = object : LocationListener {
        override fun onLocationChanged(l: Location) {
            val nowNanos = SystemClock.elapsedRealtimeNanos()
            val ageMs = liveFixAgeMs(l.elapsedRealtimeNanos, nowNanos) ?: return
            lastFixNanos = l.elapsedRealtimeNanos
            sink?.success(
                mapOf(
                    "type" to "fix",
                    "lat" to l.latitude,
                    "lon" to l.longitude,
                    "speed" to (if (l.hasSpeed()) l.speed.toDouble() else null),
                    "bearing" to (if (l.hasBearing()) l.bearing.toDouble() else null),
                    "accuracy" to (if (l.hasAccuracy()) l.accuracy.toDouble() else null),
                    "altitude" to (if (l.hasAltitude()) l.altitude else null),
                    "time" to l.time,
                    "ageMs" to ageMs,
                )
            )
        }

        override fun onProviderDisabled(provider: String) {
            sink?.success(mapOf("type" to "lost"))
        }

        override fun onProviderEnabled(provider: String) {}

        // Abstract (no default) before API 30, and the head unit runs API 28.
        @Suppress("OVERRIDE_DEPRECATION")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    }

    private val gnss = object : GnssStatus.Callback() {
        override fun onSatelliteStatusChanged(status: GnssStatus) {
            var used = 0
            for (i in 0 until status.satelliteCount) if (status.usedInFix(i)) used++
            sink?.success(
                mapOf("type" to "sats", "used" to used, "visible" to status.satelliteCount)
            )
        }

        override fun onStopped() {
            sink?.success(mapOf("type" to "lost"))
        }
    }

    private companion object {
        const val TAG = "CartDashGps"
    }

    init {
        EventChannel(messenger, "cartdash/location").setStreamHandler(this)
    }

    @SuppressLint("MissingPermission") // checked just below
    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        staleMs = ((arguments as? Map<*, *>)?.get("rerequestAfterMs") as? Number)
            ?.toLong()?.coerceAtLeast(0L) ?: 0L
        Log.i(TAG, "listen (re-request after $staleMs ms)")
        sink = events
        if (app.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            events.success(mapOf("type" to "error", "message" to "location permission denied"))
            return
        }
        if (!lm.allProviders.contains(LocationManager.GPS_PROVIDER)) {
            events.success(mapOf("type" to "error", "message" to "no GPS receiver"))
            return
        }
        active = true
        request()
        lm.getLastKnownLocation(LocationManager.GPS_PROVIDER)?.let(listener::onLocationChanged)
        main.removeCallbacks(watchdog)
        if (staleMs > 0) main.postDelayed(watchdog, staleMs)
    }

    /** The activity came back to the front: request again if the unit asked for it. */
    fun resumed() {
        if (!active) return
        // Dart timers may not have advanced while the head unit slept.
        if (lastFixNanos > 0 && liveFixAgeMs(lastFixNanos, SystemClock.elapsedRealtimeNanos()) == null) {
            sink?.success(mapOf("type" to "lost"))
        }
        if (staleMs > 0) request()
    }

    /** (Re)registers the GPS request and the satellite callback. */
    @SuppressLint("MissingPermission") // onListen checked it
    fun request() {
        val events = sink ?: return
        if (!active) return
        try {
            lm.removeUpdates(listener)
            lm.unregisterGnssStatusCallback(gnss)
            lm.requestLocationUpdates(
                LocationManager.GPS_PROVIDER, 1000L, 0f, listener, Looper.getMainLooper()
            )
            lm.registerGnssStatusCallback(gnss, main)
        } catch (e: Exception) {
            events.success(mapOf("type" to "error", "message" to (e.message ?: e.toString())))
        }
    }

    override fun onCancel(arguments: Any?) {
        Log.i(TAG, "cancel")
        main.removeCallbacks(watchdog)
        active = false
        lastFixNanos = 0L
        lm.removeUpdates(listener)
        lm.unregisterGnssStatusCallback(gnss)
        sink = null
    }
}
