package dev.sdutwsl.cliport

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

internal fun Context.safeText(): String? {
    val clipboard = getSystemService(ClipboardManager::class.java) ?: return null
    val clip = clipboard.primaryClip ?: return null
    if (clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return null
    return if (clip.itemCount > 0) clip.getItemAt(0).text?.toString() else null
}

class MainActivity : FlutterActivity() {
    private var multicast: WifiManager.MulticastLock? = null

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
                    "readSafeText" -> result.success(if (hasWindowFocus()) safeText() else null)
                    else -> result.notImplemented()
                }
            }
    }
}
