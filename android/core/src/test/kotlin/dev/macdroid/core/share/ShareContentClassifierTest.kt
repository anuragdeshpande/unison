package dev.macdroid.core.share

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ShareContentClassifierTest {
    @Test
    fun classifiesUrlsEmbeddedInSharedTextAsLinks() {
        val res = ShareContentClassifier.classify(
            mimeType = "text/plain",
            text = "Check out this page: https://example.com/docs/intro).",
            streamCount = 0,
        )
        assertTrue(res is ClassifiedShare.Link)
        val link = res as ClassifiedShare.Link
        assertEquals("https://example.com/docs/intro", link.url)
    }

    @Test
    fun classifiesPlainTextSingleImageAndMultipleFiles() {
        val text = ShareContentClassifier.classify("text/plain", "Meeting notes at 3pm", 0)
        assertTrue(text is ClassifiedShare.Text)

        val img = ShareContentClassifier.classify("image/jpeg", null, 1)
        assertTrue(img is ClassifiedShare.SingleImage)

        val multiImg = ShareContentClassifier.classify("image/jpeg", null, 3)
        assertTrue(multiImg is ClassifiedShare.Files)

        val pdf = ShareContentClassifier.classify("application/pdf", null, 1)
        assertTrue(pdf is ClassifiedShare.Files)

        assertNull(ShareContentClassifier.classify("text/plain", "   ", 0))
    }
}
