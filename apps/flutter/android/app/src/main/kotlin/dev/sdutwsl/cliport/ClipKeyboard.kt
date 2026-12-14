package dev.sdutwsl.cliport

import android.inputmethodservice.InputMethodService
import android.view.View
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

internal object KeyboardBridge {
    init { System.loadLibrary("cliport_ffi") }
    external fun invoke(payload: String): String
}

/** User-selected clipboard panel. No key events or text from the host field are read. */
class ClipKeyboard : InputMethodService() {
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var status: TextView

    private fun request(cmd: JSONObject): JSONObject {
        val response = JSONObject(KeyboardBridge.invoke(cmd.toString()))
        if (response.has("error")) throw IllegalStateException(response.getString("error"))
        return response.optJSONObject("result") ?: JSONObject()
    }

    private fun runCommand(cmd: JSONObject, done: (JSONObject) -> Unit) {
        worker.execute {
            try {
                val result = request(cmd)
                status.post { if (isInputViewShown) done(result) }
            } catch (_: Exception) {
                status.post { status.text = "请打开 Cliport 检查连接，或确认内容未被过滤" }
            }
        }
    }

    override fun onCreateInputView(): View {
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(24, 20, 24, 20)
            setBackgroundColor(0xffe4f4ed.toInt())
        }
        status = TextView(this).apply {
            text = "Cliport · 连接中"
            setTextColor(0xff173c39.toInt())
            textSize = 16f
        }
        panel.addView(status)
        fun button(label: String, action: () -> Unit) {
            panel.addView(Button(this).apply {
                text = label
                setOnClickListener { action() }
            })
        }
        button("发送本机剪贴板") {
            val text = safeText()
            if (text.isNullOrBlank()) {
                status.text = "没有可发送的文本"
            } else {
                runCommand(JSONObject().put("op","send").put("text", text)) {
                    status.text = "已送达 ${it.optInt("delivered")} 台设备"
                }
            }
        }
        button("粘贴最新同步文本") {
            runCommand(JSONObject().put("op","read")) {
                val text = it.opt("text") as? String ?: ""
                if (text.isEmpty()) status.text = "暂无文本"
                else currentInputConnection?.commitText(text,1)
            }
        }
        button("切换输入法") {
            getSystemService(InputMethodManager::class.java)?.showInputMethodPicker()
        }
        val prefs = File(filesDir, "preferences.json")
        val config = runCatching { JSONObject(prefs.readText()) }.getOrElse { JSONObject() }
        config.put("dir", File(filesDir,"profile").path)
            .put("platform","Android")
        if (!config.has("text_only")) config.put("text_only", true)
        runCommand(JSONObject().put("op","start").put("config",config)) {
            status.text = "Cliport · ${it.optString("name")}"
        }
        return panel
    }

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }
}
