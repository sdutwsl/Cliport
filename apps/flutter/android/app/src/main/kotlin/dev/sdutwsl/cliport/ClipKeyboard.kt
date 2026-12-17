package dev.sdutwsl.cliport

import android.inputmethodservice.InputMethodService
import android.view.View
import android.view.inputmethod.EditorInfo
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
    private var session = 0

    private fun runCommand(cmd: JSONObject? = null, done: (JSONObject) -> Unit) {
        val activeSession = session
        worker.execute {
            val result = runCatching { KeyboardBridge.request(cmd ?: KeyboardBridge.start(this)) }
            status.post {
                if (activeSession == session && isInputViewShown) {
                    result.onSuccess(done).onFailure {
                        status.text = "请打开 Cliport 检查连接，或确认内容未被过滤"
                    }
                }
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
        return panel
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        session++
        SyncService.keyboardVisible = true
        // Android can reuse a hidden input view after the foreground-only
        // engine was released. Restore it each time the panel is shown.
        status.text = "Cliport · 连接中"
        runCommand {
            status.text = "Cliport · ${it.optString("name")}"
        }
    }

    private fun releasePanel() {
        session++
        SyncService.keyboardVisible = false
        SyncService.releaseIfIdle(applicationContext)
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        releasePanel()
        super.onFinishInputView(finishingInput)
    }

    override fun onDestroy() {
        releasePanel()
        worker.shutdownNow()
        super.onDestroy()
    }
}
