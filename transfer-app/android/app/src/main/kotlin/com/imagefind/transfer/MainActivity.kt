package com.imagefind.transfer

import android.content.Intent
import android.content.Context
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        // Activity recreation must not tear down plugins with secure-storage
        // requests in flight or rebuild the user's current navigation state.
        private var uiEngine: FlutterEngine? = null
    }
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        uiEngine ?: FlutterEngine(context.applicationContext).also { uiEngine = it }
    override fun shouldDestroyEngineWithHost(): Boolean = false

    private var saf: SafFolderChannel? = null
    private var transfers: MethodChannel? = null
    private var authLock: MethodChannel? = null
    private var cloudLogin: CloudLogin? = null
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        TransferAwake.attach(this, engine.dartExecutor.binaryMessenger)
        transfers = MethodChannel(engine.dartExecutor.binaryMessenger, TransferHost.CHANNEL).also { TransferHost.attach(this, it) }
        saf = SafFolderChannel(this).also { bridge ->
            bridge.attachStagingRoot { File(filesDir, "upload_queue") }
            MethodChannel(engine.dartExecutor.binaryMessenger, SafFolderChannel.CHANNEL).setMethodCallHandler(bridge)
        }
        saf?.receiveShare(intent)
        authLock = MethodChannel(engine.dartExecutor.binaryMessenger, "imagefind/auth_lock").also { AuthRefreshLock.attach(it) }
        CryptNames.attach(engine.dartExecutor.binaryMessenger)
        cloudLogin = CloudLogin(this)
        MethodChannel(engine.dartExecutor.binaryMessenger, "imagefind/cloud_login").setMethodCallHandler { call, result ->
            if (call.method == "login139") cloudLogin?.open(result) else result.notImplemented()
        }
        TransferStorageChannel.attach(applicationContext, engine.dartExecutor.binaryMessenger) {
            if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED)
                requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 4815)
        }
        if (intent?.getBooleanExtra("transfers", false) == true) TransferHost.opened()
    }
    override fun onStart() { super.onStart(); TransferHost.resumeVisible(); TransferAwake.visible(true) }
    override fun onStop() { TransferAwake.visible(false); TransferHost.pauseVisible(); super.onStop() }
    override fun onDestroy() { authLock?.let { AuthRefreshLock.detach(it) }; authLock = null; transfers?.let { TransferHost.detach(it) }; TransferAwake.close(); saf?.close(); cloudLogin?.close(); super.onDestroy() }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); saf?.receiveShare(intent); if (intent.getBooleanExtra("transfers", false)) TransferHost.opened() }
    @Deprecated("Flutter forwards picker results here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (saf?.handleActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }
}
