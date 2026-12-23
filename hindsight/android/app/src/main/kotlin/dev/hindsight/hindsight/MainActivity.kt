package dev.hindsight.hindsight

import android.app.ActivityManager
import android.app.ActivityManager.RunningAppProcessInfo
import android.app.ApplicationExitInfo
import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import kotlin.concurrent.thread

/**
 * Forwards PGN handed to the app by the system ("Open with" on a .pgn file,
 * or the share sheet) to Dart over the `dev.hindsight/incoming` channel.
 *
 * - `initialPgn` (Dart -> native): the PGN the app was launched with, once.
 * - `pgn` (native -> Dart): PGN arriving while the app is already running.
 *
 * And answers what only the system knows, over `dev.hindsight/device`:
 *
 * - `memory`: whether this is a low-memory phone, and how the last run ended.
 * - `copyAsset`: copies an asset out of the APK, a piece at a time.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingPgn: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pendingPgn = pgnFrom(intent)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL).setMethodCallHandler(::device)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialPgn" -> {
                        result.success(pendingPgn)
                        pendingPgn = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun device(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "memory" -> result.success(memory())
            "copyAsset" -> copyAsset(call.argument<String>("asset")!!, File(call.argument<String>("to")!!), result)
            else -> result.notImplemented()
        }
    }

    private fun memory(): Map<String, Any?> {
        val activities = getSystemService(ACTIVITY_SERVICE) as ActivityManager
        val answer = mutableMapOf<String, Any?>("lowRam" to activities.isLowRamDevice)
        if (Build.VERSION.SDK_INT >= 30) {
            activities.getHistoricalProcessExitReasons(null, 0, 1).firstOrNull()?.let {
                // Phones that cannot tell a kill for memory report a plain SIGKILL.
                val killed = it.reason == ApplicationExitInfo.REASON_SIGNALED && it.status == SIGKILL &&
                    !ActivityManager.isLowMemoryKillReportSupported()
                answer["exitAt"] = it.timestamp
                answer["exitLowMemory"] = it.reason == ApplicationExitInfo.REASON_LOW_MEMORY || killed
                answer["exitInFront"] = it.importance <= RunningAppProcessInfo.IMPORTANCE_VISIBLE
            }
        }
        return answer
    }

    private fun copyAsset(asset: String, to: File, result: MethodChannel.Result) {
        val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)
        thread(name = "copy-asset") {
            var error: Pair<String, String?>? = null
            try {
                assets.open(key).use { input ->
                    FileOutputStream(to).use { output ->
                        input.copyTo(output, COPY_BYTES)
                        output.fd.sync()
                    }
                }
            } catch (e: FileNotFoundException) {
                error = "missing" to e.message
            } catch (e: IOException) {
                error = "copy" to e.message
            }
            runOnUiThread {
                error?.let { (code, message) -> result.error(code, message, null) } ?: result.success(null)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val pgn = pgnFrom(intent) ?: return
        channel?.invokeMethod("pgn", pgn)
    }

    private fun pgnFrom(intent: Intent?): String? {
        if (intent == null) return null
        val text = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { readUri(it) }
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
                ?: streamExtra(intent)?.let { readUri(it) }
            else -> null
        }
        return text?.takeIf { looksLikePgn(it) }
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }

    private fun readUri(uri: Uri): String? = try {
        contentResolver.openInputStream(uri)?.use { input ->
            val bytes = input.readBytes()
            if (bytes.size > MAX_BYTES) null else String(bytes, Charsets.UTF_8)
        }
    } catch (e: Exception) {
        null
    }

    /** A cheap check so arbitrary shared text doesn't open the import flow. */
    private fun looksLikePgn(text: String): Boolean {
        val head = text.trimStart('﻿', ' ', '\n', '\r', '\t').take(4000)
        return head.startsWith("[") || Regex("""(^|\s)1\.\s*[a-hKQRBNO]""").containsMatchIn(head)
    }

    companion object {
        private const val CHANNEL = "dev.hindsight/incoming"
        private const val DEVICE_CHANNEL = "dev.hindsight/device"
        private const val COPY_BYTES = 1024 * 1024
        private const val SIGKILL = 9
        private const val MAX_BYTES = 8 * 1024 * 1024
    }
}
