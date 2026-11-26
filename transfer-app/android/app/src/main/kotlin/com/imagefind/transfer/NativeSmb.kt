package com.imagefind.transfer

import java.util.concurrent.ConcurrentHashMap
import org.json.JSONObject

@androidx.annotation.Keep
object NativeSmb {
    init { System.loadLibrary("imagefind_smb") }
    private val cancelled = ConcurrentHashMap.newKeySet<String>()
    @JvmStatic fun cancel(key: String) { cancelled.add(key) }
    fun isCancelled(key: String): Boolean = cancelled.contains(key)
    private external fun perform(server: String, share: String, user: String, password: String,
        domain: String, path: String, destination: String, local: String, operation: String,
        encrypt: Boolean, key: String): ByteArray
    fun execute(args: Map<String, Any?>): String {
        val key = args["key"]?.toString().orEmpty()
        fun text(name: String) = args[name]?.toString().orEmpty()
        require(text("host").isNotBlank() && text("share").isNotBlank()) { "缺少 SMB 主机或共享名" }
        try {
            return String(perform(text("host"), text("share"), text("username"), text("password"),
                text("domain"), text("path"), text("destination"), text("local"), text("operation"),
                args["encrypt"] == true, key), Charsets.UTF_8)
        } finally { cancelled.remove(key) }
    }
}
