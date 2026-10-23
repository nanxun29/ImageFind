package com.imagefind.transfer

import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.LinearLayout
import android.widget.Button
import io.flutter.plugin.common.MethodChannel

/** Credentials are captured only from the provider's own HTTPS requests. */
class CloudLogin(private val activity: Activity) {
    private var pending: MethodChannel.Result? = null
    private var dialog: Dialog? = null
    private var web: WebView? = null
    fun open(result: MethodChannel.Result) {
        if (pending != null) { result.error("busy", "已有网盘登录正在进行", null); return }
        pending = result
        val view = WebView(activity)
        web = view
        view.settings.userAgentString = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        view.settings.useWideViewPort = true
        view.settings.loadWithOverviewMode = true
        view.settings.builtInZoomControls = true
        view.settings.displayZoomControls = false
        view.settings.javaScriptEnabled = true
        view.settings.domStorageEnabled = true
        view.settings.allowFileAccess = false
        view.settings.allowContentAccess = false
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(v: WebView?, request: WebResourceRequest?): Boolean {
                val scheme = request?.url?.scheme ?: return true
                // Keep the login inside the browser instead of invoking the cloud app.
                return scheme != "https" && scheme != "http"
            }
            override fun shouldInterceptRequest(v: WebView?, request: WebResourceRequest?): WebResourceResponse? {
                val uri = request?.url ?: return null
                val host = uri.host ?: return null
                if (uri.scheme == "https" && (host == "yun.139.com" || host.endsWith(".yun.139.com"))) {
                    val auth = request.requestHeaders.entries.firstOrNull { it.key.equals("Authorization", true) }?.value
                    if (auth?.startsWith("Basic ", true) == true) activity.runOnUiThread {
                        val reply = pending
                        pending = null
                        reply?.success(auth.substring(6).trim())
                        dialog?.dismiss()
                    }
                }
                return null
            }
        }
        val layout = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; setBackgroundColor(Color.WHITE) }
        layout.addView(Button(activity).apply { text = "关闭移动云盘登录"; setOnClickListener { dialog?.dismiss() } })
        layout.addView(view, LinearLayout.LayoutParams(-1, 0, 1f))
        dialog = Dialog(activity, android.R.style.Theme_Material_Light_NoActionBar).apply {
            setContentView(layout)
            setOnDismissListener { pending?.success(null); pending = null; view.stopLoading(); view.destroy(); web = null; dialog = null }
            show()
        }
        view.loadUrl("https://yun.139.com/w/")
    }
    fun close() { dialog?.dismiss() }
}
