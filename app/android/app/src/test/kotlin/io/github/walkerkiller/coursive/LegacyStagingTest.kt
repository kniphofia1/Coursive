package io.github.walkerkiller.coursive

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.UUID
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class LegacyStagingTest {
    @get:Rule val temp = TemporaryFolder()

    @Test fun interruptedOrRevokedCopyDoesNotBecomeAnImport() {
        val dir = temp.newFolder()
        val stage = LegacyStaging(dir)
        for (failure in listOf(IOException("disk full"), SecurityException("SAF revoked"))) {
            assertSame(failure, runCatching {
                stage.copy { File(it, "partial").writeText("half"); throw failure }
            }.exceptionOrNull())
            assertTrue(dir.listFiles()!!.isEmpty())
        }
    }

    @Test fun restartCleansOnlyOwnedPayloadsAndRetriesFailures() {
        val dir = temp.newFolder()
        val stage = LegacyStaging(dir)
        val user = File(dir, UUID.randomUUID().toString()).apply { mkdir() }
        val note = File(user, "source").apply { writeText("keep") }
        assertFalse(stage.release(note))
        val live = stage.copy { File(it, "note").writeText("in use") }
        val orphan = File(dir, UUID.randomUUID().toString()).apply { mkdir() }
        File(orphan, ".coursive-legacy-v1").writeText(orphan.name)
        val data = File(orphan, "source").apply { mkdir() }
        val link = Files.createSymbolicLink(File(data, "escape").toPath(), user.toPath())
        assertFalse(stage.recover())
        Files.delete(link)
        repeat(2) { assertTrue(stage.recover()) }
        assertFalse(orphan.exists())
        assertEquals("keep", note.readText())
        assertEquals("in use", File(live, "note").readText())
        assertTrue(stage.release(live))
        assertTrue(stage.release(live))
        assertFalse(live.exists())
    }
}
