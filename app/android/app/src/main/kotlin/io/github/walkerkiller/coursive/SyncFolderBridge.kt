package io.github.walkerkiller.coursive

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.BufferedInputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream

/** Private loopback file transport scoped to one persisted SAF tree grant. */
class SyncFolderBridge(private val context: Context, private val tree: Uri) {
    private val resolver = context.contentResolver
    private val rootId = DocumentsContract.getTreeDocumentId(tree)
    private val token = ByteArray(32).also { SecureRandom().nextBytes(it) }.joinToString("") { "%02x".format(it) }
    private val server = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
    private val workers = Executors.newFixedThreadPool(2)
    init {
        Thread {
            while (!server.isClosed) {
                try { val socket = server.accept(); workers.execute { handle(socket) } }
                catch (_: Exception) { if (server.isClosed) break }
            }
        }.apply { isDaemon = true; name = "coursive-folder"; start() }
    }
    fun descriptor() = mapOf("local_folder" to tree.toString(), "bridge_url" to "http://127.0.0.1:${server.localPort}", "bridge_token" to token)
    fun close() { server.close(); workers.shutdownNow() }
    private fun uri(id: String) = DocumentsContract.buildDocumentUriUsingTree(tree, id)
    private fun children(id: String): Map<String, String> {
        val found = linkedMapOf<String, String>()
        resolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, id), arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { c ->
            while (c.moveToNext()) found[c.getString(1)] = c.getString(0)
        } ?: throw SecurityException("文件夹授权失效")
        return found
    }
    private fun rename(id: String, name: String): String {
        val renamed = DocumentsContract.renameDocument(resolver, uri(id), name)
            ?: throw java.io.IOException("文件重命名失败")
        return DocumentsContract.getDocumentId(renamed)
    }
    private fun recover(parent: String, name: String): String? =
        recoverFolderDocument(children(parent), name, ::displayName, ::rename)

    private fun directory(name: String, create: Boolean): String? =
        children(rootId)[name] ?: if (create) {
            val created = DocumentsContract.createDocument(resolver, uri(rootId), DocumentsContract.Document.MIME_TYPE_DIR, name)
                ?: throw SecurityException("目录不可写")
            DocumentsContract.getDocumentId(created)
        } else null

    private fun displayName(id: String): String =
        resolver.query(uri(id), arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (!it.moveToFirst()) throw java.io.FileNotFoundException(id)
            it.getString(0)
        } ?: throw SecurityException("文件夹授权失效")

    private val objectIndex = FolderObjectIndex({ directory("objects", it) }, ::children, { id, name, backupName ->
        restoreFolderDocument(id, name, backupName, ::rename, ::displayName)
    })

    private fun publish(parent: String, name: String, previous: String?, input: InputStream, length: Long): String {
        require(length in 0..(4L * 1024 * 1024 * 1024))
        val temp = DocumentsContract.createDocument(resolver, uri(parent), "application/octet-stream", "$name.${System.nanoTime()}.tmp")
            ?: throw SecurityException("文件夹不可写")
        val tempId = DocumentsContract.getDocumentId(temp)
        var published = false
        try {
            val sink = resolver.openOutputStream(temp, "wt") ?: throw java.io.IOException("无法打开临时文件")
            sink.use { dest ->
                val buffer = ByteArray(65536)
                var left = length
                while (left > 0) {
                    val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
                    if (n < 0) throw java.io.EOFException()
                    dest.write(buffer, 0, n)
                    left -= n
                }
            }
            return publishFolderDocument(tempId, previous, name, "$name.previous-${System.currentTimeMillis()}",
                rename = { id, target ->
                    rename(id, target).also { if (id == tempId && target == name) published = true }
                },
                delete = { if (!DocumentsContract.deleteDocument(resolver, uri(it))) throw java.io.IOException("旧版本清理失败") },
                // Some providers choose a numbered sibling if another writer won the name.
                // Check the one final URI before recording it or retiring the previous version.
                nameOf = ::displayName,
            )
        } catch (failure: Exception) {
            if (!published) {
                try { DocumentsContract.deleteDocument(resolver, temp) }
                catch (denied: SecurityException) { denied.addSuppressed(failure); throw denied }
                catch (cleanup: Exception) { failure.addSuppressed(cleanup) }
            }
            throw failure
        }
    }

    private fun line(input: InputStream): String {
        val b = java.io.ByteArrayOutputStream()
        while (b.size() <= 8192) { val c = input.read(); if (c < 0 || c == 10) break; if (c != 13) b.write(c) }
        require(b.size() <= 8192)
        return b.toString("UTF-8")
    }
    private fun reply(out: OutputStream, status: Int, body: ByteArray = byteArrayOf()) {
        out.write("HTTP/1.1 $status Result\r\nConnection: close\r\nContent-Length: ${body.size}\r\nContent-Type: application/json\r\n\r\n".toByteArray()); out.write(body); out.flush()
    }
    private val metadataLock = Any()
    private fun handle(socket: Socket) {
        socket.use {
            socket.soTimeout = 120000
            val input = BufferedInputStream(socket.getInputStream()); val output = socket.getOutputStream()
            try {
                val request = line(input).split(' '); require(request.size == 3)
                val headers = mutableMapOf<String, String>()
                var headerCount = 0
                while (true) { val h = line(input); if (h.isBlank()) break; require(++headerCount <= 64); val pos = h.indexOf(':'); if (pos > 0) headers[h.substring(0, pos).lowercase()] = h.substring(pos+1).trim() }
                if (!MessageDigest.isEqual((headers["authorization"] ?: "").toByteArray(), "Bearer $token".toByteArray())) { reply(output, 401); return }
                val requestUri = Uri.parse(request[1]); val path = requestUri.getQueryParameter("path") ?: ""
                val inspect = requestUri.getQueryParameter("inspect") == "1"
                if (request[0] == "POST" && requestUri.path == "/missing") {
                    val length = headers["content-length"]?.toIntOrNull() ?: 0
                    require(length in 2..1048576)
                    val bytes = ByteArray(length)
                    DataInputStream(input).readFully(bytes)
                    val batch = JSONObject(String(bytes, Charsets.UTF_8))
                    require(batch.length() <= 4096)
                    val present = objectIndex.snapshot()
                    val absent = JSONArray()
                    for (hash in batch.keys()) {
                        require(FolderObjectIndex.OBJECT_NAME.matches(hash) && batch.getLong(hash) >= 0)
                        if (hash !in present) absent.put(hash)
                    }
                    reply(output, 200, absent.toString().toByteArray())
                    return
                }
                if (request[0] == "GET" && requestUri.path == "/list" && path == "objects") {
                    reply(output, 200, JSONArray(objectIndex.snapshot()).toString().toByteArray())
                    return
                }
                if (request[0] == "GET" && requestUri.path == "/list" && path == "root") {
                    reply(output, 200, JSONArray(children(rootId).keys).toString().toByteArray())
                    return
                }
                if (request[0] == "GET" && requestUri.path == "/list" && path == "devices") {
                    val devices = children(rootId)["devices"]
                    val names = if (devices == null) emptyList() else {
                        val entries = children(devices)
                        val names = entries.keys.map { it.substringBefore(".previous-") }
                            .filter { it.matches(Regex("[a-f0-9]+\\.json")) }.distinct()
                        names.filter { inspect || entries.containsKey(it) || synchronized(metadataLock) { recover(devices, it) != null } }
                    }
                    reply(output, 200, JSONArray(names).toString().toByteArray()); return
                }
                require(requestUri.path == "/file")
                val name = path.substringAfterLast('/')
                val objectPath = path == "objects/$name" && FolderObjectIndex.OBJECT_NAME.matches(name)
                val devicePath = path == "devices/$name" && name.matches(Regex("[a-f0-9]+[.]json"))
                require(objectPath || devicePath || path == "library.json")
                fun metadataParent(create: Boolean) = if (devicePath) directory("devices", create)
                    ?: throw java.io.FileNotFoundException(path) else rootId
                when (request[0]) {
                    "GET" -> {
                        fun open(id: String) = resolver.openInputStream(uri(id)) ?: throw java.io.IOException("无法打开文件")
                        // The daemon marks an upload's existence check; other reads expect the object.
                        val expected = requestUri.getQueryParameter("probe") != "1"
                        val stream = if (inspect) {
                            val parent = if (objectPath) directory("objects", false) else metadataParent(false)
                            open(parent?.let { children(it)[name] } ?: throw java.io.FileNotFoundException(path))
                        } else if (objectPath) objectIndex.open(name, expected, ::open) else
                            synchronized(metadataLock) { open(recover(metadataParent(false), name) ?: throw java.io.FileNotFoundException(path)) }
                        stream.use { source ->
                            output.write("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/octet-stream\r\n\r\n".toByteArray())
                            source.copyTo(output)
                            output.flush()
                        }
                    }
                    "PUT" -> {
                        val conditional = headers["if-none-match"] == "*"
                        fun write(parent: String, previous: String?) = publish(parent, name, previous, input,
                            headers["content-length"]?.toLongOrNull() ?: throw IllegalArgumentException("需要文件长度"))
                        val written = if (objectPath) objectIndex.put(name, conditional, ::write) else synchronized(metadataLock) {
                            val parent = metadataParent(true)
                            val previous = recover(parent, name)
                            if (conditional && previous != null) false else { write(parent, previous); true }
                        }
                        reply(output, if (written) 200 else 412)
                    }
                    else -> reply(output,405)
                }
            } catch (_: java.io.FileNotFoundException) { reply(output,404) }
              catch (_: SecurityException) { objectIndex.clear(); reply(output,403) }
              catch (_: Exception) { try { reply(output,400) } catch (_: Exception) {} }
        }
    }
    companion object {
        // A candidate needs a live bridge for preview. Keep the daemon's
        // configured tree reachable until the user confirms a replacement.
        private val running = mutableMapOf<String, SyncFolderBridge>()
        @Synchronized fun open(context: Context, tree: Uri, keep: String? = null, renew: Boolean = false): Map<String, String> {
            val key = tree.toString()
            for (old in running.keys.toList()) {
                if (old != key && old != keep) running.remove(old)?.close()
            }
            if (renew || running[key]?.server?.isClosed == true) {
                val next = SyncFolderBridge(context.applicationContext, tree)
                val old = running.put(key, next)
                // Allow an already admitted request to finish during handover.
                if (old != null) android.os.Handler(context.mainLooper).postDelayed({ old.close() }, 30_000)
            }
            val bridge = running.getOrPut(key) { SyncFolderBridge(context.applicationContext, tree) }
            return bridge.descriptor()
        }
    }
}
