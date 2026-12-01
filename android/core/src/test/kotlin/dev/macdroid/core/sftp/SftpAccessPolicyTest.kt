package dev.macdroid.core.sftp

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class SftpAccessPolicyTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun allowsPathsInsideJailAndBlocksTraversal() {
        val root = temp.newFolder("shared")
        val inside = File(root, "notes/todo.txt").apply { parentFile?.mkdirs(); writeText("ok") }

        val resolved = SftpAccessPolicy.resolveJailedPath(root, "notes/todo.txt", readOnly = false, isWrite = false)
        assertEquals(inside.canonicalFile, resolved)

        assertNull(SftpAccessPolicy.resolveJailedPath(root, "../etc/passwd", readOnly = false, isWrite = false))
        assertNull(SftpAccessPolicy.resolveJailedPath(root, "notes/../../secret", readOnly = false, isWrite = true))
        assertNull(SftpAccessPolicy.resolveJailedPath(root, "notes/out.txt", readOnly = true, isWrite = true))
        assertNotNull(SftpAccessPolicy.resolveJailedPath(root, "/", readOnly = true, isWrite = false))
    }
}
