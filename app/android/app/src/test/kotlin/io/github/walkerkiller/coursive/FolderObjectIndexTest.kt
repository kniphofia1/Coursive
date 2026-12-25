package io.github.walkerkiller.coursive

import java.io.FileNotFoundException
import java.io.IOException
import org.junit.Assert.*
import org.junit.Test

class FolderObjectIndexTest {
    private val count = 4966
    private fun name(i: Int) = i.toString(16).padStart(64, '0')

    private class Tree {
        val files = mutableMapOf<String, String>()
        var time = 0L
        var queries = 0
        var rows = 0
        var restorations = 0
        val index = FolderObjectIndex(
            directory = { queries++; rows++; "objects-dir" }, // one child in the grant root
            children = { queries++; rows += files.size; files.toMap() },
            restore = { backup, name, _ ->
                files.entries.removeAll { it.value == backup }
                restorations++
                (backup + "-restored").also { files[name] = it }
            },
            now = { time },
        )
        fun read(name: String, expected: Boolean = true) = index.open(name, expected) { id ->
            if (files[name] != id) throw FileNotFoundException(id)
            id
        }
    }

    @Test fun oneEnumerationPerRoundIncludesNewPeerObjects() {
        val tree = Tree()
        repeat(count) { tree.files[name(it)] = "id-$it" }
        val seen = tree.index.snapshot()
        repeat(count * 2) { assertEquals(it < count, name(it) in seen) }
        assertEquals(2, tree.queries)
        tree.files[name(count)] = "new-peer"
        assertTrue(name(count) in tree.index.snapshot())
        assertEquals(4, tree.queries)
    }

    @Test fun existingObjectsNeedOneRootAndOneObjectsQuery() {
        val tree = Tree()
        repeat(count) { tree.files[name(it)] = "id-$it" }
        repeat(count) {
            tree.time += 25
            assertEquals("id-$it", tree.read(name(it)))
        }
        assertEquals(2, tree.queries)
        assertEquals(count + 1, tree.rows)
        println("download: $count objects, ${tree.queries} directory queries, ${tree.rows} cursor rows")
    }

    @Test fun growingUploadUsesBoundedQueriesAndLinearCursorWork() {
        val tree = Tree()
        repeat(count) {
            val hash = name(it)
            tree.time += 25 // expire the time window repeatedly during this upload
            assertThrows(FileNotFoundException::class.java) { tree.read(hash, false) }
            assertTrue(tree.index.put(hash, false) { parent, previous ->
                assertEquals("objects-dir", parent)
                assertNull(previous)
                ("renamed-$it").also { id -> tree.files[hash] = id }
            })
        }
        assertTrue(tree.queries <= 32)
        assertTrue(tree.rows <= 3 * count)
        println("upload: $count objects, ${tree.queries} directory queries, ${tree.rows} cursor rows")
    }

    @Test fun slowGetPutPairsStillHaveLinearDirectoryWork() {
        val tree = Tree()
        repeat(count) {
            val hash = name(it)
            tree.time += 3000
            assertThrows(FileNotFoundException::class.java) { tree.read(hash, false) }
            tree.time += 3000
            tree.index.put(hash, false) { _, _ -> hash.also { tree.files[hash] = it } }
        }
        // An expired GET and its late PUT can each list at a doubling boundary.
        // Two geometric sums of object rows, plus one root row per pair of queries.
        assertTrue(tree.queries <= 64)
        assertTrue(tree.rows <= 4 * count + tree.queries / 2)
        println("slow upload: $count objects, ${tree.queries} directory queries, ${tree.rows} cursor rows")
    }

