package dev.sdutwsl.cliport

import android.content.Context
import org.json.JSONObject
import java.io.File

/** JNI and Flutter share the same Rust runtime and one profile lock. */
internal object KeyboardBridge {
    init { System.loadLibrary("cliport_ffi") }
    external fun invoke(payload: String): String

    fun request(command: JSONObject): JSONObject {
        val response = JSONObject(invoke(command.toString()))
        if (response.has("error")) throw IllegalStateException(response.getString("error"))
        return response.optJSONObject("result") ?: JSONObject()
    }

    fun command(op: String) = JSONObject().put("op", op)

    fun start(context: Context): JSONObject {
        val prefs = File(context.filesDir, "preferences.json")
        val config = if (prefs.exists()) JSONObject(prefs.readText()) else JSONObject()
        config.put("dir", File(context.filesDir, "profile").path)
            .put("platform", "Android")
        if (!config.has("text_only")) config.put("text_only", true)
        return command("start").put("config", config)
    }
}
