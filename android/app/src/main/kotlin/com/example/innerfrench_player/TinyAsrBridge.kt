package com.example.innerfrench_player

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class TinyAsrBridge(messenger: BinaryMessenger) {
    companion object {
        private const val METHOD_CHANNEL = "com.example.innerfrench_player/tinyasr"
        private const val EVENT_CHANNEL = "com.example.innerfrench_player/tinyasr_events"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private val cancelledIds = ConcurrentHashMap<String, AtomicBoolean>()

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    private var cachedModelsPtr: Long = 0L
    private var cachedModelKey: String = ""

    init {
        EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            },
        )

        MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> result.success(TinyAsrNative.isAvailable)

                "cancel" -> {
                    val episodeId = call.argument<String>("episodeId")
                    if (!episodeId.isNullOrEmpty()) {
                        cancelledIds[episodeId]?.set(true)
                    }
                    result.success(null)
                }

                "transcribeFile" -> {
                    val episodeId = call.argument<String>("episodeId") ?: ""
                    val mp3Path = call.argument<String>("mp3Path") ?: ""
                    val asrModelPath = call.argument<String>("asrModelPath") ?: ""
                    val vadModelPath = call.argument<String>("vadModelPath") ?: ""
                    val lang = call.argument<String>("lang") ?: "fr"
                    val beam = call.argument<Int>("beam") ?: 0

                    if (!TinyAsrNative.isAvailable) {
                        result.error(
                            "TINYASR_UNAVAILABLE",
                            "TinyASR native library (libtinyasr_jni.so) is not bundled in this build.",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    if (mp3Path.isBlank() || !File(mp3Path).exists()) {
                        result.error("MISSING_AUDIO", "Audio file not found: $mp3Path", null)
                        return@setMethodCallHandler
                    }
                    if (!File(asrModelPath).exists() || !File(vadModelPath).exists()) {
                        result.error("MISSING_MODEL", "TinyASR model files not found.", null)
                        return@setMethodCallHandler
                    }

                    val cancelFlag = AtomicBoolean(false)
                    cancelledIds[episodeId] = cancelFlag

                    executor.execute {
                        try {
                            val wordsJson = runTranscription(
                                episodeId = episodeId,
                                mp3Path = mp3Path,
                                asrModelPath = asrModelPath,
                                vadModelPath = vadModelPath,
                                lang = lang,
                                beam = beam,
                                cancelFlag = cancelFlag,
                            )
                            mainHandler.post { result.success(wordsJson) }
                        } catch (e: InterruptedException) {
                            emitEvent(episodeId, "cancelled", 0.0, 0.0, "Cancelled by user")
                            mainHandler.post {
                                result.error("CANCELLED", "Transcription cancelled", null)
                            }
                        } catch (e: Exception) {
                            emitEvent(episodeId, "error", 0.0, 0.0, e.message)
                            mainHandler.post {
                                result.error(
                                    "TINYASR_ERROR",
                                    e.message ?: "TinyASR transcription failed",
                                    null,
                                )
                            }
                        } finally {
                            cancelledIds.remove(episodeId)
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun ensureModelsLoaded(asrPath: String, vadPath: String): Long {
        val key = "$asrPath|$vadPath"
        if (cachedModelsPtr != 0L && cachedModelKey == key) {
            return cachedModelsPtr
        }
        if (cachedModelsPtr != 0L) {
            TinyAsrNative.nativeFreeModels(cachedModelsPtr)
            cachedModelsPtr = 0L
        }
        val threads = (Runtime.getRuntime().availableProcessors() / 2).coerceIn(2, 4)
        val ptr = TinyAsrNative.nativeLoadModels(asrPath, vadPath, threads)
        cachedModelsPtr = ptr
        cachedModelKey = key
        return ptr
    }

    private fun runTranscription(
        episodeId: String,
        mp3Path: String,
        asrModelPath: String,
        vadModelPath: String,
        lang: String,
        beam: Int,
        cancelFlag: AtomicBoolean,
    ): String {
        emitEvent(episodeId, "loading", 0.02, 0.0, "Loading French TinyASR model...")
        val modelsPtr = ensureModelsLoaded(asrModelPath, vadModelPath)
        val filePtr = TinyAsrNative.nativeFileNew(modelsPtr, lang, beam)
        val allWords = JSONArray()

        fun drainReady() {
            while (true) {
                val chunkJson = TinyAsrNative.nativeFileNext(filePtr) ?: break
                val arr = JSONArray(chunkJson)
                for (i in 0 until arr.length()) {
                    allWords.put(arr.get(i))
                }
            }
        }

        try {
            var lastEmitMs = 0L
            Mp3PcmDecoder.decodeToMono16kFloat(
                filePath = mp3Path,
                isCancelled = { cancelFlag.get() },
                onChunk = { pcm, count, decodeProgress ->
                    if (cancelFlag.get()) return@decodeToMono16kFloat
                    TinyAsrNative.nativeFilePush(filePtr, pcm, count)
                    drainReady()
                    val now = System.currentTimeMillis()
                    if (now - lastEmitMs > 250L) {
                        lastEmitMs = now
                        val posSec = TinyAsrNative.nativeFilePosition(filePtr).toDouble()
                        emitEvent(
                            episodeId = episodeId,
                            stage = "transcribing",
                            progress = (0.05 + decodeProgress * 0.90).coerceIn(0.05, 0.95),
                            positionSec = posSec.coerceAtLeast(0.0),
                            message = null,
                        )
                    }
                },
            )

            if (cancelFlag.get()) {
                throw InterruptedException("Cancelled")
            }

            emitEvent(episodeId, "transcribing", 0.96, 0.0, "Finalizing transcript...")
            TinyAsrNative.nativeFileFinish(filePtr)
            drainReady()
            emitEvent(episodeId, "done", 1.0, 0.0, null)
            return allWords.toString()
        } finally {
            TinyAsrNative.nativeFileFree(filePtr)
        }
    }

    private fun emitEvent(
        episodeId: String,
        stage: String,
        progress: Double,
        positionSec: Double,
        message: String?,
    ) {
        val payload = mapOf(
            "episodeId" to episodeId,
            "stage" to stage,
            "progress" to progress,
            "positionSec" to positionSec,
            "message" to message,
        )
        mainHandler.post {
            eventSink?.success(payload)
        }
    }

    fun dispose() {
        executor.shutdownNow()
        if (cachedModelsPtr != 0L) {
            TinyAsrNative.nativeFreeModels(cachedModelsPtr)
            cachedModelsPtr = 0L
        }
    }
}
