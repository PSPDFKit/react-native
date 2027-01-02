package com.pspdfkit.react.helper

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RequestedAnnotationsTest {
    @Test
    fun `a request without a name does not match unnamed annotations`() {
        for (request in listOf(mapOf("uuid" to "a"), mapOf("uuid" to "a", "name" to null))) {
            val requested = RequestedAnnotations(listOf(request))
            assertTrue(requested.contains("a", null))
            assertFalse(requested.contains("b", null))
        }
    }

    @Test
    fun `an empty name does not match annotations with an empty name`() {
        val requested = RequestedAnnotations(listOf(mapOf("uuid" to "a", "name" to "")))
        assertTrue(requested.contains("a", ""))
        assertFalse(requested.contains("b", ""))
        assertFalse(requested.contains("b", null))
    }

    @Test
    fun `a request without identifiers matches nothing`() {
        for (request in listOf(emptyList(), listOf(mapOf("type" to "pspdfkit/ink", "pageIndex" to 0.0)))) {
            val requested = RequestedAnnotations(request)
            assertFalse(requested.contains("a", "first"))
            assertFalse(requested.contains("a", null))
        }
    }

    @Test
    fun `identifiers that are not strings match nothing`() {
        val requested = RequestedAnnotations(listOf(mapOf("uuid" to 1.0, "name" to true)))
        assertFalse(requested.contains("1.0", "true"))
        assertFalse(requested.contains("a", null))
    }

    @Test
    fun `uuid and name each match on their own`() {
        val requested = RequestedAnnotations(listOf(mapOf("uuid" to "a", "name" to "second"), mapOf("name" to "third")))
        assertTrue(requested.contains("a", "first"))
        assertTrue(requested.contains("b", "second"))
        assertTrue(requested.contains("c", "third"))
        assertFalse(requested.contains("second", "a"))
    }
}
