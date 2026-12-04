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
