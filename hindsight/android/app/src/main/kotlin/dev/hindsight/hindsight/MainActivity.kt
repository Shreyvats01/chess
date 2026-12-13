package dev.hindsight.hindsight

import android.content.Intent
import android.net.Uri
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Forwards PGN handed to the app by the system ("Open with" on a .pgn file,
 * or the share sheet) to Dart over the `dev.hindsight/incoming` channel.
 *
 * - `initialPgn` (Dart -> native): the PGN the app was launched with, once.
 * - `pgn` (native -> Dart): PGN arriving while the app is already running.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingPgn: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pendingPgn = pgnFrom(intent)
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
        private const val MAX_BYTES = 8 * 1024 * 1024
    }
}
