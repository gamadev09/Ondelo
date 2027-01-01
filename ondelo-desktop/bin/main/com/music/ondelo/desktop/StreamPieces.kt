package com.music.ondelo.desktop

import org.w3c.dom.Element
import java.io.IOException
import java.net.URI
import javax.xml.parsers.DocumentBuilderFactory
import kotlin.math.ceil

/** The files a stream was cut into, in order, read from the list (DASH or HLS) an addon answers with. */
object StreamPieces {
    /** The pieces of the best audio in a DASH list. */
    fun dash(text: String, address: String): List<String> {
        val factory = DocumentBuilderFactory.newInstance().apply {
            // The list comes from outside, and has no business naming other files.
            setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        }
        val root = factory.newDocumentBuilder().parse(text.byteInputStream()).documentElement
        if (root.all("ContentProtection").isNotEmpty()) throw IOException("protected audio")
        val (set, best) = root.all("AdaptationSet")
            .filterNot { set -> listOf("video", "text", "image").any { it in set.getAttribute("contentType") + set.getAttribute("mimeType") } }
            .flatMap { set -> set.children("Representation").filterNot { it.getAttribute("mimeType").startsWith("video") }.map { set to it } }
            .maxByOrNull { (_, representation) -> representation.getAttribute("bandwidth").toLongOrNull() ?: 0L }
            ?: throw IOException("no audio listed")

        var base = URI(address)
        for (level in listOf(root, set.parentNode as? Element, set, best)) {
            level?.children("BaseURL")?.firstOrNull()?.textContent?.trim()?.takeIf { it.isNotEmpty() }?.let { base = base.resolve(it) }
        }

        (best.children("SegmentTemplate") + set.children("SegmentTemplate")).firstOrNull()?.let { template ->
            fun piece(pattern: String, number: Long, time: Long): String {
                val filled = PLACE.replace(pattern) { found ->
                    val value = when (found.groupValues[1]) {
                        "RepresentationID" -> return@replace best.getAttribute("id")
                        "Bandwidth" -> best.getAttribute("bandwidth").toLongOrNull() ?: 0L
                        "Number" -> number
                        else -> time
                    }
                    value.toString().padStart(found.groupValues[2].toIntOrNull() ?: 0, '0')
                }
                return base.resolve(filled.replace("$$", "$")).toString()
            }
            val media = template.getAttribute("media")
            val first = template.getAttribute("startNumber").toLongOrNull() ?: 1L
            val pieces = mutableListOf<String>()
            template.getAttribute("initialization").takeIf { it.isNotEmpty() }?.let { pieces += piece(it, first, 0L) }
            val timeline = template.children("SegmentTimeline").firstOrNull()?.children("S").orEmpty()
            if (timeline.isNotEmpty()) {
                var number = first
                var time = 0L
                for (entry in timeline) {
                    entry.getAttribute("t").toLongOrNull()?.let { time = it }
                    val length = entry.getAttribute("d").toLongOrNull() ?: throw IOException("unreadable list")
                    repeat((entry.getAttribute("r").toIntOrNull() ?: 0).coerceAtLeast(0) + 1) {
                        pieces += piece(media, number++, time)
                        time += length
                    }
                }
            } else {
                val scale = template.getAttribute("timescale").toDoubleOrNull() ?: 1.0
                val length = (template.getAttribute("duration").toDoubleOrNull() ?: throw IOException("unreadable list")) / scale
                val count = ceil(seconds(root.getAttribute("mediaPresentationDuration")) / length).toLong()
                for (number in first until first + count) pieces += piece(media, number, 0L)
            }
            return pieces
        }
        (best.children("SegmentList") + set.children("SegmentList")).firstOrNull()?.let { list ->
            val start = list.children("Initialization").map { it.getAttribute("sourceURL") }
            return (start + list.children("SegmentURL").map { it.getAttribute("media") }).filter { it.isNotEmpty() }.map { base.resolve(it).toString() }.distinct()
        }
        return listOf(base.toString())
    }

    /** The pieces of an HLS list, or the address of the best of the lists it points to. */
    fun hls(text: String, address: String): Hls {
        val base = URI(address)
        val lines = text.lines().map { it.trim() }.filter { it.isNotEmpty() }
        val versions = lines.zipWithNext().filter { it.first.startsWith("#EXT-X-STREAM-INF") }
        if (versions.isNotEmpty()) {
            val best = versions.maxBy { BANDWIDTH.find(it.first)?.groupValues?.get(1)?.toLongOrNull() ?: 0L }
            return Hls.Version(base.resolve(best.second).toString())
        }
        if (lines.any { it.startsWith("#EXT-X-KEY") && "METHOD=NONE" !in it }) throw IOException("protected audio")
        val start = lines.filter { it.startsWith("#EXT-X-MAP") }.mapNotNull { MAP.find(it)?.groupValues?.get(1) }
        return Hls.Pieces((start + lines.filterNot { it.startsWith("#") }).map { base.resolve(it).toString() }.distinct())
    }

    sealed interface Hls {
        data class Version(val address: String) : Hls
        data class Pieces(val addresses: List<String>) : Hls
    }

    private val PLACE = Regex("""\$(RepresentationID|Bandwidth|Number|Time)(?:%0(\d+)d)?\$""")
    private val BANDWIDTH = Regex("""[:,]BANDWIDTH=(\d+)""")
    private val MAP = Regex("""URI="([^"]+)"""")
    private val LENGTH = Regex("""PT(?:([\d.]+)H)?(?:([\d.]+)M)?(?:([\d.]+)S)?""")

    private fun seconds(text: String): Double {
        val (hours, minutes, seconds) = LENGTH.find(text)?.destructured ?: return 0.0
        return (hours.toDoubleOrNull() ?: 0.0) * 3600 + (minutes.toDoubleOrNull() ?: 0.0) * 60 + (seconds.toDoubleOrNull() ?: 0.0)
    }

    private fun Element.children(name: String): List<Element> =
        (0 until childNodes.length).mapNotNull { childNodes.item(it) as? Element }.filter { it.tagName.substringAfter(':') == name }

    private fun Element.all(name: String): List<Element> =
        getElementsByTagName("*").let { found -> (0 until found.length).mapNotNull { found.item(it) as? Element } }.filter { it.tagName.substringAfter(':') == name }
}
