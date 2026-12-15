package com.ril3y.cartdash.cart_dash

import org.junit.Assert.assertEquals
import org.junit.Test

class QfAccTest {
    @Test
    fun `listen edge and resume sample physical state and unknown is never off`() {
        var property: String? = "true"
        var changed: ((String?) -> Unit)? = null
        var opened = 0
        var closed = 0
        val source = QfAccObserver(
            read = { property },
            subscribe = { cb -> opened++; changed = cb; { closed++; Unit } }
        )
        val seen = mutableListOf<Boolean?>()
        source.refresh()
        assertEquals(0, opened)
        source.listen { seen.add(it) }
        property = "false"
        changed!!("com.qf.action.READY_GO_SLEEP_PRE")
        assertEquals(listOf(true), seen)
        changed!!("com.qf.action.ACC_OFF")
        property = "1"
        changed!!("com.qf.action.ACC_ON")
        source.refresh()
        property = null
        changed!!("com.qf.action.ACC_OFF")
        property = "unknown"
        source.refresh()
        property = "0"
        changed!!("com.qf.action.ACC_OFF")
        assertEquals(listOf(true, false, true, true, null, null, false), seen)
        assertEquals(1, opened)
        val late = changed!!
        source.stop()
        source.refresh()
        property = "true"
        source.listen { seen.add(it) }
        property = "false"
        late("com.qf.action.ACC_ON")
        assertEquals(true, seen.last())
        source.stop()
        source.stop()
        assertEquals(2, opened)
        assertEquals(2, closed)
    }

    @Test
    fun `a newer edge during the resume read wins`() {
        var changed: ((String?) -> Unit)? = null
        var inject = false
        var property = "true"
        val seen = mutableListOf<Boolean?>()
        val source = QfAccObserver({
            val snapshot = property
            if (inject) {
                inject = false
                property = "false"
                changed!!("com.qf.action.ACC_OFF")
            }
            snapshot
        }, { cb -> changed = cb; {} })
        source.listen { seen.add(it) }
        inject = true
        source.refresh()
        assertEquals(listOf(true, false), seen)
    }

    @Test
    fun `registration and property errors report unknown and can recover on resume`() {
        var canRegister = false
        var canRead = false
        val seen = mutableListOf<Boolean?>()
        val source = QfAccObserver(
            read = { if (!canRead) throw IllegalStateException("unavailable"); "1" },
            subscribe = { _ ->
                if (!canRegister) { throw SecurityException("unavailable") }
                val cancel: () -> Unit = {}
                cancel
            }
        )
        source.listen { seen.add(it) }
        canRegister = true
        source.refresh()
        canRead = true
        source.refresh()
        assertEquals(listOf(null, null, true), seen)
    }
}
