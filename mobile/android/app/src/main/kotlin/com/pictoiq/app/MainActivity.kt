package com.pictoiq.app

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CancellationException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

class MainActivity : FlutterActivity() {
    private val reelExecutor = Executors.newSingleThreadExecutor()
    private var pendingAudioPicker: MethodChannel.Result? = null
    @Volatile
    private var reelProgressSink: EventChannel.EventSink? = null
    // Copying a chosen audio file can take a while, so it must not run on the
    // main thread (the app would stop responding).
    private val audioExecutor = Executors.newSingleThreadExecutor()
    // Each reel gets its own cancel flag, so a late cancel for an earlier reel
    // cannot stop the next one.
    private val activeReelCancel = AtomicReference<AtomicBoolean?>(null)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.pictoiq.app/video_reel/progress",
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                reelProgressSink = events
            }

            override fun onCancel(arguments: Any?) {
                reelProgressSink = null
            }
        })
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.pictoiq.app/device",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "freeBytes" -> {
                    try {
                        val stat = StatFs(Environment.getDataDirectory().path)
                        result.success(stat.availableBytes)
                    } catch (error: Exception) {
                        result.error("storage_unavailable", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.pictoiq.app/video_reel",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickReelAudio" -> pickReelAudio(result)
                "discardReelAudio" -> {
                    deletePickedAudio(call.argument<String>("audioPath"))
                    result.success(null)
                }
                "cancelBestMomentsReel" -> {
                    activeReelCancel.get()?.set(true)
                    result.success(null)
                }
                "createBestMomentsReel" -> createBestMomentsReel(call, result)
                "saveReelToDevice" -> saveReelToDevice(call, result)
                else -> result.notImplemented()
            }
        }
    }

    private fun pickReelAudio(result: MethodChannel.Result) {
        if (pendingAudioPicker != null) {
            result.error("picker_busy", "An audio file picker is already open.", null)
            return
        }
        pendingAudioPicker = result
        try {
            startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "audio/*"
                },
                AUDIO_PICK_REQUEST,
            )
        } catch (error: Exception) {
            pendingAudioPicker = null
            result.error("audio_picker_failed", error.message, null)
        }
    }

    private fun createBestMomentsReel(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val imagePaths = call.argument<List<String>>("imagePaths")
        val outputPath = call.argument<String>("outputPath")
        val audioPath = call.argument<String>("audioPath")
        val secondsPerPhoto = call.argument<Int>("secondsPerPhoto") ?: 3
        val transitionMillis = call.argument<Int>("transitionMillis") ?: 400
        val title = call.argument<String>("title").orEmpty().take(60)
        val titleStyle = call.argument<String>("titleStyle") ?: "clean"
        if (imagePaths.isNullOrEmpty() || outputPath.isNullOrBlank()) {
            result.error("invalid_arguments", "Photos and output path are required.", null)
            return
        }
        if (secondsPerPhoto !in 2..6 || transitionMillis !in setOf(0, 250, 400, 500, 750, 1000)) {
            result.error("invalid_arguments", "Reel timing settings are out of range.", null)
            return
        }
        if (titleStyle !in setOf("clean", "bold", "elegant")) {
            result.error("invalid_arguments", "The title style is not supported.", null)
            return
        }

        val cancelFlag = AtomicBoolean(false)
        activeReelCancel.set(cancelFlag)
        reportReelProgress(0.0)
        reelExecutor.execute {
            try {
                val path = PhotoReelEncoder().create(
                    imagePaths,
                    outputPath,
                    audioPath,
                    secondsPerPhoto,
                    transitionMillis,
                    title,
                    titleStyle,
                    shouldCancel = { cancelFlag.get() },
                ) { progress -> reportReelProgress(progress) }
                // The audio copy is kept: the person can go back from the
                // preview and make the reel again with the same music. The app
                // removes it when the reel editor closes.
                Handler(Looper.getMainLooper()).post {
                    reelProgressSink?.success(1.0)
                    result.success(path)
                }
            } catch (error: CancellationException) {
                Handler(Looper.getMainLooper()).post {
                    result.error(
                        "reel_creation_cancelled",
                        "Reel creation was cancelled.",
                        null,
                    )
                }
            } catch (error: Exception) {
                Handler(Looper.getMainLooper()).post {
                    result.error(
                        "reel_creation_failed",
                        error.message ?: "The reel could not be created.",
                        null,
                    )
                }
            } finally {
                activeReelCancel.compareAndSet(cancelFlag, null)
            }
        }
    }

    /// Copies a finished reel into the phone's Movies/PictoIQ folder through
    /// the media store, which needs no storage permission on Android 10+.
    private fun saveReelToDevice(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrBlank()) {
            result.error("invalid_arguments", "The reel to save is missing.", null)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.error(
                "save_unsupported",
                "Saving to the phone needs Android 10 or newer. Use Share instead.",
                null,
            )
            return
        }
        audioExecutor.execute {
            try {
                val source = File(path).canonicalFile
                if (
                    source.parentFile != cacheDir.canonicalFile ||
                    !source.name.startsWith("pictoiq_best_moments_") ||
                    !source.exists()
                ) {
                    throw IllegalArgumentException("This reel can no longer be saved.")
                }
                val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
                val values = ContentValues().apply {
                    put(MediaStore.Video.Media.DISPLAY_NAME, "PictoIQ-reel-$stamp.mp4")
                    put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                    put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/PictoIQ")
                    put(MediaStore.Video.Media.IS_PENDING, 1)
                }
                val resolver = contentResolver
                val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                    ?: throw IllegalStateException("The phone would not create the file.")
                try {
                    val output = resolver.openOutputStream(uri)
                        ?: throw IllegalStateException("The phone would not open the file.")
                    output.use { out -> source.inputStream().use { it.copyTo(out) } }
                    val done = ContentValues().apply {
                        put(MediaStore.Video.Media.IS_PENDING, 0)
                    }
                    resolver.update(uri, done, null, null)
                } catch (error: Exception) {
                    resolver.delete(uri, null, null)
                    throw error
                }
                Handler(Looper.getMainLooper()).post {
                    result.success("Saved to Movies/PictoIQ.")
                }
            } catch (error: Exception) {
                Handler(Looper.getMainLooper()).post {
                    result.error(
                        "save_failed",
                        error.message ?: "The reel could not be saved.",
                        null,
                    )
                }
            }
        }
    }

    private fun deletePickedAudio(path: String?) {
        if (path == null) return
        try {
            val audioFile = File(path).canonicalFile
            if (
                audioFile.parentFile == cacheDir.canonicalFile &&
                audioFile.name.startsWith("pictoiq_reel_audio_")
            ) {
                audioFile.delete()
            }
        } catch (error: Exception) {
            android.util.Log.w("PictoIq", "Could not remove the temporary audio copy.", error)
        }
    }

    private fun reportReelProgress(progress: Double) {
        Handler(Looper.getMainLooper()).post {
            reelProgressSink?.success(progress.coerceIn(0.0, 1.0))
        }
    }

    @Deprecated("Deprecated in Android")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != AUDIO_PICK_REQUEST) return

        val pending = pendingAudioPicker
        pendingAudioPicker = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            pending?.success(null)
            return
        }

        val uri = data.data!!
        // Copy on a background thread and answer on the main thread.
        audioExecutor.execute {
            val copiedFile = File(cacheDir, "pictoiq_reel_audio_${System.nanoTime()}")
            try {
                val source = contentResolver.openInputStream(uri)
                    ?: throw IllegalStateException("The selected audio file could not be opened.")
                var copied = 0L
                source.use { input ->
                    FileOutputStream(copiedFile).use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            copied += read
                            if (copied > MAX_AUDIO_BYTES) {
                                throw AudioTooLargeException()
                            }
                            output.write(buffer, 0, read)
                        }
                    }
                }
                Handler(Looper.getMainLooper()).post { pending?.success(copiedFile.absolutePath) }
            } catch (error: AudioTooLargeException) {
                copiedFile.delete()
                Handler(Looper.getMainLooper()).post {
                    pending?.error(
                        "audio_too_large",
                        "That audio file is larger than 50 MB.",
                        null,
                    )
                }
            } catch (error: Exception) {
                copiedFile.delete()
                Handler(Looper.getMainLooper()).post {
                    pending?.error("audio_file_unavailable", error.message, null)
                }
            }
        }
    }

    private class AudioTooLargeException : Exception()

    override fun onDestroy() {
        // Stop an encode that is still running; nobody is waiting for it.
        activeReelCancel.get()?.set(true)
        reelProgressSink = null
        pendingAudioPicker?.error("activity_closed", "The audio picker was closed.", null)
        pendingAudioPicker = null
        audioExecutor.shutdown()
        reelExecutor.shutdown()
        try {
            if (!reelExecutor.awaitTermination(1, TimeUnit.SECONDS)) {
                reelExecutor.shutdownNow()
            }
        } catch (error: InterruptedException) {
            reelExecutor.shutdownNow()
            Thread.currentThread().interrupt()
        }
        super.onDestroy()
    }

    private companion object {
        const val AUDIO_PICK_REQUEST = 7124
        const val MAX_AUDIO_BYTES = 50L * 1024 * 1024
    }
}
