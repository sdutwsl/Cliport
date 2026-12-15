package dev.sdutwsl.cliport

import android.inputmethodservice.InputMethodService
import android.view.View
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import java.util.concurrent.Executors

/** User-selected clipboard panel. No key events or text from the host field are read. */
class ClipKeyboard : InputMethodService() {
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var status: TextView

    private fun runCommand(cmd: JSONObject, done: (JSONObject) -> Unit) {
        worker.execute {
            try {
                val result = KeyboardBridge.request(cmd)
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
        runCommand(KeyboardBridge.start(this)) {
            status.text = "Cliport · ${it.optString("name")}"
        }
        return panel
    }

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }
}
