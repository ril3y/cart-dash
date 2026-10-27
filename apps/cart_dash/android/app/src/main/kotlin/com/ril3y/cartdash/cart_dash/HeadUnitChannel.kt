package com.ril3y.cartdash.cart_dash

import android.content.Context
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * `cartdash/headunit`: who this head unit is, for the Dart side's HeadUnit
 * auto-detect (lib/src/head_unit/resolver.dart). One read-only method,
 * `identity`, returning `{sdkInt, props: {key: value}, services: [..],
 * packages: [..]}`: a fixed list of system properties (unset ones left out),
 * which of a fixed list of system services and packages exist. Nothing is
 * ever written or called.
 */
class HeadUnitChannel(context: Context, messenger: BinaryMessenger) {

    private val app = context.applicationContext

    private companion object {
        /** The properties detection (and Settings › About) may look at. */
        val PROPS = listOf(
            "ro.product.model",
            "ro.product.brand",
            "ro.product.manufacturer",
            "ro.build.fingerprint",
            "ro.build.display.id",
            "ro.board.platform",
            "ro.boot.hardware.revision",
            "ro.qf.platform",
            "persist.sys.qf.product.name",
            "persist.sys.qf.mcu.version",
        )

        /** Vendor platform services (QF: the MCU behind volume/EQ/ACC). */
        val SERVICES = listOf("mcu_service")

        /** Vendor platform packages (QF: the framework app that serves them). */
        val PACKAGES = listOf("com.qf.framework")
    }

    init {
        MethodChannel(messenger, "cartdash/headunit").setMethodCallHandler { call, result ->
            when (call.method) {
                "identity" -> result.success(
                    mapOf(
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "props" to PROPS.mapNotNull { k -> SysProps.get(k)?.let { k to it } }.toMap(),
                        "services" to SERVICES.filter(HiddenServices::has),
                        "packages" to PACKAGES.filter(app::hasPackage),
                    )
                )
                else -> result.notImplemented()
            }
        }
    }
}
