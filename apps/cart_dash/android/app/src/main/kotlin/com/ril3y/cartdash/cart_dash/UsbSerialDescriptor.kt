package com.ril3y.cartdash.cart_dash

/** Enumeration reads an already-permitted descriptor. Permission can disappear on detach. */
internal fun visibleUsbSerial(hasPermission: () -> Boolean, readSerial: () -> String?): String? =
    try {
        if (hasPermission()) readSerial()?.takeUnless { it.isBlank() } else null
    } catch (_: SecurityException) {
        null
    }
