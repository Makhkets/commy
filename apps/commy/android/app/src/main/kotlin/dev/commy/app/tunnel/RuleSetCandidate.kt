package dev.commy.app.tunnel

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CancellationException
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream

/** Checks only a staged file in the app's private directory, never a remote URL. */
internal object RuleSetCandidate {
    // Match the pinned core's constant.RuleSetVersionCurrent.
    private const val CURRENT_VERSION = 4
    private const val MAX_DECODED_BYTES = 64 * 1024 * 1024
    private val tagPattern = Regex("[\\p{L}\\p{N}_.@!+-]+")

    fun check(files: File, tag: String, parse: (String) -> Unit): Boolean {
        if (tag.startsWith('.') || tag.toByteArray().size > 200 || !tagPattern.matches(tag)) {
            return false
        }
        try {
            val root = File(files.canonicalFile, "rule-sets")
            val file = File(root, "$tag.srs.part")
            if (!file.isFile || file != file.canonicalFile || !completeArchive(file)) return false
            // Libbox.checkConfig constructs the local list synchronously. No
            // service is started and no mirror data is used as configuration.
            val list = JSONObject()
                .put("type", "local")
                .put("tag", "candidate")
                .put("format", "binary")
                .put("path", file.path)
            val route = JSONObject().put("rule_set", JSONArray().put(list))
            parse(JSONObject().put("route", route).toString())
            return true
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Keep the installed version. Parser errors may contain file data.
            return false
        }
    }

    // Reading the last rule need not consume the zlib trailer. Check it and
    // the expanded size before asking the core to construct any objects.
    private fun completeArchive(file: File): Boolean = file.inputStream().buffered().use { input ->
        if (input.read() != 'S'.code || input.read() != 'R'.code || input.read() != 'S'.code) {
            return false
        }
        if (input.read() !in 1..CURRENT_VERSION) return false
        val decoder = Inflater()
        try {
            InflaterInputStream(input, decoder).use { decoded ->
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                var total = 0
                while (true) {
                    val count = decoded.read(buffer)
                    if (count < 0) break
                    total += count
                    if (total > MAX_DECODED_BYTES) return false
                }
                total > 0 && decoder.finished() && decoder.remaining == 0 && input.read() == -1
            }
        } finally {
            decoder.end()
        }
    }
}
