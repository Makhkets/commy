package dev.commy.app.tunnel

import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import org.json.JSONObject

/** The only two non-secret facts about a mixed inbound needed after start. */
internal data class LocalListener(val port: Int, val shared: Boolean) {
    companion object {
        private val wildcard = InetAddress.getByAddress(byteArrayOf(0, 0, 0, 0))
        private val loopback = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))

        fun fromConfig(document: JSONObject?): LocalListener? {
            val inbounds = document?.optJSONArray("inbounds") ?: return null
            for (index in 0 until inbounds.length()) {
                val inbound = inbounds.optJSONObject(index) ?: continue
                if (inbound.optString("type") != "mixed") continue
                val port = inbound.optInt("listen_port")
                if (port !in 1..65535) return null
                return LocalListener(port, shared = inbound.optString("listen") == "0.0.0.0")
            }
            return null
        }

        /**
         * Ask the OS whether the app can bind this TCP port. The socket never
         * listens, connects or resolves a host. Closing it leaves the port free.
         * During a reload this app may itself own the port until libbox stops
         * the old instance, including transitions to or from loopback only.
         */
        fun available(next: LocalListener, current: LocalListener?): Boolean {
            if (next.port !in 1..65535) return false
            if (current?.port == next.port) return true
            val address = if (next.shared) wildcard else loopback
            return try {
                Socket().use { socket ->
                    socket.reuseAddress = true
                    socket.bind(InetSocketAddress(address, next.port))
                }
                true
            } catch (_: IOException) {
                false
            } catch (_: SecurityException) {
                false
            }
        }
    }
}
