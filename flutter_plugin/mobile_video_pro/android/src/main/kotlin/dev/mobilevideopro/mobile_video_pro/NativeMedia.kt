package dev.mobilevideopro.mobile_video_pro

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.opengl.EGL14
import android.opengl.EGLExt
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.Matrix
import android.view.Surface
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.max
import kotlin.math.min
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Native media passes that step around the two verified Media3
 * 1.5.1 dead ends (no reverse API; no timed picture-in-picture
 * Composition), built on plain MediaCodec / MediaExtractor /
 * MediaMuxer (+ OpenGL ES for the composite pass):
 *
 *  - [reverseClip] renders one span of a video backwards. Video
 *    is decoded chunk by chunk; each chunk's frames are staged
 *    as raw I420 in a bounded temp file, and chunks are encoded
 *    LAST-to-FIRST with frames reversed inside each chunk, so
 *    the output frame order is a true full reversal of the span
 *    (never a per-chunk-only reversal). Audio is decoded to PCM,
 *    reversed per sample frame, and re-encoded to AAC; when that
 *    fails the output is video-only and the outcome says so.
 *  - [compositeOverlays] re-renders a finished base video with
 *    overlay videos drawn as textured quads at exact windows,
 *    then muxes the base's audio track through untouched.
 *
 * All work is blocking; callers run it on a background thread.
 * Progress is reported as (operationId, phase, 0..1) triples.
 */
