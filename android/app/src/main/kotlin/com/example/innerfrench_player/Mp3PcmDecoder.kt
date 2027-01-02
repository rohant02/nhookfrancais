package com.example.innerfrench_player

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.nio.ByteOrder
import kotlin.math.floor

/**
 * Streams an MP3 (or any MediaExtractor-supported audio file) into mono 16 kHz
 * normalized `FloatArray` PCM chunks in `[-1f, 1f]` using Android's built-in
 * `MediaExtractor` + `MediaCodec` (zero FFmpeg APK bloat).
 */
object Mp3PcmDecoder {
    private const val TARGET_SAMPLE_RATE = 16000
    private const val CHUNK_FRAMES = 16000 * 8 // 8 seconds per callback
    private const val TIMEOUT_US = 10_000L

    fun decodeToMono16kFloat(
        filePath: String,
        isCancelled: () -> Boolean,
        onChunk: (pcm: FloatArray, count: Int, progress: Float) -> Unit,
    ) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(filePath)
            var audioTrackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val trackFormat = extractor.getTrackFormat(i)
                val mime = trackFormat.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    format = trackFormat
                    break
                }
            }
            if (audioTrackIndex == -1 || format == null) {
                throw IllegalArgumentException("No audio track found in $filePath")
            }

            extractor.selectTrack(audioTrackIndex)
            val mime = format.getString(MediaFormat.KEY_MIME)!!
            val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(1L)
            } else {
                0L
            }

            var inputSampleRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                44100
            }
            var channelCount = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
            } else {
                1
            }

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()

            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false

            val outChunk = FloatArray(CHUNK_FRAMES)
            var outCount = 0

            // Linear resampler state across decoded buffers
            var resamplePhase = 0.0
            var prevSample = 0.0f
            var hasPrevSample = false
            var lastProgress = 0.0f

            fun emitSample(sample: Float) {
                outChunk[outCount++] = sample.coerceIn(-1.0f, 1.0f)
                if (outCount >= CHUNK_FRAMES) {
                    onChunk(outChunk, outCount, lastProgress)
                    outCount = 0
                }
            }

            fun processMonoFrame(sample: Float) {
                if (inputSampleRate == TARGET_SAMPLE_RATE) {
                    emitSample(sample)
                    return
                }
                val step = inputSampleRate.toDouble() / TARGET_SAMPLE_RATE.toDouble()
                if (!hasPrevSample) {
                    prevSample = sample
                    hasPrevSample = true
                    emitSample(sample)
                    resamplePhase = step
                    return
                }
                while (resamplePhase <= 1.0) {
                    val interp = prevSample + (sample - prevSample) * resamplePhase.toFloat()
                    emitSample(interp)
                    resamplePhase += step
                }
                resamplePhase -= 1.0
                prevSample = sample
            }

            while (!outputDone) {
                if (isCancelled()) return

                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)
                        val sampleSize = if (inBuf != null) {
                            extractor.readSampleData(inBuf, 0)
                        } else {
                            -1
                        }
                        if (sampleSize < 0) {
                            codec.queueInputBuffer(
                                inIdx,
                                0,
                                0,
                                0L,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            val pts = extractor.sampleTime.coerceAtLeast(0L)
                            if (durationUs > 0L) {
                                lastProgress = (pts.toFloat() / durationUs.toFloat())
                                    .coerceIn(0.0f, 0.99f)
                            }
                            codec.queueInputBuffer(inIdx, 0, sampleSize, pts, 0)
                            extractor.advance()
                        }
                    }
                }

                val outIdx = codec.dequeueOutputBuffer(info, TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val newFmt = codec.outputFormat
                        if (newFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            inputSampleRate = newFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (newFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channelCount = newFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                                .coerceAtLeast(1)
                        }
                    }

                    outIdx >= 0 -> {
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                        if (info.size > 0) {
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null) {
                                outBuf.position(info.offset)
                                outBuf.limit(info.offset + info.size)
                                val shortBuf = outBuf.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                                val totalShorts = shortBuf.remaining()
                                val frameCount = totalShorts / channelCount
                                var i = 0
                                while (i < frameCount) {
                                    var sum = 0.0f
                                    var ch = 0
                                    while (ch < channelCount) {
                                        sum += shortBuf.get() / 32768.0f
                                        ch++
                                    }
                                    val mono = sum / channelCount
                                    processMonoFrame(mono)
                                    i++
                                }
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                    }
                }
            }

            if (outCount > 0 && !isCancelled()) {
                onChunk(outChunk, outCount, 1.0f)
            }
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {
            }
            try {
                codec?.release()
            } catch (_: Exception) {
            }
            try {
                extractor.release()
            } catch (_: Exception) {
            }
        }
    }
}
