package dev.sdutwsl.cliport

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.FileNotFoundException
import java.util.UUID

/** One immutable, in-memory PNG. Only the current clipboard URI can be opened. */
class ClipboardImageProvider : ContentProvider() {
    companion object {
        @Volatile private var current: Pair<Uri, ByteArray>? = null

        fun publish(context: Context, png: ByteArray): Uri {
            require(png.size in 1..(12 * 1024 * 1024))
            val uri = Uri.parse("content://${context.packageName}.clipboard/${UUID.randomUUID()}.png")
            current = uri to png
            return uri
        }

        fun clear() { current = null }
    }

    private fun image(uri: Uri): ByteArray? = current?.takeIf { it.first == uri }?.second
    override fun onCreate() = true
    override fun getType(uri: Uri): String? = if (image(uri) != null) "image/png" else null
    override fun query(
        uri: Uri, projection: Array<out String>?, selection: String?,
        selectionArgs: Array<out String>?, sortOrder: String?
    ): Cursor? {
        val data = image(uri) ?: return null
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply {
            addRow(columns.map {
                when (it) {
                    OpenableColumns.DISPLAY_NAME -> "Cliport.png"
                    OpenableColumns.SIZE -> data.size
                    else -> null
                }
            })
        }
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException()
        val data = image(uri) ?: throw FileNotFoundException()
        return openPipeHelper(uri, "image/png", null, data) { output, _, _, _, _ ->
            runCatching {
                ParcelFileDescriptor.AutoCloseOutputStream(output).use { it.write(data) }
            }
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) = 0
}
