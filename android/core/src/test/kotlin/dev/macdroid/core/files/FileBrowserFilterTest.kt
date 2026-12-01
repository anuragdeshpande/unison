package dev.macdroid.core.files

import org.junit.Assert.assertEquals
import org.junit.Test

class FileBrowserFilterTest {
    private val sample = listOf(
        BrowsableFileItem("1", "zebra.png", isDirectory = false, sizeBytes = 120, modifiedAtMs = 300),
        BrowsableFileItem("2", "Downloads", isDirectory = true, sizeBytes = 0, modifiedAtMs = 200),
        BrowsableFileItem("3", "alpha.txt", isDirectory = false, sizeBytes = 900, modifiedAtMs = 100),
    )

    @Test
    fun filtersBySubstringCaseInsensitively() {
        val out = FileBrowserFilter.apply(sample, "DOWN", FileSortField.NAME, ascending = true, foldersFirst = true)
        assertEquals(listOf("Downloads"), out.map { it.name })
    }

    @Test
    fun sortsByNameSizeKindAndRespectsFoldersFirst() {
        val bySizeAsc = FileBrowserFilter.apply(sample, "", FileSortField.SIZE, ascending = true, foldersFirst = true)
        assertEquals(listOf("Downloads", "zebra.png", "alpha.txt"), bySizeAsc.map { it.name })

        val bySizeDescNoFoldersFirst = FileBrowserFilter.apply(sample, "", FileSortField.SIZE, ascending = false, foldersFirst = false)
        assertEquals(listOf("alpha.txt", "zebra.png", "Downloads"), bySizeDescNoFoldersFirst.map { it.name })

        val byKindAsc = FileBrowserFilter.apply(sample, "", FileSortField.KIND, ascending = true, foldersFirst = true)
        assertEquals(listOf("Downloads", "zebra.png", "alpha.txt"), byKindAsc.map { it.name })
    }
}
