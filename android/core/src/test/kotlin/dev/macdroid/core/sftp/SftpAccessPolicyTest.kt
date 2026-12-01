package dev.macdroid.core.sftp

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SftpAccessPolicyTest {
    @get:Rule
    val temp = TemporaryFolder()

    @Test
    fun resolveSafTreeUriPaths() {
        assertEquals(
            "/storage/emulated/0",
            SftpAccessPolicy.resolveSafTreeUriPath("content://com.android.externalstorage.documents/tree/primary%3A"),
        )
        assertEquals(
            "/storage/emulated/0/DCIM/Camera",
            SftpAccessPolicy.resolveSafTreeUriPath("content://com.android.externalstorage.documents/tree/primary%3ADCIM%2FCamera"),
        )
        assertEquals(
            "/storage/12AB-34CD/Movies",
            SftpAccessPolicy.resolveSafTreeUriPath("content://com.android.externalstorage.documents/tree/12AB-34CD%3AMovies"),
        )
        assertEquals(
            "/storage/emulated/0/Downloads/Relay",
            SftpAccessPolicy.resolveSafTreeUriPath("/storage/emulated/0/Downloads/Relay/"),
        )
        assertNull(SftpAccessPolicy.resolveSafTreeUriPath(""))
    }

    @Test
    fun fromIdResolvesAllScopes() {
        assertEquals(SftpAccessScope.FullStorage, SftpAccessScope.fromId("full_storage"))
        assertEquals(SftpAccessScope.Documents, SftpAccessScope.fromId("documents"))
        assertEquals(SftpAccessScope.Pictures, SftpAccessScope.fromId("pictures"))
        assertEquals(SftpAccessScope.DCIM, SftpAccessScope.fromId("dcim"))
        assertEquals(SftpAccessScope.CustomFolder, SftpAccessScope.fromId("custom"))
        assertEquals(SftpAccessScope.RelayFolder, SftpAccessScope.fromId("unknown"))
    }

    @Test
    fun jailBlocksTraversalAndReadOnlyWrites() {
        val root = temp.newFolder("root")
        assertNotNull(SftpAccessPolicy.resolveJailedPath(root, "/sub/file.txt", readOnly = false, isWrite = false))
        assertNull(SftpAccessPolicy.resolveJailedPath(root, "/../../etc/passwd", readOnly = false, isWrite = false))
        assertNull(SftpAccessPolicy.resolveJailedPath(root, "/file.txt", readOnly = true, isWrite = true))
        assertNotNull(File(root.path))
    }
}
