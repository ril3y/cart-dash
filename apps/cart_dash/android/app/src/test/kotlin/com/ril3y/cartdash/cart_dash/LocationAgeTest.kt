package com.ril3y.cartdash.cart_dash

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LocationAgeTest {
    @Test
    fun `review 2026-12-14 (Codex probe) sleep and invalid timestamps cannot create a live fix`() {
        val observed = 10_000_000_000L
        assertEquals(0L, liveFixAgeMs(observed, observed))
        assertEquals(4_999L, liveFixAgeMs(observed, observed + 4_999_999_999L))
        assertNull(liveFixAgeMs(observed, observed + 5_000_000_000L))
        assertNull(liveFixAgeMs(observed, observed + 3_600_000_000_000L))
        assertNull(liveFixAgeMs(observed, observed - 1L))
        assertNull(liveFixAgeMs(0L, observed))
    }
}
