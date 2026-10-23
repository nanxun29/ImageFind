package com.imagefind.mobile

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    private var oauth: OAuthBridge? = null
    private var transfers: MethodChannel? = null
    private var saf: SafFolderChannel? = null
    private var thumbnails: ThumbnailChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
        thumbnails = ThumbnailChannel(this).also {
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "imagefind/thumbnails")
                .setMethodCallHandler(it)
        }
    }

    override fun onDestroy() {
        transfers?.let { TransferHost.detach(it) }
        saf?.close()
        thumbnails?.close()
        super.onDestroy()
    }

    override fun onStart() {
        super.onStart()
        TransferHost.resumeVisible()
    }

    override fun onStop() {
        TransferHost.pauseVisible()
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        oauth?.receive(intent)
        if (intent.getBooleanExtra("transfers", false)) TransferHost.opened()
    }

    @Deprecated("FlutterActivity forwards results for plugins via this hook")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (saf?.handleActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }
}
