package dev.macdroid.core.files

enum class FileViewMode {
    LIST,
    GRID,
}

enum class FileSortField(val label: String) {
    NAME("Name"),
    SIZE("Size"),
    KIND("Kind"),
    DATE("Date"),
}

data class BrowsableFileItem(
    val id: String,
    val name: String,
    val isDirectory: Boolean,
    val sizeBytes: Long,
    val modifiedAtMs: Long = 0L,
)

object FileBrowserFilter {
    fun apply(
        items: List<BrowsableFileItem>,
        query: String,
        sortField: FileSortField,
        ascending: Boolean,
        foldersFirst: Boolean,
    ): List<BrowsableFileItem> {
        val needle = query.trim()
        val filtered = if (needle.isEmpty()) {
            items
        } else {
            items.filter { it.name.contains(needle, ignoreCase = true) }
        }

        val comparator = Comparator<BrowsableFileItem> { a, b ->
            if (foldersFirst && a.isDirectory != b.isDirectory) {
                return@Comparator if (a.isDirectory) -1 else 1
            }
            val rawCmp = when (sortField) {
                FileSortField.NAME -> a.name.compareTo(b.name, ignoreCase = true)
                FileSortField.SIZE -> {
                    val c = a.sizeBytes.compareTo(b.sizeBytes)
                    if (c != 0) c else a.name.compareTo(b.name, ignoreCase = true)
                }
                FileSortField.KIND -> {
                    val extA = if (a.isDirectory) "" else a.name.substringAfterLast('.', "").lowercase()
                    val extB = if (b.isDirectory) "" else b.name.substringAfterLast('.', "").lowercase()
                    val c = extA.compareTo(extB)
                    if (c != 0) c else a.name.compareTo(b.name, ignoreCase = true)
                }
                FileSortField.DATE -> {
                    val c = a.modifiedAtMs.compareTo(b.modifiedAtMs)
                    if (c != 0) c else a.name.compareTo(b.name, ignoreCase = true)
                }
            }
            if (ascending) rawCmp else -rawCmp
        }
        return filtered.sortedWith(comparator)
    }
}
