package tr.duka.duo

import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Hosts the Flutter UI and answers the few platform calls Duo needs
 * (see lib/src/platform/platform_services.dart).
 */
class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    /** Copies run here, one at a time: a large file takes many seconds. */
    private val copier = Executors.newSingleThreadExecutor()
    private val mainThread = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "deviceName" -> result.success(deviceName())
                    "setMulticastLock" -> {
                        setMulticastLock(call.argument<Boolean>("enabled") == true)
                        result.success(null)
                    }
                    "publishToDownloads" -> {
                        val file = File(call.argument<String>("path")!!)
                        copier.execute {
                            try {
                                val location = publishToDownloads(file)
                                mainThread.post { result.success(location) }
                            } catch (e: Exception) {
                                mainThread.post { result.error("platform", e.message, null) }
                            }
                        }
                    }
                    "openFile" -> result.success(openFile(call.argument<String>("location")!!))
                    "openUrl" -> result.success(openUrl(call.argument<String>("url")!!))
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("platform", e.message, null)
            }
        }
    }

    override fun onDestroy() {
        setMulticastLock(false)
        super.onDestroy()
    }

    /** The name the person gave the device, or its model. */
    private fun deviceName(): String =
        Settings.Global.getString(contentResolver, "device_name")?.takeIf { it.isNotBlank() } ?: Build.MODEL

    /** Android drops multicast packets unless an app holds this lock. */
    private fun setMulticastLock(enabled: Boolean) {
        if (enabled) {
            val lock = multicastLock ?: (applicationContext.getSystemService(WIFI_SERVICE) as WifiManager)
                .createMulticastLock("duo-discovery")
                .apply { setReferenceCounted(false) }
            if (!lock.isHeld) lock.acquire()
            multicastLock = lock
        } else {
            multicastLock?.takeIf { it.isHeld }?.release()
        }
    }

    /**
     * Copies a received file into Downloads/Duo and returns where it is now.
     * Android 10+ uses MediaStore (no permission needed); older versions use
     * the app's own Downloads folder, which also needs no permission.
     */
    private fun publishToDownloads(file: File): String {
        val mime = mimeTypeOf(file.name)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, file.name)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/Duo")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore refused the file")
            try {
                contentResolver.openOutputStream(uri)!!.use { output -> file.inputStream().use { it.copyTo(output) } }
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
            } catch (e: Exception) {
                contentResolver.delete(uri, null, null)
                throw e
            }
            return uri.toString()
        }
        val directory = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), "Duo").apply { mkdirs() }
        var target = File(directory, file.name)
        var counter = 1
        while (target.exists()) {
            target = File(directory, "${file.nameWithoutExtension} ($counter)${file.extension.let { if (it.isEmpty()) "" else ".$it" }}")
            counter++
        }
        file.copyTo(target)
        return target.absolutePath
    }

    private fun openFile(location: String): Boolean {
        val uri = if (location.startsWith("content://")) {
            Uri.parse(location)
        } else {
            FileProvider.getUriForFile(this, "$packageName.files", File(location))
        }
        val mime = contentResolver.getType(uri) ?: mimeTypeOf(location)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            startActivity(intent)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun openUrl(url: String): Boolean {
        val uri = Uri.parse(url)
        if (uri.scheme != "https" && uri.scheme != "mailto") return false
        return try {
            startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun mimeTypeOf(name: String): String {
        val extension = name.substringAfterLast('.', "").lowercase()
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream"
    }

    private companion object {
        const val CHANNEL = "tr.duka.duo/platform"
    }
}
