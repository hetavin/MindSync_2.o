package com.mindsync.app.mindsync

import android.Manifest
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Native side of the Flutter app's two channels:
 *  - ai.mindsync/notifications: system notifications for security alerts and finished downloads.
 *  - ai.mindsync/files: a temp file for a large download, its copy into Downloads/MindSync, and keep-screen-on.
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val STORAGE_PERM_REQ = 4202
        private const val NOTIF_PERM_REQ = 4203
        private const val TEMP_DIR = "remote-downloads"

        @Volatile
        private var notifChannel: MethodChannel? = null
        private val mainHandler = Handler(Looper.getMainLooper())

        /** Hands a tapped notification button to the running app. False when no app channel is open. */
        fun dispatchNotificationAction(id: String, action: String): Boolean {
            val ch = notifChannel ?: return false
            mainHandler.post {
                ch.invokeMethod("onNotificationAction", mapOf("id" to id, "action" to action))
            }
            return true
        }
    }

    /** Copying big downloads into Downloads must not block the UI thread. */
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** A save waiting for the storage permission answer (Android 6 to 9). */
    private var pendingPermissionAction: (() -> Unit)? = null

    /** Answers the waiting save with an error if the permission answer never comes. */
    private var pendingPermissionCancel: (() -> Unit)? = null
    private var pendingNotifPermResult: MethodChannel.Result? = null

    /** The notification the app was opened from, until Dart takes it. */
    private var pendingLaunchAction: Map<String, String>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        extractNotificationIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val extracted = extractNotificationIntent(intent)
        if (extracted != null) {
            dispatchNotificationAction(extracted["id"] ?: "", extracted["action"] ?: "open")
        }
    }

    private fun extractNotificationIntent(intent: Intent?): Map<String, String>? {
        val id = intent?.getStringExtra(SecurityNotifier.EXTRA_NOTIF_ID) ?: return null
        val action = intent.getStringExtra(SecurityNotifier.EXTRA_ACTION) ?: "open"
        intent.removeExtra(SecurityNotifier.EXTRA_NOTIF_ID)
        intent.removeExtra(SecurityNotifier.EXTRA_ACTION)
        val payload = mapOf("id" to id, "action" to action)
        pendingLaunchAction = payload
        return payload
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        val notifications = MethodChannel(messenger, "ai.mindsync/notifications")
        notifChannel = notifications
        notifications.setMethodCallHandler { call, result -> handleNotifications(call, result) }

        MethodChannel(messenger, "ai.mindsync/files").setMethodCallHandler { call, result ->
            handleFiles(call, result)
        }
    }

    private fun handleNotifications(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasPermission" -> result.success(SecurityNotifier.hasPermission(this))
            "requestPermission" -> {
                // Android 12 and older have no runtime prompt for notifications.
                if (SecurityNotifier.hasPermission(this) || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                    result.success(SecurityNotifier.hasPermission(this))
                } else if (pendingNotifPermResult != null) {
                    result.success(false)
                } else {
                    pendingNotifPermResult = result
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIF_PERM_REQ)
                }
            }
            "showSecurityNotification" -> {
                SecurityNotifier.showSecurityNotification(
                    context = this,
                    id = call.argument<String>("id") ?: "",
                    eventType = call.argument<String>("eventType") ?: "new_device_login",
                    severity = call.argument<String>("severity") ?: "warn",
                    title = call.argument<String>("title") ?: "Security Alert",
                    message = call.argument<String>("message") ?: "",
                    deviceName = call.argument<String>("deviceName"),
                    deviceType = call.argument<String>("deviceType"),
                    os = call.argument<String>("os"),
                    location = call.argument<String>("location"),
                    timeLabel = call.argument<String>("timeLabel"),
                )
                result.success(null)
            }
            "showTaskNotification" -> {
                TaskNotifier.show(
                    this,
                    call.argument<String>("id") ?: "",
                    call.argument<String>("title") ?: "MindSync",
                    call.argument<String>("message") ?: "",
                )
                result.success(null)
            }
            "cancelNotification" -> {
                SecurityNotifier.cancel(this, call.argument<String>("id") ?: "")
                result.success(null)
            }
            "consumePendingAcks" -> result.success(SecurityNotifier.drainPendingAcks(this))
            "consumeInitialAction" -> {
                val act = pendingLaunchAction
                pendingLaunchAction = null
                result.success(act)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleFiles(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // A large download arrives in pieces: Dart writes them into this temp file, then
            // "saveDownloadFile" copies the finished file into Downloads/MindSync.
            "downloadTempPath" -> {
                val dir = File(cacheDir, TEMP_DIR).also { it.mkdirs() }
                result.success(File.createTempFile("dl-", ".part", dir).absolutePath)
            }
            "saveDownloadFile" -> {
                val name = call.argument<String>("name")?.trim()?.ifEmpty { "download" } ?: "download"
                val src = File(call.argument<String>("tempPath") ?: "")
                if (!isInTempDir(src) || !src.isFile) {
                    result.error("INVALID", "Downloaded data is missing.", null)
                    return
                }
                val save = {
                    io.execute {
                        try {
                            val where = saveToDownloads(name, src)
                            main.post { result.success(where) }
                        } catch (e: Exception) {
                            main.post { result.error("SAVE_FAILED", e.message ?: "Failed saving file.", null) }
                        } finally {
                            src.delete()
                        }
                    }
                }
                if (needsStoragePermission()) {
                    if (pendingPermissionAction != null) {
                        result.error("BUSY", "Another download is waiting for storage permission.", null)
                        return
                    }
                    pendingPermissionAction = save
                    pendingPermissionCancel = {
                        src.delete()
                        result.error("CANCELLED", "The download was interrupted. Please try again.", null)
                    }
                    requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), STORAGE_PERM_REQ)
                    return
                }
                save()
            }
            "deleteTemp" -> {
                val f = File(call.argument<String>("tempPath") ?: "")
                if (isInTempDir(f)) f.delete()
                result.success(null)
            }
            // While a download runs the screen stays on: if the phone locks, Android pauses the app.
            "keepScreenOn" -> {
                if (call.argument<Boolean>("on") == true) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Only files this app wrote for downloads may be read or deleted through the channel. */
    private fun isInTempDir(f: File): Boolean =
        f.canonicalPath.startsWith(File(cacheDir, TEMP_DIR).canonicalPath)

    /** Android 6 to 9 need the storage permission to write to the public Downloads folder. */
    private fun needsStoragePermission(): Boolean =
        Build.VERSION.SDK_INT in Build.VERSION_CODES.M until Build.VERSION_CODES.Q &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == NOTIF_PERM_REQ) {
            val res = pendingNotifPermResult
            pendingNotifPermResult = null
            res?.success(SecurityNotifier.hasPermission(this))
            return
        }
        if (requestCode != STORAGE_PERM_REQ) return
        val action = pendingPermissionAction ?: return
        pendingPermissionAction = null
        pendingPermissionCancel = null
        // Denied: saveToDownloads falls back to the app's own folder.
        action()
    }

    override fun onDestroy() {
        notifChannel = null
        pendingNotifPermResult?.success(false)
        pendingNotifPermResult = null
        // The permission answer would reach a new screen instance: answer now so Dart never waits forever.
        pendingPermissionCancel?.invoke()
        pendingPermissionCancel = null
        pendingPermissionAction = null
        io.shutdown() // lets a running copy finish; accepts no new work
        super.onDestroy()
    }

    /** Copies a finished file (streamed, never fully in memory) into Downloads/MindSync. */
    @Suppress("DEPRECATION")
    private fun saveToDownloads(name: String, src: File): String {
        val safeName = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // MediaStore renames a clash ("name (1).ext") by itself.
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/MindSync")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Couldn't create download entry.")
            try {
                contentResolver.openOutputStream(uri)?.use { out -> src.inputStream().use { it.copyTo(out) } }
                    ?: throw IllegalStateException("Couldn't write download stream.")
            } catch (e: Exception) {
                contentResolver.delete(uri, null, null)
                throw e
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
            return "Downloads/MindSync/$safeName"
        }
        // Android 9 and older: the public Downloads/MindSync folder when storage can be written,
        // otherwise the app's own folder.
        val canWritePublic = Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        val publicDir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "MindSync")
        val dir = if (canWritePublic && (publicDir.isDirectory || publicDir.mkdirs())) {
            publicDir
        } else {
            File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: filesDir, "MindSync").also { it.mkdirs() }
        }
        val outFile = uniqueFile(dir, safeName)
        try {
            src.inputStream().use { input -> outFile.outputStream().use { input.copyTo(it) } }
        } catch (e: Exception) {
            outFile.delete()
            throw e
        }
        MediaScannerConnection.scanFile(this, arrayOf(outFile.absolutePath), null, null)
        return outFile.absolutePath
    }

    /** "name.ext", then "name (1).ext", and so on: never overwrite an earlier download. */
    private fun uniqueFile(dir: File, name: String): File {
        var f = File(dir, name)
        if (!f.exists()) return f
        val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        var i = 1
        while (f.exists()) {
            f = File(dir, "${name.substring(0, dot)} ($i)${name.substring(dot)}")
            i++
        }
        return f
    }
}
