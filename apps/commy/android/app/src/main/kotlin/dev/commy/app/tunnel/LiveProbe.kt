package dev.commy.app.tunnel

import dev.commy.app.wire.Wire
import org.json.JSONObject

/**
 * One through-proxy check. The daemon selector command ignores the URL
 * and measures every member. Pass the entire request to our live binding
 * instead. No cached group update can satisfy this request.
 */
internal class LiveProbe(request: JSONObject, defaultTimeoutMs: Long) {
    private val group = request.optString(Wire.Keys.GROUP, DEFAULT_GROUP).ifBlank { DEFAULT_GROUP }
    private val tag = request.getString(Wire.Keys.TAG)
    private val url = request.getString(Wire.Keys.URL)
    private val timeoutMs = request.optLong(Wire.Keys.TIMEOUT_MS, defaultTimeoutMs)

    fun measure(probe: (String, String, String, Int) -> Int): Long? {
        if (tag.isBlank() || url.isBlank() || timeoutMs !in 1L..Int.MAX_VALUE.toLong()) {
            return null
        }
        return probe(group, tag, url, timeoutMs.toInt()).takeIf { it > 0 }?.toLong()
    }

    private companion object {
        /** Matches `SwitchNodeUseCase.defaultGroupTag` and `SingBoxTags.proxyGroup`. */
        const val DEFAULT_GROUP = "proxy"
    }
}