    @Test fun downloadsDuringAnUploadSeeObjectsWrittenElsewhere() {
        val tree = Tree()
        var external = 0
        repeat(count) {
            val hash = name(it)
            tree.time += 25
            assertThrows(FileNotFoundException::class.java) { tree.read(hash, false) }
            tree.index.put(hash, false) { _, _ -> "renamed-$it".also { id -> tree.files[hash] = id } }
            if (it % 50 == 0) {
                val other = name(count + it)
                tree.files[other] = "external-$it"
                assertEquals("external-$it", tree.read(other))
                external++
            }
        }
        // Each download that misses the index pays one scan; the upload stays bounded.
        assertTrue(tree.queries <= 32 + 2 * external)
        println("upload with downloads: $count objects, $external downloads, ${tree.queries} directory queries")
    }

    @Test fun expectedMissScansOnceAndProbeMissUsesTheIndex() {
        val tree = Tree()
        assertThrows(FileNotFoundException::class.java) { tree.read(name(6)) }
        assertEquals(2, tree.queries)
        assertThrows(FileNotFoundException::class.java) { tree.read(name(6)) }
        assertEquals(4, tree.queries)
        assertThrows(FileNotFoundException::class.java) { tree.read(name(7), false) }
        assertEquals(4, tree.queries)
    }

    @Test fun expiredMissAndStaleIdSeeExternalChanges() {
        val tree = Tree()
        val hash = name(1)
        assertThrows(FileNotFoundException::class.java) { tree.read(hash, false) }
        tree.files[hash] = "external"
        tree.time += 2001
        assertEquals("external", tree.read(hash, false))
        tree.files[hash] = "moved"
        val before = tree.queries
        assertEquals("moved", tree.read(hash))
        assertEquals(before + 2, tree.queries)
        tree.files.remove(hash)
        assertThrows(FileNotFoundException::class.java) { tree.read(hash) }
        tree.files[hash] = "stale-in-cursor"
        tree.time += 2001
        var opens = 0
        assertThrows(FileNotFoundException::class.java) {
            tree.index.open(hash, true) { opens++; throw FileNotFoundException(it) }
        }
        assertEquals(2, opens)
    }

    @Test fun conditionalWriteSeesExternalAdditionAfterMissAndNeverPublishes() {
        val tree = Tree()
        val hash = name(2)
        assertThrows(FileNotFoundException::class.java) { tree.read(hash) }
        tree.files[hash] = "external"
        assertFalse(tree.index.put(hash, true) { _, _ -> error("must return 412") })
        assertEquals("external", tree.read(hash))
    }

    @Test fun failedPublicationInvalidatesAndRecoversNewestBackupIgnoringTemps() {
        val tree = Tree()
        val hash = name(3)
        tree.files[hash] = "original"
        assertEquals("original", tree.read(hash))
        assertThrows(IOException::class.java) {
            tree.index.put(hash, false) { _, previous ->
                assertEquals("original", previous)
                tree.files.remove(hash)
                tree.files["$hash.previous-9"] = "older"
                tree.files["$hash.previous-11"] = "latest"
                tree.files["$hash.previous-invalid"] = "invalid"
                tree.files["$hash.12.tmp"] = "partial"
                throw IOException("failed publish and rollback")
            }
        }
        assertEquals("latest-restored", tree.read(hash))
        assertEquals("latest-restored", tree.read(hash))
        assertEquals(1, tree.restorations)
        val onlyTemp = name(4)
        tree.files["$onlyTemp.3.tmp"] = "bytes"
        tree.time += 2001
        assertThrows(FileNotFoundException::class.java) { tree.read(onlyTemp) }
    }

    @Test fun permissionsClearCacheAndGrantsAreIsolated() {
        val first = Tree()
        val second = Tree()
        val hash = name(5)
        first.files[hash] = "first"
        second.files[hash] = "second"
        assertEquals("first", first.read(hash))
        assertEquals("second", second.read(hash))
        assertThrows(SecurityException::class.java) {
            first.index.open(hash, true) { throw SecurityException("grant revoked") }
        }
        val before = first.queries
        first.files[hash] = "regranted"
        assertEquals("regranted", first.read(hash))
        assertEquals(before + 2, first.queries)
        assertEquals("second", second.read(hash))
    }
}
