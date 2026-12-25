package io.github.walkerkiller.coursive

import java.io.File
import java.util.UUID

/** Private import envelope. Picker-controlled names are confined to its payload.
 * Unmarked directories, even UUIDs from earlier versions, have no deletion grant. */
internal class LegacyStaging(private val imports: File) {
    companion object {
        private const val MARK = ".coursive-legacy-v1"
        private const val DATA = "source"
        private val leased = mutableSetOf<File>()
    }

    fun copy(stream: (File) -> Unit): File {
        val dir = File(imports, UUID.randomUUID().toString())
        val data = File(dir, DATA)
        synchronized(leased) {
            check(imports.isDirectory || imports.mkdirs())
            check(!imports.isLink() && dir.mkdir())
            leased.add(dir)
        }
        try {
            File(dir, MARK).outputStream().use {
                it.write(dir.name.toByteArray())
                it.fd.sync()
            }
            check(data.mkdir())
            stream(data)
            return data
        } catch (failure: Throwable) {
            release(data)
            throw failure
        }
    }

    fun release(data: File): Boolean = synchronized(leased) {
        val dir = data.parentFile ?: return false
        if (data.name != DATA || dir.parentFile != imports) return false
        leased.remove(dir)
        removeOwned(dir)
    }

    /** Called only after the host reports an idle generation. */
    fun recover(): Boolean = synchronized(leased) {
        if (!imports.exists()) return true
        if (imports.isLink()) return false
        val children = imports.listFiles() ?: return false
        var ok = true
        for (dir in children) {
            if (dir !in leased && owned(dir) && !removeOwned(dir)) ok = false
        }
        ok
    }

    private fun File.isLink() = canonicalFile != File(requireNotNull(parentFile).canonicalFile, name)

    private fun owned(dir: File) = runCatching {
        val marker = File(dir, MARK)
        dir.parentFile == imports && !imports.isLink() && !dir.isLink() &&
            UUID.fromString(dir.name).toString() == dir.name &&
            marker.isFile && !marker.isLink() && marker.length() == 36L &&
            marker.readText() == dir.name
    }.getOrDefault(false)

    private fun removeOwned(dir: File): Boolean = runCatching {
        if (!dir.exists()) return true
        if (!owned(dir)) return false
        val data = File(dir, DATA)
        if (data.exists() && !removeTree(data)) return false
        // Keep the grant for another pass if a child cannot be removed.
        if (dir.list()?.singleOrNull() != MARK) return false
        File(dir, MARK).delete() && dir.delete()
    }.getOrDefault(false)

    private fun removeTree(file: File): Boolean {
        if (file.isLink()) return false
        if (file.isDirectory && file.listFiles()?.all(::removeTree) != true) return false
        return file.delete()
    }
}
