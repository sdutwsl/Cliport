package dev.sdutwsl.cliport

import android.content.ClipData
import android.content.ClipboardManager
import java.io.File
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private fun Context.safeItem(): ClipData.Item? {
    val clipboard = getSystemService(ClipboardManager::class.java) ?: return null
    val clip = clipboard.primaryClip ?: return null
    if (clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return null
    return if (clip.itemCount > 0) clip.getItemAt(0) else null
}

internal fun Context.safeText(): String? = safeItem()?.text?.toString()

class MainActivity : FlutterActivity() {
    private var multicast: WifiManager.MulticastLock? = null

    private var pendingSave: Pair<File, MethodChannel.Result>? = null

    private fun saveFile(file: File, name: String, result: MethodChannel.Result) {
        val inbox = File(filesDir, "profile/inbox").canonicalFile
        if (pendingSave != null || file.canonicalFile.parentFile != inbox || !file.isFile) {
            result.error("file", "文件不可用", null)
            return
        }
        val picker = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/octet-stream")
            .putExtra(Intent.EXTRA_TITLE, name)
        pendingSave = file to result
        try {
            startActivityForResult(picker, 4402)
        } catch (_: Exception) {
            pendingSave = null
            result.error("picker", "无法选择保存位置", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != 4402) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val (source, result) = pendingSave ?: return
        pendingSave = null
        val uri = data?.data
        if (uri == null || resultCode != RESULT_OK) {
            result.success(null)
            return
        }
        Thread {
            try {
                require(uri.scheme == "content")
                requireNotNull(contentResolver.openOutputStream(uri, "wt")).use { target ->
                    source.inputStream().use { it.copyTo(target) }
                }
                runOnUiThread { result.success(null) }
            } catch (_: Exception) {
                runOnUiThread { result.error("write", "无法保存文件", null) }
            }
        }.start()
    }

    override fun onResume() {
        super.onResume()
        val wifi = applicationContext.getSystemService(WifiManager::class.java)
        multicast = wifi?.createMulticastLock("Cliport:mDNS")?.apply { acquire() }
    }

    override fun onPause() {
        multicast?.let { if (it.isHeld) it.release() }
        multicast = null
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.sdutwsl.cliport/share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeText" -> {
                        val text = if (intent.action == Intent.ACTION_SEND && intent.type == "text/plain") {
                            intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
                        } else null
                        intent.removeExtra(Intent.EXTRA_TEXT)
                        // Import into the editor. Only a user's Send action broadcasts it.
                        result.success(text)
                    }
                    "readSafeText" -> {
                        val item = if (hasWindowFocus()) safeItem() else null
                        result.success(item?.text?.let { text ->
                            mutableMapOf("text" to text.toString()).apply {
                                item.htmlText?.takeIf { it.isNotBlank() }?.let { put("html", it) }
                            }
                        })
                    }
                    "writePng", "writeHtml", "writeText" -> {
                        if (!hasWindowFocus()) {
                            result.error("inactive", "请切回 Cliport", null)
                            return@setMethodCallHandler
                        }
                        val value = when (call.method) {
                            "writePng" -> {
                                val uri = ClipboardImageProvider.publish(this, call.arguments as ByteArray)
                                ClipData.newUri(contentResolver, "Cliport", uri)
                            }
                            "writeHtml" -> ClipData.newHtmlText("Cliport",
                                requireNotNull(call.argument<String>("text")),
                                requireNotNull(call.argument<String>("html")))
                            else -> ClipData.newPlainText("Cliport", call.arguments as String)
                        }
                        getSystemService(ClipboardManager::class.java)?.setPrimaryClip(value)
                        if (call.method != "writePng") ClipboardImageProvider.clear()
                        result.success(null)
                    }
                    "saveFile" -> saveFile(File(requireNotNull(call.argument<String>("path"))),
                        requireNotNull(call.argument<String>("name")), result)
                    else -> result.notImplemented()
                }
            }
    }
}