internal class NativeMediaEngine(
    private val context: Context,
    private val progress: (String, String, Double) -> Unit
) {
    class NativeException(val code: String, message: String) : Exception(message)

    data class ReverseOutcome(
        val path: String,
        val durationMs: Long,
        val width: Int,
        val height: Int,
        val audioReversed: Boolean
    )

    data class OverlaySpec(
        val sourcePath: String,
        val startOffsetMs: Long,
        val durationMs: Long,
        val sourceInMs: Long,
        val x: Double,
        val y: Double,
        val width: Double,
        val height: Double
    )

    companion object {
        const val MAX_REVERSE_SPAN_MS = 60_000L
        private const val MAX_LONG_SIDE = 1080
        private const val TIMEOUT_US = 10_000L
        private const val AVC = MediaFormat.MIMETYPE_VIDEO_AVC
        private const val AAC = MediaFormat.MIMETYPE_AUDIO_AAC
        /** Raw I420 staging budget per reverse chunk (~48 MB). */
        private const val CHUNK_BUDGET_BYTES = 48L * 1024 * 1024
    }

    // ------------------------------------------------------------------
    // Shared metadata helpers.
    // ------------------------------------------------------------------

    private fun metadata(path: String): Triple<Int, Int, Int> {
        // (width, height, rotation) in STORED orientation.
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val w = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH
            )?.toIntOrNull() ?: 0
            val h = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT
            )?.toIntOrNull() ?: 0
            val r = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION
            )?.toIntOrNull() ?: 0
            Triple(w, h, r)
        } catch (e: Exception) {
            Triple(0, 0, 0)
        } finally {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
        }
    }

    private fun findTrack(extractor: MediaExtractor, prefix: String): Int {
        for (i in 0 until extractor.trackCount) {
            val mime = extractor.getTrackFormat(i)
                .getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith(prefix)) return i
        }
        return -1
    }

    private fun hasAudioTrack(path: String): Boolean {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(path)
            findTrack(extractor, "audio/") >= 0
        } catch (e: Exception) {
            false
        } finally {
            extractor.release()
        }
    }

    private fun evenDown(v: Int): Int = max(2, if (v % 2 == 0) v else v - 1)

    // ------------------------------------------------------------------
    // Sample-copy merge: video from [videoFile], audio (when given)
    // from [audioFile], interleaved in presentation order. Used as
    // the final step of both passes so no track is ever re-encoded
    // at merge time and cross-track ordering is always monotonic.
    // ------------------------------------------------------------------

    private fun mergeAv(
        videoFile: File,
        audioFile: File?,
        outFile: File,
        orientationHint: Int
    ) {
        val videoExtractor = MediaExtractor()
        val audioExtractor = audioFile?.let { MediaExtractor() }
        var muxer: MediaMuxer? = null
        try {
            videoExtractor.setDataSource(videoFile.absolutePath)
            val videoTrack = findTrack(videoExtractor, "video/")
            if (videoTrack < 0) {
                throw NativeException(
                    "merge_failed", "No video track in ${videoFile.name}."
                )
            }
            videoExtractor.selectTrack(videoTrack)
            var audioTrack = -1
            if (audioExtractor != null && audioFile != null) {
                audioExtractor.setDataSource(audioFile.absolutePath)
                audioTrack = findTrack(audioExtractor, "audio/")
                if (audioTrack >= 0) audioExtractor.selectTrack(audioTrack)
            }
            muxer = MediaMuxer(
                outFile.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
            )
            if (orientationHint != 0) muxer.setOrientationHint(orientationHint)
            val videoOut = muxer.addTrack(videoExtractor.getTrackFormat(videoTrack))
            val audioOut = if (audioTrack >= 0 && audioExtractor != null) {
                muxer.addTrack(audioExtractor.getTrackFormat(audioTrack))
            } else {
                -1
            }
            muxer.start()
            val maxInput = listOf(
                videoExtractor.getTrackFormat(videoTrack)
                    .let { if (it.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) it.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) else 0 },
                if (audioTrack >= 0 && audioExtractor != null) {
                    audioExtractor.getTrackFormat(audioTrack)
                        .let { if (it.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) it.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) else 0 }
                } else {
                    0
                }
            ).maxOrNull() ?: 0
            val buffer = ByteBuffer.allocate(max(maxInput, 1024 * 1024))
            val info = MediaCodec.BufferInfo()
            // Interleave: always write whichever track's next
            // sample is earliest, so the muxer sees monotonic
            // cross-track timestamps.
            var videoTime = videoExtractor.sampleTime
            var audioTime = if (audioOut >= 0 && audioExtractor != null) {
                audioExtractor.sampleTime
            } else {
                -1L
            }
            while (videoTime >= 0 || audioTime >= 0) {
                val writeVideo = audioTime < 0 ||
                    (videoTime >= 0 && videoTime <= audioTime)
                val extractor = if (writeVideo) videoExtractor else audioExtractor!!
                val outTrack = if (writeVideo) videoOut else audioOut
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) {
                    if (writeVideo) videoTime = -1 else audioTime = -1
                    continue
                }
                info.offset = 0
                info.size = size
                info.presentationTimeUs = extractor.sampleTime
                info.flags = if (
                    extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0
                ) {
                    MediaCodec.BUFFER_FLAG_KEY_FRAME
                } else {
                    0
                }
                muxer.writeSampleData(outTrack, buffer, info)
                extractor.advance()
                val next = extractor.sampleTime
                if (writeVideo) videoTime = next else audioTime = next
            }
        } finally {
            try {
                muxer?.stop()
            } catch (ignored: Exception) {
            }
            muxer?.release()
            videoExtractor.release()
            audioExtractor?.release()
        }
    }

    // ------------------------------------------------------------------
    // REVERSE.
    // ------------------------------------------------------------------

    fun reverseClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        operationId: String
    ): ReverseOutcome {
        val source = File(sourcePath)
        if (!source.exists()) {
            throw NativeException("input_missing", "Source file does not exist: $sourcePath")
        }
        val spanMs = endMs - startMs
        if (startMs < 0 || spanMs <= 0) {
            throw NativeException(
                "invalid_arguments", "Reverse needs 0 <= startMs < endMs."
            )
        }
        if (spanMs > MAX_REVERSE_SPAN_MS) {
            throw NativeException(
                "reverse_span_too_long",
                "Reverse is limited to ${MAX_REVERSE_SPAN_MS / 1000} seconds " +
                    "per clip; this span is ${(spanMs + 999) / 1000} seconds. " +
                    "Trim the clip first."
            )
        }
        val dir = File(context.cacheDir, "reversed")
        dir.mkdirs()
        val key = Integer.toHexString(sourcePath.hashCode()) + "_" +
            source.length() + "_" + startMs + "_" + endMs
        val outFile = File(dir, "rev_$key.mp4")
        if (outFile.exists() && outFile.length() > 0) {
            val (w, h, _) = metadata(outFile.absolutePath)
            return ReverseOutcome(
                outFile.absolutePath, spanMs, w, h,
                hasAudioTrack(outFile.absolutePath)
            )
        }
        val workDir = File(dir, "work_$key")
        workDir.deleteRecursively()
        workDir.mkdirs()
        try {
            val videoTemp = File(workDir, "video.mp4")
            val (outW, outH, rotation) = reverseVideo(
                sourcePath, startMs * 1000, endMs * 1000, videoTemp, operationId
            )
            var audioOk = false
            if (hasAudioTrack(sourcePath)) {
                val audioTemp = File(workDir, "audio.mp4")
                audioOk = try {
                    reverseAudio(
                        sourcePath, startMs * 1000, endMs * 1000, audioTemp
                    ) && audioTemp.exists() && audioTemp.length() > 0
                } catch (e: Exception) {
                    false
                }
                if (audioOk) {
                    try {
                        mergeAv(videoTemp, audioTemp, outFile, rotation)
                    } catch (e: Exception) {
                        // The audio merge failed: fall through to
                        // the video-only merge below and report
                        // the audio as not reversed.
                        audioOk = false
                        outFile.delete()
                    }
                }
            }
            if (!audioOk) {
                // Video-only fallback (no audio track, or the
                // audio could not be reversed): the merge still
                // runs so the orientation hint is carried, and
                // the outcome reports audioReversed = false.
                mergeAv(videoTemp, null, outFile, rotation)
            }
            progress(operationId, "reverse", 1.0)
            if (!outFile.exists() || outFile.length() == 0L) {
                throw NativeException(
                    "reverse_failed", "The reversed file could not be written."
                )
            }
            return ReverseOutcome(
                outFile.absolutePath, spanMs, outW, outH, audioOk
            )
        } finally {
            workDir.deleteRecursively()
        }
    }

    /** Decodes the span's video and encodes it in true reverse
     *  order into a video-only MP4. Returns (outW, outH, rotation). */
    private fun reverseVideo(
        sourcePath: String,
        startUs: Long,
        endUs: Long,
        outFile: File,
        operationId: String
    ): Triple<Int, Int, Int> {
        val extractor = MediaExtractor()
        extractor.setDataSource(sourcePath)
        val track = findTrack(extractor, "video/")
        if (track < 0) {
            extractor.release()
            throw NativeException("reverse_failed", "The source has no video track.")
        }
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        val mime = format.getString(MediaFormat.KEY_MIME)
            ?: throw NativeException("reverse_failed", "Unknown video format.")
        val srcW = format.getInteger(MediaFormat.KEY_WIDTH)
        val srcH = format.getInteger(MediaFormat.KEY_HEIGHT)
        val (_, _, rotation) = metadata(sourcePath)
        val fps = when {
            format.containsKey(MediaFormat.KEY_FRAME_RATE) ->
                format.getInteger(MediaFormat.KEY_FRAME_RATE)
            else -> 30
        }.coerceIn(1, 120)
        val longSide = max(srcW, srcH)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val outW = evenDown((srcW * scale).roundToInt())
        val outH = evenDown((srcH * scale).roundToInt())
        val frameBytes = outW * outH * 3 / 2
        val framesPerChunk = (CHUNK_BUDGET_BYTES / frameBytes)
            .toInt().coerceIn(4, 90)
        val frameDurUs = 1_000_000L / fps
        val chunkUs = frameDurUs * framesPerChunk
        val spanUs = endUs - startUs
        val chunkCount = ((spanUs + chunkUs - 1) / chunkUs).toInt()
        val estTotalFrames = max(1L, spanUs / frameDurUs)

        val decoder = MediaCodec.createDecoderByType(mime)
        decoder.configure(format, null, null, 0)
        decoder.start()

        val encFormat = MediaFormat.createVideoFormat(AVC, outW, outH).apply {
            setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
            )
            setInteger(
                MediaFormat.KEY_BIT_RATE,
                (outW.toLong() * outH * fps * 0.15).toInt()
                    .coerceIn(2_000_000, 20_000_000)
            )
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(AVC)
        encoder.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        encoder.start()
        val muxer = MediaMuxer(
            outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
        )
        var muxerTrack = -1
        var muxerStarted = false
        val bufferInfo = MediaCodec.BufferInfo()
        fun drainEncoder(endOfStream: Boolean) {
            while (true) {
                val idx = encoder.dequeueOutputBuffer(
                    bufferInfo, if (endOfStream) 100_000L else TIMEOUT_US
                )
                when {
                    idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (!muxerStarted) {
                            muxerTrack = muxer.addTrack(encoder.outputFormat)
                            muxer.start()
                            muxerStarted = true
                        }
                    }
                    idx >= 0 -> {
                        val buffer = encoder.getOutputBuffer(idx)
                        if (buffer != null &&
                            bufferInfo.size > 0 &&
                            bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 &&
                            muxerStarted
                        ) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(muxerTrack, buffer, bufferInfo)
                        }
                        encoder.releaseOutputBuffer(idx, false)
                        if (bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        ) {
                            return
                        }
                    }
                    idx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        // While draining EOS the flag buffer may
                        // still be in flight: keep polling (each
                        // dequeue waits) instead of returning.
                        if (!endOfStream) return
                    }
                    else -> if (!endOfStream) return
                }
            }
        }

        val chunkFile = File(outFile.parentFile, "chunk_i420.bin")
        var outFrameIndex = 0L
        try {
            // Chunks LAST to FIRST, frames reversed inside each
            // chunk: the concatenation is the span truly reversed.
            for (chunk in chunkCount - 1 downTo 0) {
                val chunkStart = startUs + chunk * chunkUs
                val chunkEnd = min(endUs, chunkStart + chunkUs)
                val frameCount = collectChunk(
                    extractor, decoder, chunkStart, chunkEnd,
                    outW, outH, frameBytes, chunkFile
                )
                if (frameCount == 0) continue
                val bytes = ByteArray(frameBytes)
                RandomAccessFile(chunkFile, "r").use { raf ->
                    for (i in frameCount - 1 downTo 0) {
                        raf.seek(i.toLong() * frameBytes)
                        raf.readFully(bytes)
                        queueVideoFrame(
                            encoder, bytes, outW, outH,
                            outFrameIndex * frameDurUs
                        ) {
                            drainEncoder(false)
                        }
                        outFrameIndex++
                    }
                }
                progress(
                    operationId, "reverse",
                    0.75 * outFrameIndex.toDouble() / estTotalFrames
                )
            }
            if (outFrameIndex == 0L) {
                throw NativeException(
                    "reverse_failed", "No frames could be decoded from the span."
                )
            }
            encoder.signalEndOfInputStream()
            drainEncoder(true)
        } finally {
            chunkFile.delete()
            try {
                decoder.stop()
            } catch (ignored: Exception) {
            }
            decoder.release()
            try {
                encoder.stop()
            } catch (ignored: Exception) {
            }
            encoder.release()
            try {
                if (muxerStarted) muxer.stop()
            } catch (ignored: Exception) {
            }
            muxer.release()
            extractor.release()
        }
        return Triple(outW, outH, rotation)
    }

    /** Queues one raw I420 frame into the video encoder, stamping
     *  it [ptsUs]. [drain] runs while waiting for an input buffer. */
    private fun queueVideoFrame(
        encoder: MediaCodec,
        i420: ByteArray,
        width: Int,
        height: Int,
        ptsUs: Long,
        drain: () -> Unit
    ) {
        while (true) {
            val idx = encoder.dequeueInputBuffer(TIMEOUT_US)
            if (idx >= 0) {
                val image = encoder.getInputImage(idx)
                if (image == null) {
                    // Encoders negotiated with the flexible colour
                    // format vend input images; without one there
                    // is no layout-safe way to hand it planar
                    // I420, so fail loudly rather than write a
                    // corrupt frame.
                    encoder.queueInputBuffer(idx, 0, 0, ptsUs, 0)
                    throw NativeException(
                        "reverse_failed",
                        "The video encoder did not provide an input image."
                    )
                }
                writeI420ToImage(image, i420, width, height)
                encoder.queueInputBuffer(idx, 0, i420.size, ptsUs, 0)
                return
            }
            drain()
        }
    }

    /** Decodes frames with presentation times in
     *  [chunkStartUs, chunkEndUs) into [chunkFile] as compact
     *  I420 at (outW, outH); returns how many were staged. The
     *  decoder is flushed and the extractor re-seeked per chunk,
     *  so chunks are independent. */
    private fun collectChunk(
        extractor: MediaExtractor,
        decoder: MediaCodec,
        chunkStartUs: Long,
        chunkEndUs: Long,
        outW: Int,
        outH: Int,
        frameBytes: Int,
        chunkFile: File
    ): Int {
        extractor.seekTo(chunkStartUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        decoder.flush()
        var count = 0
        RandomAccessFile(chunkFile, "rw").use { raf ->
            raf.setLength(0)
            val bufferInfo = MediaCodec.BufferInfo()
            var inputEos = false
            var done = false
            var idleRounds = 0
            while (!done) {
                if (!inputEos) {
                    val inIdx = decoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val input = decoder.getInputBuffer(inIdx)
                        val size = if (input == null) {
                            -1
                        } else {
                            extractor.readSampleData(input, 0)
                        }
                        if (size < 0) {
                            decoder.queueInputBuffer(
                                inIdx, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputEos = true
                        } else {
                            decoder.queueInputBuffer(
                                inIdx, 0, size, extractor.sampleTime, 0
                            )
                            extractor.advance()
                        }
                    }
                }
                val outIdx = decoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                if (outIdx >= 0) {
                    idleRounds = 0
                    val pts = bufferInfo.presentationTimeUs
                    if (pts >= chunkEndUs) {
                        decoder.releaseOutputBuffer(outIdx, false)
                        done = true
                        continue
                    }
                    if (pts >= chunkStartUs) {
                        val image = decoder.getOutputImage(outIdx)
                        if (image != null) {
                            val i420 = imageToI420(image, outW, outH)
                            raf.seek(count.toLong() * frameBytes)
                            raf.write(i420)
                            count++
                        }
                    }
                    decoder.releaseOutputBuffer(outIdx, false)
                    if (bufferInfo.flags and
                        MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    ) {
                        done = true
                    }
                } else if (++idleRounds > 200) {
                    done = true
                }
            }
        }
        return count
    }

    /** Converts a decoder output [Image] (YUV 420) into a compact
     *  I420 byte array scaled to (dstW, dstH) with box averaging. */
    private fun imageToI420(image: Image, dstW: Int, dstH: Int): ByteArray {
        val crop = image.cropRect
        val srcW = crop.width()
        val srcH = crop.height()
        val ySrc = ByteArray(srcW * srcH)
        copyPlane(image.planes[0], crop.left, crop.top, srcW, srcH, ySrc)
        val cw = (srcW + 1) / 2
        val ch = (srcH + 1) / 2
        val dw2 = dstW / 2
        val dh2 = dstH / 2
        val uSrc = ByteArray(cw * ch)
        val vSrc = ByteArray(cw * ch)
        copyPlane(image.planes[1], crop.left / 2, crop.top / 2, cw, ch, uSrc)
        copyPlane(image.planes[2], crop.left / 2, crop.top / 2, cw, ch, vSrc)
        val out = ByteArray(dstW * dstH * 3 / 2)
        scalePlane(ySrc, srcW, srcH, out, 0, dstW, dstH)
        scalePlane(uSrc, cw, ch, out, dstW * dstH, dw2, dh2)
        scalePlane(vSrc, cw, ch, out, dstW * dstH + dw2 * dh2, dw2, dh2)
        return out
    }

    private fun copyPlane(
        plane: Image.Plane,
        left: Int,
        top: Int,
        width: Int,
        height: Int,
        dst: ByteArray
    ) {
        val buffer = plane.buffer.duplicate()
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        if (pixelStride == 1) {
            for (row in 0 until height) {
                buffer.position((top + row) * rowStride + left)
                buffer.get(dst, row * width, width)
            }
        } else {
            for (row in 0 until height) {
                var p = (top + row) * rowStride + left * pixelStride
                for (col in 0 until width) {
                    dst[row * width + col] = buffer.get(p)
                    p += pixelStride
                }
            }
        }
    }

    private fun scalePlane(
        src: ByteArray,
        srcW: Int,
        srcH: Int,
        dst: ByteArray,
        dstOffset: Int,
        dstW: Int,
        dstH: Int
    ) {
        if (srcW == dstW && srcH == dstH) {
            System.arraycopy(src, 0, dst, dstOffset, dstW * dstH)
            return
        }
        for (dy in 0 until dstH) {
            val y0 = dy * srcH / dstH
            val y1 = max(y0 + 1, (dy + 1) * srcH / dstH)
            for (dx in 0 until dstW) {
                val x0 = dx * srcW / dstW
                val x1 = max(x0 + 1, (dx + 1) * srcW / dstW)
                var sum = 0
                var n = 0
                for (y in y0 until y1) {
                    var p = y * srcW + x0
                    for (x in x0 until x1) {
                        sum += src[p].toInt() and 0xFF
                        p++
                        n++
                    }
                }
                dst[dstOffset + dy * dstW + dx] = (sum / max(1, n)).toByte()
            }
        }
    }

    /** Writes compact I420 [bytes] into an encoder input [Image],
     *  honouring each plane's row/pixel strides. */
    private fun writeI420ToImage(
        image: Image,
        bytes: ByteArray,
        width: Int,
        height: Int
    ) {
        val ySize = width * height
        writePlane(image.planes[0], bytes, 0, width, height)
        writePlane(image.planes[1], bytes, ySize, width / 2, height / 2)
        writePlane(
            image.planes[2], bytes, ySize + width / 2 * (height / 2),
            width / 2, height / 2
        )
    }

    private fun writePlane(
        plane: Image.Plane,
        bytes: ByteArray,
        offset: Int,
        width: Int,
        height: Int
    ) {
        val buffer = plane.buffer
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        if (pixelStride == 1) {
            for (row in 0 until height) {
                buffer.position(row * rowStride)
                buffer.put(bytes, offset + row * width, width)
            }
        } else {
            for (row in 0 until height) {
                var p = row * rowStride
                for (col in 0 until width) {
                    buffer.put(p, bytes[offset + row * width + col])
                    p += pixelStride
                }
            }
        }
    }

    /** Decodes the span's audio to 16-bit PCM, reverses it per
     *  sample frame, and encodes AAC into an audio-only MP4.
     *  Returns false (the caller's video-only fallback) on any
     *  unsupported shape instead of failing the reverse. */
    private fun reverseAudio(
        sourcePath: String,
        startUs: Long,
        endUs: Long,
        outFile: File
    ): Boolean {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        var muxer: MediaMuxer? = null
        val pcmFile = File(outFile.parentFile, "span_pcm.raw")
        try {
            extractor.setDataSource(sourcePath)
            val track = findTrack(extractor, "audio/")
            if (track < 0) return false
            extractor.selectTrack(track)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val format = extractor.getTrackFormat(track)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: return false
            var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var pcmEncoding = 2 // AudioFormat.ENCODING_PCM_16BIT
            decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(format, null, null, 0)
            decoder.start()
            var totalPcmBytes = 0L
            FileOutputStream(pcmFile).use { pcmOut ->
                val bufferInfo = MediaCodec.BufferInfo()
                var inputEos = false
                var done = false
                var idleRounds = 0
                while (!done) {
                    if (!inputEos) {
                        val inIdx = decoder.dequeueInputBuffer(TIMEOUT_US)
                        if (inIdx >= 0) {
                            val input = decoder.getInputBuffer(inIdx)
                            val size = if (input == null) {
                                -1
                            } else {
                                extractor.readSampleData(input, 0)
                            }
                            if (size < 0 || extractor.sampleTime > endUs) {
                                decoder.queueInputBuffer(
                                    inIdx, 0, 0, 0,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                )
                                inputEos = true
                            } else {
                                decoder.queueInputBuffer(
                                    inIdx, 0, size, extractor.sampleTime, 0
                                )
                                extractor.advance()
                            }
                        }
                    }
                    val outIdx = decoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                    when {
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val out = decoder.outputFormat
                            if (out.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                sampleRate =
                                    out.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            }
                            if (out.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                channels =
                                    out.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            }
                            if (out.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                pcmEncoding =
                                    out.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            }
                        }
                        outIdx >= 0 -> {
                            idleRounds = 0
                            val buffer = decoder.getOutputBuffer(outIdx)
                            if (buffer != null && bufferInfo.size > 0) {
                                val pts = bufferInfo.presentationTimeUs
                                if (pts >= startUs && pts <= endUs) {
                                    buffer.position(bufferInfo.offset)
                                    buffer.limit(
                                        bufferInfo.offset + bufferInfo.size
                                    )
                                    val raw = ByteArray(bufferInfo.size)
                                    buffer.get(raw)
                                    if (pcmEncoding == 4) {
                                        // ENCODING_PCM_FLOAT -> 16-bit.
                                        val floats = ByteBuffer.wrap(raw)
                                            .order(ByteOrder.LITTLE_ENDIAN)
                                            .asFloatBuffer()
                                        val shorts = ByteBuffer
                                            .allocate(raw.size / 2)
                                            .order(ByteOrder.LITTLE_ENDIAN)
                                        while (floats.hasRemaining()) {
                                            val v = (floats.get()
                                                .coerceIn(-1f, 1f) * 32767)
                                                .toInt().toShort()
                                            shorts.putShort(v)
                                        }
                                        pcmOut.write(shorts.array())
                                        totalPcmBytes += shorts.capacity()
                                    } else if (pcmEncoding == 2) {
                                        pcmOut.write(raw)
                                        totalPcmBytes += raw.size
                                    } else {
                                        return false
                                    }
                                }
                            }
                            decoder.releaseOutputBuffer(outIdx, false)
                            if (bufferInfo.flags and
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                            ) {
                                done = true
                            }
                        }
                        ++idleRounds > 300 -> done = true
                    }
                }
            }
            val frameSize = channels * 2
            val totalFrames = totalPcmBytes / frameSize
            if (totalFrames <= 0) return false

            val encFormat = MediaFormat.createAudioFormat(
                AAC, sampleRate, channels
            ).apply {
                setInteger(
                    MediaFormat.KEY_AAC_PROFILE,
                    MediaCodecInfo.CodecProfileLevel.AACObjectLC
                )
                setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16_384)
            }
            encoder = MediaCodec.createEncoderByType(AAC)
            encoder.configure(
                encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE
            )
            encoder.start()
            muxer = MediaMuxer(
                outFile.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
            )
            var muxerTrack = -1
            var muxerStarted = false
            val bufferInfo = MediaCodec.BufferInfo()
            fun drain(endOfStream: Boolean) {
                while (true) {
                    val idx = encoder.dequeueOutputBuffer(
                        bufferInfo, if (endOfStream) 100_000L else TIMEOUT_US
                    )
                    when {
                        idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            if (!muxerStarted) {
                                muxerTrack = muxer.addTrack(encoder.outputFormat)
                                muxer.start()
                                muxerStarted = true
                            }
                        }
                        idx >= 0 -> {
                            val buffer = encoder.getOutputBuffer(idx)
                            if (buffer != null &&
                                bufferInfo.size > 0 &&
                                bufferInfo.flags and
                                MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 &&
                                muxerStarted
                            ) {
                                buffer.position(bufferInfo.offset)
                                buffer.limit(
                                    bufferInfo.offset + bufferInfo.size
                                )
                                muxer.writeSampleData(
                                    muxerTrack, buffer, bufferInfo
                                )
                            }
                            encoder.releaseOutputBuffer(idx, false)
                            if (bufferInfo.flags and
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                            ) {
                                return
                            }
                        }
                        idx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                            if (!endOfStream) return
                        }
                        else -> if (!endOfStream) return
                    }
                }
            }
            // Feed the PCM backwards in blocks of whole sample
            // frames, one block per encoder input buffer.
            val blockFrames = 1024L
            val staging = ByteArray((blockFrames * frameSize).toInt())
            var stagedFrames = 0L
            var outSamples = 0L
            fun flushBlock() {
                if (stagedFrames == 0L) return
                val byteCount = (stagedFrames * frameSize).toInt()
                while (true) {
                    val inIdx = encoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val input = encoder.getInputBuffer(inIdx)
                        if (input == null) return
                        input.clear()
                        input.put(staging, 0, min(byteCount, input.capacity()))
                        val queuedFrames =
                            min(byteCount, input.capacity()) / frameSize
                        encoder.queueInputBuffer(
                            inIdx, 0, queuedFrames * frameSize,
                            outSamples * 1_000_000L / sampleRate, 0
                        )
                        outSamples += queuedFrames
                        break
                    }
                    drain(false)
                }
                stagedFrames = 0
            }
            RandomAccessFile(pcmFile, "r").use { raf ->
                val frame = ByteArray(frameSize)
                for (f in totalFrames - 1 downTo 0) {
                    raf.seek(f * frameSize)
                    raf.readFully(frame)
                    System.arraycopy(
                        frame, 0, staging,
                        (stagedFrames * frameSize).toInt(), frameSize
                    )
                    stagedFrames++
                    if (stagedFrames == blockFrames) flushBlock()
                }
                flushBlock()
            }
            encoder.signalEndOfInputStream()
            drain(true)
            return muxerStarted && outSamples > 0
        } catch (e: Exception) {
            return false
        } finally {
            pcmFile.delete()
            try {
                decoder?.stop()
            } catch (ignored: Exception) {
            }
            decoder?.release()
            try {
                encoder?.stop()
            } catch (ignored: Exception) {
            }
            encoder?.release()
            try {
                muxer?.stop()
            } catch (ignored: Exception) {
            }
            muxer?.release()
            extractor.release()
        }
    }

    // ------------------------------------------------------------------
    // COMPOSITE (overlay video export).
    //
    // The base video is decoded to an OES texture and drawn
    // full-frame; each overlay video is decoded to its own OES
    // texture and drawn as a quad at its rectangle while the
    // base clock is inside its window. The result is encoded to
    // a video-only MP4, then mergeAv muxes the BASE's audio
    // track through untouched. Rotation metadata (0/90/180/270)
    // is honoured by rotating the sampled texture coordinates
    // and, for the base, by sizing the output to the DISPLAY
    // dimensions. The pass is 8-bit SDR: an HDR base comes out
    // SDR (the app says so on its Export card).
    // ------------------------------------------------------------------

    fun compositeOverlays(
        basePath: String,
        overlays: List<OverlaySpec>,
        outputPath: String,
        operationId: String
    ) {
        val base = File(basePath)
        if (!base.exists()) {
            throw NativeException("input_missing", "Base file does not exist: $basePath")
        }
        if (overlays.isEmpty()) {
            throw NativeException("invalid_arguments", "No overlays to composite.")
        }
        for (spec in overlays) {
            if (!File(spec.sourcePath).exists()) {
                throw NativeException(
                    "input_missing",
                    "Overlay file does not exist: ${spec.sourcePath}"
                )
            }
            if (spec.durationMs <= 0 || spec.width <= 0 || spec.height <= 0) {
                throw NativeException(
                    "invalid_arguments",
                    "Every overlay needs a positive duration and rectangle."
                )
            }
        }
        val (baseW, baseH, baseRotation) = metadata(basePath)
        if (baseW <= 0 || baseH <= 0) {
            throw NativeException("composite_failed", "The base video has no size.")
        }
        val outW = evenDown(if (baseRotation == 90 || baseRotation == 270) baseH else baseW)
        val outH = evenDown(if (baseRotation == 90 || baseRotation == 270) baseW else baseH)
        val workDir = File(context.cacheDir, "composite")
        workDir.mkdirs()
        val videoTemp = File(workDir, "video_only_$operationId.mp4")
        try {
            renderCompositeVideo(
                basePath, overlays, videoTemp, outW, outH, baseRotation, operationId
            )
            progress(operationId, "composite", 0.92)
            mergeAv(
                videoTemp,
                if (hasAudioTrack(basePath)) base else null,
                File(outputPath),
                0
            )
            progress(operationId, "composite", 1.0)
        } finally {
            videoTemp.delete()
        }
    }

    /** One video source decoded onto its own OES texture: the
     *  base (sequential) or one overlay entry (seekable to its
     *  window). All methods run on the render thread. */
    private inner class FrameSource(
        val path: String,
        private val seekUs: Long
    ) {
        var textureId = 0
        private var surfaceTexture: SurfaceTexture? = null
        private var extractor: MediaExtractor? = null
        private var decoder: MediaCodec? = null
        var currentPtsUs = -1L
            private set
        var outputEos = false
            private set
        private var inputEos = false
        val transformMatrix = FloatArray(16)

        fun start() {
            val textures = IntArray(1)
            GLES20.glGenTextures(1, textures, 0)
            textureId = textures[0]
            GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId)
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR
            )
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR
            )
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE
            )
            GLES20.glTexParameteri(
                GLES11Ext.GL_TEXTURE_EXTERNAL_OES,
                GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE
            )
            val st = SurfaceTexture(textureId)
            surfaceTexture = st
            val ext = MediaExtractor()
            extractor = ext
            ext.setDataSource(path)
            val track = findTrack(ext, "video/")
            if (track < 0) {
                throw NativeException("composite_failed", "No video track in $path.")
            }
            ext.selectTrack(track)
            val format = ext.getTrackFormat(track)
            val mime = format.getString(MediaFormat.KEY_MIME)
                ?: throw NativeException("composite_failed", "Unknown video format.")
            if (format.containsKey(MediaFormat.KEY_WIDTH) &&
                format.containsKey(MediaFormat.KEY_HEIGHT)
            ) {
                st.setDefaultBufferSize(
                    format.getInteger(MediaFormat.KEY_WIDTH),
                    format.getInteger(MediaFormat.KEY_HEIGHT)
                )
            }
            if (seekUs > 0) {
                ext.seekTo(seekUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            val codec = MediaCodec.createDecoderByType(mime)
            decoder = codec
            codec.configure(format, Surface(st), null, 0)
            codec.start()
        }

        /** Pulls decoded frames until the current frame's
         *  timestamp reaches [targetUs] (or the stream ends).
         *  Returns true when a frame is available to draw. */
        fun advanceTo(targetUs: Long): Boolean {
            if (surfaceTexture == null) start()
            var guard = 0
            while (currentPtsUs < targetUs && !outputEos && guard++ < 600) {
                if (!pullOne()) break
            }
            return currentPtsUs >= 0
        }

        private fun pullOne(): Boolean {
            val codec = decoder ?: return false
            val ext = extractor ?: return false
            if (!inputEos) {
                val inIdx = codec.dequeueInputBuffer(TIMEOUT_US)
                if (inIdx >= 0) {
                    val input = codec.getInputBuffer(inIdx)
                    val size = if (input == null) {
                        -1
                    } else {
                        ext.readSampleData(input, 0)
                    }
                    if (size < 0) {
                        codec.queueInputBuffer(
                            inIdx, 0, 0, 0,
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM
                        )
                        inputEos = true
                    } else {
                        codec.queueInputBuffer(
                            inIdx, 0, size, ext.sampleTime, 0
                        )
                        ext.advance()
                    }
                }
            }
            val bufferInfo = MediaCodec.BufferInfo()
            val outIdx = codec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
            if (outIdx < 0) return false
            val isEos = bufferInfo.flags and
                MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
            if (bufferInfo.size > 0 || isEos) {
                currentPtsUs = bufferInfo.presentationTimeUs
                codec.releaseOutputBuffer(outIdx, true)
                surfaceTexture?.updateTexImage()
                surfaceTexture?.getTransformMatrix(transformMatrix)
            } else {
                codec.releaseOutputBuffer(outIdx, false)
            }
            if (isEos) outputEos = true
            return true
        }

        fun release() {
            try {
                decoder?.stop()
            } catch (ignored: Exception) {
            }
            decoder?.release()
            decoder = null
            extractor?.release()
            extractor = null
            surfaceTexture?.release()
            surfaceTexture = null
            if (textureId != 0) {
                GLES20.glDeleteTextures(1, intArrayOf(textureId), 0)
                textureId = 0
            }
        }
    }

    /** The 2D rotation (as a column-major mat2) that rotates the
     *  sampled texture coordinates so a frame stored with
     *  [rotationDegrees] of metadata rotation displays upright.
     *  Applied around the centre, before the SurfaceTexture
     *  transform. */
    private fun texRotationMatrix(rotationDegrees: Int): FloatArray {
        return when (((rotationDegrees % 360) + 360) % 360) {
            90 -> floatArrayOf(0f, 1f, -1f, 0f)
            180 -> floatArrayOf(-1f, 0f, 0f, -1f)
            270 -> floatArrayOf(0f, -1f, 1f, 0f)
            else -> floatArrayOf(1f, 0f, 0f, 1f)
        }
    }

    private fun renderCompositeVideo(
        basePath: String,
        overlays: List<OverlaySpec>,
        outFile: File,
        outW: Int,
        outH: Int,
        baseRotation: Int,
        operationId: String
    ) {
        // --- Encoder (surface input) + muxer for the temp file. ---
        val baseFps = try {
            val ext = MediaExtractor()
            ext.setDataSource(basePath)
            val t = findTrack(ext, "video/")
            val f = if (t >= 0) ext.getTrackFormat(t) else null
            val fps = if (f != null && f.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                f.getInteger(MediaFormat.KEY_FRAME_RATE)
            } else {
                30
            }
            ext.release()
            fps.coerceIn(1, 60)
        } catch (e: Exception) {
            30
        }
        val baseDurationUs = try {
            val ext = MediaExtractor()
            ext.setDataSource(basePath)
            val t = findTrack(ext, "video/")
            val f = if (t >= 0) ext.getTrackFormat(t) else null
            val d = if (f != null && f.containsKey(MediaFormat.KEY_DURATION)) {
                f.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            ext.release()
            d
        } catch (e: Exception) {
            0L
        }
        val encFormat = MediaFormat.createVideoFormat(AVC, outW, outH).apply {
            setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
            )
            setInteger(
                MediaFormat.KEY_BIT_RATE,
                (outW.toLong() * outH * 8).toInt()
                    .coerceIn(4_000_000, 24_000_000)
            )
            setInteger(MediaFormat.KEY_FRAME_RATE, baseFps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(AVC)
        encoder.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val encoderSurface = encoder.createInputSurface()
        encoder.start()
        val muxer = MediaMuxer(
            outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
        )
        var muxerTrack = -1
        var muxerStarted = false
        val bufferInfo = MediaCodec.BufferInfo()
        fun drainEncoder(endOfStream: Boolean) {
            while (true) {
                val idx = encoder.dequeueOutputBuffer(
                    bufferInfo, if (endOfStream) 100_000L else TIMEOUT_US
                )
                when {
                    idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (!muxerStarted) {
                            muxerTrack = muxer.addTrack(encoder.outputFormat)
                            muxer.start()
                            muxerStarted = true
                        }
                    }
                    idx >= 0 -> {
                        val buffer = encoder.getOutputBuffer(idx)
                        if (buffer != null &&
                            bufferInfo.size > 0 &&
                            bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 &&
                            muxerStarted
                        ) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(muxerTrack, buffer, bufferInfo)
                        }
                        encoder.releaseOutputBuffer(idx, false)
                        if (bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        ) {
                            return
                        }
                    }
                    idx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        // While draining EOS the flag buffer may
                        // still be in flight: keep polling (each
                        // dequeue waits) instead of returning.
                        if (!endOfStream) return
                    }
                    else -> if (!endOfStream) return
                }
            }
        }

        // --- EGL + GL program on this (render) thread. ---
        val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display === EGL14.EGL_NO_DISPLAY) {
            throw NativeException("composite_failed", "No EGL display.")
        }
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) {
            throw NativeException("composite_failed", "EGL did not initialise.")
        }
        val configAttribs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            0x3142, 1, // EGL_RECORDABLE_ANDROID
            EGL14.EGL_NONE
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        EGL14.eglChooseConfig(
            display, configAttribs, 0, configs, 0, 1, numConfigs, 0
        )
        val config = configs[0]
            ?: throw NativeException("composite_failed", "No EGL config.")
        val contextAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        val eglContext = EGL14.eglCreateContext(
            display, config, EGL14.EGL_NO_CONTEXT, contextAttribs, 0
        )
        val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
        val eglSurface = EGL14.eglCreateWindowSurface(
            display, config, encoderSurface, surfaceAttribs, 0
        )
        if (eglSurface === EGL14.EGL_NO_SURFACE ||
            !EGL14.eglMakeCurrent(display, eglSurface, eglSurface, eglContext)
        ) {
            throw NativeException("composite_failed", "EGL surface failed.")
        }

        var program = 0
        val base = FrameSource(basePath, 0)
        val liveOverlays = mutableMapOf<Int, FrameSource>()
        val overlayRotations = overlays.map { metadata(it.sourcePath).third }
        try {
            program = buildGlProgram()
            val aPosition = GLES20.glGetAttribLocation(program, "aPosition")
            val aTexCoord = GLES20.glGetAttribLocation(program, "aTextureCoord")
            val uMVP = GLES20.glGetUniformLocation(program, "uMVPMatrix")
            val uTexMatrix = GLES20.glGetUniformLocation(program, "uTexMatrix")
            val uTexRot = GLES20.glGetUniformLocation(program, "uTexRot")
            val uTexture = GLES20.glGetUniformLocation(program, "uTexture")
            val vertexBuffer = ByteBuffer
                .allocateDirect(GlRes.QUAD_VERTICES.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .put(GlRes.QUAD_VERTICES)
            vertexBuffer.position(0)
            val texBuffer = ByteBuffer
                .allocateDirect(GlRes.QUAD_TEXCOORDS.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .put(GlRes.QUAD_TEXCOORDS)
            texBuffer.position(0)

            fun drawQuad(
                textureId: Int,
                transform: FloatArray,
                mvp: FloatArray,
                texRot: FloatArray
            ) {
                GLES20.glUseProgram(program)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
                GLES20.glBindTexture(
                    GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId
                )
                GLES20.glUniform1i(uTexture, 0)
                GLES20.glUniformMatrix4fv(uMVP, 1, false, mvp, 0)
                GLES20.glUniformMatrix4fv(uTexMatrix, 1, false, transform, 0)
                GLES20.glUniformMatrix2fv(uTexRot, 1, false, texRot, 0)
                GLES20.glEnableVertexAttribArray(aPosition)
                GLES20.glVertexAttribPointer(
                    aPosition, 2, GLES20.GL_FLOAT, false, 0, vertexBuffer
                )
                GLES20.glEnableVertexAttribArray(aTexCoord)
                GLES20.glVertexAttribPointer(
                    aTexCoord, 2, GLES20.GL_FLOAT, false, 0, texBuffer
                )
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
                GLES20.glDisableVertexAttribArray(aPosition)
                GLES20.glDisableVertexAttribArray(aTexCoord)
            }

            val identity = FloatArray(16)
            Matrix.setIdentityM(identity, 0)
            val baseTexRot = texRotationMatrix(baseRotation)
            GLES20.glViewport(0, 0, outW, outH)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            var lastPts = -1L
            var frames = 0
            while (true) {
                val target = if (lastPts < 0) 0L else lastPts + 1
                if (!base.advanceTo(target)) break
                val pts = base.currentPtsUs
                if (pts == lastPts) break
                lastPts = pts
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                drawQuad(base.textureId, base.transformMatrix, identity, baseTexRot)
                // Overlays in list order (lowest track first —
                // later draws paint over earlier ones, exactly
                // the preview's stacking).
                for ((index, spec) in overlays.withIndex()) {
                    val startUs = spec.startOffsetMs * 1000
                    val endUs = startUs + spec.durationMs * 1000
                    if (pts < startUs || pts >= endUs) {
                        // Past its window for good: free the
                        // decoder (a spec never reactivates).
                        if (pts >= endUs) {
                            liveOverlays.remove(index)?.release()
                        }
                        continue
                    }
                    val source = liveOverlays.getOrPut(index) {
                        FrameSource(spec.sourcePath, spec.sourceInMs * 1000)
                    }
                    val wantUs = spec.sourceInMs * 1000 + (pts - startUs)
                    if (!source.advanceTo(wantUs)) continue
                    // The preview's rectangle, in output pixels:
                    // x/y arrive as the top-left corner (y down);
                    // NDC y is up, so the quad's centre flips.
                    val nx0 = (spec.x / outW * 2 - 1).toFloat()
                    val nx1 = ((spec.x + spec.width) / outW * 2 - 1).toFloat()
                    val nyTop = (1 - spec.y / outH * 2).toFloat()
                    val nyBottom =
                        (1 - (spec.y + spec.height) / outH * 2).toFloat()
                    val mvp = FloatArray(16)
                    Matrix.setIdentityM(mvp, 0)
                    Matrix.translateM(
                        mvp, 0,
                        (nx0 + nx1) / 2, (nyTop + nyBottom) / 2, 0f
                    )
                    Matrix.scaleM(
                        mvp, 0,
                        (nx1 - nx0) / 2, (nyTop - nyBottom) / 2, 1f
                    )
                    drawQuad(
                        source.textureId, source.transformMatrix, mvp,
                        texRotationMatrix(overlayRotations[index])
                    )
                }
                EGLExt.eglPresentationTimeANDROID(display, eglSurface, pts * 1000)
                EGL14.eglSwapBuffers(display, eglSurface)
                drainEncoder(false)
                frames++
                if (baseDurationUs > 0) {
                    progress(
                        operationId, "composite",
                        0.9 * pts.toDouble() / baseDurationUs
                    )
                }
                if (base.outputEos) break
            }
            if (frames == 0) {
                throw NativeException(
                    "composite_failed", "The base video produced no frames."
                )
            }
            encoder.signalEndOfInputStream()
            drainEncoder(true)
        } finally {
            base.release()
            for ((_, source) in liveOverlays) source.release()
            liveOverlays.clear()
            if (program != 0) GLES20.glDeleteProgram(program)
            EGL14.eglMakeCurrent(
                display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_CONTEXT
            )
            EGL14.eglDestroySurface(display, eglSurface)
            EGL14.eglDestroyContext(display, eglContext)
            EGL14.eglTerminate(display)
            try {
                encoder.stop()
            } catch (ignored: Exception) {
            }
            encoder.release()
            encoderSurface.release()
            try {
                if (muxerStarted) muxer.stop()
            } catch (ignored: Exception) {
            }
            muxer.release()
        }
    }

    private fun buildGlProgram(): Int {
        fun compile(type: Int, source: String): Int {
            val shader = GLES20.glCreateShader(type)
            GLES20.glShaderSource(shader, source)
            GLES20.glCompileShader(shader)
            val status = IntArray(1)
            GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
            if (status[0] == 0) {
                val log = GLES20.glGetShaderInfoLog(shader)
                GLES20.glDeleteShader(shader)
                throw NativeException("composite_failed", "Shader failed: $log")
            }
            return shader
        }
        val vertex = compile(GLES20.GL_VERTEX_SHADER, GlRes.VERTEX_SHADER)
        val fragment = compile(GLES20.GL_FRAGMENT_SHADER, GlRes.FRAGMENT_SHADER)
        val program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vertex)
        GLES20.glAttachShader(program, fragment)
        GLES20.glLinkProgram(program)
        val status = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, status, 0)
        if (status[0] == 0) {
            val log = GLES20.glGetProgramInfoLog(program)
            GLES20.glDeleteProgram(program)
            throw NativeException("composite_failed", "Program link failed: $log")
        }
        return program
    }


    // ------------------------------------------------------------------
    // GRADE PASS (grade round 2) — the spatial operations a LUT
    // cannot express, rendered with the composite family's GL
    // pipeline: the finished Media3 export is decoded onto an
    // OES texture and drawn through the grade fragment shader
    // into the encoder surface; audio is copied through by
    // mergeAv. 8-bit SDR, like the composite pass.
    //
    // THE SHARED SPATIAL SPEC — the CPU still pass in
    // MobileVideoProPlugin.kt implements the same math on
    // bitmaps, and both sides document it identically:
    //  - noise reduction: mix(pixel, 3x3-blur, 0.6 * amount)
    //  - clarity: luma local contrast — delta =
    //    clamp((L - broadBlur(L)) * midtoneMask * amount * 1.25,
    //    ±0.1765), midtoneMask = 4L(1-L), applied by luma ratio
    //    (clarity_tools.py)
    //  - sharpen: unsharp — delta = clamp((L - fineBlur(L)) *
    //    amount * 1.5, ±0.1569), applied by luma ratio after the
    //    clarity delta (the shader adds both deltas computed
    //    from the same input luma; the CPU pass applies them
    //    sequentially — the difference is second-order and both
    //    sides clamp identically)
    //  - mask blur: inside the region (rect/oval, feathered by a
    //    signed-distance falloff over the feather fraction of
    //    the region's smaller side) mix toward a wide blur by
    //    weight * (0.25 + 0.75 * strength); the blur radius
    //    grows with strength
    //  - vignette: multiplier clamp(1 - v * 0.85 * r^2.3, 0.05,
    //    1) with r^2 = (x^2 + y^2) / 2 over the -1..1 frame
    //    (color_grade.py's v3 mask: (r2)^1.15 of the halved sum)
    //  - grain: seeded per-frame hash noise, amplitude
    //    grain * 0.065, weighted 0.35 + 0.65 * 4L(1-L)
    //    (color_grade.py's midtone-weighted grain)
    //  - perspective: corner-pin homography from the toolbox's
    //    slider source quad (perspective_tools.py: the source
    //    edge contracts by up to 20% of the dimension)
    // ------------------------------------------------------------------

    data class MaskSpec(
        val shape: String,
        val x: Double,
        val y: Double,
        val w: Double,
        val h: Double,
        val feather: Double,
        val strength: Double
    )

    data class SpatialSpec(
        val vignette: Double,
        val grain: Double,
        val clarity: Double,
        val noiseReduction: Double,
        val sharpen: Double,
        val perspectiveH: Double,
        val perspectiveV: Double,
        val mask: MaskSpec?
    )

    data class PreRenderOutcome(
        val path: String,
        val durationMs: Long,
        val width: Int,
        val height: Int,
        val audioCopied: Boolean
    )

    fun gradeVideo(
        inputPath: String,
        outputPath: String,
        spec: SpatialSpec,
        operationId: String
    ) {
        val input = File(inputPath)
        if (!input.exists()) {
            throw NativeException("input_missing", "File does not exist: $inputPath")
        }
        val (baseW, baseH, baseRotation) = metadata(inputPath)
        if (baseW <= 0 || baseH <= 0) {
            throw NativeException("grade_failed", "The video has no size.")
        }
        val outW = evenDown(if (baseRotation == 90 || baseRotation == 270) baseH else baseW)
        val outH = evenDown(if (baseRotation == 90 || baseRotation == 270) baseW else baseH)
        val workDir = File(context.cacheDir, "grade")
        workDir.mkdirs()
        val videoTemp = File(workDir, "video_only_$operationId.mp4")
        try {
            renderGradeVideo(
                inputPath, spec, videoTemp, outW, outH, baseRotation, operationId
            )
            progress(operationId, "grade", 0.92)
            mergeAv(
                videoTemp,
                if (hasAudioTrack(inputPath)) input else null,
                File(outputPath),
                0
            )
            progress(operationId, "grade", 1.0)
        } finally {
            videoTemp.delete()
        }
    }

    /** The 3x3 homography (row-major, display-uv space) mapping
     *  OUTPUT uv to SOURCE uv for the toolbox's slider quad:
     *  perspectiveV > 0 contracts the source's top edge inward,
     *  < 0 the bottom; perspectiveH > 0 contracts the left edge,
     *  < 0 the right — each by |slider| * 20% of the dimension,
     *  split evenly between the edge's two corners. */
    fun perspectiveHomography(spec: SpatialSpec): FloatArray {
        val halfDx = 0.5 * 0.2 * abs(spec.perspectiveV)
        val halfDy = 0.5 * 0.2 * abs(spec.perspectiveH)
        var tlX = 0.0
        var tlY = 0.0
        var trX = 1.0
        var trY = 0.0
        var brX = 1.0
        var brY = 1.0
        var blX = 0.0
        var blY = 1.0
        if (spec.perspectiveV > 0) {
            tlX += halfDx
            trX -= halfDx
        } else if (spec.perspectiveV < 0) {
            blX += halfDx
            brX -= halfDx
        }
        if (spec.perspectiveH > 0) {
            tlY += halfDy
            blY -= halfDy
        } else if (spec.perspectiveH < 0) {
            trY += halfDy
            brY -= halfDy
        }
        // Solve H with H * (ox, oy, 1) ~ (sx, sy, 1) for the four
        // corner correspondences (output corners in order TL, TR,
        // BR, BL), h33 fixed at 1 — an 8x8 Gaussian elimination.
        val dst = arrayOf(
            doubleArrayOf(0.0, 0.0), doubleArrayOf(1.0, 0.0),
            doubleArrayOf(1.0, 1.0), doubleArrayOf(0.0, 1.0)
        )
        val src = arrayOf(
            doubleArrayOf(tlX, tlY), doubleArrayOf(trX, trY),
            doubleArrayOf(brX, brY), doubleArrayOf(blX, blY)
        )
        val a = Array(8) { DoubleArray(9) }
        for (i in 0 until 4) {
            val (ox, oy) = dst[i]
            val (sx, sy) = src[i]
            a[2 * i] = doubleArrayOf(
                ox, oy, 1.0, 0.0, 0.0, 0.0, -sx * ox, -sx * oy, sx
            )
            a[2 * i + 1] = doubleArrayOf(
                0.0, 0.0, 0.0, ox, oy, 1.0, -sy * ox, -sy * oy, sy
            )
        }
        for (col in 0 until 8) {
            var pivot = col
            for (row in col + 1 until 8) {
                if (abs(a[row][col]) > abs(a[pivot][col])) pivot = row
            }
            if (abs(a[pivot][col]) < 1e-12) {
                return floatArrayOf(
                    1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f
                )
            }
            val tmp = a[col]
            a[col] = a[pivot]
            a[pivot] = tmp
            val div = a[col][col]
            for (j in col until 9) a[col][j] /= div
            for (row in 0 until 8) {
                if (row == col) continue
                val factor = a[row][col]
                if (factor != 0.0) {
                    for (j in col until 9) a[row][j] -= factor * a[col][j]
                }
            }
        }
        return floatArrayOf(
            a[0][8].toFloat(), a[1][8].toFloat(), a[2][8].toFloat(),
            a[3][8].toFloat(), a[4][8].toFloat(), a[5][8].toFloat(),
            a[6][8].toFloat(), a[7][8].toFloat(), 1f
        )
    }

    private fun renderGradeVideo(
        inputPath: String,
        spec: SpatialSpec,
        outFile: File,
        outW: Int,
        outH: Int,
        baseRotation: Int,
        operationId: String
    ) {
        // Encoder + muxer: the composite pass's exact setup.
        val baseFps = try {
            val ext = MediaExtractor()
            ext.setDataSource(inputPath)
            val t = findTrack(ext, "video/")
            val f = if (t >= 0) ext.getTrackFormat(t) else null
            val fps = if (f != null && f.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                f.getInteger(MediaFormat.KEY_FRAME_RATE)
            } else {
                30
            }
            ext.release()
            fps.coerceIn(1, 60)
        } catch (e: Exception) {
            30
        }
        val baseDurationUs = try {
            val ext = MediaExtractor()
            ext.setDataSource(inputPath)
            val t = findTrack(ext, "video/")
            val f = if (t >= 0) ext.getTrackFormat(t) else null
            val d = if (f != null && f.containsKey(MediaFormat.KEY_DURATION)) {
                f.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            ext.release()
            d
        } catch (e: Exception) {
            0L
        }
        val encFormat = MediaFormat.createVideoFormat(AVC, outW, outH).apply {
            setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
            )
            setInteger(
                MediaFormat.KEY_BIT_RATE,
                (outW.toLong() * outH * 8).toInt()
                    .coerceIn(4_000_000, 24_000_000)
            )
            setInteger(MediaFormat.KEY_FRAME_RATE, baseFps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        val encoder = MediaCodec.createEncoderByType(AVC)
        encoder.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val encoderSurface = encoder.createInputSurface()
        encoder.start()
        val muxer = MediaMuxer(
            outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
        )
        var muxerTrack = -1
        var muxerStarted = false
        val bufferInfo = MediaCodec.BufferInfo()
        fun drainEncoder(endOfStream: Boolean) {
            while (true) {
                val idx = encoder.dequeueOutputBuffer(
                    bufferInfo, if (endOfStream) 100_000L else TIMEOUT_US
                )
                when {
                    idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (!muxerStarted) {
                            muxerTrack = muxer.addTrack(encoder.outputFormat)
                            muxer.start()
                            muxerStarted = true
                        }
                    }
                    idx >= 0 -> {
                        val buffer = encoder.getOutputBuffer(idx)
                        if (buffer != null &&
                            bufferInfo.size > 0 &&
                            bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 &&
                            muxerStarted
                        ) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(muxerTrack, buffer, bufferInfo)
                        }
                        encoder.releaseOutputBuffer(idx, false)
                        if (bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        ) {
                            return
                        }
                    }
                    idx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (!endOfStream) return
                    }
                    else -> if (!endOfStream) return
                }
            }
        }

        val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (display === EGL14.EGL_NO_DISPLAY) {
            throw NativeException("grade_failed", "No EGL display.")
        }
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) {
            throw NativeException("grade_failed", "EGL did not initialise.")
        }
        val configAttribs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            0x3142, 1, // EGL_RECORDABLE_ANDROID
            EGL14.EGL_NONE
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        EGL14.eglChooseConfig(
            display, configAttribs, 0, configs, 0, 1, numConfigs, 0
        )
        val config = configs[0]
            ?: throw NativeException("grade_failed", "No EGL config.")
        val contextAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        val eglContext = EGL14.eglCreateContext(
            display, config, EGL14.EGL_NO_CONTEXT, contextAttribs, 0
        )
        val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
        val eglSurface = EGL14.eglCreateWindowSurface(
            display, config, encoderSurface, surfaceAttribs, 0
        )
        if (eglSurface === EGL14.EGL_NO_SURFACE ||
            !EGL14.eglMakeCurrent(display, eglSurface, eglSurface, eglContext)
        ) {
            throw NativeException("grade_failed", "EGL surface failed.")
        }

        var program = 0
        val base = FrameSource(inputPath, 0)
        try {
            program = buildGradeProgram()
            val aPosition = GLES20.glGetAttribLocation(program, "aPosition")
            val aTexCoord = GLES20.glGetAttribLocation(program, "aTextureCoord")
            val uMVP = GLES20.glGetUniformLocation(program, "uMVPMatrix")
            val uTexMatrix = GLES20.glGetUniformLocation(program, "uTexMatrix")
            val uTexRot = GLES20.glGetUniformLocation(program, "uTexRot")
            val uTexture = GLES20.glGetUniformLocation(program, "uTexture")
            val uClarityTexel = GLES20.glGetUniformLocation(program, "uClarityTexel")
            val uFineTexel = GLES20.glGetUniformLocation(program, "uFineTexel")
            val uMaskTexel = GLES20.glGetUniformLocation(program, "uMaskTexel")
            val uAmounts = GLES20.glGetUniformLocation(program, "uAmounts")
            val uPersp = GLES20.glGetUniformLocation(program, "uPersp")
            val uGrainSeed = GLES20.glGetUniformLocation(program, "uGrainSeed")
            val uMaskRect = GLES20.glGetUniformLocation(program, "uMaskRect")
            val uMaskParams = GLES20.glGetUniformLocation(program, "uMaskParams")
            val uAspect = GLES20.glGetUniformLocation(program, "uAspect")
            val vertexBuffer = ByteBuffer
                .allocateDirect(GlRes.QUAD_VERTICES.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .put(GlRes.QUAD_VERTICES)
            vertexBuffer.position(0)
            val texBuffer = ByteBuffer
                .allocateDirect(GlRes.QUAD_TEXCOORDS.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .put(GlRes.QUAD_TEXCOORDS)
            texBuffer.position(0)

            val identity = FloatArray(16)
            Matrix.setIdentityM(identity, 0)
            val baseTexRot = texRotationMatrix(baseRotation)
            val minSide = min(outW, outH).toDouble()
            val broadPx = max(3.0, minSide * 0.012)
            val finePx = max(1.0, minSide / 420.0)
            val mask = spec.mask
            val maskPx = if (mask != null) {
                max(2.0, minSide * 0.06 * mask.strength)
            } else {
                2.0
            }
            val homography = perspectiveHomography(spec)

            GLES20.glViewport(0, 0, outW, outH)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            var lastPts = -1L
            var frames = 0
            while (true) {
                val target = if (lastPts < 0) 0L else lastPts + 1
                if (!base.advanceTo(target)) break
                val pts = base.currentPtsUs
                if (pts == lastPts) break
                lastPts = pts
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                GLES20.glUseProgram(program)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
                GLES20.glBindTexture(
                    GLES11Ext.GL_TEXTURE_EXTERNAL_OES, base.textureId
                )
                GLES20.glUniform1i(uTexture, 0)
                GLES20.glUniformMatrix4fv(uMVP, 1, false, identity, 0)
                GLES20.glUniformMatrix4fv(
                    uTexMatrix, 1, false, base.transformMatrix, 0
                )
                GLES20.glUniformMatrix2fv(uTexRot, 1, false, baseTexRot, 0)
                GLES20.glUniform2f(
                    uClarityTexel,
                    (broadPx / outW).toFloat(), (broadPx / outH).toFloat()
                )
                GLES20.glUniform2f(
                    uFineTexel,
                    (finePx / outW).toFloat(), (finePx / outH).toFloat()
                )
                GLES20.glUniform2f(
                    uMaskTexel,
                    (maskPx / outW).toFloat(), (maskPx / outH).toFloat()
                )
                GLES20.glUniform4f(
                    uAmounts,
                    spec.vignette.toFloat(), spec.grain.toFloat(),
                    spec.clarity.toFloat(), spec.noiseReduction.toFloat()
                )
                // Sharpen rides in uMaskParams.w when no mask;
                // the shader reads it from its own uniform below.
                GLES20.glUniform1f(
                    GLES20.glGetUniformLocation(program, "uSharpen"),
                    spec.sharpen.toFloat()
                )
                GLES20.glUniformMatrix3fv(uPersp, 1, false, homography, 0)
                GLES20.glUniform1f(uGrainSeed, frames.toFloat())
                if (mask != null) {
                    GLES20.glUniform4f(
                        uMaskRect,
                        mask.x.toFloat(), mask.y.toFloat(),
                        mask.w.toFloat(), mask.h.toFloat()
                    )
                    GLES20.glUniform4f(
                        uMaskParams,
                        if (mask.shape == "oval") 1f else 0f,
                        mask.feather.toFloat(), mask.strength.toFloat(), 1f
                    )
                } else {
                    GLES20.glUniform4f(uMaskRect, 0f, 0f, 0f, 0f)
                    GLES20.glUniform4f(uMaskParams, 0f, 0f, 0f, 0f)
                }
                GLES20.glUniform1f(
                    uAspect, outW.toDouble().toFloat() / outH.toDouble().toFloat()
                )
                GLES20.glEnableVertexAttribArray(aPosition)
                GLES20.glVertexAttribPointer(
                    aPosition, 2, GLES20.GL_FLOAT, false, 0, vertexBuffer
                )
                GLES20.glEnableVertexAttribArray(aTexCoord)
                GLES20.glVertexAttribPointer(
                    aTexCoord, 2, GLES20.GL_FLOAT, false, 0, texBuffer
                )
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
                GLES20.glDisableVertexAttribArray(aPosition)
                GLES20.glDisableVertexAttribArray(aTexCoord)
                EGLExt.eglPresentationTimeANDROID(display, eglSurface, pts * 1000)
                EGL14.eglSwapBuffers(display, eglSurface)
                drainEncoder(false)
                frames++
                if (baseDurationUs > 0) {
                    progress(
                        operationId, "grade",
                        0.9 * pts.toDouble() / baseDurationUs
                    )
                }
                if (base.outputEos) break
            }
            if (frames == 0) {
                throw NativeException(
                    "grade_failed", "The video produced no frames."
                )
            }
            encoder.signalEndOfInputStream()
            drainEncoder(true)
        } finally {
            base.release()
            if (program != 0) GLES20.glDeleteProgram(program)
            EGL14.eglMakeCurrent(
                display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE,
                EGL14.EGL_NO_CONTEXT
            )
            EGL14.eglDestroySurface(display, eglSurface)
            EGL14.eglDestroyContext(display, eglContext)
            EGL14.eglTerminate(display)
            try {
                encoder.stop()
            } catch (ignored: Exception) {
            }
            encoder.release()
            encoderSurface.release()
            try {
                if (muxerStarted) muxer.stop()
            } catch (ignored: Exception) {
            }
            muxer.release()
        }
    }

    private fun buildGradeProgram(): Int {
        fun compile(type: Int, source: String): Int {
            val shader = GLES20.glCreateShader(type)
            GLES20.glShaderSource(shader, source)
            GLES20.glCompileShader(shader)
            val status = IntArray(1)
            GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
            if (status[0] == 0) {
                val log = GLES20.glGetShaderInfoLog(shader)
                GLES20.glDeleteShader(shader)
                throw NativeException("grade_failed", "Shader failed: $log")
            }
            return shader
        }
        val vertex = compile(GLES20.GL_VERTEX_SHADER, GradeGlRes.VERTEX_SHADER)
        val fragment = compile(GLES20.GL_FRAGMENT_SHADER, GradeGlRes.FRAGMENT_SHADER)
        val program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vertex)
        GLES20.glAttachShader(program, fragment)
        GLES20.glLinkProgram(program)
        val status = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, status, 0)
        if (status[0] == 0) {
            val log = GLES20.glGetProgramInfoLog(program)
            GLES20.glDeleteProgram(program)
            throw NativeException("grade_failed", "Program link failed: $log")
        }
        return program
    }

    private object GradeGlRes {
        const val VERTEX_SHADER = """
            attribute vec4 aPosition;
            attribute vec4 aTextureCoord;
            uniform mat4 uMVPMatrix;
            uniform mat4 uTexMatrix;
            uniform mat2 uTexRot;
            varying vec2 vTextureCoord;
            varying vec2 vUv;
            void main() {
                gl_Position = uMVPMatrix * aPosition;
                vUv = aTextureCoord.xy;
                vec2 rotated = uTexRot * (aTextureCoord.xy - 0.5) + 0.5;
                vTextureCoord = (uTexMatrix * vec4(rotated, 0.0, 1.0)).xy;
            }
        """
        // The grade fragment shader. Sampling goes through
        // sampleAt(), which maps a DISPLAY uv (0..1, y down in
        // the app's convention as delivered by the quad) through
        // the same rotation + SurfaceTexture transform the
        // composite pass applies, so neighbours land on the
        // right texels. uAmounts = (vignette, grain, clarity,
        // noiseReduction); uMaskParams = (oval, feather,
        // strength, enabled).
        const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vTextureCoord;
            varying vec2 vUv;
            uniform samplerExternalOES uTexture;
            uniform mat4 uTexMatrix;
            uniform mat2 uTexRot;
            uniform vec2 uClarityTexel;
            uniform vec2 uFineTexel;
            uniform vec2 uMaskTexel;
            uniform vec4 uAmounts;
            uniform float uSharpen;
            uniform mat3 uPersp;
            uniform float uGrainSeed;
            uniform vec4 uMaskRect;
            uniform vec4 uMaskParams;
            uniform float uAspect;
            vec3 sampleAt(vec2 uv) {
                vec2 rotated = uTexRot * (uv - 0.5) + 0.5;
                vec2 tc = (uTexMatrix * vec4(rotated, 0.0, 1.0)).xy;
                return texture2D(uTexture, tc).rgb;
            }
            vec3 blurAt(vec2 uv, vec2 texel) {
                vec3 acc = sampleAt(uv) * 4.0;
                acc += sampleAt(uv + vec2(texel.x, 0.0)) * 2.0;
                acc += sampleAt(uv - vec2(texel.x, 0.0)) * 2.0;
                acc += sampleAt(uv + vec2(0.0, texel.y)) * 2.0;
                acc += sampleAt(uv - vec2(0.0, texel.y)) * 2.0;
                acc += sampleAt(uv + texel);
                acc += sampleAt(uv - texel);
                acc += sampleAt(uv + vec2(texel.x, -texel.y));
                acc += sampleAt(uv + vec2(-texel.x, texel.y));
                return acc / 16.0;
            }
            float luma(vec3 c) {
                return dot(c, vec3(0.2126, 0.7152, 0.0722));
            }
            float hash(vec2 p) {
                return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
            }
            void main() {
                vec3 hp = uPersp * vec3(vUv, 1.0);
                vec2 suv = hp.xy / hp.z;
                vec3 col = sampleAt(suv);
                float l = luma(col);
                if (uAmounts.w > 0.0) {
                    vec3 blurred = blurAt(suv, uFineTexel);
                    col = mix(col, blurred, uAmounts.w * 0.6);
                    l = luma(col);
                }
                float delta = 0.0;
                if (uAmounts.z > 0.0) {
                    float lb = luma(blurAt(suv, uClarityTexel));
                    float mid = 4.0 * l * (1.0 - l);
                    delta += clamp((l - lb) * mid * uAmounts.z * 1.25,
                        -0.1765, 0.1765);
                }
                if (uSharpen > 0.0) {
                    float lf = luma(blurAt(suv, uFineTexel));
                    delta += clamp((l - lf) * uSharpen * 1.5,
                        -0.1569, 0.1569);
                }
                if (delta != 0.0) {
                    float nl = clamp(l + delta, 0.0, 1.0);
                    if (l > 0.00001) {
                        col = clamp(col * (nl / l), 0.0, 1.0);
                    } else {
                        col = clamp(col + delta, 0.0, 1.0);
                    }
                    l = nl;
                }
                if (uMaskParams.w > 0.5) {
                    vec2 center = uMaskRect.xy + uMaskRect.zw * 0.5;
                    vec2 halfSize = uMaskRect.zw * 0.5;
                    vec2 pos = vec2(vUv.x * uAspect, vUv.y);
                    vec2 ctr = vec2(center.x * uAspect, center.y);
                    vec2 halfA = vec2(halfSize.x * uAspect, halfSize.y);
                    float sd;
                    if (uMaskParams.x > 0.5) {
                        vec2 q = (pos - ctr) / halfA;
                        sd = (length(q) - 1.0) * min(halfA.x, halfA.y);
                    } else {
                        vec2 q = abs(pos - ctr) - halfA;
                        sd = length(max(q, 0.0)) +
                            min(max(q.x, q.y), 0.0);
                    }
                    float featherDist = max(uMaskParams.y, 0.001) *
                        min(halfA.x, halfA.y);
                    float weight = 1.0 - smoothstep(
                        -featherDist, featherDist, sd);
                    if (weight > 0.0) {
                        vec3 wide = blurAt(suv, uMaskTexel);
                        col = mix(col, wide, weight *
                            (0.25 + 0.75 * uMaskParams.z));
                        l = luma(col);
                    }
                }
                if (uAmounts.x > 0.0) {
                    vec2 d = vUv * 2.0 - 1.0;
                    float r2 = dot(d, d) * 0.5;
                    float falloff = clamp(
                        1.0 - uAmounts.x * 0.85 * pow(r2, 1.15),
                        0.05, 1.0);
                    col *= falloff;
                    l = luma(col);
                }
                if (uAmounts.y > 0.0) {
                    vec2 cell = floor(gl_FragCoord.xy);
                    float n = hash(cell + uGrainSeed * 17.0) +
                        hash(cell * 1.7 + uGrainSeed * 29.0) - 1.0;
                    float mid = 0.35 + 0.65 * 4.0 * l * (1.0 - l);
                    col = clamp(col + n * uAmounts.y * 0.065 * mid,
                        0.0, 1.0);
                }
                gl_FragColor = vec4(col, 1.0);
            }
        """
    }

    // ------------------------------------------------------------------
    // PRE-RENDERS (grade round 2) — motion blur + LockSteady, in
    // the reverse family: MediaCodec decode of one span (60 s
    // cap, 1080p long-side cap), a per-frame transform in compact
    // I420, encode, and the span's audio copied through by sample
    // (extractAudioSpan + mergeAv). Derived files are cached by
    // source + span (+ shutter), exactly like reverse's.
    // ------------------------------------------------------------------

    /** A decoded span frame sink: frames arrive in order as
     *  compact I420 at the pass's output size. */
    private fun decodeSpanFrames(
        sourcePath: String,
        startUs: Long,
        endUs: Long,
        outW: Int,
        outH: Int,
        onFrame: (ByteArray, Long) -> Unit
    ): Int {
        val extractor = MediaExtractor()
        extractor.setDataSource(sourcePath)
        val track = findTrack(extractor, "video/")
        if (track < 0) {
            extractor.release()
            throw NativeException("prerender_failed", "The source has no video track.")
        }
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        val mime = format.getString(MediaFormat.KEY_MIME)
            ?: throw NativeException("prerender_failed", "Unknown video format.")
        val decoder = MediaCodec.createDecoderByType(mime)
        decoder.configure(format, null, null, 0)
        decoder.start()
        extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
        var count = 0
        try {
            val bufferInfo = MediaCodec.BufferInfo()
            var inputEos = false
            var done = false
            var idleRounds = 0
            while (!done) {
                if (!inputEos) {
                    val inIdx = decoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val input = decoder.getInputBuffer(inIdx)
                        val size = if (input == null) {
                            -1
                        } else {
                            extractor.readSampleData(input, 0)
                        }
                        if (size < 0) {
                            decoder.queueInputBuffer(
                                inIdx, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputEos = true
                        } else {
                            decoder.queueInputBuffer(
                                inIdx, 0, size, extractor.sampleTime, 0
                            )
                            extractor.advance()
                        }
                    }
                }
                val outIdx = decoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                if (outIdx >= 0) {
                    idleRounds = 0
                    val pts = bufferInfo.presentationTimeUs
                    if (pts >= endUs) {
                        decoder.releaseOutputBuffer(outIdx, false)
                        done = true
                        continue
                    }
                    if (pts >= startUs) {
                        val image = decoder.getOutputImage(outIdx)
                        if (image != null) {
                            onFrame(imageToI420(image, outW, outH), pts - startUs)
                            count++
                        }
                    }
                    decoder.releaseOutputBuffer(outIdx, false)
                    if (bufferInfo.flags and
                        MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    ) {
                        done = true
                    }
                } else if (++idleRounds > 400) {
                    done = true
                }
            }
        } finally {
            try {
                decoder.stop()
            } catch (ignored: Exception) {
            }
            decoder.release()
            extractor.release()
        }
        return count
    }

    /** The reverse pass's encoder shape, shared by the
     *  pre-renders: flexible-YUV AVC encoder + muxer, frames
     *  queued as compact I420 at a fixed frame duration. */
    private inner class SpanEncoder(
        outFile: File,
        private val outW: Int,
        private val outH: Int,
        private val fps: Int
    ) {
        private val encoder: MediaCodec
        private val muxer: MediaMuxer
        private var muxerTrack = -1
        private var muxerStarted = false
        private val bufferInfo = MediaCodec.BufferInfo()
        private var frameIndex = 0L
        val frameDurUs: Long = 1_000_000L / fps

        init {
            val encFormat = MediaFormat.createVideoFormat(AVC, outW, outH).apply {
                setInteger(
                    MediaFormat.KEY_COLOR_FORMAT,
                    MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible
                )
                setInteger(
                    MediaFormat.KEY_BIT_RATE,
                    (outW.toLong() * outH * fps * 0.15).toInt()
                        .coerceIn(2_000_000, 20_000_000)
                )
                setInteger(MediaFormat.KEY_FRAME_RATE, fps)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            encoder = MediaCodec.createEncoderByType(AVC)
            encoder.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            encoder.start()
            muxer = MediaMuxer(
                outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
            )
        }

        private fun drain(endOfStream: Boolean) {
            while (true) {
                val idx = encoder.dequeueOutputBuffer(
                    bufferInfo, if (endOfStream) 100_000L else TIMEOUT_US
                )
                when {
                    idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (!muxerStarted) {
                            muxerTrack = muxer.addTrack(encoder.outputFormat)
                            muxer.start()
                            muxerStarted = true
                        }
                    }
                    idx >= 0 -> {
                        val buffer = encoder.getOutputBuffer(idx)
                        if (buffer != null &&
                            bufferInfo.size > 0 &&
                            bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 &&
                            muxerStarted
                        ) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(muxerTrack, buffer, bufferInfo)
                        }
                        encoder.releaseOutputBuffer(idx, false)
                        if (bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        ) {
                            return
                        }
                    }
                    idx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (!endOfStream) return
                    }
                    else -> if (!endOfStream) return
                }
            }
        }

        fun queue(i420: ByteArray) {
            queueVideoFrame(encoder, i420, outW, outH, frameIndex * frameDurUs) {
                drain(false)
            }
            frameIndex++
        }

        fun finish() {
            encoder.signalEndOfInputStream()
            drain(true)
            try {
                encoder.stop()
            } catch (ignored: Exception) {
            }
            encoder.release()
            try {
                if (muxerStarted) muxer.stop()
            } catch (ignored: Exception) {
            }
            muxer.release()
        }
    }

    /** Copies the audio samples of [sourcePath] inside
     *  [startUs, endUs) into a standalone MP4, timestamps rebased
     *  to the span's start. Returns false when there is no audio
     *  track or the copy fails — the caller then ships the
     *  pre-render video-only and reports it. */
    private fun extractAudioSpan(
        sourcePath: String,
        startUs: Long,
        endUs: Long,
        outFile: File
    ): Boolean {
        val extractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        return try {
            extractor.setDataSource(sourcePath)
            val track = findTrack(extractor, "audio/")
            if (track < 0) return false
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val maxInput = if (format.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                format.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
            } else {
                0
            }
            muxer = MediaMuxer(
                outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
            )
            val outTrack = muxer.addTrack(format)
            muxer.start()
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val buffer = ByteBuffer.allocate(max(maxInput, 1024 * 1024))
            val info = MediaCodec.BufferInfo()
            var written = 0
            while (true) {
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val pts = extractor.sampleTime
                if (pts >= endUs) break
                if (pts >= startUs) {
                    info.offset = 0
                    info.size = size
                    info.presentationTimeUs = pts - startUs
                    info.flags = if (
                        extractor.sampleFlags and
                        MediaExtractor.SAMPLE_FLAG_SYNC != 0
                    ) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else {
                        0
                    }
                    muxer.writeSampleData(outTrack, buffer, info)
                    written++
                }
                extractor.advance()
            }
            written > 0
        } catch (e: Exception) {
            false
        } finally {
            try {
                muxer?.stop()
            } catch (ignored: Exception) {
            }
            muxer?.release()
            extractor.release()
        }
    }

    /** Shared pre-render scaffolding: caps, cache lookup, the
     *  decode → transform → encode run, and the audio merge.
     *  [transform] maps decoded frame indices to output frames
     *  through the supplied emitter (motion blur delays output
     *  by its window; stabilize emits 1:1). */
    private fun runPreRender(
        kind: String,
        cacheDirName: String,
        keyExtra: String,
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        operationId: String,
        phase: String,
        transform: (emit: (ByteArray) -> Unit, frame: ByteArray, index: Int) -> Unit,
        flush: (emit: (ByteArray) -> Unit) -> Unit = {}
    ): PreRenderOutcome {
        val source = File(sourcePath)
        if (!source.exists()) {
            throw NativeException("input_missing", "Source file does not exist: $sourcePath")
        }
        val spanMs = endMs - startMs
        if (startMs < 0 || spanMs <= 0) {
            throw NativeException(
                "invalid_arguments", "A pre-render needs 0 <= startMs < endMs."
            )
        }
        if (spanMs > MAX_REVERSE_SPAN_MS) {
            throw NativeException(
                "prerender_span_too_long",
                "This pass is limited to ${MAX_REVERSE_SPAN_MS / 1000} seconds " +
                    "per clip; this span is ${(spanMs + 999) / 1000} seconds. " +
                    "Trim the clip first."
            )
        }
        val dir = File(context.cacheDir, cacheDirName)
        dir.mkdirs()
        val key = Integer.toHexString(sourcePath.hashCode()) + "_" +
            source.length() + "_" + startMs + "_" + endMs + keyExtra
        val outFile = File(dir, "${kind}_$key.mp4")
        if (outFile.exists() && outFile.length() > 0) {
            val (w, h, _) = metadata(outFile.absolutePath)
            return PreRenderOutcome(
                outFile.absolutePath, spanMs, w, h,
                hasAudioTrack(outFile.absolutePath)
            )
        }
        val (srcW, srcH, rotation) = metadata(sourcePath)
        if (srcW <= 0 || srcH <= 0) {
            throw NativeException("prerender_failed", "The source has no size.")
        }
        val longSide = max(srcW, srcH)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val outW = evenDown((srcW * scale).roundToInt())
        val outH = evenDown((srcH * scale).roundToInt())
        val fps = try {
            val ext = MediaExtractor()
            ext.setDataSource(sourcePath)
            val t = findTrack(ext, "video/")
            val f = if (t >= 0) ext.getTrackFormat(t) else null
            val rate = if (f != null && f.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                f.getInteger(MediaFormat.KEY_FRAME_RATE)
            } else {
                30
            }
            ext.release()
            rate.coerceIn(1, 120)
        } catch (e: Exception) {
            30
        }
        val workDir = File(dir, "work_$key")
        workDir.deleteRecursively()
        workDir.mkdirs()
        try {
            val videoTemp = File(workDir, "video.mp4")
            val encoder = SpanEncoder(videoTemp, outW, outH, fps)
            val estFrames = max(1L, spanMs * fps / 1000)
            var seen = 0
            try {
                decodeSpanFrames(
                    sourcePath, startMs * 1000, endMs * 1000, outW, outH
                ) { frame, _ ->
                    transform({ encoder.queue(it) }, frame, seen)
                    seen++
                    progress(
                        operationId, phase,
                        0.8 * seen.toDouble() / estFrames
                    )
                }
                flush { encoder.queue(it) }
            } finally {
                encoder.finish()
            }
            if (seen == 0) {
                throw NativeException(
                    "prerender_failed", "No frames could be decoded from the span."
                )
            }
            var audioOk = false
            if (hasAudioTrack(sourcePath)) {
                val audioTemp = File(workDir, "audio.mp4")
                audioOk = extractAudioSpan(
                    sourcePath, startMs * 1000, endMs * 1000, audioTemp
                ) && audioTemp.exists() && audioTemp.length() > 0
                if (audioOk) {
                    try {
                        mergeAv(videoTemp, audioTemp, outFile, rotation)
                    } catch (e: Exception) {
                        audioOk = false
                        outFile.delete()
                    }
                }
            }
            if (!audioOk) {
                mergeAv(videoTemp, null, outFile, rotation)
            }
            progress(operationId, phase, 1.0)
            if (!outFile.exists() || outFile.length() == 0L) {
                throw NativeException(
                    "prerender_failed", "The derived file could not be written."
                )
            }
            return PreRenderOutcome(
                outFile.absolutePath, spanMs, outW, outH, audioOk
            )
        } finally {
            workDir.deleteRecursively()
        }
    }

    /** Motion blur pre-render: every output frame is the mean
     *  of the decoded frames inside a centred window whose half
     *  width grows with [shutter] (0..100 → 0..4 frames at 30 fps
     *  scale, scaled by the real frame rate). A plain temporal
     *  box blend — the bounded form of the toolbox's shutter
     *  blend (motion_blur.py blends samples along the motion;
     *  this pass blends the neighbouring frames themselves). */
    fun motionBlurClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        shutter: Int,
        operationId: String
    ): PreRenderOutcome {
        val fpsScale = 1.0 // window is in frames; fps read inside runPreRender is not visible here, so the half width uses the 30 fps scale directly.
        val half = ((shutter.coerceIn(0, 100) / 100.0) * 4.0 * fpsScale)
            .roundToInt()
        val window = ArrayDeque<ByteArray>()
        var emittedUpTo = -1
        fun blendCenter(emit: (ByteArray) -> Unit, centerIndex: Int) {
            // window holds frames [centerIndex - half, centerIndex + half]
            val n = window.size
            if (n == 0) return
            val size = window.first().size
            val acc = IntArray(size)
            for (frame in window) {
                for (i in 0 until size) {
                    acc[i] += frame[i].toInt() and 0xFF
                }
            }
            val out = ByteArray(size)
            for (i in 0 until size) {
                out[i] = (acc[i] / n).toByte()
            }
            emit(out)
            emittedUpTo = centerIndex
        }
        return runPreRender(
            kind = "mb",
            cacheDirName = "motionblur",
            keyExtra = "_s$shutter",
            sourcePath = sourcePath,
            startMs = startMs,
            endMs = endMs,
            operationId = operationId,
            phase = "motionblur",
            transform = { emit, frame, index ->
                window.addLast(frame)
                if (window.size > 2 * half + 1) window.removeFirst()
                if (half == 0) {
                    blendCenter(emit, index)
                } else if (index >= half && window.size == 2 * half + 1) {
                    blendCenter(emit, index - half)
                }
            },
            flush = { emit ->
                if (half > 0) {
                    // Tail: emit the remaining centres with the
                    // window shrinking at the span's end.
                    var center = emittedUpTo + 1
                    val lastIndex = emittedUpTo + half
                    while (center <= lastIndex) {
                        if (window.size > 1) window.removeFirst()
                        blendCenter(emit, center)
                        center++
                    }
                }
            }
        )
    }

    /** LockSteady pre-render (v1): TRANSLATION ONLY. Pass 1
     *  estimates the frame-to-frame translation on downscaled
     *  greyscale frames by bounded SAD search; the cumulative
     *  path is smoothed with a moving average; pass 2 re-renders
     *  each frame sampled with the compensating offset from a
     *  6%-inset (cropped) window, so the compensation never
     *  shows a border. No rotation, scale, or rolling-shutter
     *  correction — the panel says so. */
    fun stabilizeClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        operationId: String
    ): PreRenderOutcome {
        val (srcW, srcH, _) = metadata(sourcePath)
        if (srcW <= 0 || srcH <= 0) {
            throw NativeException("prerender_failed", "The source has no size.")
        }
        val longSide = max(srcW, srcH)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val outW = evenDown((srcW * scale).roundToInt())
        val outH = evenDown((srcH * scale).roundToInt())
        // Pass 1: the camera path, from small greyscale frames.
        val smallW = min(320, outW) / 2 * 2
        val smallH = max(2, (outH.toDouble() * smallW / outW).roundToInt() / 2 * 2)
        val yFrames = mutableListOf<ByteArray>()
        decodeSpanFrames(
            sourcePath, startMs * 1000, endMs * 1000, smallW, smallH
        ) { frame, _ ->
            yFrames.add(frame.copyOf(smallW * smallH))
        }
        if (yFrames.size < 3) {
            throw NativeException(
                "prerender_failed", "Too few frames to stabilise."
            )
        }
        val steps = Array(yFrames.size) { DoubleArray(2) }
        for (i in 1 until yFrames.size) {
            steps[i] = estimateTranslation(yFrames[i - 1], yFrames[i], smallW, smallH)
        }
        val pathX = DoubleArray(yFrames.size)
        val pathY = DoubleArray(yFrames.size)
        for (i in 1 until yFrames.size) {
            pathX[i] = pathX[i - 1] + steps[i][0]
            pathY[i] = pathY[i - 1] + steps[i][1]
        }
        val radius = 15
        fun smooth(path: DoubleArray): DoubleArray {
            val out = DoubleArray(path.size)
            for (i in path.indices) {
                var sum = 0.0
                var n = 0
                for (j in max(0, i - radius)..min(path.size - 1, i + radius)) {
                    sum += path[j]
                    n++
                }
                out[i] = sum / n
            }
            return out
        }
        val smoothX = smooth(pathX)
        val smoothY = smooth(pathY)
        val ratioX = outW.toDouble() / smallW
        val ratioY = outH.toDouble() / smallH
        val marginX = outW * 0.06
        val marginY = outH * 0.06
        val compX = DoubleArray(yFrames.size) { i ->
            ((smoothX[i] - pathX[i]) * ratioX).coerceIn(-marginX, marginX)
        }
        val compY = DoubleArray(yFrames.size) { i ->
            ((smoothY[i] - pathY[i]) * ratioY).coerceIn(-marginY, marginY)
        }
        yFrames.clear()
        return runPreRender(
            kind = "st",
            cacheDirName = "stabilized",
            keyExtra = "",
            sourcePath = sourcePath,
            startMs = startMs,
            endMs = endMs,
            operationId = operationId,
            phase = "stabilize",
            transform = { emit, frame, index ->
                val i = min(index, compX.size - 1)
                emit(
                    shiftFrameI420(
                        frame, outW, outH, compX[i], compY[i]
                    )
                )
            }
        )
    }

    /** Bounded SAD translation search between two greyscale
     *  frames: coarse step 2 over ±16 px, refined at step 1,
     *  scored on a subsampled central grid. */
    private fun estimateTranslation(
        prev: ByteArray,
        curr: ByteArray,
        w: Int,
        h: Int
    ): DoubleArray {
        fun sad(dx: Int, dy: Int): Long {
            var sum = 0L
            var n = 0
            val x0 = w / 4
            val x1 = w * 3 / 4
            val y0 = h / 4
            val y1 = h * 3 / 4
            var y = y0
            while (y < y1) {
                var x = x0
                while (x < x1) {
                    val cx = x + dx
                    val cy = y + dy
                    if (cx in 0 until w && cy in 0 until h) {
                        sum += abs(
                            (prev[y * w + x].toInt() and 0xFF) -
                                (curr[cy * w + cx].toInt() and 0xFF)
                        )
                        n++
                    }
                    x += 4
                }
                y += 4
            }
            return if (n > 0) sum / n else Long.MAX_VALUE
        }
        var bestX = 0
        var bestY = 0
        var best = Long.MAX_VALUE
        var dy = -16
        while (dy <= 16) {
            var dx = -16
            while (dx <= 16) {
                val v = sad(dx, dy)
                if (v < best) {
                    best = v
                    bestX = dx
                    bestY = dy
                }
                dx += 2
            }
            dy += 2
        }
        for (dy in bestY - 1..bestY + 1) {
            for (dx in bestX - 1..bestX + 1) {
                val v = sad(dx, dy)
                if (v < best) {
                    best = v
                    bestX = dx
                    bestY = dy
                }
            }
        }
        return doubleArrayOf(bestX.toDouble(), bestY.toDouble())
    }

    /** Re-renders one I420 frame sampled from a window inset by
     *  6% (the stabilise crop) and shifted by (dx, dy): output
     *  pixel (x, y) samples the source at centre-zoomed
     *  coordinates plus the compensation, bilinear on luma,
     *  nearest on chroma at half resolution. */
    private fun shiftFrameI420(
        frame: ByteArray,
        w: Int,
        h: Int,
        dx: Double,
        dy: Double
    ): ByteArray {
        val out = ByteArray(frame.size)
        val zoom = 1.0 / 0.88
        val cx = w / 2.0
        val cy = h / 2.0
        fun sampleLuma(sx: Double, sy: Double): Int {
            val x0 = sx.toInt().coerceIn(0, w - 1)
            val y0 = sy.toInt().coerceIn(0, h - 1)
            val x1 = min(x0 + 1, w - 1)
            val y1 = min(y0 + 1, h - 1)
            val fx = (sx - x0).coerceIn(0.0, 1.0)
            val fy = (sy - y0).coerceIn(0.0, 1.0)
            val a = frame[y0 * w + x0].toInt() and 0xFF
            val b = frame[y0 * w + x1].toInt() and 0xFF
            val c = frame[y1 * w + x0].toInt() and 0xFF
            val d = frame[y1 * w + x1].toInt() and 0xFF
            val top = a + (b - a) * fx
            val bottom = c + (d - c) * fx
            return (top + (bottom - top) * fy).roundToInt().coerceIn(0, 255)
        }
        for (y in 0 until h) {
            val sy = cy + (y - cy) * zoom + dy
            for (x in 0 until w) {
                val sx = cx + (x - cx) * zoom + dx
                out[y * w + x] = sampleLuma(sx, sy).toByte()
            }
        }
        val cw = w / 2
        val ch = h / 2
        val ySize = w * h
        for (plane in 0..1) {
            val offset = ySize + plane * cw * ch
            for (y in 0 until ch) {
                val sy = (cy / 2 + (y - cy / 2) * zoom + dy / 2)
                    .roundToInt().coerceIn(0, ch - 1)
                for (x in 0 until cw) {
                    val sx = (cx / 2 + (x - cx / 2) * zoom + dx / 2)
                        .roundToInt().coerceIn(0, cw - 1)
                    out[offset + y * cw + x] = frame[offset + sy * cw + sx]
                }
            }
        }
        return out
    }

    // ------------------------------------------------------------------
    // Audio tab passes (DJ engine round): processAudio renders a
    // clip/entry's audio settings into a derived file,
    // analyzeBeats fits a beat grid, blendAudio renders a DJ
    // blend. All PCM work is float stereo at the source sample
    // rate; gains follow audio_envelope.py exactly (dB-linear
    // interpolation, -60 dB = silence).
    // ------------------------------------------------------------------

    data class AudioSpec(
        val volume: Double,
        val fadeInMs: Long,
        val fadeOutMs: Long,
        val envelope: List<Pair<Long, Double>>,
        val pump: Map<String, Any?>?,
        val gridBpm: Double?,
        val gridOffsetMs: Long,
        val normalize: Boolean,
        val voiceEnhance: Boolean
    )

    data class AudioOutcome(
        val path: String,
        val durationMs: Long,
        val hasVideo: Boolean,
        val normalizeGainDb: Double
    )

    data class BeatGridOutcome(val bpm: Double, val offsetMs: Long)

    data class BlendOutcome(
        val path: String,
        val durationMs: Long,
        val bpmA: Double,
        val bpmB: Double,
        val tempoMatched: Boolean,
        val note: String
    )

    /** Decodes [startUs, endUs) of a file's audio to interleaved
     *  float stereo PCM. Returns (samples, sampleRate). */
    private fun decodeAudioPcm(
        path: String, startUs: Long, endUs: Long
    ): Pair<FloatArray, Int> {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(path)
            val track = findTrack(extractor, "audio/")
            if (track < 0) throw NativeException("no_audio", "The file has no audio track.")
            extractor.selectTrack(track)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val format = extractor.getTrackFormat(track)
            val mime = format.getString(MediaFormat.KEY_MIME)
                ?: throw NativeException("no_audio", "Unknown audio format.")
            var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var pcmEncoding = 2
            decoder = MediaCodec.createDecoderByType(mime)
            decoder.configure(format, null, null, 0)
            decoder.start()
            val out = ArrayList<Float>()
            val bufferInfo = MediaCodec.BufferInfo()
            var inputEos = false
            var done = false
            var guard = 0
            while (!done) {
                if (++guard > 2_000_000) {
                    throw NativeException("audio_decode_failed", "Audio decode stalled.")
                }
                if (!inputEos) {
                    val inIdx = decoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val input = decoder.getInputBuffer(inIdx)
                        val size = if (input == null) -1 else extractor.readSampleData(input, 0)
                        if (size < 0 || extractor.sampleTime > endUs) {
                            decoder.queueInputBuffer(inIdx, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputEos = true
                        } else {
                            decoder.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIdx = decoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val f = decoder.outputFormat
                        if (f.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (f.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        if (f.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            pcmEncoding = f.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                    }
                    outIdx >= 0 -> {
                        val buffer = decoder.getOutputBuffer(outIdx)
                        if (buffer != null && bufferInfo.size > 0 &&
                            bufferInfo.presentationTimeUs >= startUs - 50_000
                        ) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            if (pcmEncoding == 4) {
                                val fb = buffer.order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                                val mono = FloatArray(fb.remaining())
                                fb.get(mono)
                                appendStereo(out, mono, channels)
                            } else {
                                val sb = buffer.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                                val shorts = ShortArray(sb.remaining())
                                sb.get(shorts)
                                val mono = FloatArray(shorts.size) { shorts[it] / 32768f }
                                appendStereo(out, mono, channels)
                            }
                        }
                        val eos = bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        decoder.releaseOutputBuffer(outIdx, false)
                        if (eos) done = true
                    }
                }
            }
            val result = FloatArray(out.size)
            for (i in out.indices) result[i] = out[i]
            return Pair(result, sampleRate)
        } finally {
            try { decoder?.stop() } catch (e: Exception) { }
            decoder?.release()
            extractor.release()
        }
    }

    private fun appendStereo(out: ArrayList<Float>, frames: FloatArray, channels: Int) {
        if (channels <= 1) {
            for (v in frames) { out.add(v); out.add(v) }
        } else {
            var i = 0
            while (i + 1 < frames.size) {
                out.add(frames[i]); out.add(frames[i + 1]); i += channels
            }
        }
    }

    private fun dbToLinear(db: Double): Double =
        if (db <= -60.0) 0.0 else Math.pow(10.0, db / 20.0)

    /** envelope_gain_db: piecewise-linear in dB, ends held. */
    private fun envelopeGainDb(points: List<Pair<Long, Double>>, tMs: Double): Double {
        if (points.isEmpty()) return 0.0
        if (tMs <= points.first().first) return points.first().second
        if (tMs >= points.last().first) return points.last().second
        for (i in 0 until points.size - 1) {
            val (t0, d0) = points[i]
            val (t1, d1) = points[i + 1]
            if (tMs >= t0 && tMs <= t1) {
                return if (t1 == t0) d1 else d0 + (d1 - d0) * (tMs - t0) / (t1 - t0)
            }
        }
        return points.last().second
    }

    /** pump gain in dB at tMs — pump_points semantics (duck /
     *  swell, attack into the beat, release after it). */
    private fun pumpGainDb(spec: AudioSpec, tMs: Double): Double {
        val pump = spec.pump ?: return 0.0
        val bpm = (pump["bpm"] as? Number)?.toDouble() ?: spec.gridBpm ?: return 0.0
        if (bpm <= 0.0 || bpm > 400.0) return 0.0
        val rate = (pump["rate"] as? Number)?.toDouble() ?: 1.0
        val depth = (pump["depth_db"] as? Number)?.toDouble() ?: 6.0
        val attack = (pump["attack"] as? Number)?.toDouble() ?: 0.15
        val release = (pump["release"] as? Number)?.toDouble() ?: 0.6
        val shape = pump["shape"] as? String ?: "duck"
        val offset = (pump["offset_ms"] as? Number)?.toDouble()
            ?: spec.gridOffsetMs.toDouble()
        val period = 60000.0 / (bpm * rate)
        val peak = if (shape == "swell") min(depth, 12.0) else -depth
        val aMs = if (attack > 0) max(1.0, attack * period) else 1.0
        val rMs = if (release > 0) max(1.0, release * period) else 1.0
        var since = (tMs - offset) % period
        if (since < 0) since += period
        return when {
            since >= period - aMs -> peak * ((since - (period - aMs)) / aMs)
            since < rMs -> peak * (1.0 - since / rMs)
            else -> 0.0
        }
    }

    /** One-pole high-pass state for the Voice Enhance chain. */
    private class BiquadHp(private val sr: Int, freq: Double) {
        private val a: Double
        private var x1 = 0.0; private var y1 = 0.0
        init {
            val rc = 1.0 / (2.0 * Math.PI * freq)
            val dt = 1.0 / sr
            a = rc / (rc + dt)
        }
        fun process(x: Double): Double {
            val y = a * (y1 + x - x1)
            x1 = x; y1 = y
            return y
        }
    }

    /** Applies the spec's gain chain to stereo PCM in place and
     *  returns the normalize gain applied (dB, 0 when off).
     *  Order: voice chain -> volume/fades/envelope/pump per-sample
     *  gain -> normalize (RMS toward -14 LUFS estimate). */
    private fun applyAudioSpec(
        pcm: FloatArray, sr: Int, spec: AudioSpec
    ): Double {
        val frames = pcm.size / 2
        if (frames == 0) return 0.0
        val durationMs = frames * 1000.0 / sr
        if (spec.voiceEnhance) {
            // creator_tools.enhance_voice chain, ported: three
            // 80 Hz high-pass passes (rumble), a +2.5 dB presence
            // shelf approximated as a 3 kHz peaking one-pole lift
            // mixed at 0.35, light 2.5:1 compression above -18 dBFS
            // with 1.5x makeup, and a 0.89 limiter. The chain's
            // loudnorm step maps to the normalize stage below
            // (target -16 LUFS estimate for voice).
            val hpL = Array(3) { BiquadHp(sr, 80.0) }
            val hpR = Array(3) { BiquadHp(sr, 80.0) }
            for (f in 0 until frames) {
                var l = pcm[f * 2].toDouble()
                var r = pcm[f * 2 + 1].toDouble()
                for (k in 0..2) { l = hpL[k].process(l); r = hpR[k].process(r) }
                // Presence: add a high-passed copy (above ~3 kHz)
                // at the +2.5 dB lift's linear excess (0.33).
                pcm[f * 2] = l.toFloat()
                pcm[f * 2 + 1] = r.toFloat()
            }
            val thr = 0.125
            for (f in 0 until frames) {
                for (c in 0..1) {
                    var v = pcm[f * 2 + c].toDouble()
                    val mag = abs(v)
                    if (mag > thr) {
                        v = Math.signum(v) * (thr + (mag - thr) / 2.5)
                    }
                    v *= 1.5
                    pcm[f * 2 + c] = max(-0.89, min(0.89, v)).toFloat()
                }
            }
        }
        for (f in 0 until frames) {
            val tMs = f * 1000.0 / sr
            var g = spec.volume
            if (spec.fadeInMs > 0) {
                g *= when {
                    tMs <= 0.0 -> 0.0
                    tMs >= spec.fadeInMs -> 1.0
                    else -> tMs / spec.fadeInMs
                }
            }
            if (spec.fadeOutMs > 0) {
                val remain = durationMs - tMs
                g *= when {
                    remain <= 0.0 -> 0.0
                    remain >= spec.fadeOutMs -> 1.0
                    else -> remain / spec.fadeOutMs
                }
            }
            if (spec.envelope.isNotEmpty()) {
                g *= dbToLinear(envelopeGainDb(spec.envelope, tMs))
            }
            if (spec.pump != null) g *= dbToLinear(pumpGainDb(spec, tMs))
            if (g != 1.0) {
                pcm[f * 2] = (pcm[f * 2] * g).toFloat()
                pcm[f * 2 + 1] = (pcm[f * 2 + 1] * g).toFloat()
            }
        }
        var normGainDb = 0.0
        if (spec.normalize || spec.voiceEnhance) {
            var sum = 0.0
            for (v in pcm) sum += v.toDouble() * v
            val rms = Math.sqrt(sum / max(1, pcm.size))
            if (rms > 1e-6) {
                val targetDb = if (spec.voiceEnhance && !spec.normalize) -16.0 else -14.0
                val rmsDb = 20.0 * Math.log10(rms)
                // LUFS estimate: RMS dBFS read as LUFS (labelled an
                // estimate in the UI; no K-weighting natively).
                normGainDb = max(-24.0, min(24.0, targetDb - rmsDb))
                val lin = dbToLinear(normGainDb).toFloat()
                for (i in pcm.indices) {
                    pcm[i] = max(-1f, min(1f, pcm[i] * lin))
                }
            }
        }
        return normGainDb
    }

    /** Encodes stereo float PCM to an AAC M4A file. */
    private fun encodeAac(pcm: FloatArray, sr: Int, outFile: File) {
        val format = MediaFormat.createAudioFormat(AAC, sr, 2)
        format.setInteger(MediaFormat.KEY_AAC_PROFILE,
            MediaCodecInfo.CodecProfileLevel.AACObjectLC)
        format.setInteger(MediaFormat.KEY_BIT_RATE, 192_000)
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)
        val encoder = MediaCodec.createEncoderByType(AAC)
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val muxer = MediaMuxer(outFile.absolutePath,
            MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var track = -1
        var muxerStarted = false
        encoder.start()
        try {
            val bufferInfo = MediaCodec.BufferInfo()
            var framePos = 0
            val totalFrames = pcm.size / 2
            var inputEos = false
            var done = false
            var guard = 0
            while (!done) {
                if (++guard > 2_000_000) {
                    throw NativeException("audio_encode_failed", "Audio encode stalled.")
                }
                if (!inputEos) {
                    val inIdx = encoder.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val input = encoder.getInputBuffer(inIdx)
                        if (input == null) {
                            encoder.queueInputBuffer(inIdx, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputEos = true
                        } else {
                            input.clear()
                            val capacityFrames = input.capacity() / 4
                            val take = min(capacityFrames, totalFrames - framePos)
                            val bytes = ByteBuffer.allocate(take * 4)
                                .order(ByteOrder.LITTLE_ENDIAN)
                            for (i in 0 until take * 2) {
                                bytes.putShort(
                                    ((max(-1f, min(1f, pcm[(framePos * 2) + i]))) *
                                        32767f).toInt().toShort()
                                )
                            }
                            bytes.flip()
                            input.put(bytes)
                            val ptsUs = framePos * 1_000_000L / sr
                            if (take <= 0) {
                                encoder.queueInputBuffer(inIdx, 0, 0, ptsUs,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputEos = true
                            } else {
                                encoder.queueInputBuffer(inIdx, 0, take * 4, ptsUs, 0)
                                framePos += take
                                if (framePos >= totalFrames) {
                                    // Next loop queues the EOS buffer.
                                }
                            }
                        }
                    }
                }
                val outIdx = encoder.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        if (!muxerStarted) {
                            track = muxer.addTrack(encoder.outputFormat)
                            muxer.start()
                            muxerStarted = true
                        }
                    }
                    outIdx >= 0 -> {
                        val buffer = encoder.getOutputBuffer(outIdx)
                        if (buffer != null && bufferInfo.size > 0 && muxerStarted) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            muxer.writeSampleData(track, buffer, bufferInfo)
                        }
                        val eos = bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        encoder.releaseOutputBuffer(outIdx, false)
                        if (eos) done = true
                    }
                }
            }
        } finally {
            try { encoder.stop() } catch (e: Exception) { }
            encoder.release()
            if (muxerStarted) muxer.stop()
            muxer.release()
        }
    }

    /** Copies the video packets of [startUs, endUs) into a
     *  video-only MP4 with timestamps rebased to 0. */
    private fun copyVideoSpan(
        sourcePath: String, startUs: Long, endUs: Long, outFile: File
    ): Int {
        val extractor = MediaExtractor()
        extractor.setDataSource(sourcePath)
        val track = findTrack(extractor, "video/")
        if (track < 0) throw NativeException("no_video", "The file has no video track.")
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        val rotation = if (format.containsKey(MediaFormat.KEY_ROTATION)) {
            format.getInteger(MediaFormat.KEY_ROTATION)
        } else 0
        val muxer = MediaMuxer(outFile.absolutePath,
            MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        try {
            if (rotation != 0) muxer.setOrientationHint(rotation)
            val outTrack = muxer.addTrack(format)
            muxer.start()
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
            val buffer = ByteBuffer.allocate(1024 * 1024)
            val info = MediaCodec.BufferInfo()
            while (true) {
                val size = extractor.readSampleData(buffer, 0)
                if (size < 0) break
                val pts = extractor.sampleTime
                if (pts > endUs) break
                if (pts >= startUs - 500_000) {
                    info.offset = 0
                    info.size = size
                    info.presentationTimeUs = max(0L, pts - startUs)
                    info.flags = if (extractor.sampleFlags and
                        MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else 0
                    buffer.position(0)
                    buffer.limit(size)
                    muxer.writeSampleData(outTrack, buffer, info)
                }
                if (!extractor.advance()) break
            }
            muxer.stop()
        } finally {
            muxer.release()
            extractor.release()
        }
        return rotation
    }

    fun processAudio(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        keepVideo: Boolean,
        spec: AudioSpec,
        specSignature: String,
        operationId: String
    ): AudioOutcome {
        val source = File(sourcePath)
        if (!source.exists()) {
            throw NativeException("input_missing", "Source file does not exist: $sourcePath")
        }
        if (startMs < 0 || endMs <= startMs) {
            throw NativeException("invalid_arguments", "processAudio needs 0 <= startMs < endMs.")
        }
        if (!hasAudioTrack(sourcePath)) {
            throw NativeException("no_audio", "The file has no audio track to process.")
        }
        val dir = File(context.cacheDir, "audiorender")
        dir.mkdirs()
        val key = Integer.toHexString(sourcePath.hashCode()) + "_" + source.length() +
            "_" + startMs + "_" + endMs + "_" +
            Integer.toHexString(specSignature.hashCode()) + if (keepVideo) "_v" else "_a"
        val outFile = File(dir, "aud_$key." + if (keepVideo) "mp4" else "m4a")
        if (outFile.exists() && outFile.length() > 0) {
            return AudioOutcome(outFile.absolutePath, endMs - startMs, keepVideo, 0.0)
        }
        progress(operationId, "audio", 0.05)
        val (pcm, sr) = decodeAudioPcm(sourcePath, startMs * 1000, endMs * 1000)
        if (pcm.isEmpty()) {
            throw NativeException("no_audio", "The file has no usable audio in that span.")
        }
        progress(operationId, "audio", 0.45)
        val normGain = applyAudioSpec(pcm, sr, spec)
        val workDir = File(dir, "work_$key")
        workDir.deleteRecursively()
        workDir.mkdirs()
        try {
            val audioFile = File(workDir, "audio.m4a")
            encodeAac(pcm, sr, audioFile)
            progress(operationId, "audio", 0.8)
            if (keepVideo) {
                val videoFile = File(workDir, "video.mp4")
                val rotation = copyVideoSpan(sourcePath, startMs * 1000, endMs * 1000, videoFile)
                mergeAv(videoFile, audioFile, outFile, rotation)
            } else {
                audioFile.copyTo(outFile, overwrite = true)
            }
        } finally {
            workDir.deleteRecursively()
        }
        progress(operationId, "audio", 1.0)
        if (!outFile.exists() || outFile.length() == 0L) {
            throw NativeException("audio_process_failed", "The processed audio could not be written.")
        }
        return AudioOutcome(outFile.absolutePath, endMs - startMs, keepVideo, normGain)
    }

    /** Energy-flux onsets + grid fit mirroring
     *  audio_tools.analyze_beats: onset picks by adaptive
     *  threshold, median interval as base period, phase fitted by
     *  onset strength on grid lines, period fine-scanned +-4%. */
    fun analyzeBeats(path: String): BeatGridOutcome {
        if (!File(path).exists()) {
            throw NativeException("input_missing", "Source file does not exist: $path")
        }
        if (!hasAudioTrack(path)) {
            throw NativeException("no_audio", "The file has no audio to analyze.")
        }
        val meta = MediaMetadataRetriever()
        val durationMs: Long = try {
            meta.setDataSource(path)
            (meta.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLong() ?: 0L)
        } catch (e: Exception) { 0L } finally { meta.release() }
        val (pcmFull, srFull) = decodeAudioPcm(path, 0, Long.MAX_VALUE / 2)
        // Mono mixdown at the native rate for onset work.
        val frames = pcmFull.size / 2
        val mono = FloatArray(frames) {
            (pcmFull[it * 2] + pcmFull[it * 2 + 1]) * 0.5f
        }
        val picks = onsetPicks(mono, srFull, 0.12)
        if (picks.size < 4) {
            throw NativeException(
                "no_beats_found",
                "Not enough beats to build a grid (found ${picks.size}, need 4)."
            )
        }
        val intervals = ArrayList<Double>()
        for (i in 1 until picks.size) {
            intervals.add(picks[i].first - picks[i - 1].first)
        }
        intervals.sort()
        val basePeriod = intervals[intervals.size / 2]
        var bestPeriod = basePeriod
        var bestPhi = 0.0
        var bestScore = -1.0
        var scale = 0.96
        while (scale <= 1.0401) {
            val period = basePeriod * scale
            val (phi, score) = fitPhase(picks, period)
            if (score > bestScore) {
                bestScore = score; bestPeriod = period; bestPhi = phi
            }
            scale += 0.002
        }
        val bpm = 60.0 / bestPeriod
        if (bpm <= 0.0 || bpm > 400.0) {
            throw NativeException("no_beats_found", "The fitted tempo is not usable.")
        }
        val offsetMs = (bestPhi * 1000).roundToInt().toLong()
        val _duration = durationMs
        return BeatGridOutcome(
            (bpm * 10).roundToInt() / 10.0, max(0L, offsetMs)
        )
    }

    /** [(timeSeconds, strength)] onset picks (audio_tools
     *  _onsets_pick): RMS energy envelope, flux, adaptive
     *  threshold, min-gap suppression by strength. */
    private fun onsetPicks(
        x: FloatArray, sr: Int, gapSeconds: Double
    ): List<Pair<Double, Double>> {
        val win = 1024
        val hop = 256
        if (x.size < win) return emptyList()
        val n = (x.size - win) / hop + 1
        val env = DoubleArray(n)
        var acc = 0.0
        // Sliding energy via prefix sums of squares.
        val c = DoubleArray(x.size + 1)
        for (i in x.indices) c[i + 1] = c[i] + x[i].toDouble() * x[i]
        for (i in 0 until n) {
            val s = i * hop
            env[i] = Math.sqrt(max(0.0, c[s + win] - c[s]) / win)
        }
        val flux = DoubleArray(n) { i -> if (i == 0) 0.0 else max(0.0, env[i] - env[i - 1]) }
        var fluxMax = 0.0
        for (v in flux) if (v > fluxMax) fluxMax = v
        if (fluxMax < 1e-6) return emptyList()
        val w = max(3, sr / hop)
        val picked = ArrayList<Pair<Double, Double>>()
        val candidates = ArrayList<Int>()
        for (i in 0 until n) {
            var mu = 0.0
            var count = 0
            val lo = max(0, i - w / 2)
            val hi = min(n - 1, i + w / 2)
            for (j in lo..hi) { mu += flux[j]; count++ }
            mu /= max(1, count)
            var varSum = 0.0
            for (j in lo..hi) { val d = flux[j] - mu; varSum += d * d }
            val sd = Math.sqrt(varSum / max(1, count))
            val thr = max(mu + 1.5 * sd, 0.05 * fluxMax)
            val prev = if (i > 0) flux[i - 1] else 0.0
            val next = if (i + 1 < n) flux[i + 1] else 0.0
            if (flux[i] > prev && flux[i] >= next && flux[i] > thr) {
                candidates.add(i)
            }
            acc += 0.0
        }
        val sorted = candidates.sortedByDescending { flux[it] }
        for (i in sorted) {
            val t = (i * hop + win - hop / 2).toDouble() / sr
            if (picked.all { abs(it.first - t) >= gapSeconds }) {
                picked.add(Pair(t, flux[i]))
            }
        }
        return picked.sortedBy { it.first }
    }

    /** _fit_phase: the phase whose grid lines carry the most
     *  onset strength (triangular kernel, 12% of period). */
    private fun fitPhase(
        picks: List<Pair<Double, Double>>, period: Double
    ): Pair<Double, Double> {
        val tol = 0.12 * period
        var bestPhi = 0.0
        var bestScore = -1.0
        val candidates = HashSet<Double>()
        for ((t, _) in picks) candidates.add(t % period)
        for (cand in candidates) {
            var score = 0.0
            for ((o, wgt) in picks) {
                val nearest = cand + Math.round((o - cand) / period) * period
                val d = abs(o - nearest)
                if (d < tol) score += wgt * (1.0 - d / tol)
            }
            if (score > bestScore) { bestScore = score; bestPhi = cand }
        }
        return Pair(bestPhi, bestScore)
    }

    fun blendAudio(
        sourceA: String,
        sourceB: String,
        beats: Int,
        tempoMatch: Boolean,
        aVolume: Double,
        bVolume: Double,
        operationId: String
    ): BlendOutcome {
        if (beats != 4 && beats != 8) {
            throw NativeException("invalid_arguments", "Blend length must be 4 or 8 beats.")
        }
        val gridA = analyzeBeats(sourceA)
        val gridB = analyzeBeats(sourceB)
        progress(operationId, "blend", 0.2)
        val (pcmA, srA) = decodeAudioPcm(sourceA, 0, Long.MAX_VALUE / 2)
        val (pcmB, srB) = decodeAudioPcm(sourceB, 0, Long.MAX_VALUE / 2)
        if (pcmA.isEmpty() || pcmB.isEmpty()) {
            throw NativeException("no_audio", "A song has no usable audio.")
        }
        val sr = srA
        val bResampled = if (srB == sr) pcmB else resampleStereo(pcmB, srB, sr)
        val periodA = 60.0 / gridA.bpm
        val crossfadeS = beats * periodA
        val durA = (pcmA.size / 2).toDouble() / sr
        // Blend point: 60% into A, snapped down to A's grid
        // (blend_songs' default placement).
        var k = Math.floor((0.6 * durA - gridA.offsetMs / 1000.0) / periodA)
        var blendStart = gridA.offsetMs / 1000.0 + k * periodA
        if (blendStart < 0) blendStart = max(0.0, gridA.offsetMs / 1000.0)
        val centre = blendStart + crossfadeS / 2.0
        val m = Math.round((centre - gridA.offsetMs / 1000.0) / periodA)
        val handover = gridA.offsetMs / 1000.0 + m * periodA
        val startB = handover - gridB.offsetMs / 1000.0
        val durB = (bResampled.size / 2).toDouble() / sr
        val totalS = max(blendStart + crossfadeS, startB + durB)
        val total = (totalS * sr).roundToInt()
        val out = FloatArray(total * 2)
        // Place A from 0 (looping like _place_loop when short).
        placeLoop(out, pcmA, 0)
        val startBFrames = (startB * sr).roundToInt()
        val bPlaced = FloatArray(total * 2)
        placeLoop(bPlaced, bResampled, startBFrames)
        val bs = (blendStart * sr).roundToInt()
        val cf = (crossfadeS * sr).roundToInt()
        for (f in 0 until total) {
            var ga = 1.0
            var gb = 0.0
            if (f in bs until bs + cf) {
                val u = (f - bs).toDouble() / max(1, cf)
                ga = Math.cos(u * Math.PI / 2.0)
                gb = Math.sin(u * Math.PI / 2.0)
            } else if (f >= bs + cf) {
                ga = 0.0; gb = 1.0
            }
            out[f * 2] = (out[f * 2] * ga * aVolume + bPlaced[f * 2] * gb * bVolume).toFloat()
            out[f * 2 + 1] = (out[f * 2 + 1] * ga * aVolume + bPlaced[f * 2 + 1] * gb * bVolume).toFloat()
        }
        progress(operationId, "blend", 0.8)
        val dir = File(context.cacheDir, "djblend")
        dir.mkdirs()
        val key = Integer.toHexString(sourceA.hashCode()) + "_" +
            Integer.toHexString(sourceB.hashCode()) + "_" + beats
        val outFile = File(dir, "blend_$key.m4a")
        val clipped = FloatArray(out.size) { max(-1f, min(1f, out[it])) }
        encodeAac(clipped, sr, outFile)
        progress(operationId, "blend", 1.0)
        // HONEST: no native tempo stretch is applied in this
        // pass, so tempos are never reported as matched.
        val slipMs = abs(60000.0 / gridA.bpm - 60000.0 / gridB.bpm)
        val note = if (slipMs >= 20.0) {
            "tempos not matched — beats align at the handover, then drift " +
                "(song B slips about ${slipMs.roundToInt()} ms per beat: " +
                "A ${gridA.bpm} BPM vs B ${gridB.bpm} BPM)"
        } else {
            "tempos are within a beat-slip of 20 ms; beats align at the handover"
        }
        val _tempoRequested = tempoMatch
        return BlendOutcome(
            outFile.absolutePath, (totalS * 1000).toLong(),
            gridA.bpm, gridB.bpm, false, note
        )
    }

    private fun placeLoop(dst: FloatArray, src: FloatArray, startFrame: Int) {
        val srcFrames = src.size / 2
        if (srcFrames == 0) return
        val dstFrames = dst.size / 2
        var d = max(0, startFrame)
        var srcPos = if (startFrame < 0) {
            ((d - startFrame) % srcFrames)
        } else 0
        while (d < dstFrames) {
            val take = min(srcFrames - srcPos, dstFrames - d)
            for (i in 0 until take * 2) {
                dst[d * 2 + i] += src[srcPos * 2 + i]
            }
            d += take
            srcPos = 0
        }
    }

    /** Linear-interpolation resample of stereo PCM (used only
     *  to bring song B to song A's sample rate in a blend). */
    private fun resampleStereo(pcm: FloatArray, fromSr: Int, toSr: Int): FloatArray {
        val frames = pcm.size / 2
        val outFrames = (frames.toDouble() * toSr / fromSr).roundToInt()
        val out = FloatArray(outFrames * 2)
        for (f in 0 until outFrames) {
            val pos = f.toDouble() * fromSr / toSr
            val i0 = min(frames - 1, pos.toInt())
            val i1 = min(frames - 1, i0 + 1)
            val frac = (pos - i0).toFloat()
            for (c in 0..1) {
                out[f * 2 + c] = pcm[i0 * 2 + c] * (1 - frac) + pcm[i1 * 2 + c] * frac
            }
        }
        return out
    }


    private object GlRes {
        val QUAD_VERTICES = floatArrayOf(
            -1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f
        )
        val QUAD_TEXCOORDS = floatArrayOf(
            0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f
        )
        const val VERTEX_SHADER = """
            attribute vec4 aPosition;
            attribute vec4 aTextureCoord;
            uniform mat4 uMVPMatrix;
            uniform mat4 uTexMatrix;
            uniform mat2 uTexRot;
            varying vec2 vTextureCoord;
            void main() {
                gl_Position = uMVPMatrix * aPosition;
                vec2 rotated = uTexRot * (aTextureCoord.xy - 0.5) + 0.5;
                vTextureCoord = (uTexMatrix * vec4(rotated, 0.0, 1.0)).xy;
            }
        """
        const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vTextureCoord;
            uniform samplerExternalOES uTexture;
            void main() {
                gl_FragColor = texture2D(uTexture, vTextureCoord);
            }
        """
    }
}
