package com.imagefind.mobile

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    private var originalBrightness: Float? = null
    private var oauth: OAuthBridge? = null
    private var transfers: MethodChannel? = null
    private var saf: SafFolderChannel? = null
    private var thumbnails: ThumbnailChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PlaybackPreloadService.attach(this, MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/playback_preload"))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/offline_open")
            .setMethodCallHandler(OfflineOpenChannel(this))
        TransferAwake.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/display")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "brightness" -> {
                        val current = window.attributes.screenBrightness
                        val value = if (current >= 0) current else
                            android.provider.Settings.System.getInt(contentResolver,
                                android.provider.Settings.System.SCREEN_BRIGHTNESS, 128) / 255f
                        result.success(value.toDouble())
                    }
                    "setBrightness" -> {
                        val value = (call.arguments as? Number)?.toFloat()
                        if (value == null || !value.isFinite()) {
                            result.error("invalid-brightness", "亮度值无效", null)
                        } else {
                            val attrs = window.attributes
                            if (originalBrightness == null) originalBrightness = attrs.screenBrightness
                            attrs.screenBrightness = value.coerceIn(0.01f, 1f)
                            window.attributes = attrs
                            result.success(null)
                        }
                    }
                    "restoreBrightness" -> {
                        originalBrightness?.let { value ->
                            val attrs = window.attributes
                            attrs.screenBrightness = value
                            window.attributes = attrs
                        }
                        originalBrightness = null
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        AuthRefreshLock.attach(MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/auth_lock"))
        oauth = OAuthBridge(this, MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/oauth"))
        oauth?.receive(intent)
        transfers = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TransferHost.CHANNEL).also {
            TransferHost.attach(this, it)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/transfer_permissions")
            .setMethodCallHandler { call, result ->
                if (call.method == "notifications") {
                    if (android.os.Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 4815)
                    }
                    result.success(null)
                } else result.notImplemented()
            }
        if (intent?.getBooleanExtra("transfers", false) == true) TransferHost.opened()
        val channel = SafFolderChannel(this)
        // The stager writes next to the app's private files so the Dart side can
        // adopt the copy without another pass over the data.
        channel.attachStagingRoot { File(filesDir, "upload_queue") }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SafFolderChannel.CHANNEL)
            .setMethodCallHandler(channel)
        saf = channel
        saf?.receiveShare(intent)
        thumbnails = ThumbnailChannel(this).also {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/thumbnails")
                .setMethodCallHandler(it)
        }
    }

    override fun onDestroy() {
        transfers?.let { TransferHost.detach(it) }
        TransferAwake.close(); saf?.close()
        thumbnails?.close()
        super.onDestroy()
    }

    override fun onStart() {
        super.onStart()
        TransferHost.resumeVisible(); TransferAwake.visible(true)
    }

    override fun onStop() {
        TransferAwake.visible(false); TransferHost.pauseVisible()
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        oauth?.receive(intent)
        saf?.receiveShare(intent)
        if (intent.getBooleanExtra("transfers", false)) TransferHost.opened()
    }

    @Deprecated("FlutterActivity forwards results for plugins via this hook")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (saf?.handleActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }
}
