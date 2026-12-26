package dev.commy.app.tunnel

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.zip.DeflaterOutputStream

class RuleSetCandidateTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val name = "geosite-test"

    private fun stage(): File {
        val file = File(temp.newFolder("rule-sets"), "$name.srs.part")
        file.outputStream().use { output ->
            output.write(byteArrayOf(83, 82, 83, 4))
            DeflaterOutputStream(output).use { it.write(byteArrayOf(1, 0, -1)) }
        }
        return file
    }

    @Test
    fun `the core sees a single local list and no inbound or remote source`() {
        val file = stage()
        var calls = 0
        assertTrue(RuleSetCandidate.check(temp.root, name) { document ->
            calls++
            val config = JSONObject(document)
            assertEquals(1, config.length())
            val lists = config.getJSONObject("route").getJSONArray("rule_set")
            assertEquals(1, lists.length())
            val item = lists.getJSONObject(0)
            assertEquals("local", item.getString("type"))
            assertEquals("binary", item.getString("format"))
            assertEquals(file.canonicalPath, item.getString("path"))
            assertFalse(item.has("url"))
        })
        assertEquals(1, calls)
    }

    @Test
    fun `an unparseable rule is rejected even in a valid archive`() {
        stage()
        assertFalse(RuleSetCandidate.check(temp.root, name) { error("invalid rules") })
    }

    @Test
    fun `truncation unsupported versions and trailing bytes are rejected before parsing`() {
        val file = stage()
        val bytes = file.readBytes()
        for (invalid in listOf(
            bytes.dropLast(1).toByteArray(),
            bytes.copyOf().apply { set(3, 5) },
            bytes.copyOf().apply { set(0, 0) },
            bytes + 0.toByte(),
            "upstream unavailable".toByteArray(),
        )) {
            file.writeBytes(invalid)
            assertFalse(RuleSetCandidate.check(temp.root, name) { throw AssertionError("unexpected parse") })
        }
    }

    @Test
    fun `a missing or invalid name does not reach the core`() {
        stage()
        for (tag in listOf("missing", ".", "other/$name", "a?b", "x".repeat(201))) {
            assertFalse(RuleSetCandidate.check(temp.root, tag) { throw AssertionError("unexpected parse") })
        }
    }
}
