package io.github.walkerkiller.coursive

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.util.Log
import java.net.HttpURLConnection
import java.net.URL

/** Emulator-only activity. The system picker grants access to a disposable
 * directory. Start twice to verify Android retains the grant across process death. */
class GrantFixture : Activity() {
    private val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val saved = getPreferences(0).getString("tree", null)
        if (saved != null) {
            verify(Uri.parse(saved), true)
        } else if (state == null) {
            val uri = DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", "primary:Documents/CoursiveFixture")
            val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(flags or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                .putExtra(DocumentsContract.EXTRA_INITIAL_URI, uri)
            startActivityForResult(picker, 1)
        }
    }
    @Deprecated("Platform picker callback")
    override fun onActivityResult(request: Int, result: Int, data: Intent?) {
        super.onActivityResult(request,result,data)
        val tree = checkNotNull(data?.data)
        contentResolver.takePersistableUriPermission(tree, flags)
        check(getPreferences(0).edit().putString("tree", tree.toString()).commit())
        verify(tree,false)
    }
    private fun verify(tree: Uri, restarting: Boolean) {
        Thread {
            try {
                check(contentResolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission && it.isWritePermission })
                val bridge = SyncFolderBridge(this,tree)
                val descriptor = bridge.descriptor()
                fun exchange(path: String, body: String? = null, status: Int = 200, createOnly: Boolean = false, token: String = descriptor.getValue("bridge_token")): String {
                    val connection = URL(descriptor.getValue("bridge_url") + path).openConnection() as HttpURLConnection
                    try {
                        connection.setRequestProperty("Authorization", "Bearer " + token)
                        if (createOnly) connection.setRequestProperty("If-None-Match", "*")
                        if (body != null) {
                            val bytes = body.toByteArray()
                            connection.requestMethod = "PUT"
                            connection.doOutput = true
                            connection.setFixedLengthStreamingMode(bytes.size)
                            connection.outputStream.use { it.write(bytes) }
                        }
                        check(connection.responseCode == status) { "HTTP ${connection.responseCode} for $path" }
                        if (status != 200) return ""
                        return connection.inputStream.bufferedReader().use { it.readText() }
                    } finally { connection.disconnect() }
                }
                val path = "/file?path=devices/abc.json"
                val objectPath = "/file?path=objects/" + "a".repeat(64)
                exchange(objectPath, status = 401, token = "expired")
                if (!restarting) {
                    exchange(objectPath, status = 404)
                    exchange(objectPath, "fixture object")
                    exchange(objectPath, "do not replace", status = 412, createOnly = true)
                    check(exchange(objectPath) == "fixture object")
                    exchange(path,"first")
                    exchange(path,"complete")
                    check(exchange(path) == "complete")
                    // Interrupt a provider's nontransactional rename before the
                    // new document has acquired the live manifest's name.
                    val id = DocumentsContract.getTreeDocumentId(tree) + "/devices/abc.json"
                    checkNotNull(DocumentsContract.renameDocument(contentResolver,DocumentsContract.buildDocumentUriUsingTree(tree,id),"abc.json.previous-100"))
                } else {
                    check(exchange("/list?path=devices").contains("abc.json"))
                    check(exchange(path) == "complete")
                    check(exchange(objectPath) == "fixture object")
                    contentResolver.releasePersistableUriPermission(tree, flags)
                    exchange(objectPath, status = 403)
                }
                bridge.close()
                Log.i("SyncGrantFixture", if (restarting) "PASS restored" else "PASS first")
            } catch (e: Throwable) {
                Log.e("SyncGrantFixture","FAIL",e)
            } finally { runOnUiThread { finish() } }
        }.start()
    }
}
