package com.ril3y.cartdash.cart_dash

/**
 * A USB port reset (`USBDEVFS_RESET`) on a device the app has open, by the
 * file descriptor of its `UsbDeviceConnection` (src/main/cpp/usb_reset.c).
 * The device re-enumerates in place and its firmware keeps running; every
 * interface claim on the old connection is gone, so the caller closes it.
 */
object UsbReset {
    init {
        System.loadLibrary("cartdash_usb")
    }

    /** 0, or a negative errno. */
    @JvmStatic
    external fun reset(fd: Int): Int
}
