package dev.macdroid.core.share

/** High-level classification of an Android `ACTION_SEND` / `ACTION_SEND_MULTIPLE` payload. */
enum class ShareContentKind(val key: String, val label: String) {
    Link("link", "Links"),
    Text("text", "Text"),
    SingleImage("single_image", "Photos"),
    Files("files", "Files"),
}

sealed interface ClassifiedShare {
    val kind: ShareContentKind

    data class Link(val url: String, val rawText: String) : ClassifiedShare {
        override val kind: ShareContentKind = ShareContentKind.Link
    }

    data class Text(val text: String) : ClassifiedShare {
        override val kind: ShareContentKind = ShareContentKind.Text
    }

    data class SingleImage(val uriCount: Int, val mimeType: String?) : ClassifiedShare {
        override val kind: ShareContentKind = ShareContentKind.SingleImage
    }

    data class Files(val uriCount: Int, val mimeType: String?) : ClassifiedShare {
        override val kind: ShareContentKind = ShareContentKind.Files
    }
}

object ShareContentClassifier {
    private val urlRegex = Regex("""https?://\S+""", RegexOption.IGNORE_CASE)

    fun classify(
        mimeType: String?,
        text: String?,
        streamCount: Int,
    ): ClassifiedShare? {
        if (streamCount == 1 && mimeType?.startsWith("image/", ignoreCase = true) == true) {
            return ClassifiedShare.SingleImage(uriCount = 1, mimeType = mimeType)
        }
        if (streamCount > 0) {
            return ClassifiedShare.Files(uriCount = streamCount, mimeType = mimeType)
        }
        val cleanText = text?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val url = extractUrl(cleanText)
        if (url != null) {
            return ClassifiedShare.Link(url = url, rawText = cleanText)
        }
        return ClassifiedShare.Text(text = cleanText)
    }

    fun extractUrl(text: String): String? {
        val match = urlRegex.find(text.trim()) ?: return null
        return match.value.trimEnd('.', ',', ';', ')', ']', '>')
    }
}
