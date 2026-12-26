package dev.commy.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/** Notification, tile, widget and shortcut labels are provided before Flutter starts. */
class NativeStringsTest {
    @Test
    fun `native messages and their format arguments match across languages`() {
        val english = resources("values")
        val russian = resources("values-ru")
        assertTrue("No native strings found", english.isNotEmpty())
        assertEquals(english.keys, russian.keys)
        for ((key, arguments) in english) {
            assertEquals(key, arguments, russian.getValue(key))
        }
    }

    private fun resources(directory: String): Map<String, List<String>> {
        val file = File("src/main/res/$directory/strings.xml")
        val xml = DocumentBuilderFactory.newInstance().apply {
            setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        }.newDocumentBuilder().parse(file)
        val items = xml.documentElement.childNodes
        val entries = mutableMapOf<String, List<String>>()
        fun record(key: String, text: String) {
            assertTrue("Blank $key in $directory", text.isNotBlank())
            val arguments = FORMAT.findAll(text).map { it.value }.sorted().toList()
            assertTrue("Repeated $key in $directory", entries.put(key, arguments) == null)
        }
        for (i in 0 until items.length) {
            val item = items.item(i) as? Element ?: continue
            if (item.getAttribute("translatable") == "false") continue
            val name = item.getAttribute("name")
            when (item.tagName) {
                "string" -> record(name, item.textContent)
                "string-array" -> {
                    val values = item.getElementsByTagName("item")
                    for (j in 0 until values.length) {
                        record("$name[$j]", values.item(j).textContent)
                    }
                }
            }
        }
        return entries
    }

    private companion object {
        val FORMAT = Regex("""%(?:\d+\$)?[a-zA-Z]""")
    }
}
