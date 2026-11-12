package com.insdruva.app

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.AtomicFile
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.concurrent.Executors

/** User-selected files are copied into private storage only after Dart validates the map. */
class IndoorFiles(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val saved = AtomicFile(File(activity.filesDir, "indoor-map-v1.json"))
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: MethodChannel.Result? = null
    private var closed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> {
                if (pending != null) {
                    result.error("busy", "A map is already being selected.", null)
                    return
                }
                pending = result
                try {
                    val chooser = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    activity.startActivityForResult(chooser, requestCode)
                } catch (e: Exception) {
                    pending = null
                    result.error("picker", "Could not open the Android file picker.", null)
                }
            }
            "last" -> runIo(result) {
                try { saved.openRead().use(::readBounded) } catch (_: FileNotFoundException) { null }
            }
            "save" -> {
                val bytes = call.arguments as? ByteArray
                if (bytes == null || bytes.isEmpty() || bytes.size > limit) {
                    result.error("invalid", "The phone map must be under 16 MB.", null)
                    return
                }
                runIo(result) {
                    val output = saved.startWrite()
                    try {
                        output.write(bytes)
                        saved.finishWrite(output)
                    } catch (e: Exception) {
                        saved.failWrite(output)
                        throw e
                    }
                    null
                }
            }
            else -> result.notImplemented()
        }
    }

    fun onResult(code: Int, status: Int, data: Intent?): Boolean {
        if (code != requestCode) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null) result.success(null)
        else runIo(result) {
            activity.contentResolver.openInputStream(uri)?.use(::readBounded)
                ?: throw IllegalArgumentException("The selected file could not be opened.")
        }
        return true
    }

    private fun readBounded(input: InputStream): ByteArray {
        val bytes = ByteArrayOutputStream()
        val buffer = ByteArray(32 * 1024)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            require(bytes.size() + count <= limit) { "The phone map must be under 16 MB." }
            bytes.write(buffer, 0, count)
        }
        return bytes.toByteArray()
    }

    private fun runIo(result: MethodChannel.Result, task: () -> Any?) {
        io.execute {
            val outcome = runCatching(task)
            main.post {
                if (!closed) outcome.fold(
                    onSuccess = { result.success(it) },
                    onFailure = { result.error("map_file", it.message ?: "Could not read or save this map.", null) }
                )
            }
        }
    }

    fun close() {
        closed = true
        pending?.success(null)
        pending = null
        io.shutdown()
    }

    companion object {
        private const val requestCode = 8143
        private const val limit = 16 * 1024 * 1024
    }
}
