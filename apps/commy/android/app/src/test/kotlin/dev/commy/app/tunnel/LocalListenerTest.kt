package dev.commy.app.tunnel

import java.net.InetAddress
import java.net.ServerSocket
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LocalListenerTest {
    @Test
    fun aMixedInboundCarriesOnlyAnAddressScopeAndPort() {
        for (host in listOf("127.0.0.1", "0.0.0.0")) {
            val options = CoreSnapshots.options(
                """{"inbounds":[{"type":"tun"},{"type":"mixed","listen":"$host","listen_port":8088,
                "users":[{"username":"private","password":"only-for-the-engine"}]}]}""",
            )
            val shared = host == "0.0.0.0"
            assertEquals(LocalListener(8088, shared), options.listener)
            val info = JSONObject(StatusEvent.connected(734, options.listener).toJson())
            assertEquals(734, info.getInt("since"))
            assertEquals(8088, info.getInt("mixedPort"))
            assertEquals(shared, info.getBoolean("allowLan"))
            assertFalse(info.toString().contains("private"))
            assertFalse(info.toString().contains("only-for-the-engine"))
        }
    }

    @Test
    fun missingOrInvalidInboundsHaveNoListener() {
        for (text in listOf(
            "bad",
            """{}""",
            """{"inbounds":[{"type":"tun"}]}""",
            """{"inbounds":[{"type":"mixed","listen_port":0}]}""",
            """{"inbounds":[{"type":"mixed","listen_port":66000}]}""",
        )) {
            assertNull(CoreSnapshots.options(text).listener)
        }
        val info = JSONObject(StatusEvent.connected(734).toJson())
        assertFalse(info.has("mixedPort"))
        assertFalse(info.has("allowLan"))
    }

    @Test
    fun availabilityRejectsInvalidPortsEvenWhenReportedAsCurrent() {
        for (port in listOf(-1, 0, 65536)) {
            val invalid = LocalListener(port, shared = true)
            assertFalse(LocalListener.available(invalid, invalid))
        }
    }

    @Test
    fun thePortMustBeFreeUnlessTheCurrentListenerOwnsIt() {
        val local = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))
        val port = ServerSocket(0, 1, local).use { other ->
            val localOnly = LocalListener(other.localPort, shared = false)
            val shared = localOnly.copy(shared = true)
            assertFalse(LocalListener.available(localOnly, null))
            assertFalse(LocalListener.available(shared, null))
            assertTrue(LocalListener.available(shared, localOnly))
            assertTrue(LocalListener.available(localOnly, shared))
            other.localPort
        }
        val candidate = LocalListener(port, shared = true)
        assertTrue(LocalListener.available(candidate, null))
        assertTrue(LocalListener.available(candidate.copy(shared = false), null))
        ServerSocket(port, 1, local).close()
    }
}
