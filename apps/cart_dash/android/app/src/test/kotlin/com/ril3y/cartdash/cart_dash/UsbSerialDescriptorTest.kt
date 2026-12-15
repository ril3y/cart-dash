package com.ril3y.cartdash.cart_dash

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class UsbSerialDescriptorTest {
    @Test
    fun alreadyPermittedDeviceSuppliesItsSerial() {
        assertEquals("FT42", visibleUsbSerial({ true }, { "FT42" }))
        assertNull(visibleUsbSerial({ true }, { " " }))
    }

    @Test
    fun missingPermissionDoesNotTouchTheDescriptor() {
        assertNull(visibleUsbSerial({ false }, { error("read without permission") }))
    }

    @Test
    fun permissionLostWhileEnumeratingLeavesSerialUnknown() {
        assertNull(visibleUsbSerial({ true }, { throw SecurityException("device detached") }))
    }
}
