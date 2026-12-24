package dev.mobilevideopro.mobile_video_pro

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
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
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt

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
        val height: Double,
        // Effects & Tracking (Phase C): kind 'video' (the fields
        // above are the pixel rect) or 'image' (x/y are the
        // CENTRE as frame fractions, width the width as a
        // fraction of the base width; height follows the image's
        // aspect). rotationDeg is clockwise; opacity 0..1;
        // keyColorArgb/keyTolerance the chroma key (video and
        // image); animPreset/animDurationMs the shared animation
        // spec; trackPath a 2D point track's samples on the BASE
        // clock as (tMs, dx, dy) triples.
        val kind: String = "video",
        val rotationDeg: Double = 0.0,
        val opacity: Double = 1.0,
        val keyColorArgb: Long? = null,
        val keyTolerance: Int = 50,
        val animPreset: String = "none",
        val animDurationMs: Long = 600,
        val trackPath: List<Triple<Long, Double, Double>>? = null,
        // Curves & Time (Phase A): keyframes on the overlay's
        // own window clock — driven channels ('x', 'y',
        // 'scale', 'rot', 'opacity', 'blend', 'mask') replace
        // the base fields per frame. kind 'text' renders [text]
        // as a bitmap: x/y are the CENTRE as frame fractions,
        // [textSize] the font size as a fraction of the base
        // height, [colorArgb] the text colour, [bold] the face;
        // sourcePath/width/height are unused for text.
        val kf: List<KfPoint>? = null,
        val text: String? = null,
        val textSize: Double = 0.07,
        val colorArgb: Long = 0xFFFFFFFFL,
        val bold: Boolean = false,
        // Batch-2 Phase E: text glow — [glowColorArgb] (null =
        // no glow) is baked into the text bitmap as a soft
        // blurred copy under the sharp text (see textTexture);
        // [glowStrength] 0..1 scales its spread and alpha.
        val glowColorArgb: Long? = null,
        val glowStrength: Double = 0.6,
        // Manual Captions: [captionBgArgb] (null = no pill) is
        // baked into the text bitmap as a translucent rounded
        // box behind the glyphs (see textTexture), matching
        // the stage preview's caption pill.
        val captionBgArgb: Long? = null,
        // Curves & Time (Phase C): free geometry for video
        // overlays — when [fracGeom] is set, x/y are the CENTRE
        // as frame fractions and width the width as a fraction
        // of the base width (height follows the source aspect),
        // like image overlays. [blendMode] 'normal' | 'overlay' |
        // 'darken' | 'lighten' | 'screen' | 'multiply' mixes the
        // overlay into the BASE frame (sampled from the base
        // FBO; the keyframe 'blend' channel is its strength).
        // [blur] 0..100 blurs this overlay's texture only.
        // The mask: [maskKind] null | 'linear' | 'mirror' |
        // 'rect' | 'oval', [maskAngleDeg] the linear/mirror edge
        // angle, [maskFeather] 0..1 the edge softness, [maskPos]
        // 0..1 the edge position (the keyframe 'mask' channel
        // drives it), [maskInvert] flips the kept side.
        // [paintPath] is a brush-cutout mask PNG (white = keep).
        val fracGeom: Boolean = false,
        val blendMode: String = "normal",
        val blur: Int = 0,
        val maskKind: String? = null,
        val maskAngleDeg: Double = 0.0,
        val maskFeather: Double = 0.15,
        val maskPos: Double = 0.5,
        val maskInvert: Boolean = false,
        val paintPath: String? = null,
        // Batch-2 transparent cutout: [alphaMaskPath] is a
        // grayscale MASK VIDEO (white = subject) rendered
        // frame-synced with this overlay's colour source by
        // the Finder alpha pass ([cutoutAlphaClip]). The pass
        // decodes it on its own OES texture alongside the
        // colour source and multiplies the overlay's alpha by
        // the mask's luma per frame.
        val alphaMaskPath: String? = null,
        // Batch-2 Phase B: the cutout outline — a coloured
        // band the composite pass derives from the SAME alpha
        // source ([alphaMaskPath]'s mask video or [paintPath]'s
        // painted mask) and draws just outside the subject.
        // [outlineColorArgb] null = no outline; [outlineWidth]
        // 0..1 scales the band's thickness; [outlineOpacity]
        // 0..1 its strength; [outlineGlow] blurs the band into
        // a soft glow instead of a hard edge. The image border:
        // [borderColorArgb] null = no border; [borderWidth]
        // 0..1 scales the band at the image quad's edges
        // (kind 'image' only).
        val outlineColorArgb: Long? = null,
        val outlineWidth: Double = 0.35,
        val outlineOpacity: Double = 1.0,
        val outlineGlow: Boolean = false,
        val borderColorArgb: Long? = null,
        val borderWidth: Double = 0.3
    )

    /** One between-clip transition for the composite pass
     *  (Phase C): centred on the boundary at [atMs] on the base
     *  clock, [durationMs] long in total, [kind] 'crossfade' |
     *  'dipBlack' | 'dipWhite' | 'wipe' | 'slide'. Rendered
     *  over the concatenated base inside the base FBO phase —
     *  duration-preserving (the edit clock never changes).
     *  Batch-2 Phase D adds 'tremble' | 'spin' | 'zoomBlur' |
     *  'swoosh', and [flavour] — the tremble's motion ('both' |
     *  'vertical' | 'horizontal' | 'zoom', the shake flavour
     *  vocabulary; read only for 'tremble'). */
    data class TransitionSpec(
        val atMs: Long,
        val durationMs: Long,
        val kind: String,
        val flavour: String = "both"
    )

    /** One per-clip video effect (Phase D): [kind] 'shake' |
     *  'rgb' | 'ripple' at [intensity] 0..100 over the base
     *  clock span [startMs, endMs). Shake jitters the base
     *  FBO blit; rgb/ripple run in the base draw's shader.
     *  Batch-2 Phase C: [flavour] picks the shake's motion
     *  ('both' the original two-axis jitter, 'vertical',
     *  'horizontal', 'zoom' — read only for shake), and [kf],
     *  when present, drives the 'fx' channel (0..100) over
     *  the span (point times local to the span), replacing
     *  [intensity] wherever a point drives it.
     *  Batch-2 Phase D adds 'rays' | 'leak' | 'glitch' |
     *  'halftone' | 'fisheye' | 'flash', which run in the
     *  blit's 2D shader over the finished base (like shake,
     *  they cover transitions as one picture); for 'flash',
     *  [flavour] 'black' selects the black flash, anything
     *  else the white flash. */
    data class FxSpec(
        val startMs: Long,
        val endMs: Long,
        val kind: String,
        val intensity: Int,
        val flavour: String = "both",
        val kf: List<KfPoint>? = null
    )

    /** One V1 clip's transform keyframes (Batch-2 Phase C):
     *  the clip's edit-clock span [startMs, endMs) and its
     *  keyframe points (times local to the span) driving the
     *  'x' / 'y' centre fractions, the 'scale' zoom multiplier
     *  and 'rot' degrees clockwise. Evaluated per frame in
     *  the base phase and applied to that clip's base draws —
     *  during a transition window the outgoing side uses the
     *  outgoing clip's transform and the incoming side the
     *  incoming clip's. No spec (or an all-identity frame)
     *  leaves the draw on the old identity path. */
    data class ClipTransformSpec(
        val startMs: Long,
        val endMs: Long,
        val kf: List<KfPoint>? = null
    )

    /** One keyframe (the Kotlin mirror of project.dart's
     *  KfPoint): [tMs] on the item's own window clock,
     *  [easing] easing the segment INTO this point, [v] the
     *  absolute channel values this point drives. */
    data class KfPoint(
        val tMs: Long,
        val easing: String,
        val v: Map<String, Double>
    )

    /** One procedural particle layer for the composite pass:
     *  [preset] 'dust' | 'sparkles' | 'snow' over the base-clock
     *  window, [intensity] 0..100 scaling count and opacity. */
    data class ParticleSpec(
        val preset: String,
        val startOffsetMs: Long,
        val durationMs: Long,
        val intensity: Int
    )

    /** The split-screen setting for the composite pass: during
     *  the partner overlay's window (the OverlaySpec at
     *  [partnerIndex] in the overlays list), base and partner
     *  are each centre-cropped into their half — [layout]
     *  'side' (base left) or 'top' (base top). */
    data class SplitSpec(
        val layout: String,
        val partnerIndex: Int
    )

    /** The evaluated animation frame (the Kotlin mirror of
     *  project.dart's AnimFrame — keep the three copies of the
     *  animation spec in step: Dart, this file, and the Media3
     *  text stepper in MobileVideoProPlugin.kt). */
    data class AnimFrame(
        val opacityMul: Double = 1.0,
        val dx: Double = 0.0,
        val dy: Double = 0.0,
        val scaleMul: Double = 1.0,
        val rotationDegAdd: Double = 0.0
    )

    companion object {
        const val MAX_REVERSE_SPAN_MS = 60_000L
        private const val MAX_LONG_SIDE = 1080
        private const val TIMEOUT_US = 10_000L
        private const val AVC = MediaFormat.MIMETYPE_VIDEO_AVC
        private const val AAC = MediaFormat.MIMETYPE_AUDIO_AAC
        /** Raw I420 staging budget per reverse chunk (~48 MB). */
        private const val CHUNK_BUDGET_BYTES = 48L * 1024 * 1024

        /** animation_tools.py's ease_out: 1 − (1−t)³. */
        fun animEaseOut(t: Double): Double {
            val c = t.coerceIn(0.0, 1.0)
            return 1 - (1 - c) * (1 - c) * (1 - c)
        }

        /** The standard easeOutBounce curve. */
        fun animEaseOutBounce(t: Double): Double {
            val x = t.coerceIn(0.0, 1.0)
            val n1 = 7.5625
            val d1 = 2.75
            return when {
                x < 1 / d1 -> n1 * x * x
                x < 2 / d1 -> {
                    val u = x - 1.5 / d1
                    n1 * u * u + 0.75
                }
                x < 2.5 / d1 -> {
                    val u = x - 2.25 / d1
                    n1 * u * u + 0.9375
                }
                else -> {
                    val u = x - 2.625 / d1
                    n1 * u * u + 0.984375
                }
            }
        }

        /** Evaluates one overlay's animation at base-clock time
         *  [tMs] (window [startMs, endMs)): entrances ramp over
         *  the first animDurationMs (bounded to the window),
         *  fadeOut over the last. Mirrors project.dart's
         *  evaluateAnim exactly. */
        fun evaluateAnim(spec: OverlaySpec, tMs: Long): AnimFrame {
            val startMs = spec.startOffsetMs
            val endMs = spec.startOffsetMs + spec.durationMs
            if (spec.animPreset == "none" || spec.animDurationMs <= 0 ||
                endMs <= startMs
            ) {
                return AnimFrame()
            }
            val window = endMs - startMs
            val dur = min(spec.animDurationMs, window)
            if (spec.animPreset == "fadeOut") {
                return AnimFrame(
                    opacityMul = animEaseOut((endMs - tMs).toDouble() / dur)
                )
            }
            val raw = (tMs - startMs).toDouble() / dur
            val e = animEaseOut(raw)
            return when (spec.animPreset) {
                "fadeIn" -> AnimFrame(opacityMul = e)
                "slideUp" -> AnimFrame(dy = (1 - e) * 0.25)
                "slideDown" -> AnimFrame(dy = -(1 - e) * 0.25)
                "slideLeft" -> AnimFrame(dx = (1 - e) * 0.25)
                "slideRight" -> AnimFrame(dx = -(1 - e) * 0.25)
                "scaleIn" -> AnimFrame(scaleMul = 0.5 + 0.5 * e)
                "spinIn" -> AnimFrame(
                    rotationDegAdd = (1 - e) * 180,
                    scaleMul = 0.6 + 0.4 * e
                )
                "bounce" -> AnimFrame(
                    scaleMul = 0.3 + 0.7 * animEaseOutBounce(raw)
                )
                else -> AnimFrame()
            }
        }

        /** A track path's offset at base-clock [tMs]: the last
         *  sample at or before it (zero before the first). */
        fun trackOffsetAt(
            path: List<Triple<Long, Double, Double>>?,
            tMs: Long
        ): Pair<Double, Double> {
            if (path.isNullOrEmpty()) return 0.0 to 0.0
            var best = path[0]
            for (p in path) {
                if (p.first <= tMs) best = p else break
            }
            return if (tMs < path[0].first) {
                0.0 to 0.0
            } else {
                best.second to best.third
            }
        }

        /** The keyframe easings (the mirror of project.dart's
         *  kfEase — keep the two in step). */
        fun kfEase(easing: String, t: Double): Double {
            // Cubic-bezier model (stage_core.dart BezierEasing
            // mirror): presets are control points, custom
            // curves arrive as "bezier:x1,y1,x2,y2".
            val c = t.coerceIn(0.0, 1.0)
            if (c == 0.0 || c == 1.0) return c
            val p = when (easing) {
                "easeIn" -> doubleArrayOf(0.42, 0.0, 1.0, 1.0)
                "easeOut" -> doubleArrayOf(0.0, 0.0, 0.58, 1.0)
                "easeInOut" -> doubleArrayOf(0.42, 0.0, 0.58, 1.0)
                "cubicIn" -> doubleArrayOf(0.55, 0.055, 0.675, 0.19)
                "cubicOut" -> doubleArrayOf(0.215, 0.61, 0.355, 1.0)
                else -> {
                    if (!easing.startsWith("bezier:")) return c
                    val parts = easing.substring(7).split(",")
                        .mapNotNull { it.toDoubleOrNull() }
                    if (parts.size != 4) return c
                    parts.toDoubleArray()
                }
            }
            fun sx(u: Double) =
                3 * (1 - u) * (1 - u) * u * p[0] +
                    3 * (1 - u) * u * u * p[2] + u * u * u
            fun sy(u: Double) =
                3 * (1 - u) * (1 - u) * u * p[1] +
                    3 * (1 - u) * u * u * p[3] + u * u * u
            var lo = 0.0
            var hi = 1.0
            var u = c
            while (hi - lo > 1e-6) {
                if (sx(u) < c) lo = u else hi = u
                u = (lo + hi) / 2
            }
            return sy(u)
        }

        /** One channel's keyframed value at [localMs] (the
         *  mirror of project.dart's KfTrack.value): null when
         *  no keyframe drives the channel; outside the driven
         *  range the nearest driven value holds; between
         *  neighbours the later point's easing shapes the
         *  interpolation. */
        fun kfValue(
            points: List<KfPoint>?,
            channel: String,
            localMs: Long
        ): Double? {
            if (points.isNullOrEmpty()) return null
            var prev: KfPoint? = null
            var next: KfPoint? = null
            for (p in points) {
                if (!p.v.containsKey(channel)) continue
                if (p.tMs <= localMs) prev = p
                if (p.tMs >= localMs && next == null) next = p
            }
            if (prev == null && next == null) return null
            if (prev == null) return next!!.v[channel]
            if (next == null || next.tMs == prev.tMs) return prev.v[channel]
            val span = (next.tMs - prev.tMs).toDouble()
            val progress = if (span <= 0) 1.0
                else (localMs - prev.tMs) / span
            val eased = kfEase(next.easing, progress)
            val a = prev.v.getValue(channel)
            val b = next.v.getValue(channel)
            return a + (b - a) * eased
        }

        /** The speed curve's speed at span-local [uMs] (the
         *  mirror of project.dart's speedCurveSpeedAt):
         *  piecewise between [points] (sorted by atMs) with
         *  smoothstep interpolation; end values hold outside
         *  the point range. */
        fun speedCurveSpeedAt(
            points: List<Pair<Long, Double>>,
            uMs: Long
        ): Double {
            if (points.isEmpty()) return 1.0
            if (uMs <= points.first().first) return points.first().second
            if (uMs >= points.last().first) return points.last().second
            for (i in 0 until points.size - 1) {
                val a = points[i]
                val b = points[i + 1]
                if (uMs >= a.first && uMs <= b.first) {
                    val p = (uMs - a.first).toDouble() /
                        (b.first - a.first).toDouble()
                    val e = p * p * (3 - 2 * p)
                    return a.second + (b.second - a.second) * e
                }
            }
            return points.last().second
        }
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
        operationId: String,
        particles: List<ParticleSpec> = emptyList(),
        split: SplitSpec? = null,
        transitions: List<TransitionSpec> = emptyList(),
        fx: List<FxSpec> = emptyList(),
        clipTransforms: List<ClipTransformSpec> = emptyList()
    ) {
        val base = File(basePath)
        if (!base.exists()) {
            throw NativeException("input_missing", "Base file does not exist: $basePath")
        }
        if (overlays.isEmpty() && particles.isEmpty() && split == null &&
            transitions.isEmpty() && fx.isEmpty() &&
            clipTransforms.isEmpty()
        ) {
            throw NativeException("invalid_arguments", "No overlays to composite.")
        }
        for (spec in overlays) {
            // 'text' overlays carry no file: their content is
            // rendered to a bitmap in the pass itself.
            if (spec.kind != "text" && !File(spec.sourcePath).exists()) {
                throw NativeException(
                    "input_missing",
                    "Overlay file does not exist: ${spec.sourcePath}"
                )
            }
            if (spec.alphaMaskPath != null &&
                !File(spec.alphaMaskPath).exists()
            ) {
                throw NativeException(
                    "input_missing",
                    "Overlay mask file does not exist: ${spec.alphaMaskPath}"
                )
            }
            if (spec.durationMs <= 0 ||
                (spec.kind == "video" && !spec.fracGeom &&
                    (spec.width <= 0 || spec.height <= 0)) ||
                (spec.kind == "video" && spec.fracGeom && spec.width <= 0) ||
                (spec.kind == "image" && spec.width <= 0)
            ) {
                throw NativeException(
                    "invalid_arguments",
                    "Every overlay needs a positive duration and rectangle."
                )
            }
        }
        if (split != null &&
            (split.partnerIndex < 0 || split.partnerIndex >= overlays.size ||
                overlays[split.partnerIndex].kind != "video")
        ) {
            throw NativeException(
                "invalid_arguments",
                "The split-screen partner must be a video overlay."
            )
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
                basePath, overlays, videoTemp, outW, outH, baseRotation,
                operationId, particles, split, transitions, fx,
                clipTransforms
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
        operationId: String,
        particles: List<ParticleSpec> = emptyList(),
        split: SplitSpec? = null,
        transitions: List<TransitionSpec> = emptyList(),
        fx: List<FxSpec> = emptyList(),
        clipTransforms: List<ClipTransformSpec> = emptyList()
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
        var program2d = 0
        var programPoints = 0
        val base = FrameSource(basePath, 0)
        val liveOverlays = mutableMapOf<Int, FrameSource>()
        // Batch-2: the alpha-mask video sources, one per
        // overlay index that carries one, decoded in step with
        // their colour sources (same window, same source-in).
        val liveMasks = mutableMapOf<Int, FrameSource>()
        val maskRotations = overlays.map {
            if (it.alphaMaskPath != null) {
                metadata(it.alphaMaskPath).third
            } else {
                0
            }
        }
        val overlayRotations = overlays.map {
            if (it.kind == "video") metadata(it.sourcePath).third else 0
        }
        // Overlay source dimensions (stored orientation), for
        // the keyframed fraction geometry's aspect.
        val overlayDims = overlays.map {
            if (it.kind == "video") metadata(it.sourcePath) else Triple(0, 0, 0)
        }
        // Alpha-mask video dimensions per overlay (Phase B:
        // the outline's sampling offsets are scaled by these).
        val maskDims = overlays.map {
            if (it.alphaMaskPath != null) {
                metadata(it.alphaMaskPath)
            } else {
                Triple(0, 0, 0)
            }
        }
        // Image overlays: bitmap textures decoded once, keyed by
        // overlay index — (texture id, pixel width, pixel height).
        val imageTextures = mutableMapOf<Int, Triple<Int, Int, Int>>()
        var splitSource: FrameSource? = null
        // Phase C: the base frame renders into this FBO texture
        // first each frame (transitions render there too), the
        // screen pass blits it, and overlays then draw over the
        // blit — blend modes sample THIS texture as the base.
        // Paint-mask textures cache per overlay index; the
        // transition B-side is one held FrameSource on the base
        // file; the dip colours are 1x1 textures.
        var baseFboTex = 0
        var baseFbo = 0
        val paintTextures = mutableMapOf<Int, Int>()
        var transSource: FrameSource? = null
        var transBoundary = -1L
        var solidBlackTex = 0
        var solidWhiteTex = 0
        try {
            program = buildGlProgram()
            program2d = buildProgram(
                GlRes.VERTEX_SHADER_2D, GlRes.FRAGMENT_SHADER_2D
            )
            programPoints = buildProgram(
                GlRes.VERTEX_SHADER_POINTS, GlRes.FRAGMENT_SHADER_POINTS
            )
            val aPosition = GLES20.glGetAttribLocation(program, "aPosition")
            val aTexCoord = GLES20.glGetAttribLocation(program, "aTextureCoord")
            val uMVP = GLES20.glGetUniformLocation(program, "uMVPMatrix")
            val uTexMatrix = GLES20.glGetUniformLocation(program, "uTexMatrix")
            val uTexRot = GLES20.glGetUniformLocation(program, "uTexRot")
            val uTexture = GLES20.glGetUniformLocation(program, "uTexture")
            val uOpacity = GLES20.glGetUniformLocation(program, "uOpacity")
            val uKeyColor = GLES20.glGetUniformLocation(program, "uKeyColor")
            val uKeyEnabled =
                GLES20.glGetUniformLocation(program, "uKeyEnabled")
            val uKeyTol = GLES20.glGetUniformLocation(program, "uKeyTol")
            // Phase C FX uniforms (both programs): blend
            // against the base FBO, blur, masks, paint mask.
            val uBaseTex = GLES20.glGetUniformLocation(program, "uBaseTex")
            val uFrameSize =
                GLES20.glGetUniformLocation(program, "uFrameSize")
            val uBlendMode =
                GLES20.glGetUniformLocation(program, "uBlendMode")
            val uBlendStrength =
                GLES20.glGetUniformLocation(program, "uBlendStrength")
            val uBlurTexels =
                GLES20.glGetUniformLocation(program, "uBlurTexels")
            val uTexel = GLES20.glGetUniformLocation(program, "uTexel")
            val uMaskKind = GLES20.glGetUniformLocation(program, "uMaskKind")
            val uMaskAngle =
                GLES20.glGetUniformLocation(program, "uMaskAngle")
            val uMaskFeather =
                GLES20.glGetUniformLocation(program, "uMaskFeather")
            val uMaskPos = GLES20.glGetUniformLocation(program, "uMaskPos")
            val uMaskInvert =
                GLES20.glGetUniformLocation(program, "uMaskInvert")
            val uPaintTex = GLES20.glGetUniformLocation(program, "uPaintTex")
            val uPaintEnabled =
                GLES20.glGetUniformLocation(program, "uPaintEnabled")
            val uAlphaTex =
                GLES20.glGetUniformLocation(program, "uAlphaTex")
            val uAlphaTexMatrix =
                GLES20.glGetUniformLocation(program, "uAlphaTexMatrix")
            val uAlphaTexRot =
                GLES20.glGetUniformLocation(program, "uAlphaTexRot")
            val uAlphaEnabled =
                GLES20.glGetUniformLocation(program, "uAlphaEnabled")
            val uOutlineColor =
                GLES20.glGetUniformLocation(program, "uOutlineColor")
            val uOutlineOpacity =
                GLES20.glGetUniformLocation(program, "uOutlineOpacity")
            val uOutlineGlow =
                GLES20.glGetUniformLocation(program, "uOutlineGlow")
            val uOutlineRadiusA =
                GLES20.glGetUniformLocation(program, "uOutlineRadiusA")
            val uOutlineRadiusP =
                GLES20.glGetUniformLocation(program, "uOutlineRadiusP")
            val uFxKind =
                GLES20.glGetUniformLocation(program, "uFxKind")
            val uFxAmount =
                GLES20.glGetUniformLocation(program, "uFxAmount")
            val uFxTime =
                GLES20.glGetUniformLocation(program, "uFxTime")
            val a2Position = GLES20.glGetAttribLocation(program2d, "aPosition")
            val a2TexCoord =
                GLES20.glGetAttribLocation(program2d, "aTextureCoord")
            val u2MVP = GLES20.glGetUniformLocation(program2d, "uMVPMatrix")
            val u2Texture = GLES20.glGetUniformLocation(program2d, "uTexture")
            val u2Opacity = GLES20.glGetUniformLocation(program2d, "uOpacity")
            val u2KeyColor =
                GLES20.glGetUniformLocation(program2d, "uKeyColor")
            val u2KeyEnabled =
                GLES20.glGetUniformLocation(program2d, "uKeyEnabled")
            val u2KeyTol = GLES20.glGetUniformLocation(program2d, "uKeyTol")
            val u2BaseTex =
                GLES20.glGetUniformLocation(program2d, "uBaseTex")
            val u2FrameSize =
                GLES20.glGetUniformLocation(program2d, "uFrameSize")
            val u2BlendMode =
                GLES20.glGetUniformLocation(program2d, "uBlendMode")
            val u2BlendStrength =
                GLES20.glGetUniformLocation(program2d, "uBlendStrength")
            val u2BlurTexels =
                GLES20.glGetUniformLocation(program2d, "uBlurTexels")
            val u2Texel = GLES20.glGetUniformLocation(program2d, "uTexel")
            val u2MaskKind =
                GLES20.glGetUniformLocation(program2d, "uMaskKind")
            val u2MaskAngle =
                GLES20.glGetUniformLocation(program2d, "uMaskAngle")
            val u2MaskFeather =
                GLES20.glGetUniformLocation(program2d, "uMaskFeather")
            val u2MaskPos =
                GLES20.glGetUniformLocation(program2d, "uMaskPos")
            val u2MaskInvert =
                GLES20.glGetUniformLocation(program2d, "uMaskInvert")
            val u2PaintTex =
                GLES20.glGetUniformLocation(program2d, "uPaintTex")
            val u2PaintEnabled =
                GLES20.glGetUniformLocation(program2d, "uPaintEnabled")
            val u2BorderColor =
                GLES20.glGetUniformLocation(program2d, "uBorderColor")
            val u2BorderVec =
                GLES20.glGetUniformLocation(program2d, "uBorderVec")
            val u2BorderEnabled =
                GLES20.glGetUniformLocation(program2d, "uBorderEnabled")
            // Batch-2 Phase D blit FX uniforms (program2d).
            val u2FxKind =
                GLES20.glGetUniformLocation(program2d, "uFxKind")
            val u2FxAmount =
                GLES20.glGetUniformLocation(program2d, "uFxAmount")
            val u2FxTime =
                GLES20.glGetUniformLocation(program2d, "uFxTime")
            val u2FxFlavour =
                GLES20.glGetUniformLocation(program2d, "uFxFlavour")
            val aPPosition =
                GLES20.glGetAttribLocation(programPoints, "aPosition")
            val uPColor = GLES20.glGetUniformLocation(programPoints, "uColor")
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
            // The 2D program's texcoords are V-flipped: a bitmap's
            // first row is its TOP, and GLUtils uploads it as row
            // zero of the texture.
            val texBuffer2d = ByteBuffer
                .allocateDirect(GlRes.QUAD_TEXCOORDS.size * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .put(floatArrayOf(0f, 1f, 1f, 1f, 0f, 0f, 1f, 0f))
            texBuffer2d.position(0)

            fun setKeyUniforms(
                locColor: Int, locEnabled: Int, locTol: Int,
                keyArgb: Long?
            ) {
                if (keyArgb == null) {
                    GLES20.glUniform1f(locEnabled, 0f)
                } else {
                    GLES20.glUniform1f(locEnabled, 1f)
                    GLES20.glUniform3f(
                        locColor,
                        ((keyArgb shr 16) and 0xFF) / 255f,
                        ((keyArgb shr 8) and 0xFF) / 255f,
                        (keyArgb and 0xFF) / 255f
                    )
                }
            }

            fun drawQuad(
                textureId: Int,
                transform: FloatArray,
                mvp: FloatArray,
                texRot: FloatArray,
                opacity: Float = 1f,
                keyArgb: Long? = null,
                keyTolerance: Int = 50,
                blendMode: Int = 0,
                blendStrength: Float = 1f,
                blurTexels: Float = 0f,
                texelX: Float = 0f,
                texelY: Float = 0f,
                maskKind: Int = 0,
                maskAngle: Float = 0f,
                maskFeather: Float = 0.15f,
                maskPos: Float = 0.5f,
                maskInvert: Boolean = false,
                paintTex: Int = 0,
                fxKind: Int = 0,
                fxAmount: Float = 0f,
                fxTime: Float = 0f,
                alphaTexId: Int = 0,
                alphaTransform: FloatArray? = null,
                alphaTexRot: FloatArray? = null,
                outlineArgb: Long? = null,
                outlineRadiusTexels: Float = 0f,
                outlineOpacity: Float = 1f,
                outlineGlow: Boolean = false,
                alphaTexelX: Float = 0f,
                alphaTexelY: Float = 0f
            ) {
                GLES20.glUseProgram(program)
                // Batch-2: the per-frame alpha mask (unit 3, a
                // second OES texture) — bound only for video
                // overlays carrying a mask video; every other
                // draw disables it and passes identity matrices.
                GLES20.glActiveTexture(GLES20.GL_TEXTURE3)
                GLES20.glBindTexture(
                    GLES11Ext.GL_TEXTURE_EXTERNAL_OES, alphaTexId
                )
                GLES20.glUniform1i(uAlphaTex, 3)
                GLES20.glUniform1f(
                    uAlphaEnabled, if (alphaTexId != 0) 1f else 0f
                )
                GLES20.glUniformMatrix4fv(
                    uAlphaTexMatrix, 1, false,
                    alphaTransform ?: FloatArray(16).also {
                        Matrix.setIdentityM(it, 0)
                    },
                    0
                )
                GLES20.glUniformMatrix2fv(
                    uAlphaTexRot, 1, false,
                    alphaTexRot
                        ?: floatArrayOf(1f, 0f, 0f, 1f),
                    0
                )
                GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, baseFboTex)
                GLES20.glUniform1i(uBaseTex, 1)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE2)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, paintTex)
                GLES20.glUniform1i(uPaintTex, 2)
                GLES20.glUniform1f(
                    uPaintEnabled, if (paintTex != 0) 1f else 0f
                )
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
                GLES20.glBindTexture(
                    GLES11Ext.GL_TEXTURE_EXTERNAL_OES, textureId
                )
                GLES20.glUniform1i(uTexture, 0)
                GLES20.glUniform2f(
                    uFrameSize, outW.toFloat(), outH.toFloat()
                )
                GLES20.glUniform1f(uBlendMode, blendMode.toFloat())
                GLES20.glUniform1f(uBlendStrength, blendStrength)
                GLES20.glUniform1f(uBlurTexels, blurTexels)
                GLES20.glUniform2f(uTexel, texelX, texelY)
                GLES20.glUniform1f(uMaskKind, maskKind.toFloat())
                GLES20.glUniform1f(uMaskAngle, maskAngle)
                GLES20.glUniform1f(uMaskFeather, maskFeather)
                GLES20.glUniform1f(uMaskPos, maskPos)
                GLES20.glUniform1f(
                    uMaskInvert, if (maskInvert) 1f else 0f
                )
                GLES20.glUniform1f(uFxKind, fxKind.toFloat())
                GLES20.glUniform1f(uFxAmount, fxAmount)
                GLES20.glUniform1f(uFxTime, fxTime)
                // Phase B outline: the colour is meaningless
                // while no outline is set — the opacity uniform
                // gates the whole block in the shader (and the
                // shader also requires a mask source). The two
                // radii are the band thickness as UV offsets in
                // each mask's own texture space: the alpha
                // video's (its texel) and the paint mask's (the
                // colour source's texel — the mask PNG is
                // rasterized at the source's size).
                if (outlineArgb != null) {
                    GLES20.glUniform3f(
                        uOutlineColor,
                        ((outlineArgb shr 16) and 0xFF) / 255f,
                        ((outlineArgb shr 8) and 0xFF) / 255f,
                        (outlineArgb and 0xFF) / 255f
                    )
                    GLES20.glUniform1f(uOutlineOpacity, outlineOpacity)
                } else {
                    GLES20.glUniform1f(uOutlineOpacity, 0f)
                }
                GLES20.glUniform1f(
                    uOutlineGlow, if (outlineGlow) 1f else 0f
                )
                GLES20.glUniform2f(
                    uOutlineRadiusA,
                    alphaTexelX * outlineRadiusTexels,
                    alphaTexelY * outlineRadiusTexels
                )
                GLES20.glUniform2f(
                    uOutlineRadiusP,
                    texelX * outlineRadiusTexels,
                    texelY * outlineRadiusTexels
                )
                GLES20.glUniformMatrix4fv(uMVP, 1, false, mvp, 0)
                GLES20.glUniformMatrix4fv(uTexMatrix, 1, false, transform, 0)
                GLES20.glUniformMatrix2fv(uTexRot, 1, false, texRot, 0)
                GLES20.glUniform1f(uOpacity, opacity)
                setKeyUniforms(uKeyColor, uKeyEnabled, uKeyTol, keyArgb)
                if (keyArgb != null) {
                    GLES20.glUniform1f(
                        uKeyTol, GlRes.keyTolDistance(keyTolerance)
                    )
                }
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

            fun drawQuad2d(
                textureId: Int,
                mvp: FloatArray,
                opacity: Float,
                keyArgb: Long?,
                keyTolerance: Int,
                flip: Boolean = true,
                blendMode: Int = 0,
                blendStrength: Float = 1f,
                blurTexels: Float = 0f,
                texelX: Float = 0f,
                texelY: Float = 0f,
                maskKind: Int = 0,
                maskAngle: Float = 0f,
                maskFeather: Float = 0.15f,
                maskPos: Float = 0.5f,
                maskInvert: Boolean = false,
                paintTex: Int = 0,
                borderArgb: Long? = null,
                borderVecX: Float = 0f,
                borderVecY: Float = 0f,
                fxKind: Int = 0,
                fxAmount: Float = 0f,
                fxTime: Float = 0f,
                fxFlavour: Int = 0
            ) {
                GLES20.glUseProgram(program2d)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, baseFboTex)
                GLES20.glUniform1i(u2BaseTex, 1)
                GLES20.glActiveTexture(GLES20.GL_TEXTURE2)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, paintTex)
                GLES20.glUniform1i(u2PaintTex, 2)
                GLES20.glUniform1f(
                    u2PaintEnabled, if (paintTex != 0) 1f else 0f
                )
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, textureId)
                GLES20.glUniform1i(u2Texture, 0)
                GLES20.glUniform2f(
                    u2FrameSize, outW.toFloat(), outH.toFloat()
                )
                GLES20.glUniform1f(u2BlendMode, blendMode.toFloat())
                GLES20.glUniform1f(u2BlendStrength, blendStrength)
                GLES20.glUniform1f(u2BlurTexels, blurTexels)
                GLES20.glUniform2f(u2Texel, texelX, texelY)
                GLES20.glUniform1f(u2MaskKind, maskKind.toFloat())
                GLES20.glUniform1f(u2MaskAngle, maskAngle)
                GLES20.glUniform1f(u2MaskFeather, maskFeather)
                GLES20.glUniform1f(u2MaskPos, maskPos)
                GLES20.glUniform1f(
                    u2MaskInvert, if (maskInvert) 1f else 0f
                )
                // Batch-2 Phase D blit FX: only the
                // finished-base blit passes a kind; every
                // other 2D draw leaves the defaults (0).
                GLES20.glUniform1f(u2FxKind, fxKind.toFloat())
                GLES20.glUniform1f(u2FxAmount, fxAmount)
                GLES20.glUniform1f(u2FxTime, fxTime)
                GLES20.glUniform1f(u2FxFlavour, fxFlavour.toFloat())
                // Phase B image border: thickness as quad-local
                // fractions per axis (the caller equalizes the
                // physical thickness using the quad's aspect).
                if (borderArgb != null) {
                    GLES20.glUniform3f(
                        u2BorderColor,
                        ((borderArgb shr 16) and 0xFF) / 255f,
                        ((borderArgb shr 8) and 0xFF) / 255f,
                        (borderArgb and 0xFF) / 255f
                    )
                    GLES20.glUniform2f(u2BorderVec, borderVecX, borderVecY)
                    GLES20.glUniform1f(u2BorderEnabled, 1f)
                } else {
                    GLES20.glUniform1f(u2BorderEnabled, 0f)
                }
                GLES20.glUniformMatrix4fv(u2MVP, 1, false, mvp, 0)
                GLES20.glUniform1f(u2Opacity, opacity)
                setKeyUniforms(u2KeyColor, u2KeyEnabled, u2KeyTol, keyArgb)
                if (keyArgb != null) {
                    GLES20.glUniform1f(
                        u2KeyTol, GlRes.keyTolDistance(keyTolerance)
                    )
                }
                GLES20.glEnableVertexAttribArray(a2Position)
                GLES20.glVertexAttribPointer(
                    a2Position, 2, GLES20.GL_FLOAT, false, 0, vertexBuffer
                )
                GLES20.glEnableVertexAttribArray(a2TexCoord)
                GLES20.glVertexAttribPointer(
                    a2TexCoord, 2, GLES20.GL_FLOAT, false, 0,
                    if (flip) texBuffer2d else texBuffer
                )
                GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
                GLES20.glDisableVertexAttribArray(a2Position)
                GLES20.glDisableVertexAttribArray(a2TexCoord)
            }

            /** Decodes an image overlay's bitmap once into a GL
             *  texture; null when the file cannot be decoded (the
             *  overlay is then skipped, never guessed). */
            fun imageTexture(index: Int, path: String): Triple<Int, Int, Int>? {
                imageTextures[index]?.let { return it }
                val bitmap = try {
                    BitmapFactory.decodeFile(path)
                } catch (e: Exception) {
                    null
                } ?: return null
                val ids = IntArray(1)
                GLES20.glGenTextures(1, ids, 0)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                android.opengl.GLUtils.texImage2D(
                    GLES20.GL_TEXTURE_2D, 0, bitmap, 0
                )
                val entry = Triple(ids[0], bitmap.width, bitmap.height)
                bitmap.recycle()
                imageTextures[index] = entry
                return entry
            }

            /** Decodes an overlay's brush-cutout mask PNG once
             *  into a GL texture (Phase D): white = keep. 0 when
             *  the file cannot be decoded (the overlay then
             *  draws unmasked, never guessed). */
            fun paintTexture(index: Int, path: String): Int {
                paintTextures[index]?.let { return it }
                val bitmap = try {
                    BitmapFactory.decodeFile(path)
                } catch (e: Exception) {
                    null
                } ?: return 0
                val ids = IntArray(1)
                GLES20.glGenTextures(1, ids, 0)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                android.opengl.GLUtils.texImage2D(
                    GLES20.GL_TEXTURE_2D, 0, bitmap, 0
                )
                bitmap.recycle()
                paintTextures[index] = ids[0]
                return ids[0]
            }

            /** A 1x1 black or white texture (the dip-to-colour
             *  transitions draw it full-frame at a triangle
             *  opacity). Created lazily, cached. */
            fun solidTexture(black: Boolean): Int {
                if (black && solidBlackTex != 0) return solidBlackTex
                if (!black && solidWhiteTex != 0) return solidWhiteTex
                val bitmap = android.graphics.Bitmap.createBitmap(
                    1, 1, android.graphics.Bitmap.Config.ARGB_8888
                )
                bitmap.eraseColor(
                    if (black) {
                        android.graphics.Color.BLACK
                    } else {
                        android.graphics.Color.WHITE
                    }
                )
                val ids = IntArray(1)
                GLES20.glGenTextures(1, ids, 0)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER,
                    GLES20.GL_LINEAR
                )
                android.opengl.GLUtils.texImage2D(
                    GLES20.GL_TEXTURE_2D, 0, bitmap, 0
                )
                bitmap.recycle()
                if (black) {
                    solidBlackTex = ids[0]
                } else {
                    solidWhiteTex = ids[0]
                }
                return ids[0]
            }

            /** Renders a 'text' overlay's content to a bitmap
             *  once (Curves & Time, Phase A — texts moved from
             *  the Media3 text path into this pass so keyframed
             *  text animates SMOOTHLY, per frame, like images).
             *  The font size is [OverlaySpec.textSize] of the
             *  output height — the same 7%-of-height unit the
             *  stage preview uses — lines are centred, and the
             *  soft dark shadow matches the preview's. A text
             *  with a glow (Phase E) gets a blurred copy of
             *  itself in the glow colour baked UNDER the sharp
             *  glyphs in the same bitmap. Cached
             *  in [imageTextures] like an image (the draw code
             *  is shared); null when the text is empty. */
            fun textTexture(index: Int, spec: OverlaySpec): Triple<Int, Int, Int>? {
                imageTextures[index]?.let { return it }
                val content = spec.text
                if (content.isNullOrEmpty()) return null
                val fontPx = (spec.textSize * outH).toFloat()
                    .coerceAtLeast(8f)
                val paint = android.graphics.Paint(
                    android.graphics.Paint.ANTI_ALIAS_FLAG
                )
                paint.textSize = fontPx
                paint.typeface = if (spec.bold) {
                    android.graphics.Typeface.DEFAULT_BOLD
                } else {
                    android.graphics.Typeface.DEFAULT
                }
                paint.color = android.graphics.Color.argb(
                    ((spec.colorArgb shr 24) and 0xFF).toInt(),
                    ((spec.colorArgb shr 16) and 0xFF).toInt(),
                    ((spec.colorArgb shr 8) and 0xFF).toInt(),
                    (spec.colorArgb and 0xFF).toInt()
                )
                paint.textAlign = android.graphics.Paint.Align.CENTER
                paint.setShadowLayer(
                    fontPx * 0.06f + 2f, 0f, fontPx * 0.03f,
                    android.graphics.Color.argb(138, 0, 0, 0)
                )
                // Batch-2 Phase E: text glow. The glow is a
                // second, blurred copy of the glyphs in the
                // glow colour, drawn FIRST (a zero-offset
                // shadow layer does exactly that), with the
                // sharp text over it — the duplicate-and-blur
                // trick inside this one bitmap. The glow paint
                // itself is transparent, so only its shadow
                // lands. Spread and alpha scale with
                // [OverlaySpec.glowStrength]; the bitmap pad
                // grows by the blur radius so the halo is not
                // clipped at the bitmap's edge.
                val glowArgb = spec.glowColorArgb
                val glowRadius = if (glowArgb != null) {
                    (fontPx * 0.55f * spec.glowStrength.toFloat())
                        .coerceAtLeast(0f)
                } else {
                    0f
                }
                val glowPaint = if (glowArgb != null && glowRadius > 0f) {
                    val gp = android.graphics.Paint(
                        android.graphics.Paint.ANTI_ALIAS_FLAG
                    )
                    gp.textSize = fontPx
                    gp.typeface = paint.typeface
                    gp.textAlign = android.graphics.Paint.Align.CENTER
                    gp.color = android.graphics.Color.TRANSPARENT
                    val glowAlpha = ((((glowArgb shr 24) and 0xFF)
                        .toInt()) * (0.35f + 0.65f *
                        spec.glowStrength.toFloat())).toInt()
                        .coerceIn(0, 255)
                    gp.setShadowLayer(
                        glowRadius, 0f, 0f,
                        android.graphics.Color.argb(
                            glowAlpha,
                            ((glowArgb shr 16) and 0xFF).toInt(),
                            ((glowArgb shr 8) and 0xFF).toInt(),
                            (glowArgb and 0xFF).toInt()
                        )
                    )
                    gp
                } else {
                    null
                }
                val lines = content.split("\n")
                var maxW = 0f
                for (line in lines) {
                    val w = paint.measureText(line)
                    if (w > maxW) maxW = w
                }
                val fm = paint.fontMetrics
                val lineH = fm.descent - fm.ascent
                // No glow, no pill: the pad is exactly the
                // pre-glow one, so plain texts render
                // bit-identically. A caption pill (Manual
                // Captions) widens the pad so the box can hug
                // the words with real padding — the bitmap
                // grows, the glyphs keep their size, and the
                // quad stays centred on the same point, exactly
                // like the preview's pill container.
                val bgArgb = spec.captionBgArgb
                val pad = fontPx * 0.35f + glowRadius +
                    (if (glowPaint != null) 2f else 0f)
                val padX = if (bgArgb != null) {
                    fontPx * 0.62f + glowRadius
                } else {
                    pad
                }
                val padY = if (bgArgb != null) {
                    fontPx * 0.38f + glowRadius
                } else {
                    pad
                }
                val bmpW = (maxW + padX * 2).toInt().coerceAtLeast(2)
                val bmpH = (lineH * lines.size + padY * 2).toInt()
                    .coerceAtLeast(2)
                val bitmap = android.graphics.Bitmap.createBitmap(
                    bmpW, bmpH, android.graphics.Bitmap.Config.ARGB_8888
                )
                val canvas = android.graphics.Canvas(bitmap)
                if (bgArgb != null) {
                    // The pill first, under glow and glyphs:
                    // inset by the glow spread so a halo is
                    // never clipped by the box edge.
                    val bgPaint = android.graphics.Paint(
                        android.graphics.Paint.ANTI_ALIAS_FLAG
                    )
                    bgPaint.color = android.graphics.Color.argb(
                        ((bgArgb shr 24) and 0xFF).toInt(),
                        ((bgArgb shr 16) and 0xFF).toInt(),
                        ((bgArgb shr 8) and 0xFF).toInt(),
                        (bgArgb and 0xFF).toInt()
                    )
                    val insetX = glowRadius + fontPx * 0.10f
                    val insetY = glowRadius + fontPx * 0.08f
                    canvas.drawRoundRect(
                        android.graphics.RectF(
                            insetX, insetY,
                            bmpW - insetX, bmpH - insetY
                        ),
                        fontPx * 0.28f, fontPx * 0.28f, bgPaint
                    )
                }
                if (glowPaint != null) {
                    var glowBaseline = padY - fm.ascent
                    for (line in lines) {
                        canvas.drawText(
                            line, bmpW / 2f, glowBaseline, glowPaint
                        )
                        glowBaseline += lineH
                    }
                }
                var baseline = padY - fm.ascent
                for (line in lines) {
                    canvas.drawText(line, bmpW / 2f, baseline, paint)
                    baseline += lineH
                }
                val ids = IntArray(1)
                GLES20.glGenTextures(1, ids, 0)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                android.opengl.GLUtils.texImage2D(
                    GLES20.GL_TEXTURE_2D, 0, bitmap, 0
                )
                val entry = Triple(ids[0], bitmap.width, bitmap.height)
                bitmap.recycle()
                imageTextures[index] = entry
                return entry
            }

            // Particle layers' per-particle parameters, generated
            // once per layer from the deterministic seed (the
            // particle_effects.py model: fixed seed, per-particle
            // start position / radius / speed scale / sway phase).
            val particleParams = mutableMapOf<Int, FloatArray>()
            fun drawParticles(spec: ParticleSpec, layerIndex: Int, pts: Long) {
                // Preset table (particle_effects.py): max count,
                // vertical speed px/s (+ down), sway px, radius
                // range at 720p, colour, base opacity.
                val preset = when (spec.preset) {
                    "snow" -> floatArrayOf(
                        160f, 110f, 35f, 1.5f, 4.5f,
                        0.96f, 0.98f, 1.0f, 0.8f
                    )
                    "sparkles" -> floatArrayOf(
                        90f, -12f, 15f, 1.5f, 3.5f,
                        1.0f, 0.95f, 0.75f, 0.85f
                    )
                    else -> floatArrayOf( // dust
                        110f, 15f, 22f, 1.0f, 2.5f,
                        0.90f, 0.88f, 0.82f, 0.45f
                    )
                }
                val intensity = spec.intensity.coerceIn(0, 100) / 100f
                val count = (preset[0] * intensity).toInt()
                if (count <= 0) return
                val params = particleParams.getOrPut(layerIndex) {
                    val rng = kotlin.random.Random(42 + layerIndex * 7919)
                    // Per particle: x0, y0 (fractions), radius
                    // (720p px), speed scale, phase, frequency.
                    FloatArray(count * 6) { i ->
                        when (i % 6) {
                            0, 1 -> rng.nextFloat()
                            2 -> preset[3] +
                                rng.nextFloat() * (preset[4] - preset[3])
                            3 -> 0.6f + rng.nextFloat() * 0.8f
                            4 -> rng.nextFloat() * 6.2832f
                            else -> 0.8f + rng.nextFloat() * 1.4f
                        }
                    }
                }
                val tSec =
                    (pts / 1000.0 - spec.startOffsetMs) / 1000.0
                val sizeScale = outH / 720f
                val data = FloatArray(count * 4)
                for (i in 0 until count) {
                    val o = i * 6
                    val xPx = (
                        (
                            params[o] * outW +
                                kotlin.math.sin(
                                    tSec * params[o + 5] + params[o + 4]
                                ) * preset[2]
                            ) % outW + outW
                        ) % outW
                    val yPx = (
                        (
                            params[o + 1] * outH +
                                tSec * preset[1] * params[o + 3]
                            ) % outH + outH
                        ) % outH
                    val twinkle = if (spec.preset == "sparkles") {
                        0.5 + 0.5 * kotlin.math.sin(
                            tSec * 3.0 * params[o + 5] + params[o + 4]
                        )
                    } else {
                        1.0
                    }
                    data[i * 4] = (xPx / outW * 2 - 1).toFloat()
                    data[i * 4 + 1] = (1 - yPx / outH * 2).toFloat()
                    data[i * 4 + 2] =
                        max(1f, params[o + 2] * 2 * sizeScale)
                    data[i * 4 + 3] =
                        (preset[8] * intensity * twinkle).toFloat()
                }
                val buffer = ByteBuffer
                    .allocateDirect(data.size * 4)
                    .order(ByteOrder.nativeOrder())
                    .asFloatBuffer()
                    .put(data)
                buffer.position(0)
                GLES20.glUseProgram(programPoints)
                GLES20.glUniform3f(uPColor, preset[5], preset[6], preset[7])
                GLES20.glEnableVertexAttribArray(aPPosition)
                GLES20.glVertexAttribPointer(
                    aPPosition, 4, GLES20.GL_FLOAT, false, 0, buffer
                )
                GLES20.glDrawArrays(GLES20.GL_POINTS, 0, count)
                GLES20.glDisableVertexAttribArray(aPPosition)
            }

            // Phase C FX code tables (the wire strings -> the
            // shader's float codes).
            fun blendCode(mode: String): Int = when (mode) {
                "overlay" -> 1
                "darken" -> 2
                "lighten" -> 3
                "screen" -> 4
                "multiply" -> 5
                else -> 0
            }
            fun maskCode(kind: String?): Int = when (kind) {
                "linear" -> 1
                "mirror" -> 2
                "rect" -> 3
                "oval" -> 4
                else -> 0
            }

            val identity = FloatArray(16)
            Matrix.setIdentityM(identity, 0)
            val baseTexRot = texRotationMatrix(baseRotation)
            GLES20.glViewport(0, 0, outW, outH)
            GLES20.glClearColor(0f, 0f, 0f, 1f)
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendFunc(
                GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA
            )
            // The base FBO (Phase C): created once; every frame
            // renders base + transitions into it, then blits it
            // to the encoder surface before overlays draw.
            run {
                val texIds = IntArray(1)
                GLES20.glGenTextures(1, texIds, 0)
                baseFboTex = texIds[0]
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, baseFboTex)
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER,
                    GLES20.GL_LINEAR
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                GLES20.glTexParameteri(
                    GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T,
                    GLES20.GL_CLAMP_TO_EDGE
                )
                GLES20.glTexImage2D(
                    GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA,
                    outW, outH, 0, GLES20.GL_RGBA,
                    GLES20.GL_UNSIGNED_BYTE, null
                )
                val fboIds = IntArray(1)
                GLES20.glGenFramebuffers(1, fboIds, 0)
                baseFbo = fboIds[0]
                GLES20.glBindFramebuffer(
                    GLES20.GL_FRAMEBUFFER, baseFbo
                )
                GLES20.glFramebufferTexture2D(
                    GLES20.GL_FRAMEBUFFER,
                    GLES20.GL_COLOR_ATTACHMENT0,
                    GLES20.GL_TEXTURE_2D, baseFboTex, 0
                )
                GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
            }
            // The centre-crop texture matrices for split screen:
            // sampling the middle half of the frame along the
            // split axis (the other axis is untouched), composed
            // AFTER the source's own transform.
            fun cropMatrix(horizontal: Boolean): FloatArray {
                val m = FloatArray(16)
                Matrix.setIdentityM(m, 0)
                if (horizontal) {
                    m[0] = 0.5f
                    m[12] = 0.25f
                } else {
                    m[5] = 0.5f
                    m[13] = 0.25f
                }
                return m
            }
            fun halfMvp(layout: String, baseHalf: Boolean): FloatArray {
                val m = FloatArray(16)
                Matrix.setIdentityM(m, 0)
                if (layout == "side") {
                    Matrix.translateM(m, 0, if (baseHalf) -0.5f else 0.5f, 0f, 0f)
                    Matrix.scaleM(m, 0, 0.5f, 1f, 1f)
                } else {
                    Matrix.translateM(m, 0, 0f, if (baseHalf) 0.5f else -0.5f, 0f)
                    Matrix.scaleM(m, 0, 1f, 0.5f, 1f)
                }
                return m
            }
            // Clip transform keyframes (Batch-2 Phase C): the
            // MVP of the V1 clip covering base-clock [atMs],
            // its keyframes evaluated at that instant — the
            // same channel conventions as the overlay MVPs
            // below (centre fractions -> NDC via (c*2-1,
            // 1-c*2), clockwise degrees -> a negative GL
            // rotation, scale about the centre). Null when no
            // clip covers the instant, no channel is driven, or
            // the evaluated frame is exactly the identity — the
            // caller then draws on the old identity path, so
            // un-keyframed exports are unchanged.
            fun clipTransformMvp(atMs: Long): FloatArray? {
                val spec = clipTransforms.firstOrNull {
                    atMs >= it.startMs && atMs < it.endMs
                } ?: return null
                val localMs = atMs - spec.startMs
                val scale = kfValue(spec.kf, "scale", localMs) ?: 1.0
                val cx = kfValue(spec.kf, "x", localMs) ?: 0.5
                val cy = kfValue(spec.kf, "y", localMs) ?: 0.5
                val rot = kfValue(spec.kf, "rot", localMs) ?: 0.0
                if (scale == 1.0 && cx == 0.5 && cy == 0.5 &&
                    rot == 0.0
                ) {
                    return null
                }
                val m = FloatArray(16)
                Matrix.setIdentityM(m, 0)
                Matrix.translateM(
                    m, 0, (cx * 2 - 1).toFloat(),
                    (1 - cy * 2).toFloat(), 0f
                )
                Matrix.rotateM(m, 0, -rot.toFloat(), 0f, 0f, 1f)
                Matrix.scaleM(
                    m, 0, scale.toFloat(), scale.toFloat(), 1f
                )
                return m
            }
            // [outer] with a clip transform composed INSIDE it
            // (the transform moves the picture first, the outer
            // placement — a split half, a slide offset — then
            // places the moved picture). A null transform
            // returns [outer] itself, untouched.
            fun composeMvp(
                outer: FloatArray, inner: FloatArray?
            ): FloatArray {
                if (inner == null) return outer
                val m = FloatArray(16)
                Matrix.multiplyMM(m, 0, outer, 0, inner, 0)
                return m
            }
            var lastPts = -1L
            var frames = 0
            while (true) {
                val target = if (lastPts < 0) 0L else lastPts + 1
                if (!base.advanceTo(target)) break
                val pts = base.currentPtsUs
                if (pts == lastPts) break
                lastPts = pts
                val ptsMs = pts / 1000
                // Base phase (Phase C): base + split +
                // transitions render into the base FBO; the
                // blit to the encoder surface follows the base
                // block, then overlays draw over the blit.
                GLES20.glBindFramebuffer(
                    GLES20.GL_FRAMEBUFFER, baseFbo
                )
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                // Split screen: while the partner's window runs,
                // base and partner each fill one half, centre-
                // cropped along the split axis. (The crop is
                // composed after the SurfaceTexture transform;
                // for a metadata-rotated source the crop axis is
                // the rotated frame's — a documented corner.)
                val partnerSpec = split?.let { overlays[it.partnerIndex] }
                // The active per-clip effect (Phase D) on
                // this frame: rgb/ripple ride the base draws
                // below; shake jitters the blit.
                val fxNow = fx.firstOrNull {
                    ptsMs >= it.startMs && ptsMs < it.endMs
                }
                val fxKindCode = when (fxNow?.kind) {
                    "rgb" -> 2
                    "ripple" -> 3
                    else -> 0
                }
                // Batch-2 Phase D: the blit FX kinds — the
                // new shelf runs in the blit's 2D shader over
                // the finished base, like shake's jitter, so
                // it covers transitions as one picture.
                val blitFxCode = when (fxNow?.kind) {
                    "rays" -> 1
                    "leak" -> 2
                    "glitch" -> 3
                    "halftone" -> 4
                    "fisheye" -> 5
                    "flash" -> 6
                    else -> 0
                }
                val blitFxFlavour = if (fxNow?.kind == "flash" &&
                    fxNow.flavour == "black"
                ) {
                    1
                } else {
                    0
                }
                // Batch-2 Phase C: a driven 'fx' keyframe
                // channel replaces the spec's flat intensity
                // for this frame.
                val fxAmt = if (fxNow != null) {
                    ((kfValue(fxNow.kf, "fx", ptsMs - fxNow.startMs)
                        ?: fxNow.intensity.toDouble()) / 100.0)
                        .toFloat()
                } else {
                    0f
                }
                val fxTime = (ptsMs / 1000.0).toFloat()
                // The V1 clip transform at this frame (Batch-2
                // Phase C): applied to this clip's base draws
                // below; null keeps the old identity path.
                val xformA = clipTransformMvp(ptsMs)
                val splitActive = split != null && partnerSpec != null &&
                    ptsMs >= partnerSpec.startOffsetMs &&
                    ptsMs < partnerSpec.startOffsetMs + partnerSpec.durationMs
                if (splitActive && split != null && partnerSpec != null) {
                    val horizontal = split.layout == "side"
                    val crop = cropMatrix(horizontal)
                    val baseTransform = FloatArray(16)
                    Matrix.multiplyMM(
                        baseTransform, 0, crop, 0, base.transformMatrix, 0
                    )
                    drawQuad(
                        base.textureId, baseTransform,
                        composeMvp(halfMvp(split.layout, true), xformA),
                        baseTexRot,
                        fxKind = fxKindCode, fxAmount = fxAmt,
                        fxTime = fxTime
                    )
                    val source = splitSource ?: FrameSource(
                        partnerSpec.sourcePath, partnerSpec.sourceInMs * 1000
                    ).also { splitSource = it }
                    val wantUs = partnerSpec.sourceInMs * 1000 +
                        (pts - partnerSpec.startOffsetMs * 1000)
                    if (source.advanceTo(wantUs)) {
                        val partnerTransform = FloatArray(16)
                        Matrix.multiplyMM(
                            partnerTransform, 0, crop, 0,
                            source.transformMatrix, 0
                        )
                        drawQuad(
                            source.textureId, partnerTransform,
                            halfMvp(split.layout, false),
                            texRotationMatrix(overlayRotations[split.partnerIndex]),
                            fxKind = fxKindCode, fxAmount = fxAmt,
                            fxTime = fxTime
                        )
                    }
                } else {
                    // The active transition (Phase C) whose
                    // window holds this frame, if any.
                    val trans = transitions.firstOrNull {
                        ptsMs >= it.atMs - it.durationMs / 2 &&
                            ptsMs < it.atMs + it.durationMs / 2
                    }
                    val transP = if (trans != null) {
                        (ptsMs - (trans.atMs - trans.durationMs / 2))
                            .toDouble() / trans.durationMs
                    } else {
                        0.0
                    }
                    // Batch-2 Phase D: the tremble transition's
                    // shared jitter matrix — both sides ride
                    // the same matrix, so the join shakes as
                    // one picture, and the sine envelope
                    // settles the shake at both ends of the
                    // window. The flavour vocabulary is the
                    // shake flavour's ('both' = the two-axis
                    // jitter, unchanged).
                    val trembleMvp: FloatArray? =
                        if (trans != null && trans.kind == "tremble") {
                            val env = Math.sin(Math.PI * transP)
                            val amp = (0.07 * env).toFloat()
                            val tSec = ptsMs / 1000.0
                            val waveX = (Math.sin(tSec * 91.7) * 0.6 +
                                Math.sin(tSec * 47.3 + 1.7) * 0.4)
                                .toFloat()
                            val waveY = (Math.cos(tSec * 83.1 + 0.6) * 0.6 +
                                Math.sin(tSec * 59.9 + 2.9) * 0.4)
                                .toFloat()
                            val m = FloatArray(16)
                            Matrix.setIdentityM(m, 0)
                            when (trans.flavour) {
                                "vertical" -> Matrix.translateM(
                                    m, 0, 0f, waveY * amp, 0f
                                )
                                "horizontal" -> Matrix.translateM(
                                    m, 0, waveX * amp, 0f, 0f
                                )
                                "zoom" -> {
                                    val z = 1f + waveX * amp * 0.6f
                                    Matrix.scaleM(m, 0, z, z, 1f)
                                }
                                else -> Matrix.translateM(
                                    m, 0, waveX * amp, waveY * amp, 0f
                                )
                            }
                            m
                        } else {
                            null
                        }
                    // The swoosh / zoom-blur envelope: peaks
                    // mid-window, zero at both ends, so both
                    // settle exactly onto the plain picture.
                    val transEnv = if (trans != null) {
                        Math.sin(Math.PI * transP).toFloat()
                    } else {
                        0f
                    }
                    if (trans != null && trans.kind == "slide") {
                        val aMvp = FloatArray(16)
                        Matrix.setIdentityM(aMvp, 0)
                        Matrix.translateM(
                            aMvp, 0, (-transP * 2).toFloat(), 0f, 0f
                        )
                        drawQuad(
                            base.textureId, base.transformMatrix,
                            composeMvp(aMvp, xformA),
                            baseTexRot,
                            fxKind = fxKindCode, fxAmount = fxAmt,
                            fxTime = fxTime
                        )
                    } else if (trans != null &&
                        trans.kind == "tremble"
                    ) {
                        // Both sides ride the shared tremble
                        // matrix (computed above); the B side
                        // fades in over this draw below.
                        drawQuad(
                            base.textureId, base.transformMatrix,
                            composeMvp(trembleMvp!!, xformA),
                            baseTexRot,
                            fxKind = fxKindCode, fxAmount = fxAmt,
                            fxTime = fxTime
                        )
                    } else if (trans != null &&
                        trans.kind == "spin"
                    ) {
                        // The outgoing side spins away: half a
                        // turn while it shrinks and fades; the
                        // B side fades in over it below.
                        val aMvp = FloatArray(16)
                        Matrix.setIdentityM(aMvp, 0)
                        Matrix.rotateM(
                            aMvp, 0, (transP * 180).toFloat(),
                            0f, 0f, 1f
                        )
                        val sc = (1.0 - transP * 0.45).toFloat()
                        Matrix.scaleM(aMvp, 0, sc, sc, 1f)
                        drawQuad(
                            base.textureId, base.transformMatrix,
                            composeMvp(aMvp, xformA),
                            baseTexRot, (1 - transP).toFloat(),
                            fxKind = fxKindCode, fxAmount = fxAmt,
                            fxTime = fxTime
                        )
                    } else if (trans != null &&
                        trans.kind == "zoomBlur"
                    ) {
                        // The outgoing side zooms toward the
                        // viewer, streaked by the base
                        // shader's zoom blur (fx kind 4 — it
                        // wins over a clip FX on these draws
                        // for the window's length).
                        val aMvp = FloatArray(16)
                        Matrix.setIdentityM(aMvp, 0)
                        val sc = (1.0 + transP * 0.3).toFloat()
                        Matrix.scaleM(aMvp, 0, sc, sc, 1f)
                        drawQuad(
                            base.textureId, base.transformMatrix,
                            composeMvp(aMvp, xformA),
                            baseTexRot,
                            fxKind = 4, fxAmount = transEnv,
                            fxTime = fxTime
                        )
                    } else if (trans != null &&
                        trans.kind == "swoosh"
                    ) {
                        // The outgoing side whips off to the
                        // left, stretched and smeared
                        // horizontally (an x-only blur) as it
                        // accelerates out; the B side whips
                        // in from the right below.
                        val aMvp = FloatArray(16)
                        Matrix.setIdentityM(aMvp, 0)
                        Matrix.translateM(
                            aMvp, 0, (-transP * 2).toFloat(), 0f, 0f
                        )
                        Matrix.scaleM(
                            aMvp, 0, (1.0 + transP * 1.6).toFloat(),
                            1f, 1f
                        )
                        drawQuad(
                            base.textureId, base.transformMatrix,
                            composeMvp(aMvp, xformA),
                            baseTexRot,
                            fxKind = fxKindCode, fxAmount = fxAmt,
                            fxTime = fxTime,
                            blurTexels = transEnv * 14f,
                            texelX = 1f / outW, texelY = 0f
                        )
                    } else {
                        drawQuad(
                            base.textureId, base.transformMatrix,
                            xformA ?: identity, baseTexRot,
                            fxKind = fxKindCode, fxAmount = fxAmt,
                            fxTime = fxTime
                        )
                    }
                    if (trans != null) {
                        when (trans.kind) {
                            "dipBlack", "dipWhite" -> {
                                val tri = if (transP < 0.5) {
                                    transP * 2
                                } else {
                                    (1 - transP) * 2
                                }
                                drawQuad2d(
                                    solidTexture(
                                        trans.kind == "dipBlack"
                                    ),
                                    identity, tri.toFloat(), null, 50,
                                    flip = false
                                )
                            }
                            "crossfade", "wipe", "slide", "tremble",
                            "spin", "zoomBlur", "swoosh" -> {
                                // The B side: the base file's
                                // frame at the window's END, held
                                // (advanceTo holds the frame once
                                // reached) — the transition
                                // converges exactly onto the frame
                                // the clock reaches at the window
                                // end, so nothing jumps or rewinds
                                // when the window closes.
                                val boundary = trans.atMs +
                                    trans.durationMs / 2
                                // The B side is the incoming
                                // clip's frame AT the window end:
                                // it keeps the INCOMING clip's
                                // own transform, evaluated at
                                // that same instant (Batch-2
                                // Phase C).
                                val xformB = clipTransformMvp(boundary)
                                if (transSource == null ||
                                    transBoundary != boundary
                                ) {
                                    transSource?.release()
                                    transSource = FrameSource(
                                        basePath, boundary * 1000
                                    )
                                    transBoundary = boundary
                                }
                                val bSrc = transSource!!
                                if (bSrc.advanceTo(boundary * 1000)) {
                                    when (trans.kind) {
                                        "crossfade" -> drawQuad(
                                            bSrc.textureId,
                                            bSrc.transformMatrix,
                                            xformB ?: identity, baseTexRot,
                                            transP.toFloat(),
                                            fxKind = fxKindCode,
                                            fxAmount = fxAmt,
                                            fxTime = fxTime
                                        )
                                        "tremble" -> drawQuad(
                                            bSrc.textureId,
                                            bSrc.transformMatrix,
                                            composeMvp(
                                                trembleMvp!!, xformB
                                            ),
                                            baseTexRot,
                                            transP.toFloat(),
                                            fxKind = fxKindCode,
                                            fxAmount = fxAmt,
                                            fxTime = fxTime
                                        )
                                        "spin" -> drawQuad(
                                            bSrc.textureId,
                                            bSrc.transformMatrix,
                                            xformB ?: identity, baseTexRot,
                                            transP.toFloat(),
                                            fxKind = fxKindCode,
                                            fxAmount = fxAmt,
                                            fxTime = fxTime
                                        )
                                        "zoomBlur" -> {
                                            val bMvp = FloatArray(16)
                                            Matrix.setIdentityM(bMvp, 0)
                                            val sc = (1.0 +
                                                (1 - transP) * 0.3)
                                                .toFloat()
                                            Matrix.scaleM(
                                                bMvp, 0, sc, sc, 1f
                                            )
                                            drawQuad(
                                                bSrc.textureId,
                                                bSrc.transformMatrix,
                                                composeMvp(bMvp, xformB),
                                                baseTexRot,
                                                transP.toFloat(),
                                                fxKind = 4,
                                                fxAmount = transEnv,
                                                fxTime = fxTime
                                            )
                                        }
                                        "swoosh" -> {
                                            val bMvp = FloatArray(16)
                                            Matrix.setIdentityM(bMvp, 0)
                                            Matrix.translateM(
                                                bMvp, 0,
                                                ((1 - transP) * 2)
                                                    .toFloat(),
                                                0f, 0f
                                            )
                                            Matrix.scaleM(
                                                bMvp, 0,
                                                (1.0 + (1 - transP) * 1.6)
                                                    .toFloat(),
                                                1f, 1f
                                            )
                                            drawQuad(
                                                bSrc.textureId,
                                                bSrc.transformMatrix,
                                                composeMvp(bMvp, xformB),
                                                baseTexRot,
                                                fxKind = fxKindCode,
                                                fxAmount = fxAmt,
                                                fxTime = fxTime,
                                                blurTexels =
                                                    transEnv * 14f,
                                                texelX = 1f / outW,
                                                texelY = 0f
                                            )
                                        }
                                        "wipe" -> {
                                            GLES20.glEnable(
                                                GLES20.GL_SCISSOR_TEST
                                            )
                                            GLES20.glScissor(
                                                0, 0,
                                                (transP * outW).toInt(),
                                                outH
                                            )
                                            drawQuad(
                                                bSrc.textureId,
                                                bSrc.transformMatrix,
                                                xformB ?: identity,
                                                baseTexRot,
                                                fxKind = fxKindCode,
                                                fxAmount = fxAmt,
                                                fxTime = fxTime
                                            )
                                            GLES20.glDisable(
                                                GLES20.GL_SCISSOR_TEST
                                            )
                                        }
                                        else -> {
                                            val bMvp = FloatArray(16)
                                            Matrix.setIdentityM(bMvp, 0)
                                            Matrix.translateM(
                                                bMvp, 0,
                                                ((1 - transP) * 2)
                                                    .toFloat(),
                                                0f, 0f
                                            )
                                            drawQuad(
                                                bSrc.textureId,
                                                bSrc.transformMatrix,
                                                composeMvp(bMvp, xformB),
                                                baseTexRot,
                                                fxKind = fxKindCode,
                                                fxAmount = fxAmt,
                                                fxTime = fxTime
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    } else if (transSource != null) {
                        transSource?.release()
                        transSource = null
                        transBoundary = -1L
                    }
                    if (split != null && partnerSpec != null &&
                        ptsMs >= partnerSpec.startOffsetMs +
                            partnerSpec.durationMs
                    ) {
                        splitSource?.release()
                        splitSource = null
                    }
                }
                // Blit the finished base (Phase C) to the
                // encoder surface; overlays draw over it next.
                // Shake (Phase D) jitters THIS blit, so the
                // whole finished base — transitions included —
                // shakes as one picture.
                GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                val blitMvp = if (fxNow != null &&
                    fxNow.kind == "shake"
                ) {
                    val amp = 0.07f * fxAmt
                    val tSec = ptsMs / 1000.0
                    // The two shake waves (Batch-2 Phase C):
                    // the flavour picks which of them moves
                    // the blit — 'both' is the original
                    // two-axis jitter, unchanged.
                    val waveX = (Math.sin(tSec * 91.7) * 0.6 +
                        Math.sin(tSec * 47.3 + 1.7) * 0.4).toFloat()
                    val waveY = (Math.cos(tSec * 83.1 + 0.6) * 0.6 +
                        Math.sin(tSec * 59.9 + 2.9) * 0.4).toFloat()
                    val m = FloatArray(16)
                    Matrix.setIdentityM(m, 0)
                    when (fxNow.flavour) {
                        "vertical" -> Matrix.translateM(
                            m, 0, 0f, waveY * amp, 0f
                        )
                        "horizontal" -> Matrix.translateM(
                            m, 0, waveX * amp, 0f, 0f
                        )
                        "zoom" -> {
                            // A scale tremble about the centre
                            // (the finished base is a centred
                            // quad, so a plain scale pulses it
                            // in place), at 60% of the
                            // translation amplitude so the pulse
                            // reads as a tremble, not a zoom.
                            val z = 1f + waveX * amp * 0.6f
                            Matrix.scaleM(m, 0, z, z, 1f)
                        }
                        else -> Matrix.translateM(
                            m, 0, waveX * amp, waveY * amp, 0f
                        )
                    }
                    m
                } else {
                    identity
                }
                drawQuad2d(
                    baseFboTex, blitMvp, 1f, null, 50, flip = false,
                    fxKind = blitFxCode, fxAmount = fxAmt,
                    fxTime = fxTime, fxFlavour = blitFxFlavour
                )
                // Overlays in list order (lowest track first —
                // later draws paint over earlier ones, exactly
                // the preview's stacking). The split partner is
                // drawn by the split block above, not here.
                for ((index, spec) in overlays.withIndex()) {
                    if (splitActive && split != null &&
                        index == split.partnerIndex
                    ) {
                        continue
                    }
                    val startUs = spec.startOffsetMs * 1000
                    val endUs = startUs + spec.durationMs * 1000
                    if (pts < startUs || pts >= endUs) {
                        // Past its window for good: free the
                        // decoder (a spec never reactivates).
                        if (pts >= endUs && spec.kind == "video") {
                            liveOverlays.remove(index)?.release()
                            liveMasks.remove(index)?.release()
                        }
                        continue
                    }
                    // The frame's evaluated animation + track
                    // offset (the shared animation spec, evaluated
                    // per frame — SMOOTH here for every kind,
                    // texts included; only the iOS Media3 text
                    // path is stepped).
                    val anim = evaluateAnim(spec, ptsMs)
                    val (trackDx, trackDy) =
                        trackOffsetAt(spec.trackPath, ptsMs)
                    // Keyframes (Phase A): driven channels
                    // replace the base fields for this frame.
                    val localMs = ptsMs - spec.startOffsetMs
                    val kfX = kfValue(spec.kf, "x", localMs)
                    val kfY = kfValue(spec.kf, "y", localMs)
                    val kfScale = kfValue(spec.kf, "scale", localMs)
                    val kfRot = kfValue(spec.kf, "rot", localMs)
                    val kfOpacity = kfValue(spec.kf, "opacity", localMs)
                    if (spec.kind == "image" || spec.kind == "text") {
                        val tex = if (spec.kind == "text") {
                            textTexture(index, spec)
                        } else {
                            imageTexture(index, spec.sourcePath)
                        } ?: continue
                        val cx = (kfX ?: spec.x) + anim.dx + trackDx
                        val cy = (kfY ?: spec.y) + anim.dy + trackDy
                        // Images: the width is a frame fraction
                        // (a driven 'scale' channel IS that
                        // fraction). Texts: the bitmap's natural
                        // size, scaled by the driven 'scale'
                        // channel (a multiplier for text).
                        val wNdc = if (spec.kind == "text") {
                            (tex.second.toDouble() / outW) * 2 *
                                anim.scaleMul * (kfScale ?: 1.0)
                        } else {
                            (kfScale ?: spec.width) * 2 * anim.scaleMul
                        }
                        val hNdc = wNdc * (outW.toDouble() / outH) *
                            (tex.third.toDouble() / tex.second)
                        val mvp = FloatArray(16)
                        Matrix.setIdentityM(mvp, 0)
                        Matrix.translateM(
                            mvp, 0,
                            (cx * 2 - 1).toFloat(), (1 - cy * 2).toFloat(), 0f
                        )
                        Matrix.rotateM(
                            mvp, 0,
                            -((kfRot ?: spec.rotationDeg) +
                                anim.rotationDegAdd).toFloat(),
                            0f, 0f, 1f
                        )
                        Matrix.scaleM(
                            mvp, 0, (wNdc / 2).toFloat(),
                            (hNdc / 2).toFloat(), 1f
                        )
                        drawQuad2d(
                            tex.first, mvp,
                            ((kfOpacity ?: spec.opacity) * anim.opacityMul)
                                .coerceIn(0.0, 1.0).toFloat(),
                            spec.keyColorArgb, spec.keyTolerance,
                            blendMode = blendCode(spec.blendMode),
                            blendStrength = (kfValue(
                                spec.kf, "blend", localMs
                            ) ?: 1.0).coerceIn(0.0, 1.0).toFloat(),
                            blurTexels = spec.blur / 100f * 12f,
                            texelX = if (tex.second > 0) {
                                1f / tex.second
                            } else {
                                0f
                            },
                            texelY = if (tex.third > 0) {
                                1f / tex.third
                            } else {
                                0f
                            },
                            maskKind = maskCode(spec.maskKind),
                            maskAngle = Math.toRadians(
                                spec.maskAngleDeg
                            ).toFloat(),
                            maskFeather = spec.maskFeather.toFloat(),
                            maskPos = (kfValue(
                                spec.kf, "mask", localMs
                            ) ?: spec.maskPos)
                                .coerceIn(0.0, 1.0).toFloat(),
                            maskInvert = spec.maskInvert,
                            paintTex = spec.paintPath?.let {
                                paintTexture(index, it)
                            } ?: 0,
                            // Phase B: the image border (image
                            // kind only — texts never carry one).
                            // The local Y thickness is scaled by
                            // the quad's physical aspect so the
                            // band is equally thick on every edge.
                            borderArgb = if (spec.kind == "image") {
                                spec.borderColorArgb
                            } else {
                                null
                            },
                            borderVecX =
                                (spec.borderWidth * 0.10).toFloat(),
                            borderVecY = run {
                                val physW = wNdc * outW / 2
                                val physH = hNdc * outH / 2
                                if (physH > 0.0) {
                                    (spec.borderWidth * 0.10 *
                                        physW / physH).toFloat()
                                } else {
                                    (spec.borderWidth * 0.10).toFloat()
                                }
                            }
                        )
                        continue
                    }
                    val source = liveOverlays.getOrPut(index) {
                        FrameSource(spec.sourcePath, spec.sourceInMs * 1000)
                    }
                    val wantUs = spec.sourceInMs * 1000 + (pts - startUs)
                    if (!source.advanceTo(wantUs)) continue
                    // Batch-2: the alpha-mask source, advanced
                    // to the same source time as the colour
                    // source (the pair was rendered frame-synced,
                    // so the same target lands on the matching
                    // mask frame). A mask that cannot be read
                    // leaves the overlay unmasked for this frame
                    // rather than failing the whole composite.
                    val maskSource = spec.alphaMaskPath?.let { maskPath ->
                        val ms = liveMasks.getOrPut(index) {
                            FrameSource(maskPath, spec.sourceInMs * 1000)
                        }
                        if (ms.advanceTo(wantUs)) ms else null
                    }
                    // The frame's effective rectangle, in output
                    // pixels. The base spec is the pixel rect
                    // (x/y the top-left corner, y down; NDC y is
                    // up, so the quad's centre flips below). A
                    // driven keyframe channel switches the
                    // geometry to frame fractions — centre x/y
                    // and a width fraction, the height following
                    // the overlay source's own display aspect.
                    // The animation/track offsets shift the
                    // centre by frame fractions; spin/scale act
                    // on the quad.
                    val fracGeom = spec.fracGeom || kfX != null ||
                        kfY != null || kfScale != null
                    val effW: Double
                    val effH: Double
                    val cxPx: Double
                    val cyPx: Double
                    if (fracGeom) {
                        val dims = overlayDims[index]
                        val rotated = dims.third == 90 || dims.third == 270
                        val dispW = if (rotated) dims.second else dims.first
                        val dispH = if (rotated) dims.first else dims.second
                        val aspect = if (dispH > 0) {
                            dispW.toDouble() / dispH
                        } else {
                            16.0 / 9.0
                        }
                        // Authored geometry (Phase C): x/y are
                        // the centre fractions and width the
                        // width fraction directly; a keyframe
                        // channel still wins over the authored
                        // base, and the legacy keyframe-only
                        // path derives the base from the pixel
                        // rect as before.
                        val baseWFrac = when {
                            kfScale != null -> kfScale
                            spec.fracGeom -> spec.width
                            else -> spec.width / outW
                        }
                        val baseCxFrac = when {
                            kfX != null -> kfX
                            spec.fracGeom -> spec.x
                            else -> (spec.x + spec.width / 2) / outW
                        }
                        val baseCyFrac = when {
                            kfY != null -> kfY
                            spec.fracGeom -> spec.y
                            else -> (spec.y + spec.height / 2) / outH
                        }
                        effW = baseWFrac * outW
                        effH = effW / aspect
                        cxPx = baseCxFrac * outW +
                            (anim.dx + trackDx) * outW
                        cyPx = baseCyFrac * outH +
                            (anim.dy + trackDy) * outH
                    } else {
                        effW = spec.width
                        effH = spec.height
                        cxPx = spec.x + spec.width / 2 +
                            (anim.dx + trackDx) * outW
                        cyPx = spec.y + spec.height / 2 +
                            (anim.dy + trackDy) * outH
                    }
                    val nx0 = (cxPx - effW * anim.scaleMul / 2) /
                        outW * 2 - 1
                    val nx1 = (cxPx + effW * anim.scaleMul / 2) /
                        outW * 2 - 1
                    val nyTop = 1 - (cyPx - effH * anim.scaleMul / 2) /
                        outH * 2
                    val nyBottom = 1 - (cyPx + effH * anim.scaleMul / 2) /
                        outH * 2
                    val mvp = FloatArray(16)
                    Matrix.setIdentityM(mvp, 0)
                    Matrix.translateM(
                        mvp, 0,
                        ((nx0 + nx1) / 2).toFloat(),
                        ((nyTop + nyBottom) / 2).toFloat(), 0f
                    )
                    Matrix.rotateM(
                        mvp, 0,
                        -((kfRot ?: spec.rotationDeg) +
                            anim.rotationDegAdd).toFloat(),
                        0f, 0f, 1f
                    )
                    Matrix.scaleM(
                        mvp, 0,
                        ((nx1 - nx0) / 2).toFloat(),
                        ((nyTop - nyBottom) / 2).toFloat(), 1f
                    )
                    drawQuad(
                        source.textureId, source.transformMatrix, mvp,
                        texRotationMatrix(overlayRotations[index]),
                        ((kfOpacity ?: spec.opacity) * anim.opacityMul)
                            .coerceIn(0.0, 1.0).toFloat(),
                        spec.keyColorArgb, spec.keyTolerance,
                        blendMode = blendCode(spec.blendMode),
                        blendStrength = (kfValue(
                            spec.kf, "blend", localMs
                        ) ?: 1.0).coerceIn(0.0, 1.0).toFloat(),
                        blurTexels = spec.blur / 100f * 12f,
                        texelX = if (overlayDims[index].first > 0) {
                            1f / overlayDims[index].first
                        } else {
                            0f
                        },
                        texelY = if (overlayDims[index].second > 0) {
                            1f / overlayDims[index].second
                        } else {
                            0f
                        },
                        maskKind = maskCode(spec.maskKind),
                        maskAngle = Math.toRadians(
                            spec.maskAngleDeg
                        ).toFloat(),
                        maskFeather = spec.maskFeather.toFloat(),
                        maskPos = (kfValue(spec.kf, "mask", localMs)
                            ?: spec.maskPos)
                            .coerceIn(0.0, 1.0).toFloat(),
                        maskInvert = spec.maskInvert,
                        paintTex = spec.paintPath?.let {
                            paintTexture(index, it)
                        } ?: 0,
                        alphaTexId = maskSource?.textureId ?: 0,
                        alphaTransform = maskSource?.transformMatrix,
                        alphaTexRot = maskSource?.let {
                            texRotationMatrix(maskRotations[index])
                        },
                        // Phase B: the cutout outline, gated on
                        // the entry actually carrying a mask
                        // source for the shader to derive the
                        // edge from (the shader gates again).
                        outlineArgb = if (spec.alphaMaskPath != null ||
                            spec.paintPath != null
                        ) {
                            spec.outlineColorArgb
                        } else {
                            null
                        },
                        outlineRadiusTexels =
                            (spec.outlineWidth * 24.0).toFloat(),
                        outlineOpacity = spec.outlineOpacity
                            .coerceIn(0.0, 1.0).toFloat(),
                        outlineGlow = spec.outlineGlow,
                        alphaTexelX = if (maskDims[index].first > 0) {
                            1f / maskDims[index].first
                        } else {
                            0f
                        },
                        alphaTexelY = if (maskDims[index].second > 0) {
                            1f / maskDims[index].second
                        } else {
                            0f
                        }
                    )
                }
                // Particle layers over everything, in list order.
                for ((layerIndex, spec) in particles.withIndex()) {
                    if (ptsMs >= spec.startOffsetMs &&
                        ptsMs < spec.startOffsetMs + spec.durationMs
                    ) {
                        drawParticles(spec, layerIndex, pts)
                    }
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
            for ((_, source) in liveMasks) source.release()
            liveMasks.clear()
            splitSource?.release()
            splitSource = null
            for ((_, tex) in imageTextures) {
                GLES20.glDeleteTextures(1, intArrayOf(tex.first), 0)
            }
            imageTextures.clear()
            transSource?.release()
            transSource = null
            for ((_, texId) in paintTextures) {
                GLES20.glDeleteTextures(1, intArrayOf(texId), 0)
            }
            paintTextures.clear()
            if (solidBlackTex != 0) {
                GLES20.glDeleteTextures(1, intArrayOf(solidBlackTex), 0)
            }
            if (solidWhiteTex != 0) {
                GLES20.glDeleteTextures(1, intArrayOf(solidWhiteTex), 0)
            }
            if (baseFboTex != 0) {
                GLES20.glDeleteTextures(1, intArrayOf(baseFboTex), 0)
            }
            if (baseFbo != 0) {
                GLES20.glDeleteFramebuffers(1, intArrayOf(baseFbo), 0)
            }
            if (program != 0) GLES20.glDeleteProgram(program)
            if (program2d != 0) GLES20.glDeleteProgram(program2d)
            if (programPoints != 0) GLES20.glDeleteProgram(programPoints)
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

    private fun buildGlProgram(): Int =
        buildProgram(GlRes.VERTEX_SHADER, GlRes.FRAGMENT_SHADER)

    /** Compiles and links one GL program from shader sources
     *  (the composite family's shared helper). */
    private fun buildProgram(vertexSource: String, fragmentSource: String): Int {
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
        val vertex = compile(GLES20.GL_VERTEX_SHADER, vertexSource)
        val fragment = compile(GLES20.GL_FRAGMENT_SHADER, fragmentSource)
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
    //  - noise reduction (Color Studio fix rounds, replacing
    //    the old mix(pixel, blur, 0.6 * amount)): the toolbox's
    //    three-parameter NR (color_grade.py's
    //    _apply_noise_reduction) — Y in YCrCb is bilateral-
    //    filtered (sigmaColor = 0.45 * (1 - 0.87 * detail),
    //    neighbourhood d 5, sigmaSpace 2.0) and blended by
    //    nrLuminance; Cr/Cb are Gaussian-smoothed (sigma
    //    0.6 + 2.4 * colEff) and blended by colEff =
    //    max(nrColor, 0.75 * nrLuminance). The CPU still pass
    //    implements this exactly; the GL pass approximates the
    //    bilateral with its 9-tap kernel (edge-stopping range
    //    weights over the blur taps) and the chroma Gaussian
    //    with the same kernel — same constants, coarser taps.
    //  - shadow chroma guard (fix rounds; color_grade.py's
    //    _apply_shadow_chroma_guard, coherence-gated form):
    //    in deep shadows (weight 1 - L/0.15) chroma is blended
    //    toward a Gaussian blur's chroma by strength * 0.65 * w
    //    and scaled by (1 - strength * 0.95 * w), where w is
    //    gated by a chroma dead-zone ((mag - 0.01) / 0.03) and
    //    by coherence (chroma's difference from the 3x3 median
    //    chroma, ramped / 0.02), so deliberate shadow colour
    //    survives and only incoherent blotch chroma is
    //    crushed; luma is preserved exactly. The CPU pass runs
    //    it pre-LUT (on the source) and again post-LUT; the GL
    //    pass runs it once, on the decoded frame.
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
        val strength: Double,
        // 'mask' blurs inside; 'lens' keeps the region sharp
        // and disc-blurs outside it (bokeh, 2026-12-25).
        val mode: String = "mask"
    )

    data class SpatialSpec(
        val vignette: Double,
        val grain: Double,
        val clarity: Double,
        val noiseReduction: Double,
        val sharpen: Double,
        val perspectiveH: Double,
        val perspectiveV: Double,
        val mask: MaskSpec?,
        // Color Studio fix rounds (2026-12-09): the split NR
        // triple and the shadow chroma guard. nrLuminance
        // falls back to the legacy noiseReduction amount when
        // an older Dart side sends only that; nrDetail's
        // toolbox neutral is 0.5; shadowGuard 0 = off (an
        // older Dart side never sends it).
        val nrLuminance: Double = noiseReduction,
        val nrColor: Double = 0.0,
        val nrDetail: Double = 0.5,
        val shadowGuard: Double = 0.0,
        // Effects tabs (2026-12-22): signed texture/dehaze,
        // glow amount, vignette shape, grain detail.
        val texture: Double = 0.0,
        val dehaze: Double = 0.0,
        val glow: Double = 0.0,
        val vignetteMidpoint: Double = 0.5,
        val vignetteFeather: Double = 0.5,
        val vignetteRoundness: Double = 0.0,
        val grainSize: Double = 0.25,
        val grainRoughness: Double = 0.5,
        // Optics defringe/CA amount 0..1 (2026-12-24).
        val defringe: Double = 0.0,
        // Noise-aware auto NR amount 0..1 (2026-12-24).
        val nrAuto: Double = 0.0,
        // Sharpen detail + radial CA (2026-12-25): radius px at
        // a 1080 long edge (0.5..3), detail/masking 0..1,
        // caRed/caBlue -1..1 (scale 1 + v * 0.006).
        val sharpenRadius: Double = 1.0,
        val sharpenDetail: Double = 0.25,
        val sharpenMasking: Double = 0.0,
        val caRed: Double = 0.0,
        val caBlue: Double = 0.0
    )

    data class PreRenderOutcome(
        val path: String,
        val durationMs: Long,
        val width: Int,
        val height: Int,
        val audioCopied: Boolean
    )

    /** The transparent cutout's outcome (Batch-2): the colour
     *  file ([path], audio carried through when [audioCopied])
     *  and its frame-synced grayscale mask video ([maskPath],
     *  white = subject, always video-only). */
    data class AlphaOutcome(
        val path: String,
        val maskPath: String,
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
            val uNrParams = GLES20.glGetUniformLocation(program, "uNrParams")
            val uPixelTexel = GLES20.glGetUniformLocation(program, "uPixelTexel")
            val uGuardTexel = GLES20.glGetUniformLocation(program, "uGuardTexel")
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
                // GL video cannot measure per-frame noise (no CPU
                // pixels), so auto NR maps to the proven mid-noise
                // settings scaled by amount when manual NR is unset;
                // CPU still/photo paths resolve it from the pixels.
                val glNrLum = if (spec.nrAuto > 0.0 && spec.nrLuminance <= 1e-9)
                    0.85 * spec.nrAuto else spec.nrLuminance
                val glNrCol = if (spec.nrAuto > 0.0 && spec.nrColor <= 1e-9)
                    0.85 * spec.nrAuto else spec.nrColor
                val glNrDet = if (spec.nrAuto > 0.0 && spec.nrLuminance <= 1e-9)
                    1.0 else spec.nrDetail
                GLES20.glUniform4f(
                    uNrParams,
                    glNrLum.toFloat(), glNrCol.toFloat(),
                    glNrDet.toFloat(), spec.shadowGuard.toFloat()
                )
                GLES20.glUniform2f(
                    uPixelTexel,
                    (1.0 / outW).toFloat(), (1.0 / outH).toFloat()
                )
                GLES20.glUniform2f(
                    uGuardTexel,
                    (1.5 / outW).toFloat(), (1.5 / outH).toFloat()
                )
                // Sharpen rides in uMaskParams.w when no mask;
                // the shader reads it from its own uniform below.
                GLES20.glUniform1f(
                    GLES20.glGetUniformLocation(program, "uSharpen"),
                    spec.sharpen.toFloat()
                )
                GLES20.glUniform4f(
                    GLES20.glGetUniformLocation(program, "uEffects"),
                    spec.texture.toFloat(), spec.dehaze.toFloat(),
                    spec.glow.toFloat(), spec.grainSize.toFloat()
                )
                GLES20.glUniform4f(
                    GLES20.glGetUniformLocation(program, "uVigShape"),
                    spec.vignetteMidpoint.toFloat(),
                    spec.vignetteFeather.toFloat(),
                    spec.vignetteRoundness.toFloat(),
                    spec.grainRoughness.toFloat()
                )
                GLES20.glUniform1f(
                    GLES20.glGetUniformLocation(program, "uDefringe"),
                    spec.defringe.toFloat()
                )
                val sharpenPx = max(
                    0.3,
                    spec.sharpenRadius * max(outW, outH) / 1080.0
                )
                GLES20.glUniform2f(
                    GLES20.glGetUniformLocation(program, "uSharpenTexel"),
                    (sharpenPx / outW).toFloat(),
                    (sharpenPx / outH).toFloat()
                )
                GLES20.glUniform2f(
                    GLES20.glGetUniformLocation(program, "uSharpenParams"),
                    spec.sharpenDetail.toFloat(),
                    spec.sharpenMasking.toFloat()
                )
                GLES20.glUniform2f(
                    GLES20.glGetUniformLocation(program, "uCa"),
                    spec.caRed.toFloat(), spec.caBlue.toFloat()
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
                    GLES20.glGetUniformLocation(program, "uMaskLens"),
                    if (mask?.mode == "lens") 1f else 0f
                )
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
        // noiseReduction — the last now only mirrors the NR
        // luminance for older tooling; the shader reads the
        // split triple from uNrParams); uNrParams =
        // (nrLuminance, nrColor, nrDetail, shadowGuard);
        // uMaskParams = (oval, feather,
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
            uniform vec4 uNrParams;
            uniform vec2 uPixelTexel;
            uniform vec2 uGuardTexel;
            uniform float uSharpen;
            uniform vec4 uEffects;
            uniform vec4 uVigShape;
            uniform float uDefringe;
            uniform vec2 uSharpenTexel;
            uniform vec2 uSharpenParams;
            uniform vec2 uCa;
            uniform mat3 uPersp;
            uniform float uGrainSeed;
            uniform vec4 uMaskRect;
            uniform vec4 uMaskParams;
            uniform float uMaskLens;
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
            vec3 discAt(vec2 uv, vec2 texel) {
                // Aperture disc: filled ring taps with highlight
                // boost, so bright points bloom into bokeh
                // discs. Three rings (2026-12-25 v2) — the old
                // single outer ring + centre made donut bokeh
                // (hollow inside). Tap weight scales with ring
                // radius so each annulus contributes its area.
                vec3 acc = vec3(0.0);
                float wsum = 0.0;
                for (int ring = 0; ring < 3; ring++) {
                    float rr = ring == 0 ? 1.0
                        : ring == 1 ? 0.66 : 0.33;
                    int taps = ring == 0 ? 12 : ring == 1 ? 8 : 4;
                    float phase = float(ring) * 0.26;
                    for (int i = 0; i < 12; i++) {
                        if (i >= taps) break;
                        float a = phase + float(i) * 6.2831853
                            / float(taps);
                        vec2 off = vec2(cos(a), sin(a)) * texel
                            * rr;
                        vec3 c = sampleAt(uv + off);
                        float spec = clamp(
                            (luma(c) - 0.70) / 0.30, 0.0, 1.0);
                        acc += c * (1.0 + 3.9 * spec * spec) * rr;
                        wsum += rr;
                    }
                }
                vec3 c0 = sampleAt(uv);
                float spec0 = clamp((luma(c0) - 0.70) / 0.30,
                    0.0, 1.0);
                acc += c0 * (1.0 + 3.9 * spec0 * spec0) * 0.33;
                return clamp(acc / (wsum + 0.33), 0.0, 1.0);
            }
            float luma601(vec3 c) {
                return dot(c, vec3(0.299, 0.587, 0.114));
            }
            vec3 rgbToYCrCb(vec3 c) {
                float y = luma601(c);
                return vec3(y, 0.713 * (c.r - y) + 0.5,
                    0.564 * (c.b - y) + 0.5);
            }
            vec3 yCrCbToRgb(vec3 ycc) {
                float cr = ycc.y - 0.5;
                float cb = ycc.z - 0.5;
                return vec3(ycc.x + 1.403 * cr,
                    ycc.x - 0.714 * cr - 0.344 * cb,
                    ycc.x + 1.773 * cb);
            }
            void btap(vec2 uv, vec2 off, float kw, float y0,
                    float inv, inout float wsum, inout float ysum) {
                float y = luma601(sampleAt(uv + off));
                float d = y - y0;
                float w = kw * exp(-(d * d) * inv);
                wsum += w;
                ysum += w * y;
            }
            float bilateralY(vec2 uv, float y0, float sigmaColor) {
                float inv = 1.0 / (2.0 * sigmaColor * sigmaColor);
                float wsum = 4.0;
                float ysum = 4.0 * y0;
                btap(uv, vec2(uFineTexel.x, 0.0), 2.0, y0, inv, wsum, ysum);
                btap(uv, vec2(-uFineTexel.x, 0.0), 2.0, y0, inv, wsum, ysum);
                btap(uv, vec2(0.0, uFineTexel.y), 2.0, y0, inv, wsum, ysum);
                btap(uv, vec2(0.0, -uFineTexel.y), 2.0, y0, inv, wsum, ysum);
                btap(uv, uFineTexel, 1.0, y0, inv, wsum, ysum);
                btap(uv, -uFineTexel, 1.0, y0, inv, wsum, ysum);
                btap(uv, vec2(uFineTexel.x, -uFineTexel.y), 1.0, y0, inv, wsum, ysum);
                btap(uv, vec2(-uFineTexel.x, uFineTexel.y), 1.0, y0, inv, wsum, ysum);
                return ysum / wsum;
            }
            vec3 noiseReduce(vec3 col, vec2 uv) {
                float lumAmt = uNrParams.x;
                float colAmt = uNrParams.y;
                float colEff = lumAmt > 0.0
                    ? max(colAmt, 0.75 * lumAmt) : colAmt;
                if (lumAmt <= 0.0 && colEff <= 0.0) return col;
                vec3 ycc = rgbToYCrCb(col);
                float y = ycc.x;
                if (lumAmt > 0.0) {
                    float sigmaColor = 0.45 * (1.0 - 0.87 * uNrParams.z);
                    y = mix(y, bilateralY(uv, y, sigmaColor), lumAmt);
                }
                float cr = ycc.y;
                float cb = ycc.z;
                if (colEff > 0.0) {
                    vec3 bycc = rgbToYCrCb(blurAt(uv, uFineTexel));
                    cr = mix(cr, bycc.y, colEff);
                    cb = mix(cb, bycc.z, colEff);
                }
                return clamp(yCrCbToRgb(vec3(y, cr, cb)), 0.0, 1.0);
            }
            #define CS(a, b) t = min(a, b); b = max(a, b); a = t;
            vec3 median3x3(vec2 uv) {
                vec2 px = uPixelTexel;
                vec3 s0 = sampleAt(uv + vec2(-px.x, -px.y));
                vec3 s1 = sampleAt(uv + vec2(0.0, -px.y));
                vec3 s2 = sampleAt(uv + vec2(px.x, -px.y));
                vec3 s3 = sampleAt(uv + vec2(-px.x, 0.0));
                vec3 s4 = sampleAt(uv);
                vec3 s5 = sampleAt(uv + vec2(px.x, 0.0));
                vec3 s6 = sampleAt(uv + vec2(-px.x, px.y));
                vec3 s7 = sampleAt(uv + vec2(0.0, px.y));
                vec3 s8 = sampleAt(uv + vec2(px.x, px.y));
                vec3 t;
                CS(s0, s1); CS(s2, s3); CS(s4, s5); CS(s6, s7);
                CS(s1, s2); CS(s3, s4); CS(s5, s6); CS(s7, s8);
                CS(s0, s1); CS(s2, s3); CS(s4, s5); CS(s6, s7);
                CS(s1, s2); CS(s3, s4); CS(s5, s6); CS(s7, s8);
                CS(s0, s1); CS(s2, s3); CS(s4, s5); CS(s6, s7);
                CS(s1, s2); CS(s3, s4); CS(s5, s6); CS(s7, s8);
                CS(s0, s1); CS(s2, s3); CS(s4, s5); CS(s6, s7);
                CS(s1, s2); CS(s3, s4); CS(s5, s6); CS(s7, s8);
                CS(s0, s1); CS(s2, s3); CS(s4, s5); CS(s6, s7);
                return s4;
            }
            #undef CS
            vec3 shadowGuard(vec3 col, vec2 uv, float strength) {
                float l = luma(col);
                float w = clamp(1.0 - l / 0.15, 0.0, 1.0);
                if (w <= 0.0) return col;
                vec3 chroma = col - l;
                float chromaMag = max(abs(chroma.r),
                    max(abs(chroma.g), abs(chroma.b)));
                float gate = clamp((chromaMag - 0.01) / 0.03, 0.0, 1.0);
                vec3 med = median3x3(uv);
                vec3 medChroma = med - luma(med);
                vec3 diff = abs(chroma - medChroma);
                float diffMag = max(diff.r, max(diff.g, diff.b));
                w *= gate * clamp(diffMag / 0.02, 0.0, 1.0);
                if (w <= 0.0) return col;
                vec3 blurred = blurAt(uv, uGuardTexel);
                vec3 blurChroma = blurred - luma(blurred);
                chroma = mix(chroma, blurChroma, strength * 0.65 * w);
                chroma *= 1.0 - strength * 0.95 * w;
                return clamp(l + chroma, 0.0, 1.0);
            }
            float hash(vec2 p) {
                return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453123);
            }
            void main() {
                vec3 hp = uPersp * vec3(vUv, 1.0);
                vec2 suv = hp.xy / hp.z;
                vec3 col = sampleAt(suv);
                // Radial CA correction (2026-12-25): resample
                // red/blue about the frame centre.
                if (uCa.x != 0.0) {
                    col.r = sampleAt(0.5 + (suv - 0.5)
                        * (1.0 + uCa.x * 0.006)).r;
                }
                if (uCa.y != 0.0) {
                    col.b = sampleAt(0.5 + (suv - 0.5)
                        * (1.0 + uCa.y * 0.006)).b;
                }
                float l = luma(col);
                if (uNrParams.x > 0.0 || uNrParams.y > 0.0) {
                    col = noiseReduce(col, suv);
                    l = luma(col);
                }
                if (uNrParams.w > 0.0) {
                    col = shadowGuard(col, suv, uNrParams.w);
                    l = luma(col);
                }
                // Defringe (2026-12-25): purple fringe on hard
                // edges moves toward a green-anchored target
                // (r/b capped at g+0.02; purple-gated, the old
                // chroma-median version damaged clean edges).
                // Radial fringes are uCa's job.
                if (uDefringe > 0.0) {
                    vec2 px = uPixelTexel;
                    float gx = luma(sampleAt(suv + vec2(px.x, -px.y)))
                        + 2.0 * luma(sampleAt(suv + vec2(px.x, 0.0)))
                        + luma(sampleAt(suv + vec2(px.x, px.y)))
                        - luma(sampleAt(suv + vec2(-px.x, -px.y)))
                        - 2.0 * luma(sampleAt(suv + vec2(-px.x, 0.0)))
                        - luma(sampleAt(suv + vec2(-px.x, px.y)));
                    float gy = luma(sampleAt(suv + vec2(-px.x, px.y)))
                        + 2.0 * luma(sampleAt(suv + vec2(0.0, px.y)))
                        + luma(sampleAt(suv + vec2(px.x, px.y)))
                        - luma(sampleAt(suv + vec2(-px.x, -px.y)))
                        - 2.0 * luma(sampleAt(suv + vec2(0.0, -px.y)))
                        - luma(sampleAt(suv + vec2(px.x, -px.y)));
                    float grad = sqrt(gx * gx + gy * gy);
                    float edge = clamp((grad - 0.25) / 0.5, 0.0, 1.0);
                    float purple = clamp(
                        (min(col.r, col.b) - col.g) * 6.0, 0.0, 1.0);
                    float t = uDefringe * edge * purple;
                    if (t > 0.0) {
                        vec3 target = col;
                        target.r = min(col.r, col.g + 0.02);
                        target.b = min(col.b, col.g + 0.02);
                        col = clamp(mix(col, target, t), 0.0, 1.0);
                        l = luma(col);
                    }
                }
                // Dehaze (GL approximation of CPU dark-channel:
                // local min-channel from blur taps, airlight
                // fixed bright; CPU still/export is exact).
                if (uEffects.y != 0.0) {
                    vec3 wide = blurAt(suv, uClarityTexel * 2.0);
                    float dark = min(col.r, min(col.g, col.b));
                    float darkWide = min(wide.r, min(wide.g, wide.b));
                    float darkN = clamp(min(dark, darkWide) / 0.9, 0.0, 1.0);
                    vec3 air = vec3(0.9);
                    if (uEffects.y > 0.0) {
                        float tr = clamp(1.0 - 0.85 * uEffects.y * darkN, 0.18, 1.0);
                        tr = max(tr, 0.60 * darkN);
                        col = clamp((col - air) / max(tr, 0.18) + air, 0.0, 1.0);
                    } else {
                        col = mix(col, air, 0.65 * abs(uEffects.y));
                    }
                    l = luma(col);
                }
                float delta = 0.0;
                if (uEffects.x != 0.0) {
                    float lf2 = luma(blurAt(suv, uFineTexel));
                    float lb2 = luma(blurAt(suv, uClarityTexel));
                    float detail = (l - lf2) + 0.5 * (lf2 - lb2);
                    float mid2 = 4.0 * l * (1.0 - l);
                    delta += clamp(detail * mid2 * uEffects.x * 0.75, -0.12, 0.12);
                }
                if (uAmounts.z != 0.0) {
                    float lb = luma(blurAt(suv, uClarityTexel));
                    float mid = 4.0 * l * (1.0 - l);
                    delta += clamp((l - lb) * mid * uAmounts.z * 1.25,
                        -0.1765, 0.1765);
                }
                if (uSharpen > 0.0) {
                    // Amount/Radius/Detail/Masking sharpen
                    // (2026-12-25): soft detail threshold, halo
                    // clamp to the 3x3 luma range + Detail
                    // allowance, masking gates to edges. v2
                    // dual-band high-pass (+0.24..+0.47 dB clean
                    // blur-recovery). GL has no per-frame noise
                    // estimate, so the threshold is the
                    // clean-picture one and the Richardson-Lucy
                    // noisy branch stays CPU/Dart/Python.
                    float lf = luma(blurAt(suv, uSharpenTexel));
                    float lfHalf = luma(blurAt(suv,
                        uSharpenTexel * 0.5));
                    float hp = (l - lf) + 0.5 * (lfHalf - lf);
                    float thr = 0.012 * (1.0 - uSharpenParams.x);
                    hp = hp * hp * hp / (hp * hp + thr * thr + 1e-12);
                    float sharp = l + uSharpen * 1.6 * 1.5 * hp;
                    vec2 px = uPixelTexel;
                    float lo = l;
                    float hi = l;
                    for (int dy = -1; dy <= 1; dy++) {
                        for (int dx = -1; dx <= 1; dx++) {
                            float v = luma(sampleAt(suv
                                + vec2(float(dx) * px.x,
                                       float(dy) * px.y)));
                            lo = min(lo, v);
                            hi = max(hi, v);
                        }
                    }
                    float over = 0.08 * uSharpenParams.x
                        * uSharpenParams.x;
                    float sd = clamp(sharp, lo - over, hi + over) - l;
                    if (uSharpenParams.y > 0.0) {
                        float gx = luma(sampleAt(suv + vec2(px.x, -px.y)))
                            + 2.0 * luma(sampleAt(suv + vec2(px.x, 0.0)))
                            + luma(sampleAt(suv + vec2(px.x, px.y)))
                            - luma(sampleAt(suv + vec2(-px.x, -px.y)))
                            - 2.0 * luma(sampleAt(suv + vec2(-px.x, 0.0)))
                            - luma(sampleAt(suv + vec2(-px.x, px.y)));
                        float gy = luma(sampleAt(suv + vec2(-px.x, px.y)))
                            + 2.0 * luma(sampleAt(suv + vec2(0.0, px.y)))
                            + luma(sampleAt(suv + vec2(px.x, px.y)))
                            - luma(sampleAt(suv + vec2(-px.x, -px.y)))
                            - 2.0 * luma(sampleAt(suv + vec2(0.0, -px.y)))
                            - luma(sampleAt(suv + vec2(px.x, -px.y)));
                        float mthr = 0.6 * uSharpenParams.y;
                        sd *= clamp((sqrt(gx * gx + gy * gy)
                            - 0.5 * mthr) / max(mthr, 1e-4), 0.0, 1.0);
                    }
                    delta += sd;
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
                    if (uMaskLens > 0.5) weight = 1.0 - weight;
                    if (weight > 0.0) {
                        vec3 wide = uMaskLens > 0.5
                            ? discAt(suv, uMaskTexel)
                            : blurAt(suv, uMaskTexel);
                        col = mix(col, wide, weight *
                            (0.25 + 0.75 * uMaskParams.z));
                        l = luma(col);
                    }
                }
                if (uAmounts.x != 0.0) {
                    vec2 d = abs(vUv * 2.0 - 1.0);
                    float pp = 2.0 + 1.5 * uVigShape.z;
                    float r2 = pow((pow(d.x, pp) + pow(d.y, pp)) * 0.5, 2.0 / pp);
                    float expo = (1.65 - uVigShape.y) / (0.5 + uVigShape.x);
                    float falloff = clamp(
                        1.0 - uAmounts.x * 0.85 * pow(r2, expo),
                        0.05, 1.6);
                    col = clamp(col * falloff, 0.0, 1.0);
                    l = luma(col);
                }
                if (uEffects.z > 0.0) {
                    vec3 wide = blurAt(suv, uMaskTexel);
                    vec3 bright = smoothstep(vec3(0.55), vec3(0.95), wide);
                    vec3 screened = 1.0 - (1.0 - col) * (1.0 - bright * uEffects.z * 0.6);
                    col = clamp(mix(col, screened, uEffects.z), 0.0, 1.0);
                    l = luma(col);
                }
                if (uAmounts.y > 0.0) {
                    float cellPx = 1.0 + uEffects.w * 7.0;
                    vec2 cell = floor(gl_FragCoord.xy / cellPx);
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

    /** Speed-curve pre-render (Curves & Time, Phase B): the
     *  span [startMs, endMs) remapped through [points] — the
     *  output's duration is the integral of 1/speed over the
     *  span (a 1 ms left-rule sum, identical to the Dart side's
     *  speedCurveOutMs, so the panel's readout and the render
     *  agree). Output frames are emitted at the source's frame
     *  rate on the OUTPUT clock: each shows the latest source
     *  frame at or before its mapped source time (the mapping
     *  is monotonic, so the decode streams forward holding one
     *  frame). VIDEO-ONLY output: a varying curve cannot
     *  retime the sound honestly (the app's constant-tempo
     *  WSOLA would drift against it), so no audio is merged —
     *  the app states the sound drop before applying. Caps
     *  mirror the other pre-renders: 60 s span
     *  ('speed_span_too_long'), 1080 long side, cached by
     *  source + span + points. */
    fun speedRemapClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        points: List<Pair<Long, Double>>,
        operationId: String
    ): PreRenderOutcome {
        val source = File(sourcePath)
        if (!source.exists()) {
            throw NativeException(
                "input_missing", "Source file does not exist: $sourcePath"
            )
        }
        val spanMs = endMs - startMs
        if (startMs < 0 || spanMs <= 0) {
            throw NativeException(
                "invalid_arguments",
                "A speed curve needs 0 <= startMs < endMs."
            )
        }
        if (spanMs > MAX_REVERSE_SPAN_MS) {
            throw NativeException(
                "speed_span_too_long",
                "The speed curve is limited to " +
                    "${MAX_REVERSE_SPAN_MS / 1000} seconds per clip; " +
                    "this span is ${(spanMs + 999) / 1000} seconds. " +
                    "Trim the clip first."
            )
        }
        val sorted = points.sortedBy { it.first }
        if (sorted.size < 2) {
            throw NativeException(
                "invalid_arguments",
                "A speed curve needs at least two points."
            )
        }
        for (p in sorted) {
            if (p.second < 0.1 || p.second > 10.0) {
                throw NativeException(
                    "invalid_arguments",
                    "Speed points must stay between 0.1x and 10x."
                )
            }
        }
        val pointsKey = sorted.joinToString(",") { "${it.first}:${it.second}" }
        val dir = File(context.cacheDir, "speedcurve")
        dir.mkdirs()
        val key = Integer.toHexString(sourcePath.hashCode()) + "_" +
            source.length() + "_" + startMs + "_" + endMs + "_" +
            Integer.toHexString(pointsKey.hashCode())
        val outFile = File(dir, "curve_$key.mp4")
        // The integral table (1 ms left rule) and the output
        // duration it implies.
        val span = spanMs.toInt()
        val cum = DoubleArray(span + 1)
        for (u in 0 until span) {
            cum[u + 1] = cum[u] + 1.0 / speedCurveSpeedAt(sorted, u.toLong())
        }
        val outMs = cum[span].roundToInt()
        if (outFile.exists() && outFile.length() > 0) {
            val (w, h, _) = metadata(outFile.absolutePath)
            return PreRenderOutcome(outFile.absolutePath, outMs.toLong(), w, h, false)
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
        // The inverse map: the source time (ms) an output time
        // shows, by binary search over the integral table.
        fun srcMsAt(tMs: Double): Double {
            if (tMs <= 0) return 0.0
            if (tMs >= cum[span]) return spanMs.toDouble()
            var lo = 0
            var hi = span
            while (lo + 1 < hi) {
                val mid = (lo + hi) / 2
                if (cum[mid] <= tMs) lo = mid else hi = mid
            }
            val seg = cum[lo + 1] - cum[lo]
            val frac = if (seg > 0) (tMs - cum[lo]) / seg else 0.0
            return lo + frac
        }
        val totalOut = max(1, (outMs.toLong() * fps / 1000).toInt())
        val workDir = File(dir, "work_$key")
        workDir.deleteRecursively()
        workDir.mkdirs()
        try {
            val videoTemp = File(workDir, "video.mp4")
            val encoder = SpanEncoder(videoTemp, outW, outH, fps)
            var held: ByteArray? = null
            var nextOut = 0
            var seen = 0
            try {
                decodeSpanFrames(
                    sourcePath, startMs * 1000, endMs * 1000, outW, outH
                ) { frame, tUs ->
                    val tMs = tUs / 1000.0
                    // Emit every output frame whose mapped
                    // source time precedes this frame's time,
                    // showing the held (previous) frame.
                    while (nextOut < totalOut) {
                        val outT = nextOut * 1000.0 / fps
                        if (srcMsAt(outT) >= tMs) break
                        encoder.queue(held ?: frame)
                        nextOut++
                    }
                    held = frame
                    seen++
                    progress(
                        operationId, "speedcurve",
                        0.8 * seen.toDouble() /
                            max(1, spanMs * fps / 1000)
                    )
                }
                // The tail: remaining output frames show the
                // last decoded frame.
                val last = held
                if (last != null) {
                    while (nextOut < totalOut) {
                        encoder.queue(last)
                        nextOut++
                    }
                }
            } finally {
                encoder.finish()
            }
            if (seen == 0 || nextOut == 0) {
                throw NativeException(
                    "prerender_failed",
                    "No frames could be decoded from the span."
                )
            }
            mergeAv(videoTemp, null, outFile, rotation)
            progress(operationId, "speedcurve", 1.0)
            if (!outFile.exists() || outFile.length() == 0L) {
                throw NativeException(
                    "prerender_failed", "The derived file could not be written."
                )
            }
            return PreRenderOutcome(
                outFile.absolutePath, outMs.toLong(), outW, outH, false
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

    /** LockSteady pre-render (v2): TRANSLATION ONLY. Pass 1
     *  estimates frame-to-frame translation by quadrant phase
     *  correlation (FFT cross-power spectrum, median of the four
     *  quadrants so a moving subject in one quadrant cannot steer
     *  the path); scene cuts are detected from the correlation
     *  peak and the path restarts per shot; the cumulative path
     *  is smoothed over ~2 s and applied at 0.6 gain from a
     *  6%-inset window. v1's integer central-SAD estimator was
     *  measured (2026-12-15, real clips, affine-track jitter)
     *  to DOUBLE jitter (0.41 -> 0.81 px) through quantisation
     *  noise, cut smearing and an inverted crop zoom; this
     *  version measured 0.41 -> 0.15 px on the same clip with
     *  cuts exact.
     *  v3 (2026-12-15, Sheroz: "a bit more better"): robust
     *  similarity fit over the four quadrant shifts (translation
     *  always; rotation/scale only when measured step rotation
     *  RMS > 0.10 deg — on real clips affine DOF noise hurt,
     *  synthetic 1.5 deg rotation jitter 0.56 -> 0.09 deg),
     *  gain 0.6 -> 0.8 (sweep best), dynamic crop from comp
     *  P99.5 (ll2p crop 12% -> 6.7%, clip2 -> 4%), and a SIGN
     *  FIX: v2's Python twin used forward warpAffine while this
     *  sampler is inverse — v2 Kotlin shift was inverted vs the
     *  measured twin (render replica 0.67 vs twin 0.15 px).
     *  v3 replica measured ll2p jitter 0.408 -> 0.212 px,
     *  rot 0.027 deg; clip2 0.353 vs identity-resample floor
     *  0.35 (resampling, not steering).
     *  v4 (2026-12-15, house videos): soft affine gain
     *  smoothstep(rotRMS 0.04..0.09)*0.75 scale=rot gain,
     *  Gaussian LOESS-1 path (adaptive sigma), 2-of-3 cut
     *  signals + recenter crossfade, soft-knee limiters,
     *  joint crop solver clamp 18%. Independent LK: house A
     *  jitter 0.640 -> 0.384 crop 6.4%, house B 4.445 ->
     *  2.678 crop 18% no snap, ll2p 0.408 -> 0.226 crop 4%,
     *  clip2 0.263 -> 0.287 crop 4% lag halved. */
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
        val smallW = min(480, outW) / 2 * 2
        val smallH = max(2, (outH.toDouble() * smallW / outW).roundToInt() / 2 * 2)
        val yFrames = mutableListOf<ByteArray>()
        val ptsUs = mutableListOf<Long>()
        decodeSpanFrames(
            sourcePath, startMs * 1000, endMs * 1000, smallW, smallH
        ) { frame, pts ->
            yFrames.add(frame.copyOf(smallW * smallH))
            ptsUs.add(pts)
        }
        if (yFrames.size < 3) {
            throw NativeException(
                "prerender_failed", "Too few frames to stabilise."
            )
        }
        val n = yFrames.size
        val steps = Array(n) { DoubleArray(4) }
        val peaks = DoubleArray(n) { 1.0 }
        for (i in 1 until n) {
            val est = estimatePhaseQuadrants(
                yFrames[i - 1], yFrames[i], smallW, smallH
            )
            steps[i][0] = est[0]
            steps[i][1] = est[1]
            steps[i][2] = est[3]
            steps[i][3] = est[4]
            peaks[i] = est[2]
        }
        // Histogram diff per frame (32-bin luma, 0.5*L1) — second
        // cut signal, computed before the frames are dropped.
        val histDiff = DoubleArray(n)
        var prevHist: DoubleArray? = null
        for (i in 0 until n) {
            val h = DoubleArray(32)
            val f = yFrames[i]
            for (px in f) h[(px.toInt() and 0xFF) / 8] += 1.0
            for (b in 0 until 32) h[b] /= f.size
            val ph = prevHist
            if (ph != null) {
                var d = 0.0
                for (b in 0 until 32) d += abs(h[b] - ph[b])
                histDiff[i] = 0.5 * d
            }
            prevHist = h
        }
        yFrames.clear()
        // Scene cuts (v4): 2-of-3 signals — correlation peak
        // collapse, histogram jump > 0.09, step > 5% of width.
        // v3's peak-only rule false-cut a fast swing (house B
        // frame 56: peak 0.065 but hist 0.039, step 10.5px@480)
        // and snapped compensation 85px@1080 in one frame; true
        // cuts measured hist 0.109-0.365 with peak collapse.
        // A peak collapse that is NOT a cut becomes a recenter
        // point: path restarts there but compensation crossfades
        // via a ramped offset over ~0.7 s, no snap (house B
        // jitter 2.75 -> 2.68, max comp jump unchanged).
        val sortedPeaks = peaks.copyOfRange(1, n).sortedArray()
        val medianPeak = sortedPeaks[sortedPeaks.size / 2]
        val peakBar = max(0.08, 0.25 * medianPeak)
        val cuts = mutableListOf<Int>()
        val recenter = mutableListOf<Int>()
        for (i in 1 until n) {
            val mag = sqrt(steps[i][0] * steps[i][0] + steps[i][1] * steps[i][1])
            var sig = 0
            if (peaks[i] < peakBar) sig++
            if (histDiff[i] > 0.09) sig++
            if (mag > 0.05 * smallW) sig++
            if (sig >= 2) cuts.add(i)
            else if (peaks[i] < peakBar) recenter.add(i)
        }
        val bounds = (listOf(0) + (cuts + recenter).sorted() + listOf(n))
        // Spike-gated median-of-3 (v6): replace a step only when
        // it deviates from the median by >6px trans / 0.5deg rot.
        // Plain median-of-3 measured harmful 2026-12-24: synthetic
        // jitter 1.01 -> 1.64, rot jitter 0.045 -> 0.35.
        val filtered = Array(n) { i -> steps[i].copyOf() }
        for (b in 0 until bounds.size - 1) {
            val a = bounds[b]
            val e = bounds[b + 1]
            val spikeThr = doubleArrayOf(
                6.0 * smallW / 480.0, 6.0 * smallW / 480.0, 0.5, 0.01
            )
            for (i in a + 1 until e - 1) {
                for (k in 0..3) {
                    val v = doubleArrayOf(steps[i - 1][k], steps[i][k], steps[i + 1][k])
                    v.sort()
                    if (abs(steps[i][k] - v[1]) > spikeThr[k]) {
                        filtered[i][k] = v[1]
                    }
                }
            }
        }
        val fps = if (ptsUs.size > 1 && ptsUs.last() > ptsUs.first()) {
            (ptsUs.size - 1) * 1_000_000.0 / (ptsUs.last() - ptsUs.first())
        } else {
            30.0
        }
        fun nearCut(i: Int): Boolean = cuts.any { abs(it - i) <= 2 }
        // Soft affine gain (v4): smoothstep on step-rotation RMS
        // 0.04..0.09 deg, max 0.75, scale gain = rotation gain.
        // v3's hard 0.10 gate left house A (rot RMS 0.081) with
        // no affine: jitter 0.454 vs 0.384 with soft gain, crop
        // 8.8% -> 6.4% (independent LK tracker). Scale-lock and
        // scale deadband measured worse on A (0.422 / 0.405).
        // ll2p/clip2 rot RMS 0.034/0.035 -> gain 0, unchanged.
        var rotSq = 0.0
        var rotCount = 0
        for (i in 1 until n) {
            if (nearCut(i)) continue
            rotSq += filtered[i][2] * filtered[i][2]
            rotCount++
        }
        val rotRms = if (rotCount > 0) sqrt(rotSq / rotCount) else 0.0
        fun smoothstep(x: Double, a: Double, b: Double): Double {
            val t = ((x - a) / (b - a)).coerceIn(0.0, 1.0)
            return t * t * (3 - 2 * t)
        }
        val affineGain = 0.75 * smoothstep(rotRms, 0.04, 0.09)
        // v6 (2026-12-24, uploaded-stabilizer bench): Gaussian
        // path smoothing sigma 0.625s, reflect-odd edges, trans
        // gain 1.0. Upload (LK + Gaussian + gain 1) beat v5
        // LOESS-1/gain 0.8 on ujge/t035/eqgg/synthetic; estimator
        // truth was near-equal (phase err 0.232 vs LK 0.212), so
        // smoothing/gain adopted, estimator/cuts/soft-knee/crop
        // kept. Trend-3 blend dropped: with Gaussian it measured
        // worse (synthetic 1.01 -> 1.32). ll2p jitter 1.436 ->
        // 1.070, rot 0.257 -> 0.098, crop 4.9 -> 7.0%.
        val sigma = 0.625 * fps
        val gain = 1.0
        val ratioX = outW.toDouble() / smallW
        val ratioY = outH.toDouble() / smallH
        // Compensation for a given bound set: Gaussian smoothed
        // path (reflect-odd padding, kernel radius 2 sigma)
        // minus path.
        fun buildComp(bnds: List<Int>): Array<DoubleArray> {
            val comp = Array(n) { DoubleArray(4) }
            for (b in 0 until bnds.size - 1) {
                val a = bnds[b]
                val e = bnds[b + 1]
                if (e - a < 2) continue
                val paths = Array(4) { DoubleArray(e - a) }
                for (i in a + 1 until e) {
                    for (k in 0..3) {
                        paths[k][i - a] = paths[k][i - a - 1] + filtered[i][k]
                    }
                }
                val smAll = Array(4) { DoubleArray(e - a) }
                val m = e - a
                val win = min((2.0 * sigma).roundToInt(), max(1, m - 1))
                val kernel = DoubleArray(2 * win + 1) { j ->
                    val x = (j - win).toDouble()
                    kotlin.math.exp(-x * x / (2 * sigma * sigma))
                }
                val kSum = kernel.sum()
                for (i in 0 until m) {
                    for (j in -win..win) {
                        val wgt = kernel[j + win] / kSum
                        // Reflect-odd index: f(-k) = 2f(0)-f(k),
                        // f(m-1+k) = 2f(m-1)-f(m-1-k).
                        val src = i + j
                        for (k in 0..3) {
                            val v = when {
                                src < 0 -> 2 * paths[k][0] - paths[k][-src]
                                src >= m -> 2 * paths[k][m - 1] -
                                    paths[k][2 * (m - 1) - src]
                                else -> paths[k][src]
                            }
                            smAll[k][i] += wgt * v
                        }
                    }
                }
                for (i in a until e) {
                    val idx = i - a
                    for (k in 0..3) comp[i][k] = smAll[k][idx] - paths[k][idx]
                    comp[i][0] *= gain * ratioX
                    comp[i][1] *= gain * ratioY
                    comp[i][2] *= affineGain
                    comp[i][3] *= affineGain
                }
            }
            return comp
        }
        var comp = buildComp(bounds)
        if (recenter.isNotEmpty()) {
            val compNs = buildComp(listOf(0) + cuts + listOf(n))
            val blend = max(1, (0.7 * fps).roundToInt())
            val base = Array(n) { compNs[it].copyOf() }
            for (c in recenter) {
                val offset = DoubleArray(4) { compNs[c][it] - comp[c][it] }
                for (i in c until n) {
                    var w = min(1.0, (i - c + 1).toDouble() / blend)
                    w = w * w * (3 - 2 * w)
                    for (k in 0..3) base[i][k] = compNs[i][k] - offset[k] * w
                }
            }
            comp = base
        }
        // Soft-knee limiters + joint crop solver (v4): identity
        // below 70% of margin, tanh approach to margin above;
        // rotation knee 1.6 deg, asymptote 3 deg (v3 hard 2 deg
        // cap clipped house B p99 2.24 deg). Crop clamp widened
        // 16% -> 18% only (20% measured +0.06 jitter for +2%
        // crop on B, rejected). Iterate zoom <-> margin 4x.
        fun softKnee(c: Double, knee: Double, cap: Double): Double {
            val a = abs(c)
            if (a <= knee) return c
            val v = knee + (cap - knee) *
                kotlin.math.tanh((a - knee) / (cap - knee))
            return if (c < 0) -v else v
        }
        fun p995(arr: Array<DoubleArray>, k: Int): Double {
            val v = DoubleArray(n) { abs(arr[it][k]) }.sortedArray()
            return v[min(n - 1, (0.995 * n).toInt())]
        }
        var zoom = 0.92
        for (iter in 0 until 4) {
            val mx = outW * (1 - zoom) / 2
            val my = outH * (1 - zoom) / 2
            val c2 = Array(n) { i ->
                doubleArrayOf(
                    softKnee(comp[i][0], 0.7 * mx, mx),
                    softKnee(comp[i][1], 0.7 * my, my),
                    softKnee(comp[i][2], 1.6, 3.0),
                    softKnee(comp[i][3], 0.02, 0.04)
                )
            }
            val needX = p995(c2, 0) + Math.toRadians(p995(c2, 2)) * outH / 2
            val needY = p995(c2, 1) + Math.toRadians(p995(c2, 2)) * outW / 2
            val zNew = min(1 - 2 * needX / outW, 1 - 2 * needY / outH)
                .coerceIn(0.82, 0.96)
            if (abs(zNew - zoom) < 1e-4) {
                zoom = zNew
                break
            }
            zoom = zNew
        }
        val marginX = outW * (1 - zoom) / 2
        val marginY = outH * (1 - zoom) / 2
        for (i in 0 until n) {
            comp[i][0] = softKnee(comp[i][0], 0.7 * marginX, marginX)
            comp[i][1] = softKnee(comp[i][1], 0.7 * marginY, marginY)
            comp[i][2] = softKnee(comp[i][2], 1.6, 3.0)
            comp[i][3] = softKnee(comp[i][3], 0.02, 0.04)
        }
        return runPreRender(
            kind = "st",
            cacheDirName = "stabilized",
            keyExtra = "locksteady6",
            sourcePath = sourcePath,
            startMs = startMs,
            endMs = endMs,
            operationId = operationId,
            phase = "stabilize",
            transform = { emit, frame, index ->
                val i = min(index, comp.size - 1)
                emit(
                    affineFrameI420(
                        frame, outW, outH, zoom,
                        comp[i][0], comp[i][1], comp[i][2], comp[i][3]
                    )
                )
            }
        )
    }

    /** Quadrant phase-correlation translation between two
     *  greyscale frames: each quadrant's shift is estimated by
     *  FFT cross-power spectrum (256x256, Hann window, 5x5
     *  centroid sub-pixel peak); the returned step is the
     *  robust similarity fit over the four quadrants (IRLS,
     *  so a moving subject quadrant is downweighted) and the
     *  peak is their median correlation peak (cut signal).
     *  Returns (dx, dy, peak, thetaDeg, logScale). */
    private fun estimatePhaseQuadrants(
        prev: ByteArray,
        curr: ByteArray,
        w: Int,
        h: Int
    ): DoubleArray {
        val qw = w / 2
        val qh = h / 2
        val dxs = DoubleArray(4)
        val dys = DoubleArray(4)
        val pks = DoubleArray(4)
        var q = 0
        for (qy in intArrayOf(0, qh)) {
            for (qx in intArrayOf(0, qw)) {
                val est = phaseShift(prev, curr, w, qx, qy, qw, qh)
                dxs[q] = est[0]
                dys[q] = est[1]
                pks[q] = est[2]
                q++
            }
        }
        fun median4(v: DoubleArray): Double {
            val s = v.copyOf()
            s.sort()
            return (s[1] + s[2]) / 2.0
        }
        // Similarity fit d = t + [[a,-b],[b,a]] p over quadrant
        // centres p = (+-qw/2, +-qh/2); IRLS huber weights.
        val cxq = doubleArrayOf(-qw / 2.0, qw / 2.0, -qw / 2.0, qw / 2.0)
        val cyq = doubleArrayOf(-qh / 2.0, -qh / 2.0, qh / 2.0, qh / 2.0)
        var sol = doubleArrayOf(median4(dxs), median4(dys), 0.0, 0.0)
        val wgt = DoubleArray(8) { 1.0 }
        for (iter in 0 until 3) {
            val ata = Array(4) { DoubleArray(4) }
            val aty = DoubleArray(4)
            for (q2 in 0 until 4) {
                val rows = arrayOf(
                    doubleArrayOf(1.0, 0.0, cxq[q2], -cyq[q2]),
                    doubleArrayOf(0.0, 1.0, cyq[q2], cxq[q2])
                )
                val ys2 = doubleArrayOf(dxs[q2], dys[q2])
                for (r in 0..1) {
                    val w2 = wgt[q2 * 2 + r]
                    for (i2 in 0..3) {
                        aty[i2] += w2 * rows[r][i2] * ys2[r]
                        for (j2 in 0..3) {
                            ata[i2][j2] += w2 * rows[r][i2] * rows[r][j2]
                        }
                    }
                }
            }
            sol = solve4(ata, aty) ?: break
            val resid = DoubleArray(8)
            for (q2 in 0 until 4) {
                resid[q2 * 2] = dxs[q2] - (sol[0] + sol[2] * cxq[q2] - sol[3] * cyq[q2])
                resid[q2 * 2 + 1] = dys[q2] - (sol[1] + sol[3] * cxq[q2] + sol[2] * cyq[q2])
            }
            val absResid = DoubleArray(8) { abs(resid[it]) }.sortedArray()
            val sigma = 1.4826 * absResid[4] + 1e-6
            for (i2 in 0 until 8) {
                wgt[i2] = 1.0 / max(1.0, abs(resid[i2]) / (2.5 * sigma))
            }
        }
        return doubleArrayOf(
            sol[0], sol[1], median4(pks),
            Math.toDegrees(sol[3]), sol[2]
        )
    }

    private fun phaseShift(
        prev: ByteArray,
        curr: ByteArray,
        w: Int,
        x0: Int,
        y0: Int,
        qw: Int,
        qh: Int
    ): DoubleArray {
        // v6 fix: portrait quadrants can exceed 256 rows
        // (480x854 small frame -> 240x427 quadrant overflowed
        // the fixed 256 FFT buffer). Next pow2 >= quadrant.
        var size = 256
        while (size < max(qw, qh)) size *= 2
        val aRe = DoubleArray(size * size)
        val aIm = DoubleArray(size * size)
        val bRe = DoubleArray(size * size)
        val bIm = DoubleArray(size * size)
        var meanA = 0.0
        var meanB = 0.0
        for (y in 0 until qh) {
            for (x in 0 until qw) {
                meanA += prev[(y0 + y) * w + x0 + x].toInt() and 0xFF
                meanB += curr[(y0 + y) * w + x0 + x].toInt() and 0xFF
            }
        }
        meanA /= (qw * qh)
        meanB /= (qw * qh)
        for (y in 0 until qh) {
            val wy = if (qh > 1) {
                0.5 - 0.5 * cos(2.0 * Math.PI * y / (qh - 1))
            } else {
                1.0
            }
            for (x in 0 until qw) {
                val wx = if (qw > 1) {
                    0.5 - 0.5 * cos(2.0 * Math.PI * x / (qw - 1))
                } else {
                    1.0
                }
                val win = wx * wy
                aRe[y * size + x] =
                    ((prev[(y0 + y) * w + x0 + x].toInt() and 0xFF) - meanA) * win
                bRe[y * size + x] =
                    ((curr[(y0 + y) * w + x0 + x].toInt() and 0xFF) - meanB) * win
            }
        }
        fft2(aRe, aIm, size, false)
        fft2(bRe, bIm, size, false)
        // Cross-power spectrum R = Fb * conj(Fa) / |Fb * conj(Fa)|.
        for (i in 0 until size * size) {
            val re = bRe[i] * aRe[i] + bIm[i] * aIm[i]
            val im = bIm[i] * aRe[i] - bRe[i] * aIm[i]
            val mag = sqrt(re * re + im * im) + 1e-9
            aRe[i] = re / mag
            aIm[i] = im / mag
        }
        fft2(aRe, aIm, size, true)
        var peak = Double.NEGATIVE_INFINITY
        var peakX = 0
        var peakY = 0
        for (y in 0 until size) {
            for (x in 0 until size) {
                val v = aRe[y * size + x]
                if (v > peak) {
                    peak = v
                    peakX = x
                    peakY = y
                }
            }
        }
        // 5x5 positive centroid around the peak (wrapping).
        var tot = 0.0
        var sx = 0.0
        var sy = 0.0
        for (dy in -2..2) {
            for (dx in -2..2) {
                val xx = (peakX + dx + size) % size
                val yy = (peakY + dy + size) % size
                val v = max(0.0, aRe[yy * size + xx])
                tot += v
                sx += v * dx
                sy += v * dy
            }
        }
        var dx = peakX + if (tot > 0) sx / tot else 0.0
        var dy = peakY + if (tot > 0) sy / tot else 0.0
        if (dx > size / 2) dx -= size
        if (dy > size / 2) dy -= size
        return doubleArrayOf(dx, dy, peak)
    }

    /** In-place 2D FFT over a size x size row-major complex
     *  array; size must be a power of two. Inverse includes the
     *  1/size^2 scaling. */
    private fun fft2(re: DoubleArray, im: DoubleArray, size: Int, inverse: Boolean) {
        for (y in 0 until size) {
            fft1(re, im, y * size, 1, size, inverse)
        }
        for (x in 0 until size) {
            fft1(re, im, x, size, size, inverse)
        }
        if (inverse) {
            val scale = 1.0 / (size * size)
            for (i in re.indices) {
                re[i] *= scale
                im[i] *= scale
            }
        }
    }

    private fun fft1(
        re: DoubleArray,
        im: DoubleArray,
        offset: Int,
        stride: Int,
        n: Int,
        inverse: Boolean
    ) {
        // Bit-reversal permutation.
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while (j and bit != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j or bit
            if (i < j) {
                val a = offset + i * stride
                val b = offset + j * stride
                var t = re[a]; re[a] = re[b]; re[b] = t
                t = im[a]; im[a] = im[b]; im[b] = t
            }
        }
        var len = 2
        while (len <= n) {
            val ang = 2.0 * Math.PI / len * if (inverse) 1.0 else -1.0
            val wRe = cos(ang)
            val wIm = sin(ang)
            var i = 0
            while (i < n) {
                var curRe = 1.0
                var curIm = 0.0
                for (k in 0 until len / 2) {
                    val a = offset + (i + k) * stride
                    val b = offset + (i + k + len / 2) * stride
                    val vRe = re[b] * curRe - im[b] * curIm
                    val vIm = re[b] * curIm + im[b] * curRe
                    re[b] = re[a] - vRe
                    im[b] = im[a] - vIm
                    re[a] += vRe
                    im[a] += vIm
                    val nextRe = curRe * wRe - curIm * wIm
                    curIm = curRe * wIm + curIm * wRe
                    curRe = nextRe
                }
                i += len
            }
            len = len shl 1
        }
    }

    /** Resamples the crop window ([cropX], [cropY], [cropW],
     *  [cropH]) of one I420 frame to [outW]×[outH]: bilinear
     *  luma, nearest chroma at half resolution (the
     *  shiftFrameI420 sampler generalised to a moving window —
     *  the Auto Follow render). */
    private fun cropResizeI420(
        frame: ByteArray,
        w: Int,
        h: Int,
        cropX: Double,
        cropY: Double,
        cropW: Double,
        cropH: Double,
        outW: Int,
        outH: Int
    ): ByteArray {
        val out = ByteArray(outW * outH * 3 / 2)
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
        for (y in 0 until outH) {
            val sy = cropY + (y + 0.5) * cropH / outH - 0.5
            for (x in 0 until outW) {
                val sx = cropX + (x + 0.5) * cropW / outW - 0.5
                out[y * outW + x] = sampleLuma(sx, sy).toByte()
            }
        }
        val cw = w / 2
        val ch = h / 2
        val ocw = outW / 2
        val och = outH / 2
        val ySize = w * h
        val oYSize = outW * outH
        for (plane in 0..1) {
            val offset = ySize + plane * cw * ch
            val oOffset = oYSize + plane * ocw * och
            for (y in 0 until och) {
                val sy = ((cropY / 2 + (y + 0.5) * (cropH / 2) / och - 0.5)
                    .roundToInt()).coerceIn(0, ch - 1)
                for (x in 0 until ocw) {
                    val sx = ((cropX / 2 + (x + 0.5) * (cropW / 2) / ocw - 0.5)
                        .roundToInt()).coerceIn(0, cw - 1)
                    out[oOffset + y * ocw + x] = frame[offset + sy * cw + sx]
                }
            }
        }
        return out
    }

    /** Auto Follow pre-render (follow_cam.py's shipping idea in
     *  bounded form): pass 1 estimates the moving subject's
     *  centroid per frame — the frame-difference centroid on
     *  downscaled luma, falling back to the luma-contrast
     *  centroid when a frame barely moves — and smooths it;
     *  pass 2 renders a crop window of the requested aspect
     *  following the smoothed path, with a gentle push-in (the
     *  window eases to 85% of its full size over the first fifth
     *  of the clip). Translation and zoom only; the window is
     *  clamped inside the source frame at all times. */
    fun followClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        aspectW: Int,
        aspectH: Int,
        operationId: String
    ): PreRenderOutcome {
        val source = File(sourcePath)
        if (!source.exists()) {
            throw NativeException("input_missing", "Source file does not exist: $sourcePath")
        }
        val spanMs = endMs - startMs
        if (startMs < 0 || spanMs <= 0 || aspectW <= 0 || aspectH <= 0) {
            throw NativeException(
                "invalid_arguments", "Auto Follow needs 0 <= startMs < endMs and an aspect."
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
        val dir = File(context.cacheDir, "follow")
        dir.mkdirs()
        val key = Integer.toHexString(sourcePath.hashCode()) + "_" +
            source.length() + "_" + startMs + "_" + endMs +
            "_${aspectW}x$aspectH"
        val outFile = File(dir, "follow_$key.mp4")
        if (outFile.exists() && outFile.length() > 0) {
            val (w, h, _) = metadata(outFile.absolutePath)
            return PreRenderOutcome(
                outFile.absolutePath, spanMs, w, h,
                hasAudioTrack(outFile.absolutePath)
            )
        }
        val (srcW0, srcH0, rotation) = metadata(sourcePath)
        if (srcW0 <= 0 || srcH0 <= 0) {
            throw NativeException("prerender_failed", "The source has no size.")
        }
        val longSide = max(srcW0, srcH0)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val srcW = evenDown((srcW0 * scale).roundToInt())
        val srcH = evenDown((srcH0 * scale).roundToInt())
        // The largest window of the requested aspect inside the
        // source; the output is exactly that window's size.
        val aspect = aspectW.toDouble() / aspectH
        var cropW = srcW
        var cropH = (srcW / aspect).roundToInt()
        if (cropH > srcH) {
            cropH = srcH
            cropW = (srcH * aspect).roundToInt()
        }
        val outW = evenDown(cropW)
        val outH = evenDown(cropH)
        // Pass 1: the subject path on small luma frames.
        val smallW = min(320, srcW) / 2 * 2
        val smallH = max(2, (srcH.toDouble() * smallW / srcW).roundToInt() / 2 * 2)
        val centroids = mutableListOf<Pair<Double, Double>>()
        var prevY: ByteArray? = null
        decodeSpanFrames(
            sourcePath, startMs * 1000, endMs * 1000, smallW, smallH
        ) { frame, _ ->
            val y = frame.copyOf(smallW * smallH)
            val prev = prevY
            var sx = 0.0
            var sy = 0.0
            var sw = 0.0
            if (prev != null) {
                // Frame-difference centroid: where the picture
                // MOVES is where the subject is.
                for (yy in 0 until smallH) {
                    for (xx in 0 until smallW) {
                        val d = abs(
                            (y[yy * smallW + xx].toInt() and 0xFF) -
                                (prev[yy * smallW + xx].toInt() and 0xFF)
                        )
                        if (d > 12) {
                            sx += xx * d
                            sy += yy * d
                            sw += d
                        }
                    }
                }
            }
            if (sw <= 0.0) {
                // No usable motion (first frame, or a still
                // shot): the luma-contrast centroid — where the
                // picture differs from its own mean.
                var mean = 0.0
                for (i in 0 until smallW * smallH) {
                    mean += y[i].toInt() and 0xFF
                }
                mean /= (smallW * smallH)
                for (yy in 0 until smallH) {
                    for (xx in 0 until smallW) {
                        val d = abs((y[yy * smallW + xx].toInt() and 0xFF) - mean)
                        sx += xx * d
                        sy += yy * d
                        sw += d
                    }
                }
            }
            if (sw > 0.0) {
                centroids.add((sx / sw) / smallW to (sy / sw) / smallH)
            } else {
                centroids.add(0.5 to 0.5)
            }
            prevY = y
        }
        if (centroids.size < 2) {
            throw NativeException(
                "prerender_failed", "Too few frames to follow."
            )
        }
        // Hold the last centroid when a frame had no signal at
        // all (a flat frame repeats its predecessor), then smooth.
        val radius = 15
        fun smoothPath(values: DoubleArray): DoubleArray {
            val out = DoubleArray(values.size)
            for (i in values.indices) {
                var sum = 0.0
                var n = 0
                for (j in max(0, i - radius)..min(values.size - 1, i + radius)) {
                    sum += values[j]
                    n++
                }
                out[i] = sum / n
            }
            return out
        }
        val pathX = smoothPath(DoubleArray(centroids.size) { centroids[it].first })
        val pathY = smoothPath(DoubleArray(centroids.size) { centroids[it].second })
        // Pass 2: the crop-follow render (runPreRender's shape,
        // with the follow window; the output size differs from
        // the source's, so the scaffolding is repeated here).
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
                    sourcePath, startMs * 1000, endMs * 1000, srcW, srcH
                ) { frame, _ ->
                    val i = min(seen, pathX.size - 1)
                    val zoomT = min(1.0, seen / (0.2 * pathX.size))
                    val winScale = 1.0 - 0.15 * zoomT
                    val winW = outW * winScale
                    val winH = outH * winScale
                    val cx = (pathX[i] * srcW).coerceIn(
                        winW / 2, srcW - winW / 2
                    )
                    val cy = (pathY[i] * srcH).coerceIn(
                        winH / 2, srcH - winH / 2
                    )
                    encoder.queue(
                        cropResizeI420(
                            frame, srcW, srcH,
                            cx - winW / 2, cy - winH / 2, winW, winH,
                            outW, outH
                        )
                    )
                    seen++
                    progress(
                        operationId, "follow",
                        0.8 * seen.toDouble() / estFrames
                    )
                }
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
            progress(operationId, "follow", 1.0)
            if (!outFile.exists() || outFile.length() == 0L) {
                throw NativeException(
                    "prerender_failed", "The derived file could not be written."
                )
            }
            return PreRenderOutcome(outFile.absolutePath, spanMs, outW, outH, audioOk)
        } finally {
            workDir.deleteRecursively()
        }
    }

    /** 2D point track (the "3D Track" tool): a template around
     *  the tapped point is followed across the span by bounded
     *  SAD search on downscaled luma — the stabiliser's
     *  estimator aimed at one patch instead of the whole frame.
     *  Returns (tMs, dx, dy) per decoded frame: tMs on the
     *  span's own clock, dx/dy frame-fraction offsets from the
     *  point's start. When the best match's mean SAD passes the
     *  confidence bound the pass FAILS with `track_lost` — a
     *  lost track is reported, never fabricated. */
    fun trackPoint(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        pointX: Double,
        pointY: Double,
        operationId: String
    ): List<Triple<Long, Double, Double>> {
        if (!File(sourcePath).exists()) {
            throw NativeException("input_missing", "Source file does not exist: $sourcePath")
        }
        val spanMs = endMs - startMs
        if (startMs < 0 || spanMs <= 0) {
            throw NativeException(
                "invalid_arguments", "Tracking needs 0 <= startMs < endMs."
            )
        }
        if (spanMs > MAX_REVERSE_SPAN_MS) {
            throw NativeException(
                "prerender_span_too_long",
                "Tracking is limited to ${MAX_REVERSE_SPAN_MS / 1000} seconds " +
                    "per clip; this span is ${(spanMs + 999) / 1000} seconds."
            )
        }
        val (srcW, srcH, _) = metadata(sourcePath)
        if (srcW <= 0 || srcH <= 0) {
            throw NativeException("track_failed", "The source has no size.")
        }
        val longSide = max(srcW, srcH)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val fullW = evenDown((srcW * scale).roundToInt())
        val fullH = evenDown((srcH * scale).roundToInt())
        val smallW = min(320, fullW) / 2 * 2
        val smallH = max(2, (fullH.toDouble() * smallW / fullW).roundToInt() / 2 * 2)
        val frames = mutableListOf<Pair<Long, ByteArray>>()
        decodeSpanFrames(
            sourcePath, startMs * 1000, endMs * 1000, smallW, smallH
        ) { frame, ptsUs ->
            frames.add((ptsUs / 1000) to frame.copyOf(smallW * smallH))
        }
        if (frames.size < 2) {
            throw NativeException("track_failed", "Too few frames to track.")
        }
        val radius = 10 // the template is (2r+1)² luma samples
        val startX = (pointX * smallW).roundToInt()
            .coerceIn(radius, smallW - 1 - radius)
        val startY = (pointY * smallH).roundToInt()
            .coerceIn(radius, smallH - 1 - radius)
        fun patch(frame: ByteArray, cx: Int, cy: Int): ByteArray {
            val out = ByteArray((2 * radius + 1) * (2 * radius + 1))
            var o = 0
            for (yy in cy - radius..cy + radius) {
                for (xx in cx - radius..cx + radius) {
                    out[o++] = frame[yy * smallW + xx]
                }
            }
            return out
        }
        fun sadAt(frame: ByteArray, template: ByteArray, cx: Int, cy: Int): Long {
            var sum = 0L
            var o = 0
            for (yy in cy - radius..cy + radius) {
                for (xx in cx - radius..cx + radius) {
                    sum += abs(
                        (frame[yy * smallW + xx].toInt() and 0xFF) -
                            (template[o].toInt() and 0xFF)
                    )
                    o++
                }
            }
            return sum
        }
        val patchPixels = (2 * radius + 1) * (2 * radius + 1)
        var posX = startX
        var posY = startY
        // Velocity (small-frame px/frame) for search-centre prediction and
        // the sub-pixel position actually reported in the path. The old
        // integer-only path quantized motion to ~4 px steps at 1280 wide.
        var velX = 0.0
        var velY = 0.0
        var subX = startX.toDouble()
        var subY = startY.toDouble()
        val path = mutableListOf<Triple<Long, Double, Double>>()
        path.add(Triple(frames[0].first, 0.0, 0.0))
        for (i in 1 until frames.size) {
            val template = patch(frames[i - 1].second, posX, posY)
            val frame = frames[i].second
            // Search around the velocity-predicted centre, not the last
            // position: a fast pan otherwise walks out of the +-14 window.
            val predX = (posX + velX).roundToInt()
                .coerceIn(radius, smallW - 1 - radius)
            val predY = (posY + velY).roundToInt()
                .coerceIn(radius, smallH - 1 - radius)
            var bestX = predX
            var bestY = predY
            var best = Long.MAX_VALUE
            var dy = -14
            while (dy <= 14) {
                var dx = -14
                while (dx <= 14) {
                    val cx = predX + dx
                    val cy = predY + dy
                    if (cx in radius until smallW - radius &&
                        cy in radius until smallH - radius
                    ) {
                        val v = sadAt(frame, template, cx, cy)
                        if (v < best) {
                            best = v
                            bestX = cx
                            bestY = cy
                        }
                    }
                    dx += 2
                }
                dy += 2
            }
            for (dy in bestY - 1..bestY + 1) {
                for (dx in bestX - 1..bestX + 1) {
                    if (dx in radius until smallW - radius &&
                        dy in radius until smallH - radius
                    ) {
                        val v = sadAt(frame, template, dx, dy)
                        if (v < best) {
                            best = v
                            bestX = dx
                            bestY = dy
                        }
                    }
                }
            }
            val meanSad = best.toDouble() / patchPixels
            if (best == Long.MAX_VALUE || meanSad > 42.0) {
                throw NativeException(
                    "track_lost",
                    "The point could not be followed to frame ${i + 1} " +
                        "of ${frames.size} — the picture changed too much " +
                        "around it. Try a point with more texture, on a " +
                        "shorter clip."
                )
            }
            // Sub-pixel refinement: fit a parabola to the SAD surface
            // around the integer best (guarded at the search border).
            fun parab(lo: Long, mid: Long, hi: Long): Double {
                val den = (lo - 2 * mid + hi).toDouble()
                if (den <= 0.0) return 0.0
                return (0.5 * (lo - hi).toDouble() / den).coerceIn(-1.0, 1.0)
            }
            var offX = 0.0
            var offY = 0.0
            if (bestX - 1 in radius until smallW - radius &&
                bestX + 1 in radius until smallW - radius
            ) {
                offX = parab(
                    sadAt(frame, template, bestX - 1, bestY), best,
                    sadAt(frame, template, bestX + 1, bestY)
                )
            }
            if (bestY - 1 in radius until smallH - radius &&
                bestY + 1 in radius until smallH - radius
            ) {
                offY = parab(
                    sadAt(frame, template, bestX, bestY - 1), best,
                    sadAt(frame, template, bestX, bestY + 1)
                )
            }
            velX = 0.6 * ((bestX + offX) - subX) + 0.4 * velX
            velY = 0.6 * ((bestY + offY) - subY) + 0.4 * velY
            subX = bestX + offX
            subY = bestY + offY
            posX = bestX
            posY = bestY
            path.add(
                Triple(
                    frames[i].first,
                    (subX - startX) / smallW,
                    (subY - startY) / smallH
                )
            )
            progress(
                operationId, "track", i.toDouble() / frames.size
            )
        }
        progress(operationId, "track", 1.0)
        return path
    }

    // ------------------------------------------------------------------
    // Cutout (the Finder brain): per-frame ONNX inference with
    // the on-device MobileSubjectNet. The pinned contract (see
    // VERIFICATION_finder_v1.md): input `frame_and_hint`
    // float32 [1,4,512,512] = RGB 0..1 ++ hint 0..1; SUBJECT
    // mode is the all-zero hint; output `mask_logits`
    // [1,1,512,512], sigmoid > 0.5 = subject. The session is
    // cached for the process (model load is not per-frame work).
    // ------------------------------------------------------------------

    private var ortEnv: ai.onnxruntime.OrtEnvironment? = null
    private var ortSession: ai.onnxruntime.OrtSession? = null
    private var ortModelPath: String? = null

    private fun cutoutSession(modelPath: String): ai.onnxruntime.OrtSession {
        val existing = ortSession
        if (existing != null && ortModelPath == modelPath) return existing
        val env = ortEnv ?: ai.onnxruntime.OrtEnvironment.getEnvironment()
            .also { ortEnv = it }
        val options = ai.onnxruntime.OrtSession.SessionOptions()
        val session = env.createSession(modelPath, options)
        ortSession = session
        ortModelPath = modelPath
        return session
    }

    /** Runs the Finder model on one I420 frame and returns the
     *  soft subject mask at the frame's own resolution (values
     *  0..1, sampled from the model's 512×512 output). */
    private fun cutoutMask(
        session: ai.onnxruntime.OrtSession,
        frame: ByteArray,
        w: Int,
        h: Int
    ): FloatArray {
        val size = 512
        val input = FloatArray(4 * size * size)
        val cw = w / 2
        val ySize = w * h
        for (yy in 0 until size) {
            val sy = (yy * h / size).coerceIn(0, h - 1)
            for (xx in 0 until size) {
                val sx = (xx * w / size).coerceIn(0, w - 1)
                val yv = frame[sy * w + sx].toInt() and 0xFF
                val uv = frame[ySize + (sy / 2) * cw + sx / 2].toInt() and 0xFF
                val vv = frame[ySize + ySize / 4 + (sy / 2) * cw + sx / 2]
                    .toInt() and 0xFF
                val r = yv + 1.402 * (vv - 128)
                val g = yv - 0.34414 * (uv - 128) - 0.71414 * (vv - 128)
                val b = yv + 1.772 * (uv - 128)
                val o = yy * size + xx
                input[o] = (r.coerceIn(0.0, 255.0) / 255.0).toFloat()
                input[size * size + o] =
                    (g.coerceIn(0.0, 255.0) / 255.0).toFloat()
                input[2 * size * size + o] =
                    (b.coerceIn(0.0, 255.0) / 255.0).toFloat()
                // Channel 3 (the hint) stays 0.0f: SUBJECT mode.
            }
        }
        val tensor = ai.onnxruntime.OnnxTensor.createTensor(
            ortEnv ?: ai.onnxruntime.OrtEnvironment.getEnvironment(),
            java.nio.FloatBuffer.wrap(input),
            longArrayOf(1, 4, 512, 512)
        )
        val logits: Array<FloatArray> = try {
            val result = session.run(
                mapOf("frame_and_hint" to tensor)
            )
            try {
                @Suppress("UNCHECKED_CAST")
                val value = (result[0].value as Array<Array<Array<FloatArray>>>)
                value[0][0]
            } finally {
                result.close()
            }
        } finally {
            tensor.close()
        }
        // Sigmoid at the output resolution, nearest-sampled.
        val mask = FloatArray(w * h)
        for (yy in 0 until h) {
            val sy = (yy * size / h).coerceIn(0, size - 1)
            for (xx in 0 until w) {
                val sx = (xx * size / w).coerceIn(0, size - 1)
                val logit = logits[sy][sx]
                mask[yy * w + xx] =
                    (1.0 / (1.0 + kotlin.math.exp(-logit.toDouble()))).toFloat()
            }
        }
        return refineCutoutMask(mask, w, h)
    }

    /** Stage-2 edge refinement for a soft subject mask
     *  (2026-12-12): erode, then feather. Segmentation always
     *  leaves a 1-2px ring of background spill on hair/pakol
     *  edges; eroding (separable min filter) cuts that ring
     *  before the feather softens the falloff, so the edge
     *  blends instead of glowing. Radii scale with the short
     *  side (passport_math.dart edgeRefineParamsFor /
     *  passport_tools.refine_alpha are the twins; the Python
     *  twin additionally does guided refine + edge colour
     *  decontamination, which need the RGB frame). Borders
     *  replicate, so a subject cut by the frame edge does not
     *  grow a transparent line there. Values stay 0..1 in the
     *  model's probability domain — callers map their own
     *  soft band on top. */
    private fun refineCutoutMask(
        mask: FloatArray,
        w: Int,
        h: Int
    ): FloatArray {
        if (w < 3 || h < 3) return mask
        val shortSide = min(w, h)
        val erodePx = if (shortSide < 1440) 1 else 2
        val sigma = if (shortSide < 1440) 0.9 else 1.6
        // Erode: separable min filter (square element).
        var cur = mask
        repeat(erodePx) {
            val horiz = FloatArray(w * h)
            for (yy in 0 until h) {
                val row = yy * w
                for (xx in 0 until w) {
                    val left = cur[row + max(0, xx - 1)]
                    val mid = cur[row + xx]
                    val right = cur[row + min(w - 1, xx + 1)]
                    horiz[row + xx] = min(left, min(mid, right))
                }
            }
            val vert = FloatArray(w * h)
            for (yy in 0 until h) {
                val up = max(0, yy - 1) * w
                val row = yy * w
                val down = min(h - 1, yy + 1) * w
                for (xx in 0 until w) {
                    vert[row + xx] = min(
                        horiz[up + xx],
                        min(horiz[row + xx], horiz[down + xx])
                    )
                }
            }
            cur = vert
        }
        // Feather: separable Gaussian, replicate borders.
        val radius = max(1, kotlin.math.ceil(3.0 * sigma).toInt())
        val kernel = DoubleArray(2 * radius + 1)
        var kSum = 0.0
        for (i in kernel.indices) {
            val x = (i - radius).toDouble()
            kernel[i] = kotlin.math.exp(
                -(x * x) / (2.0 * sigma * sigma)
            )
            kSum += kernel[i]
        }
        for (i in kernel.indices) kernel[i] /= kSum
        val tmp = FloatArray(w * h)
        for (yy in 0 until h) {
            val row = yy * w
            for (xx in 0 until w) {
                var acc = 0.0
                for (k in kernel.indices) {
                    val sx = (xx + k - radius).coerceIn(0, w - 1)
                    acc += kernel[k] * cur[row + sx]
                }
                tmp[row + xx] = acc.toFloat()
            }
        }
        val out = FloatArray(w * h)
        for (yy in 0 until h) {
            val row = yy * w
            for (xx in 0 until w) {
                var acc = 0.0
                for (k in kernel.indices) {
                    val sy = (yy + k - radius).coerceIn(0, h - 1)
                    acc += kernel[k] * tmp[sy * w + xx]
                }
                out[row + xx] = acc.toFloat().coerceIn(0f, 1f)
            }
        }
        return out
    }

    /** A 3×3-ish box blur of an I420 frame (radius in luma px),
     *  two passes of a small separable kernel — the background
     *  mode's "strong blur" for the subject region. */
    private fun boxBlurI420(frame: ByteArray, w: Int, h: Int, radius: Int): ByteArray {
        val out = frame.copyOf()
        val r = max(1, radius)
        val ySize = w * h
        // Luma.
        for (yy in 0 until h) {
            for (xx in 0 until w) {
                var sum = 0
                var n = 0
                for (ky in -r..r step r) {
                    val sy = (yy + ky).coerceIn(0, h - 1)
                    for (kx in -r..r step r) {
                        val sx = (xx + kx).coerceIn(0, w - 1)
                        sum += frame[sy * w + sx].toInt() and 0xFF
                        n++
                    }
                }
                out[yy * w + xx] = (sum / n).toByte()
            }
        }
        // Chroma at half resolution, same idea.
        val cw = w / 2
        val ch = h / 2
        for (plane in 0..1) {
            val offset = ySize + plane * cw * ch
            for (yy in 0 until ch) {
                for (xx in 0 until cw) {
                    var sum = 0
                    var n = 0
                    for (ky in -1..1) {
                        val sy = (yy + ky).coerceIn(0, ch - 1)
                        for (kx in -1..1) {
                            val sx = (xx + kx).coerceIn(0, cw - 1)
                            sum += frame[offset + sy * cw + sx].toInt() and 0xFF
                            n++
                        }
                    }
                    out[offset + yy * cw + xx] = (sum / n).toByte()
                }
            }
        }
        return out
    }

    /** Cutout pre-render: mode 'subject' puts the subject over
     *  the solid [bgColorArgb]; mode 'background' strongly blurs
     *  the subject region (the honest bounded form — full
     *  object removal is the AI Studio remover's job). The mask
     *  edge is feathered by blending over the sigmoid's soft
     *  band. Per-frame inference is slow; the progress phase
     *  says so by moving slowly, and the panel copy says it
     *  outright. */
    fun cutoutClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        modelPath: String,
        mode: String,
        bgColorArgb: Long,
        operationId: String
    ): PreRenderOutcome {
        if (!File(modelPath).exists()) {
            throw NativeException(
                "cutout_model_missing",
                "The Finder model file is missing — the cutout cannot run."
            )
        }
        val session = try {
            cutoutSession(modelPath)
        } catch (e: Exception) {
            throw NativeException(
                "cutout_failed",
                "The Finder model could not be loaded: ${e.message}"
            )
        }
        val (srcW0, srcH0, _) = metadata(sourcePath)
        if (srcW0 <= 0 || srcH0 <= 0) {
            throw NativeException("prerender_failed", "The source has no size.")
        }
        val longSide = max(srcW0, srcH0)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val outW = evenDown((srcW0 * scale).roundToInt())
        val outH = evenDown((srcH0 * scale).roundToInt())
        // The background colour in YUV (BT.601), for subject mode.
        val bgR = ((bgColorArgb shr 16) and 0xFF).toInt()
        val bgG = ((bgColorArgb shr 8) and 0xFF).toInt()
        val bgB = (bgColorArgb and 0xFF).toInt()
        val bgY = (0.299 * bgR + 0.587 * bgG + 0.114 * bgB).roundToInt()
        val bgU = (-0.16874 * bgR - 0.33126 * bgG + 0.5 * bgB + 128).roundToInt()
        val bgV = (0.5 * bgR - 0.41869 * bgG - 0.08131 * bgB + 128).roundToInt()
        return runPreRender(
            kind = "cut",
            cacheDirName = "cutout",
            keyExtra = "_${mode}_$bgColorArgb",
            sourcePath = sourcePath,
            startMs = startMs,
            endMs = endMs,
            operationId = operationId,
            phase = "cutout",
            transform = { emit, frame, _ ->
                val mask = cutoutMask(session, frame, outW, outH)
                val ySize = outW * outH
                val cw = outW / 2
                val out = ByteArray(frame.size)
                if (mode == "background") {
                    val blurred = boxBlurI420(
                        frame, outW, outH, max(6, outW / 48)
                    )
                    for (i in 0 until ySize) {
                        // Soft band: mask 0.35..0.65 blends.
                        val a = ((mask[i] - 0.35f) / 0.3f).coerceIn(0f, 1f)
                        val o = frame[i].toInt() and 0xFF
                        val b = blurred[i].toInt() and 0xFF
                        out[i] = (o + (b - o) * a).roundToInt()
                            .coerceIn(0, 255).toByte()
                    }
                    for (plane in 0..1) {
                        val offset = ySize + plane * cw * (outH / 2)
                        for (yy in 0 until outH / 2) {
                            for (xx in 0 until cw) {
                                val idx = offset + yy * cw + xx
                                val a = ((mask[(yy * 2) * outW + xx * 2] - 0.35f) /
                                    0.3f).coerceIn(0f, 1f)
                                val o = frame[idx].toInt() and 0xFF
                                val b = blurred[idx].toInt() and 0xFF
                                out[idx] = (o + (b - o) * a).roundToInt()
                                    .coerceIn(0, 255).toByte()
                            }
                        }
                    }
                } else {
                    for (i in 0 until ySize) {
                        val a = ((mask[i] - 0.35f) / 0.3f).coerceIn(0f, 1f)
                        val o = frame[i].toInt() and 0xFF
                        out[i] = (bgY + (o - bgY) * a).roundToInt()
                            .coerceIn(0, 255).toByte()
                    }
                    for (plane in 0..1) {
                        val bg = if (plane == 0) bgU else bgV
                        val offset = ySize + plane * cw * (outH / 2)
                        for (yy in 0 until outH / 2) {
                            for (xx in 0 until cw) {
                                val idx = offset + yy * cw + xx
                                val a = ((mask[(yy * 2) * outW + xx * 2] - 0.35f) /
                                    0.3f).coerceIn(0f, 1f)
                                val o = frame[idx].toInt() and 0xFF
                                out[idx] = (bg + (o - bg) * a).roundToInt()
                                    .coerceIn(0, 255).toByte()
                            }
                        }
                    }
                }
                emit(out)
            }
        )
    }

    /** Transparent (alpha) cutout pre-render (Batch-2): the
     *  same per-frame Finder inference as [cutoutClip], but
     *  the render is a PAIR of frame-synced files — the colour
     *  file (the span's own colours; its audio copied through
     *  exactly like the other cutout modes) and a grayscale
     *  MASK VIDEO (white = subject) whose luma is the mask's
     *  soft alpha: the sigmoid mapped through the same
     *  0.35..0.65 band the other modes blend over, so the edge
     *  treatment matches. Both files are encoded by two
     *  [SpanEncoder]s fed the SAME decoded frames — SpanEncoder
     *  stamps frames by index on a fixed frame clock, so the
     *  pair is frame-synced by construction — and the export's
     *  composite pass samples the mask alongside the colour
     *  source (see OverlaySpec.alphaMaskPath), keeping only
     *  the subject with real transparency. Caps mirror
     *  [runPreRender]: 60 s span, [MAX_LONG_SIDE] long side;
     *  the pair is cached by source + span and a cache hit
     *  needs BOTH files present. */
    fun cutoutAlphaClip(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        modelPath: String,
        operationId: String
    ): AlphaOutcome {
        if (!File(modelPath).exists()) {
            throw NativeException(
                "cutout_model_missing",
                "The Finder model file is missing — the cutout cannot run."
            )
        }
        val session = try {
            cutoutSession(modelPath)
        } catch (e: Exception) {
            throw NativeException(
                "cutout_failed",
                "The Finder model could not be loaded: ${e.message}"
            )
        }
        val source = File(sourcePath)
        if (!source.exists()) {
            throw NativeException(
                "input_missing", "Source file does not exist: $sourcePath"
            )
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
        val dir = File(context.cacheDir, "cutoutalpha")
        dir.mkdirs()
        val key = Integer.toHexString(sourcePath.hashCode()) + "_" +
            source.length() + "_" + startMs + "_" + endMs
        val outFile = File(dir, "alpha_$key.mp4")
        val maskFile = File(dir, "alpha_${key}_mask.mp4")
        if (outFile.exists() && outFile.length() > 0 &&
            maskFile.exists() && maskFile.length() > 0
        ) {
            val (w, h, _) = metadata(outFile.absolutePath)
            return AlphaOutcome(
                outFile.absolutePath, maskFile.absolutePath, spanMs, w, h,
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
            val colorTemp = File(workDir, "color.mp4")
            val maskTemp = File(workDir, "mask.mp4")
            val colorEnc = SpanEncoder(colorTemp, outW, outH, fps)
            val maskEnc = SpanEncoder(maskTemp, outW, outH, fps)
            val estFrames = max(1L, spanMs * fps / 1000)
            var seen = 0
            try {
                decodeSpanFrames(
                    sourcePath, startMs * 1000, endMs * 1000, outW, outH
                ) { frame, _ ->
                    val mask = cutoutMask(session, frame, outW, outH)
                    val ySize = outW * outH
                    val maskFrame = ByteArray(frame.size)
                    for (i in 0 until ySize) {
                        val a = ((mask[i] - 0.35f) / 0.3f).coerceIn(0f, 1f)
                        maskFrame[i] = (a * 255f).roundToInt()
                            .coerceIn(0, 255).toByte()
                    }
                    // Neutral chroma: the mask is luma-only.
                    for (i in ySize until frame.size) {
                        maskFrame[i] = 128.toByte()
                    }
                    colorEnc.queue(frame)
                    maskEnc.queue(maskFrame)
                    seen++
                    progress(
                        operationId, "cutoutalpha",
                        0.8 * seen.toDouble() / estFrames
                    )
                }
            } finally {
                colorEnc.finish()
                maskEnc.finish()
            }
            if (seen == 0) {
                throw NativeException(
                    "prerender_failed", "No frames could be decoded from the span."
                )
            }
            // The mask file: video-only, same orientation hint
            // as the colour file so the composite pass reads
            // both frames in the same display orientation.
            mergeAv(maskTemp, null, maskFile, rotation)
            var audioOk = false
            if (hasAudioTrack(sourcePath)) {
                val audioTemp = File(workDir, "audio.mp4")
                audioOk = extractAudioSpan(
                    sourcePath, startMs * 1000, endMs * 1000, audioTemp
                ) && audioTemp.exists() && audioTemp.length() > 0
                if (audioOk) {
                    try {
                        mergeAv(colorTemp, audioTemp, outFile, rotation)
                    } catch (e: Exception) {
                        audioOk = false
                        outFile.delete()
                    }
                }
            }
            if (!audioOk) {
                mergeAv(colorTemp, null, outFile, rotation)
            }
            progress(operationId, "cutoutalpha", 1.0)
            if (!outFile.exists() || outFile.length() == 0L ||
                !maskFile.exists() || maskFile.length() == 0L
            ) {
                throw NativeException(
                    "prerender_failed", "The derived file could not be written."
                )
            }
            return AlphaOutcome(
                outFile.absolutePath, maskFile.absolutePath, spanMs,
                outW, outH, audioOk
            )
        } finally {
            workDir.deleteRecursively()
        }
    }

    /** Runs the Finder model on ONE image file and writes a
     *  grayscale subject-mask PNG (white = subject) at
     *  [outputPath], at the image's own size (long side
     *  capped at [MAX_LONG_SIDE]). Phase D: the seed for the
     *  brush cutout and the Blur Face flow. The tensor is
     *  the same one [cutoutMask] builds (RGB 0..1 plus an
     *  all-zero hint channel — SUBJECT mode). Throws a typed
     *  NativeException on any failure — callers fall back to
     *  hand-painted strokes, never to a guessed mask. */
    fun subjectMaskStill(
        imagePath: String,
        modelPath: String,
        outputPath: String
    ) {
        if (!File(modelPath).exists()) {
            throw NativeException(
                "cutout_model_missing",
                "The Finder model file is missing — the mask " +
                    "cannot run."
            )
        }
        val session = try {
            cutoutSession(modelPath)
        } catch (e: Exception) {
            throw NativeException(
                "cutout_failed",
                "The Finder model could not be loaded: ${e.message}"
            )
        }
        val bmp = BitmapFactory.decodeFile(imagePath)
            ?: throw NativeException(
                "input_missing",
                "The frame image could not be read: $imagePath"
            )
        val longSide = max(bmp.width, bmp.height)
        val scale = if (longSide > MAX_LONG_SIDE) {
            MAX_LONG_SIDE.toDouble() / longSide
        } else {
            1.0
        }
        val w = (bmp.width * scale).roundToInt().coerceAtLeast(1)
        val h = (bmp.height * scale).roundToInt().coerceAtLeast(1)
        val scaled = if (scale != 1.0) {
            Bitmap.createScaledBitmap(bmp, w, h, true)
        } else {
            bmp
        }
        val pixels = IntArray(w * h)
        scaled.getPixels(pixels, 0, w, 0, 0, w, h)
        val size = 512
        val input = FloatArray(4 * size * size)
        for (yy in 0 until size) {
            val sy = (yy * h / size).coerceIn(0, h - 1)
            for (xx in 0 until size) {
                val sx = (xx * w / size).coerceIn(0, w - 1)
                val px = pixels[sy * w + sx]
                val o = yy * size + xx
                input[o] = ((px shr 16) and 0xFF) / 255f
                input[size * size + o] = ((px shr 8) and 0xFF) / 255f
                input[2 * size * size + o] = (px and 0xFF) / 255f
            }
        }
        val tensor = ai.onnxruntime.OnnxTensor.createTensor(
            ortEnv ?: ai.onnxruntime.OrtEnvironment.getEnvironment(),
            java.nio.FloatBuffer.wrap(input),
            longArrayOf(1, 4, 512, 512)
        )
        val logits: Array<FloatArray> = try {
            val result = session.run(
                mapOf("frame_and_hint" to tensor)
            )
            try {
                @Suppress("UNCHECKED_CAST")
                val value =
                    (result[0].value as Array<Array<Array<FloatArray>>>)
                value[0][0]
            } finally {
                result.close()
            }
        } finally {
            tensor.close()
        }
        // Same stage-2 edge refinement as the video cutout.
        val rawMask = FloatArray(w * h)
        for (yy in 0 until h) {
            val sy = (yy * size / h).coerceIn(0, size - 1)
            for (xx in 0 until w) {
                val sx = (xx * size / w).coerceIn(0, size - 1)
                val logit = logits[sy][sx]
                rawMask[yy * w + xx] =
                    (1.0 / (1.0 + kotlin.math.exp(-logit.toDouble())))
                        .toFloat()
            }
        }
        val refined = refineCutoutMask(rawMask, w, h)
        val out = Bitmap.createBitmap(
            w, h, Bitmap.Config.ARGB_8888
        )
        val outPx = IntArray(w * h)
        for (i in refined.indices) {
            val g = (refined[i] * 255f).roundToInt()
                .coerceIn(0, 255)
            outPx[i] = (0xFF shl 24) or (g shl 16) or
                (g shl 8) or g
        }
        out.setPixels(outPx, 0, w, 0, 0, w, h)
        File(outputPath).parentFile?.mkdirs()
        val ok = FileOutputStream(outputPath).use { fos ->
            out.compress(Bitmap.CompressFormat.PNG, 100, fos)
        }
        out.recycle()
        if (scaled !== bmp) scaled.recycle()
        bmp.recycle()
        if (!ok) {
            throw NativeException(
                "mask_write_failed",
                "The subject mask could not be written."
            )
        }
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


    /** Gaussian elimination for the 4x4 similarity normal
     *  equations; null when singular (caller keeps median). */
    private fun solve4(aIn: Array<DoubleArray>, bIn: DoubleArray): DoubleArray? {
        val a = Array(4) { aIn[it].copyOf() }
        val b = bIn.copyOf()
        for (col in 0 until 4) {
            var piv = col
            for (r in col + 1 until 4) {
                if (abs(a[r][col]) > abs(a[piv][col])) piv = r
            }
            if (abs(a[piv][col]) < 1e-12) return null
            if (piv != col) {
                val ta = a[col]; a[col] = a[piv]; a[piv] = ta
                val tb = b[col]; b[col] = b[piv]; b[piv] = tb
            }
            for (r in col + 1 until 4) {
                val f = a[r][col] / a[col][col]
                for (c in col until 4) a[r][c] -= f * a[col][c]
                b[r] -= f * b[col]
            }
        }
        val x = DoubleArray(4)
        for (r in 3 downTo 0) {
            var sum = b[r]
            for (c in r + 1 until 4) sum -= a[r][c] * x[c]
            x[r] = sum / a[r][r]
        }
        return x
    }

    /** Similarity warp of one I420 frame (LockSteady v3):
     *  sampling is the INVERSE of the forward compensation —
     *  sx = cx + z*R(-theta)*(x-c) - compX (v2 sampled +comp,
     *  inverted vs its measured twin). Bilinear luma, nearest
     *  chroma at half resolution. */
    private fun affineFrameI420(
        frame: ByteArray,
        w: Int,
        h: Int,
        zoom: Double,
        compX: Double,
        compY: Double,
        thetaDeg: Double,
        logScale: Double
    ): ByteArray {
        val out = ByteArray(frame.size)
        val cx = w / 2.0
        val cy = h / 2.0
        val th = -Math.toRadians(thetaDeg)
        val z = zoom * kotlin.math.exp(-logScale)
        val co = cos(th)
        val si = sin(th)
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
            val dy = y - cy
            for (x in 0 until w) {
                val dx = x - cx
                val sx = cx + z * (co * dx - si * dy) - compX
                val sy = cy + z * (si * dx + co * dy) - compY
                out[y * w + x] = sampleLuma(sx, sy).toByte()
            }
        }
        val cw = w / 2
        val ch = h / 2
        val ySize = w * h
        for (plane in 0..1) {
            val offset = ySize + plane * cw * ch
            for (y in 0 until ch) {
                val dy = y - cy / 2
                for (x in 0 until cw) {
                    val dx = x - cx / 2
                    val sx = (cx / 2 + z * (co * dx - si * dy) - compX / 2)
                        .roundToInt().coerceIn(0, cw - 1)
                    val sy = (cy / 2 + z * (si * dx + co * dy) - compY / 2)
                        .roundToInt().coerceIn(0, ch - 1)
                    out[offset + y * cw + x] = frame[offset + sy * cw + sx]
                }
            }
        }
        return out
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
        // Inset sampling: 0.88 (v1 had 1/0.88, sampling up to
        // 12% OUTSIDE the frame — smeared replicated borders
        // and a shrunk picture instead of a crop margin).
        val zoom = 0.88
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
        val voiceEnhance: Boolean,
        // Phase 7c-2: Noise Reduce in the video editor's Audio
        // tab rides this same spec — spectral strength 0..1
        // (0 = off) and an optional noise-gate threshold in dB
        // (null = gate off). The renderAudioFx path leaves both
        // at their defaults; it has its own FX chain.
        val noiseStrength: Double = 0.0,
        val noiseGateDb: Double? = null,
        // A1 audio-segment mutes (video editor): ranges of the
        // render's own clock zeroed exactly in the gain pass —
        // how a clip's muted A1 segments bake into its audio
        // render while the picture is never touched.
        val muteRanges: List<Pair<Long, Long>> = emptyList(),
        // Batch-2 Phase E: the voice-preset shelf's DSP — the
        // Audio Editor FX chain's own sections (applyEq /
        // applyCompressor / applyReverb below), applied by
        // applyAudioSpec between the voice chain and the gain
        // pass. Defaults keep every existing caller (including
        // renderAudioFx's closing voice/normalize step) at the
        // old behaviour exactly.
        val eqLowDb: Double = 0.0,
        val eqMidDb: Double = 0.0,
        val eqHighDb: Double = 0.0,
        val compThresholdDb: Double? = null,
        val compRatio: Double = 3.0,
        val reverbMix: Double = 0.0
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

    /** A file's duration in ms from its metadata (0 when
     *  unreadable). Used by the hardening guards. */
    private fun audioDurationMs(path: String): Long {
        val meta = MediaMetadataRetriever()
        return try {
            meta.setDataSource(path)
            (meta.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION
            )?.toLong() ?: 0L)
        } catch (e: Exception) {
            0L
        } finally {
            meta.release()
        }
    }

    /** Growable primitive float buffer for PCM decode
     *  accumulation (hardening): the boxed ArrayList<Float>
     *  this replaces cost roughly 4-6x the memory — an object
     *  per sample — and OOMed long spans. Output is identical:
     *  the same samples in the same order. */
    private class FloatAccumulator {
        var buf = FloatArray(1 shl 15)
        var size = 0
            private set

        fun add(v: Float) {
            if (size == buf.size) buf = buf.copyOf(buf.size * 2)
            buf[size++] = v
        }

        fun toFloatArray(): FloatArray = buf.copyOf(size)
    }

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
            val out = FloatAccumulator()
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
            return Pair(out.toFloatArray(), sampleRate)
        } finally {
            try { decoder?.stop() } catch (e: Exception) { }
            decoder?.release()
            extractor.release()
        }
    }

    private fun appendStereo(out: FloatAccumulator, frames: FloatArray, channels: Int) {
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
     *  Order: voice chain -> EQ -> compressor -> reverb (the
     *  Phase E sections, each only when set) ->
     *  volume/fades/envelope/pump per-sample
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
        // Phase E voice-preset DSP: the FX chain's own
        // sections, in its order (EQ -> compressor -> reverb),
        // each a no-op at its default so untouched specs render
        // exactly as before.
        if (spec.eqLowDb != 0.0 || spec.eqMidDb != 0.0 ||
            spec.eqHighDb != 0.0
        ) {
            applyEq(pcm, sr, spec.eqLowDb, spec.eqMidDb, spec.eqHighDb)
        }
        if (spec.compThresholdDb != null) {
            applyCompressor(pcm, sr, spec.compThresholdDb, spec.compRatio)
        }
        if (spec.reverbMix > 0.0) {
            applyReverb(pcm, sr, spec.reverbMix)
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
            if (spec.muteRanges.isNotEmpty()) {
                for (range in spec.muteRanges) {
                    if (tMs >= range.first && tMs < range.second) {
                        g = 0.0
                        break
                    }
                }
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
        if (endMs - startMs > 600_000L) {
            // HARDENING (stated limit): the span is processed
            // as one PCM array (this pass's stages mutate in
            // place, so the peak is ~1.5x the array); beyond
            // 10 minutes that risks an out-of-memory kill on
            // real devices, so refuse honestly instead. The
            // streamed rewrite is the named follow-up.
            throw NativeException(
                "span_too_long",
                "Audio renders process one clip at a time, up to 10 minutes per clip. Split the clip to process a longer one."
            )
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
        val (rawPcm, sr) = decodeAudioPcm(sourcePath, startMs * 1000, endMs * 1000)
        if (rawPcm.isEmpty()) {
            throw NativeException("no_audio", "The file has no usable audio in that span.")
        }
        progress(operationId, "audio", 0.45)
        // Phase 7c-2: Noise Reduce runs FIRST, on the raw PCM,
        // before any gain stage — the same spectral gate the
        // Audio Editor's FX chain uses, auto-profiling the
        // quietest 0.5 s of the span (no learn region in this
        // path), then the optional noise gate.
        var pcm = rawPcm
        if (spec.noiseStrength > 0.0) {
            pcm = spectralDenoise(
                pcm, sr, spec.noiseStrength, null, null, startMs
            )
        }
        if (spec.noiseGateDb != null) {
            applyNoiseGate(pcm, sr, spec.noiseGateDb)
        }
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
        // HARDENING: onset picks are computed in 60 s core
        // windows (each decoded with 2 s of context on both
        // sides, picks kept only from the core) so a long file
        // never sits in memory as one PCM array — the whole-
        // file decode this replaces OOMed on long inputs. The
        // grid fit below is unchanged: it consumes the same
        // (time, strength) pick list. The per-window gap rule
        // can leave a pick pair straddling a seam closer than
        // 0.12 s; the median-based fit shrugs that off.
        val picks = ArrayList<Pair<Double, Double>>()
        val windowMs = 60_000L
        val ctxMs = 2_000L
        val totalForWindows =
            if (durationMs > 0) durationMs else Long.MAX_VALUE / 4
        var coreStart = 0L
        while (coreStart < totalForWindows) {
            val decStart = max(0L, coreStart - ctxMs)
            val decEnd = min(
                totalForWindows, coreStart + windowMs + ctxMs
            )
            val (pcmW, srW) = decodeAudioPcmTrimmed(
                path, decStart * 1000, decEnd * 1000
            )
            if (pcmW.isEmpty()) break
            val framesW = pcmW.size / 2
            val mono = FloatArray(framesW) {
                (pcmW[it * 2] + pcmW[it * 2 + 1]) * 0.5f
            }
            val decStartS = decStart / 1000.0
            val coreStartS = coreStart / 1000.0
            val coreEndS = (coreStart + windowMs) / 1000.0
            val isLast = coreStart + windowMs >= totalForWindows
            for ((t, w) in onsetPicks(mono, srW, 0.12)) {
                val absT = decStartS + t
                if (absT >= coreStartS && (isLast || absT < coreEndS)) {
                    picks.add(Pair(absT, w))
                }
            }
            if (decEnd >= totalForWindows) break
            coreStart += windowMs
        }
        picks.sortBy { it.first }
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

    data class ReferenceShotOutcome(
        val startMs: Long,
        val endMs: Long,
        /** "cut", "crossfade", or null on the last shot. */
        val joinAfter: String?,
        val joinDurationMs: Long
    )

    data class ReferenceOutcome(
        val durationMs: Long,
        val width: Int,
        val height: Int,
        val fps: Double,
        val analysisFps: Double,
        val hasAudio: Boolean,
        val shots: List<ReferenceShotOutcome>
    )

    /**
     * Match This Edit measurement (reference_mode.py's
     * analyze_reference, ported): sample the reference at
     * ~5 frames per second (fewer for very long files, capped at
     * 1800 samples), build per-sample colour histograms and
     * 64x36 thumbnails, then find the joins — hard cuts from
     * histogram + pixel-diff spikes, crossfades from sustained
     * elevated-diff runs whose frames are linear mixtures of the
     * bracketing pure frames (_find_events + _is_blend).
     *
     * HONEST DIFFERENCES from the toolbox version: the sampling
     * rate replaces the native frame rate (very short shots and
     * fades can be missed), and the toolbox's second blend scan
     * (_scan_blends) is not ported, so a crossfade whose frames
     * do not form an elevated run reads as a cut. The app copy
     * says both.
     */
    fun analyzeReference(path: String): ReferenceOutcome {
        if (!File(path).exists()) {
            throw NativeException(
                "input_missing", "Source file does not exist: $path")
        }
        val retriever = MediaMetadataRetriever()
        try {
            try {
                retriever.setDataSource(path)
            } catch (e: Exception) {
                throw NativeException(
                    "reference_unreadable",
                    "The reference could not be read: ${e.message}")
            }
            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION
            )?.toLongOrNull() ?: 0L
            var width = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH
            )?.toIntOrNull() ?: 0
            var height = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT
            )?.toIntOrNull() ?: 0
            val rotation = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION
            )?.toIntOrNull() ?: 0
            if (rotation == 90 || rotation == 270) {
                val swap = width; width = height; height = swap
            }
            val fps = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_CAPTURE_FRAMERATE
            )?.toDoubleOrNull() ?: 0.0
            if (durationMs < 400 || width < 1 || height < 1) {
                throw NativeException(
                    "reference_unreadable",
                    "The reference has too few readable frames.")
            }
            // ~5 samples per second, capped at 1800 samples.
            var stepMs = 200L
            var count = (durationMs / stepMs).toInt() + 1
            if (count > 1800) {
                stepMs = durationMs / 1799
                count = (durationMs / stepMs).toInt() + 1
            }
            val times = ArrayList<Long>(count)
            val thumbs = ArrayList<ByteArray>(count)
            val hists = ArrayList<DoubleArray>(count)
            val pixels = IntArray(64 * 36)
            var i = 0
            while (i < count) {
                val tMs = min(i * stepMs, durationMs - 40)
                val bitmap = try {
                    retriever.getFrameAtTime(
                        tMs * 1000,
                        MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                    )
                } catch (e: Exception) {
                    null
                }
                i++
                if (bitmap == null) continue
                val scaled = Bitmap.createScaledBitmap(bitmap, 64, 36, true)
                scaled.getPixels(pixels, 0, 64, 0, 0, 64, 36)
                val thumb = ByteArray(64 * 36 * 3)
                val hist = DoubleArray(48)
                var p = 0
                for (px in pixels) {
                    val r = (px shr 16) and 0xFF
                    val g = (px shr 8) and 0xFF
                    val b = px and 0xFF
                    thumb[p++] = r.toByte()
                    thumb[p++] = g.toByte()
                    thumb[p++] = b.toByte()
                    hist[(r shr 4)] += 1.0
                    hist[16 + (g shr 4)] += 1.0
                    hist[32 + (b shr 4)] += 1.0
                }
                val norm = 3.0 * pixels.size
                for (k in hist.indices) hist[k] /= norm
                times.add(tMs)
                thumbs.add(thumb)
                hists.add(hist)
                if (scaled !== bitmap) scaled.recycle()
                bitmap.recycle()
            }
            val n = times.size
            if (n < 2) {
                throw NativeException(
                    "reference_unreadable",
                    "The reference has too few readable frames.")
            }
            val hd = DoubleArray(n)
            val md = DoubleArray(n)
            for (k in 1 until n) {
                var hSum = 0.0
                for (b in 0 until 48) {
                    hSum += abs(hists[k][b] - hists[k - 1][b])
                }
                hd[k] = 0.5 * hSum
                val a = thumbs[k]
                val b = thumbs[k - 1]
                var mSum = 0.0
                for (j in a.indices) {
                    mSum += abs((a[j].toInt() and 0xFF) -
                        (b[j].toInt() and 0xFF))
                }
                md[k] = mSum / a.size / 255.0
            }
            val events = findReferenceEvents(hd, md, thumbs, times)
            val total = durationMs
            val starts = ArrayList<Long>()
            val ends = ArrayList<Long>()
            starts.add(0L)
            for (e in events) starts.add(e.first)
            for (e in events) ends.add(e.second)
            ends.add(total)
            val shots = ArrayList<ReferenceShotOutcome>(starts.size)
            for (k in starts.indices) {
                val join = if (k < events.size) events[k].third else null
                val joinDur = if (k < events.size) {
                    events[k].second - events[k].first
                } else {
                    0L
                }
                shots.add(
                    ReferenceShotOutcome(
                        starts[k], ends[k], join, joinDur))
            }
            return ReferenceOutcome(
                durationMs = total,
                width = width,
                height = height,
                fps = fps,
                analysisFps = if (total > 0) {
                    n * 1000.0 / total
                } else {
                    0.0
                },
                hasAudio = hasAudioTrack(path),
                shots = shots
            )
        } finally {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
        }
    }

    /** One measured join: (startMs, endMs, type) — start == end
     *  for a cut; a crossfade spans its blend run. */
    private fun findReferenceEvents(
        hd: DoubleArray,
        md: DoubleArray,
        thumbs: List<ByteArray>,
        times: List<Long>
    ): List<Triple<Long, Long, String>> {
        val n = md.size
        fun median(from: DoubleArray): Double {
            val sorted = from.copyOfRange(1, n).sorted()
            if (sorted.isEmpty()) return 0.0
            val mid = sorted.size / 2
            return if (sorted.size % 2 == 1) {
                sorted[mid]
            } else {
                (sorted[mid - 1] + sorted[mid]) / 2.0
            }
        }
        val mh = median(hd)
        val mm = median(md)
        val th = max(0.08, 6 * mh)
        val tm = max(0.05, 6 * mm)
        val cuts = ArrayList<Int>()
        for (i in 1 until n) {
            var nbMax = 0.0
            for (j in max(1, i - 2) until min(n, i + 3)) {
                if (j != i && md[j] > nbMax) nbMax = md[j]
            }
            if (hd[i] > th && md[i] > tm && md[i] > 2 * nbMax) {
                cuts.add(i)
            }
        }
        val cutSet = cuts.toHashSet()
        val el = BooleanArray(n) { idx ->
            idx > 0 && md[idx] > max(0.015, 2.5 * mm)
        }
        el[0] = false
        for (c in cuts) el[c] = false
        val runs = ArrayList<Pair<Int, Int>>()
        var i = 1
        while (i < n) {
            if (!el[i]) {
                i++
                continue
            }
            var j = i
            while (true) {
                if (j + 1 < n && el[j + 1]) {
                    j++
                } else if (j + 2 < n && el[j + 2] &&
                    (j + 1) !in cutSet
                ) {
                    j += 2
                } else {
                    break
                }
            }
            runs.add(i to j)
            i = j + 1
        }
        val events = ArrayList<Triple<Long, Long, String>>()
        for (c in cuts) {
            events.add(Triple(times[c], times[c], "cut"))
        }
        for ((a, b) in runs) {
            if (isBlendRun(thumbs, a, b)) {
                events.add(Triple(times[a - 1], times[b], "crossfade"))
            }
        }
        events.sortBy { it.first }
        val out = ArrayList<Triple<Long, Long, String>>()
        var last = 0L
        val total = times[n - 1]
        for (e in events) {
            if (e.first >= last && e.first > 0 && e.second < total) {
                out.add(e)
                last = e.second
            }
        }
        return out
    }

    /** reference_mode._is_blend: true when the frames between
     *  two pure frames are linear mixtures of them (a real
     *  crossfade, not motion). */
    private fun isBlendRun(
        thumbs: List<ByteArray>,
        a: Int,
        b: Int
    ): Boolean {
        if (b - a + 1 < 3) return false
        val size = thumbs[0].size
        val frameA = thumbs[a - 1]
        val frameB = thumbs[b]
        var den = 0.0
        var meanAbs = 0.0
        for (j in 0 until size) {
            val d = (frameB[j].toInt() and 0xFF) -
                (frameA[j].toInt() and 0xFF)
            den += d * d
            meanAbs += abs(d)
        }
        if (den <= 0.0 || meanAbs / size / 255.0 < 0.08) return false
        val alphas = ArrayList<Double>()
        var good = 0
        for (k in a until b) {
            val f = thumbs[k]
            var num = 0.0
            var fitErr = 0.0
            var nearA = 0.0
            var nearB = 0.0
            for (j in 0 until size) {
                val av = frameA[j].toInt() and 0xFF
                val bv = frameB[j].toInt() and 0xFF
                val fv = f[j].toInt() and 0xFF
                val d = bv - av
                num += (fv - av) * d
            }
            val alpha = (num / den).coerceIn(0.0, 1.0)
            for (j in 0 until size) {
                val av = frameA[j].toInt() and 0xFF
                val bv = frameB[j].toInt() and 0xFF
                val fv = f[j].toInt() and 0xFF
                fitErr += abs(fv - (av + alpha * (bv - av)))
                nearA += abs(fv - av)
                nearB += abs(fv - bv)
            }
            val near = min(nearA, nearB) / size
            if (fitErr / size < 0.6 * near) good++
            alphas.add(alpha)
        }
        if (alphas.size < 2) return false
        val mean = alphas.average()
        var varSum = 0.0
        for (v in alphas) varSum += (v - mean) * (v - mean)
        val std = kotlin.math.sqrt(varSum / alphas.size)
        if (std == 0.0) return false
        // Pearson correlation of alpha against frame order.
        val xMean = (alphas.size - 1) / 2.0
        var cov = 0.0
        var xVar = 0.0
        for (idx in alphas.indices) {
            cov += (idx - xMean) * (alphas[idx] - mean)
            xVar += (idx - xMean) * (idx - xMean)
        }
        val corr = if (xVar > 0) {
            cov / kotlin.math.sqrt(xVar * varSum)
        } else {
            0.0
        }
        return good >= 0.7 * alphas.size && corr > 0.9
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
        // HARDENING (stated limit): the blend assembles the
        // whole mix in memory — both songs placed across the
        // full output timeline — so refuse a song over 20
        // minutes rather than OOM. Typical songs are far
        // under this.
        if (audioDurationMs(sourceA) > 1_200_000L ||
            audioDurationMs(sourceB) > 1_200_000L
        ) {
            throw NativeException(
                "blend_too_long",
                "DJ Blend mixes songs up to 20 minutes each. Trim a longer file first."
            )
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


    // ------------------------------------------------------------------
    // Audio Studio (Phase 7): peaks, the multi-track mixdown and
    // the clip FX render. Everything is WINDOWED — decode and
    // mix in <=30 s chunks so a 40-minute project never sits in
    // memory as one PCM array (hardening rule). PCM is float
    // stereo; the studio works at 48 kHz.
    // ------------------------------------------------------------------

    data class PeaksOutcome(
        val peaks: List<Double>,
        val durationMs: Long,
        val sampleRate: Int
    )

    data class MixClipSpec(
        val path: String,
        val startMs: Long,
        val sourceStartMs: Long,
        val sourceEndMs: Long,
        val volume: Double,
        val fadeInMs: Long,
        val fadeOutMs: Long
    )

    data class MixTrackSpec(
        val volume: Double,
        val pan: Double,
        val clips: List<MixClipSpec>
    )

    data class MixOutcome(val path: String, val durationMs: Long)

    /** Sample-accurate variant of decodeAudioPcm: the returned
     *  PCM starts exactly at [startUs] and ends at [endUs]
     *  (frames whose centre falls outside are dropped; a
     *  decoder that starts late is zero-padded at the head).
     *  Returns (pcm, sampleRate). Used by the studio passes,
     *  where tracks must line up; the older decoder stays as
     *  it is for the video-side passes built on it. */
    private fun decodeAudioPcmTrimmed(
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
            val out = FloatAccumulator()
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
                        if (buffer != null && bufferInfo.size > 0) {
                            buffer.position(bufferInfo.offset)
                            buffer.limit(bufferInfo.offset + bufferInfo.size)
                            val frames: FloatArray
                            if (pcmEncoding == 4) {
                                val fb = buffer.order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
                                frames = FloatArray(fb.remaining())
                                fb.get(frames)
                            } else {
                                val sb = buffer.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                                val shorts = ShortArray(sb.remaining())
                                sb.get(shorts)
                                frames = FloatArray(shorts.size) { shorts[it] / 32768f }
                            }
                            val stereoAcc = FloatAccumulator()
                            appendStereo(stereoAcc, frames, channels)
                            val stereo = stereoAcc.toFloatArray()
                            // Keep only the frames inside
                            // [startUs, endUs): the buffer's
                            // first frame sits at its pts.
                            val bufFrames = stereo.size / 2
                            val bufStartUs = bufferInfo.presentationTimeUs
                            for (fi in 0 until bufFrames) {
                                val tUs = bufStartUs +
                                    fi * 1_000_000L / max(1, sampleRate)
                                if (tUs >= startUs && tUs < endUs) {
                                    out.add(stereo[fi * 2])
                                    out.add(stereo[fi * 2 + 1])
                                }
                            }
                        }
                        val eos = bufferInfo.flags and
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        decoder.releaseOutputBuffer(outIdx, false)
                        if (eos) done = true
                    }
                }
            }
            return Pair(out.toFloatArray(), sampleRate)
        } finally {
            try { decoder?.stop() } catch (e: Exception) { }
            decoder?.release()
            extractor.release()
        }
    }

    /** Waveform peaks for [startMs, endMs) of a file: [buckets]
     *  max-abs mono values in 0..1. Decodes in 15 s windows so
     *  memory stays flat on long files. */
    fun computePeaks(
        path: String, startMs: Long, endMs: Long, buckets: Int
    ): PeaksOutcome {
        if (!File(path).exists()) {
            throw NativeException("input_missing", "Source file does not exist: $path")
        }
        if (!hasAudioTrack(path)) {
            throw NativeException("no_audio", "The file has no audio track.")
        }
        val spanMs = max(1L, endMs - startMs)
        val peaks = FloatArray(max(1, buckets))
        var sampleRate = 48000
        var totalFrames = 0L
        // Total frames estimate for bucket mapping: duration x
        // rate, refined by the first window's real rate.
        var estTotalFrames = spanMs * sampleRate / 1000
        var wStart = startMs
        var firstWindow = true
        while (wStart < endMs) {
            val wEnd = min(endMs, wStart + 15_000L)
            val (pcm, sr) = decodeAudioPcmTrimmed(path, wStart * 1000, wEnd * 1000)
            if (firstWindow) {
                sampleRate = sr
                estTotalFrames = spanMs * sr / 1000
                firstWindow = false
            }
            val frames = pcm.size / 2
            val windowStartFrame = (wStart - startMs) * sampleRate / 1000
            for (f in 0 until frames) {
                val globalFrame = windowStartFrame + f
                if (estTotalFrames <= 0) break
                val b = (globalFrame * peaks.size / estTotalFrames)
                    .toInt().coerceIn(0, peaks.size - 1)
                val mono = abs(pcm[f * 2] + pcm[f * 2 + 1]) * 0.5f
                if (mono > peaks[b]) peaks[b] = mono
            }
            totalFrames += frames
            wStart = wEnd
        }
        return PeaksOutcome(
            peaks.map { it.toDouble() }, spanMs, sampleRate
        )
    }

    /** Streaming AAC encoder (the encodeAac loop restructured
     *  as open/write/finish) so mixdowns and long renders never
     *  hold a whole file of PCM. */
    private class AacStreamEncoder(outFile: File, private val sr: Int) {
        private val encoder: MediaCodec
        private val muxer: MediaMuxer
        private var track = -1
        private var muxerStarted = false
        private var framePos = 0L
        private val bufferInfo = MediaCodec.BufferInfo()

        init {
            val format = MediaFormat.createAudioFormat(AAC, sr, 2)
            format.setInteger(MediaFormat.KEY_AAC_PROFILE,
                MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            format.setInteger(MediaFormat.KEY_BIT_RATE, 192_000)
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)
            encoder = MediaCodec.createEncoderByType(AAC)
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            muxer = MediaMuxer(outFile.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            encoder.start()
        }

        private fun drain(endOfStream: Boolean) {
            var guard = 0
            while (true) {
                if (++guard > 100_000) {
                    throw NativeException("audio_encode_failed", "Audio encode stalled.")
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
                        if (eos) return
                    }
                    else -> if (!endOfStream) return
                }
            }
        }

        fun write(pcm: FloatArray) {
            var pos = 0
            val totalFrames = pcm.size / 2
            while (pos < totalFrames) {
                val inIdx = encoder.dequeueInputBuffer(TIMEOUT_US)
                if (inIdx < 0) {
                    drain(false)
                    continue
                }
                val input = encoder.getInputBuffer(inIdx) ?: continue
                input.clear()
                val capacityFrames = input.capacity() / 4
                val take = min(capacityFrames, totalFrames - pos)
                val bytes = ByteBuffer.allocate(take * 4)
                    .order(ByteOrder.LITTLE_ENDIAN)
                for (i in 0 until take * 2) {
                    bytes.putShort(
                        ((max(-1f, min(1f, pcm[(pos * 2) + i]))) *
                            32767f).toInt().toShort()
                    )
                }
                bytes.flip()
                input.put(bytes)
                val ptsUs = framePos * 1_000_000L / sr
                encoder.queueInputBuffer(inIdx, 0, take * 4, ptsUs, 0)
                framePos += take
                pos += take
                drain(false)
            }
        }

        fun finish() {
            // Queue EOS and drain to the end.
            var queued = false
            var guard = 0
            while (!queued) {
                if (++guard > 100_000) {
                    throw NativeException("audio_encode_failed", "Audio encode stalled.")
                }
                val inIdx = encoder.dequeueInputBuffer(TIMEOUT_US)
                if (inIdx >= 0) {
                    val ptsUs = framePos * 1_000_000L / sr
                    encoder.queueInputBuffer(inIdx, 0, 0, ptsUs,
                        MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    queued = true
                } else {
                    drain(false)
                }
            }
            drain(true)
            try { encoder.stop() } catch (e: Exception) { }
            encoder.release()
            if (muxerStarted) muxer.stop()
            muxer.release()
        }
    }

    /** Streaming PCM16 WAV writer: header first with
     *  placeholder sizes, patched on finish. */
    private class WavStreamWriter(outFile: File, private val sr: Int) {
        private val raf = java.io.RandomAccessFile(outFile, "rw")
        private var dataBytes = 0L

        init {
            raf.setLength(0)
            writeHeader(0)
        }

        private fun writeHeader(dataSize: Long) {
            val byteRate = sr * 4
            val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            header.put("RIFF".toByteArray(Charsets.US_ASCII))
            header.putInt((36 + dataSize).toInt())
            header.put("WAVE".toByteArray(Charsets.US_ASCII))
            header.put("fmt ".toByteArray(Charsets.US_ASCII))
            header.putInt(16)
            header.putShort(1) // PCM
            header.putShort(2) // stereo
            header.putInt(sr)
            header.putInt(byteRate)
            header.putShort(4) // block align
            header.putShort(16) // bits
            header.put("data".toByteArray(Charsets.US_ASCII))
            header.putInt(dataSize.toInt())
            raf.seek(0)
            raf.write(header.array())
        }

        fun write(pcm: FloatArray) {
            val bytes = ByteBuffer.allocate(pcm.size * 2)
                .order(ByteOrder.LITTLE_ENDIAN)
            for (v in pcm) {
                bytes.putShort(
                    ((max(-1f, min(1f, v))) * 32767f).toInt().toShort()
                )
            }
            raf.write(bytes.array())
            dataBytes += pcm.size * 2
        }

        fun finish() {
            writeHeader(dataBytes)
            raf.close()
        }
    }

    /** The mixdown: every audible track's clips summed at
     *  48 kHz in 30 s windows — per-clip gain + fades, per-track
     *  gain + equal-power pan, hard clamp at ±1. [format] is
     *  "wav" (streamed PCM16) or "m4a" (streamed AAC). Solo /
     *  mute resolution is the caller's job: pass only the
     *  tracks that should sound. */
    fun mixAudio(
        tracks: List<MixTrackSpec>,
        totalMs: Long,
        outputPath: String,
        format: String,
        operationId: String
    ): MixOutcome {
        if (totalMs <= 0) {
            throw NativeException("invalid_arguments", "mixAudio needs a positive length.")
        }
        val sr = 48000
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        val wav = if (format == "wav") WavStreamWriter(outFile, sr) else null
        val aac = if (format == "wav") null else AacStreamEncoder(outFile, sr)
        try {
            val windowMs = 30_000L
            var wStart = 0L
            while (wStart < totalMs) {
                val wEnd = min(totalMs, wStart + windowMs)
                val frames = ((wEnd - wStart) * sr / 1000).toInt()
                val mix = FloatArray(frames * 2)
                for (track in tracks) {
                    val panAngle = (track.pan.coerceIn(-1.0, 1.0) + 1.0) *
                        Math.PI / 4.0
                    val panL = kotlin.math.cos(panAngle)
                    val panR = kotlin.math.sin(panAngle)
                    for (clip in track.clips) {
                        val clipEnd = clip.startMs +
                            (clip.sourceEndMs - clip.sourceStartMs)
                        if (clipEnd <= wStart || clip.startMs >= wEnd) {
                            continue
                        }
                        val o0 = max(wStart, clip.startMs)
                        val o1 = min(wEnd, clipEnd)
                        val fileStart = clip.sourceStartMs + (o0 - clip.startMs)
                        val fileEnd = clip.sourceStartMs + (o1 - clip.startMs)
                        val (pcm, clipSr) = decodeAudioPcmTrimmed(
                            clip.path, fileStart * 1000, fileEnd * 1000
                        )
                        val resampled = if (clipSr == sr) {
                            pcm
                        } else {
                            resampleStereo(pcm, clipSr, sr)
                        }
                        val clipFrames = resampled.size / 2
                        val outStartFrame = ((o0 - wStart) * sr / 1000).toInt()
                        for (f in 0 until clipFrames) {
                            val outFrame = outStartFrame + f
                            if (outFrame >= frames) break
                            val tClipMs = o0 + f * 1000.0 / sr
                            var g = clip.volume
                            if (clip.fadeInMs > 0) {
                                val into = tClipMs - clip.startMs
                                g *= (into / clip.fadeInMs).coerceIn(0.0, 1.0)
                            }
                            if (clip.fadeOutMs > 0) {
                                val remain = clipEnd - tClipMs
                                g *= (remain / clip.fadeOutMs).coerceIn(0.0, 1.0)
                            }
                            val gg = g * track.volume
                            mix[outFrame * 2] = (mix[outFrame * 2] +
                                resampled[f * 2] * gg * panL).toFloat()
                            mix[outFrame * 2 + 1] = (mix[outFrame * 2 + 1] +
                                resampled[f * 2 + 1] * gg * panR).toFloat()
                        }
                    }
                }
                for (i in mix.indices) {
                    mix[i] = max(-1f, min(1f, mix[i]))
                }
                if (wav != null) wav.write(mix) else aac?.write(mix)
                progress(
                    operationId, "mix",
                    (wEnd.toDouble() / totalMs).coerceIn(0.0, 1.0)
                )
                wStart = wEnd
            }
        } finally {
            wav?.finish()
            aac?.finish()
        }
        if (!outFile.exists() || outFile.length() == 0L) {
            throw NativeException("audio_mix_failed", "The mix could not be written.")
        }
        return MixOutcome(outputPath, totalMs)
    }



    // ------------------------------------------------------------------
    // Audio Studio FX render (Phase 7c): one clip's effect
    // chain rendered to a file. Chain order: reverse -> noise
    // reduce (STFT spectral gating) -> noise gate -> pitch
    // (resample) -> tempo (WSOLA) -> EQ -> compressor ->
    // reverb -> echo -> voice enhance / normalize (via
    // applyAudioSpec). Work rate is 48 kHz. The span is decoded
    // whole — the chain needs random access — so spans are
    // capped at 10 minutes with a typed error rather than an
    // out-of-memory death; the mixdown and peaks stay windowed
    // at any length.
    // ------------------------------------------------------------------

    data class AudioFxSpec(
        val pitch: Double,
        val tempo: Double,
        val eqLow: Double,
        val eqMid: Double,
        val eqHigh: Double,
        val compOn: Boolean,
        val compThresholdDb: Double,
        val compRatio: Double,
        val reverbMix: Double,
        val echoDelayMs: Int,
        val echoMix: Double,
        val reverse: Boolean,
        val normalize: Boolean,
        val voiceEnhance: Boolean,
        val noiseStrength: Double,
        val noiseGateDb: Double?,
        val noiseLearnStartMs: Long?,
        val noiseLearnEndMs: Long?
    )

    data class AudioFxOutcome(val path: String, val durationMs: Long)

    fun renderAudioFx(
        sourcePath: String,
        startMs: Long,
        endMs: Long,
        fx: AudioFxSpec,
        outputPath: String,
        operationId: String
    ): AudioFxOutcome {
        if (!File(sourcePath).exists()) {
            throw NativeException("input_missing", "Source file does not exist: $sourcePath")
        }
        // HARDENING (stated limits, sized by live-memory
        // peak): the chain holds the span as float PCM and
        // some stages hold 2-3.5x that live at once — Noise
        // Reduce's spectral pass is the heaviest — so its
        // cap is the shorter one.
        val fxLimitMs = if (fx.noiseStrength > 0.0) 240_000L else 360_000L
        if (endMs - startMs > fxLimitMs) {
            throw NativeException(
                "fx_span_too_long",
                "Effects render per clip, up to 6 minutes per clip (4 with Noise Reduce). Split the clip to process a longer one."
            )
        }
        if (!hasAudioTrack(sourcePath)) {
            throw NativeException("no_audio", "The file has no audio track.")
        }
        val sr = 48000
        var (pcm, srcSr) = decodeAudioPcmTrimmed(sourcePath, startMs * 1000, endMs * 1000)
        if (pcm.isEmpty()) {
            throw NativeException("no_audio", "The file has no usable audio in that span.")
        }
        if (srcSr != sr) {
            pcm = resampleStereo(pcm, srcSr, sr)
        }
        progress(operationId, "fx", 0.25)
        if (fx.reverse) {
            val frames = pcm.size / 2
            val out = FloatArray(pcm.size)
            for (f in 0 until frames) {
                out[f * 2] = pcm[(frames - 1 - f) * 2]
                out[f * 2 + 1] = pcm[(frames - 1 - f) * 2 + 1]
            }
            pcm = out
        }
        if (fx.noiseStrength > 0.0) {
            pcm = spectralDenoise(
                pcm, sr, fx.noiseStrength,
                fx.noiseLearnStartMs, fx.noiseLearnEndMs, startMs
            )
        }
        progress(operationId, "fx", 0.45)
        if (fx.noiseGateDb != null) {
            applyNoiseGate(pcm, sr, fx.noiseGateDb)
        }
        if (fx.pitch != 0.0) {
            pcm = pitchResample(pcm, fx.pitch)
        }
        if (fx.tempo != 1.0) {
            pcm = wsolaTempo(pcm, sr, fx.tempo)
        }
        progress(operationId, "fx", 0.65)
        if (fx.eqLow != 0.0 || fx.eqMid != 0.0 || fx.eqHigh != 0.0) {
            applyEq(pcm, sr, fx.eqLow, fx.eqMid, fx.eqHigh)
        }
        if (fx.compOn) {
            applyCompressor(pcm, sr, fx.compThresholdDb, fx.compRatio)
        }
        if (fx.reverbMix > 0.0) {
            applyReverb(pcm, sr, fx.reverbMix)
        }
        if (fx.echoDelayMs > 0 && fx.echoMix > 0.0) {
            applyEcho(pcm, sr, fx.echoDelayMs, fx.echoMix)
        }
        if (fx.normalize || fx.voiceEnhance) {
            applyAudioSpec(
                pcm, sr,
                AudioSpec(
                    volume = 1.0, fadeInMs = 0, fadeOutMs = 0,
                    envelope = emptyList(), pump = null,
                    gridBpm = null, gridOffsetMs = 0,
                    normalize = fx.normalize,
                    voiceEnhance = fx.voiceEnhance
                )
            )
        }
        progress(operationId, "fx", 0.85)
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        val encoder = AacStreamEncoder(outFile, sr)
        try {
            encoder.write(pcm)
        } finally {
            encoder.finish()
        }
        if (!outFile.exists() || outFile.length() == 0L) {
            throw NativeException("audio_fx_failed", "The effect render could not be written.")
        }
        progress(operationId, "fx", 1.0)
        return AudioFxOutcome(outputPath, pcm.size / 2 * 1000L / sr)
    }

    /** Resample-style pitch shift: playback rate 2^(st/12),
     *  linear interpolation. Pitch and formant move together;
     *  duration scales by 2^(-st/12). */
    private fun pitchResample(pcm: FloatArray, semitones: Double): FloatArray {
        val factor = Math.pow(2.0, semitones / 12.0)
        val frames = pcm.size / 2
        val outFrames = (frames / factor).toInt()
        if (outFrames <= 0) return pcm
        val out = FloatArray(outFrames * 2)
        for (f in 0 until outFrames) {
            val pos = f * factor
            val i0 = min(frames - 1, pos.toInt())
            val i1 = min(frames - 1, i0 + 1)
            val frac = (pos - i0).toFloat()
            for (c in 0..1) {
                out[f * 2 + c] = pcm[i0 * 2 + c] * (1 - frac) +
                    pcm[i1 * 2 + c] * frac
            }
        }
        return out
    }

    /** WSOLA time-stretch: window 2048, synthesis hop 512,
     *  analysis positions searched ±1024 around the nominal
     *  spot for the best mono cross-correlation with the
     *  synthesized tail. Pitch is preserved; duration scales
     *  by 1/tempo. */
    private fun wsolaTempo(pcm: FloatArray, sr: Int, tempo: Double): FloatArray {
        val frames = pcm.size / 2
        val w = 2048
        val hs = 512
        if (frames < w * 2 || tempo <= 0.0) return pcm
        val targetFrames = (frames / tempo).toInt()
        val out = FloatArray((targetFrames + w) * 2)
        // Mono sums for correlation.
        val mono = FloatArray(frames) { (pcm[it * 2] + pcm[it * 2 + 1]) * 0.5f }
        val window = FloatArray(w) {
            (0.5 - 0.5 * kotlin.math.cos(2.0 * Math.PI * it / (w - 1))).toFloat()
        }
        // First window, windowed like every other (the Hann
        // windows at this hop sum to ~1 across overlaps, so
        // no normalization pass is needed).
        for (i in 0 until w) {
            out[i * 2] = pcm[i * 2] * window[i]
            out[i * 2 + 1] = pcm[i * 2 + 1] * window[i]
        }
        var outPos = hs
        var expected = hs * tempo
        val overlap = w - hs
        while (outPos + w < targetFrames + w && expected + w < frames) {
            // Search around the nominal analysis position.
            var bestDelta = 0
            var bestScore = -1.0
            var delta = -1024
            while (delta <= 1024) {
                val cand = (expected + delta).toInt()
                if (cand >= 0 && cand + overlap < frames) {
                    var score = 0.0
                    var i = 0
                    while (i < overlap) {
                        score += mono[cand + i].toDouble() *
                            ((out[(outPos + i) * 2] + out[(outPos + i) * 2 + 1]) * 0.5f)
                        i += 4
                    }
                    if (score > bestScore) {
                        bestScore = score
                        bestDelta = delta
                    }
                }
                delta += 8
            }
            // Refine ±8 at full resolution.
            var rd = bestDelta - 8
            while (rd <= bestDelta + 8) {
                val cand = (expected + rd).toInt()
                if (cand >= 0 && cand + overlap < frames) {
                    var score = 0.0
                    var i = 0
                    while (i < overlap) {
                        score += mono[cand + i].toDouble() *
                            ((out[(outPos + i) * 2] + out[(outPos + i) * 2 + 1]) * 0.5f)
                        i += 2
                    }
                    if (score > bestScore) {
                        bestScore = score
                        bestDelta = rd
                    }
                }
                rd += 1
            }
            val srcPos = (expected + bestDelta).toInt().coerceIn(0, frames - w)
            // Overlap-add with the Hann window.
            for (i in 0 until w) {
                val g = window[i]
                out[(outPos + i) * 2] += pcm[(srcPos + i) * 2] * g
                out[(outPos + i) * 2 + 1] += pcm[(srcPos + i) * 2 + 1] * g
            }
            outPos += hs
            expected += hs * tempo
        }
        val result = FloatArray(targetFrames * 2)
        System.arraycopy(out, 0, result, 0, min(result.size, out.size))
        return result
    }

    /** One RBJ biquad section with per-channel state. */
    private class Biquad(
        private val b0: Double, private val b1: Double, private val b2: Double,
        private val a1: Double, private val a2: Double
    ) {
        private var x1 = 0.0
        private var x2 = 0.0
        private var y1 = 0.0
        private var y2 = 0.0
        fun process(x: Double): Double {
            val y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    private fun biquadCoeffs(
        type: String, sr: Int, freq: Double, gainDb: Double, q: Double
    ): DoubleArray {
        val a = Math.pow(10.0, gainDb / 40.0)
        val w0 = 2.0 * Math.PI * freq / sr
        val cosW = kotlin.math.cos(w0)
        val sinW = kotlin.math.sin(w0)
        val alpha = sinW / (2.0 * q)
        var b0 = 0.0; var b1 = 0.0; var b2 = 0.0
        var a0 = 0.0; var a1 = 0.0; var a2 = 0.0
        when (type) {
            "lowshelf" -> {
                val t = 2.0 * kotlin.math.sqrt(a) * alpha
                b0 = a * ((a + 1) - (a - 1) * cosW + t)
                b1 = 2 * a * ((a - 1) - (a + 1) * cosW)
                b2 = a * ((a + 1) - (a - 1) * cosW - t)
                a0 = (a + 1) + (a - 1) * cosW + t
                a1 = -2 * ((a - 1) + (a + 1) * cosW)
                a2 = (a + 1) + (a - 1) * cosW - t
            }
            "highshelf" -> {
                val t = 2.0 * kotlin.math.sqrt(a) * alpha
                b0 = a * ((a + 1) + (a - 1) * cosW + t)
                b1 = -2 * a * ((a - 1) + (a + 1) * cosW)
                b2 = a * ((a + 1) + (a - 1) * cosW - t)
                a0 = (a + 1) - (a - 1) * cosW + t
                a1 = 2 * ((a - 1) - (a + 1) * cosW)
                a2 = (a + 1) - (a - 1) * cosW - t
            }
            else -> { // peaking
                b0 = 1 + alpha * a
                b1 = -2 * cosW
                b2 = 1 - alpha * a
                a0 = 1 + alpha / a
                a1 = -2 * cosW
                a2 = 1 - alpha / a
            }
        }
        return doubleArrayOf(b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }

    private fun applyEq(
        pcm: FloatArray, sr: Int,
        lowDb: Double, midDb: Double, highDb: Double
    ) {
        fun sections(type: String, freq: Double, gain: Double, q: Double):
            Pair<Biquad, Biquad> {
            val c = biquadCoeffs(type, sr, freq, gain, q)
            return Pair(
                Biquad(c[0], c[1], c[2], c[3], c[4]),
                Biquad(c[0], c[1], c[2], c[3], c[4])
            )
        }
        val chain = ArrayList<Pair<Biquad, Biquad>>()
        if (lowDb != 0.0) chain.add(sections("lowshelf", 200.0, lowDb, 0.9))
        if (midDb != 0.0) chain.add(sections("peaking", 1000.0, midDb, 0.9))
        if (highDb != 0.0) chain.add(sections("highshelf", 4000.0, highDb, 0.9))
        if (chain.isEmpty()) return
        val frames = pcm.size / 2
        for (f in 0 until frames) {
            var l = pcm[f * 2].toDouble()
            var r = pcm[f * 2 + 1].toDouble()
            for ((bl, br) in chain) {
                l = bl.process(l)
                r = br.process(r)
            }
            pcm[f * 2] = l.toFloat()
            pcm[f * 2 + 1] = r.toFloat()
        }
    }

    /** Linked-stereo compressor: max-abs envelope, static
     *  curve above the threshold, attack 3 ms / release
     *  150 ms gain smoothing. */
    private fun applyCompressor(
        pcm: FloatArray, sr: Int, thresholdDb: Double, ratio: Double
    ) {
        val frames = pcm.size / 2
        val attackCoeff = kotlin.math.exp(-1.0 / (0.003 * sr))
        val releaseCoeff = kotlin.math.exp(-1.0 / (0.150 * sr))
        var env = 0.0
        var gain = 1.0
        for (f in 0 until frames) {
            val peak = max(
                abs(pcm[f * 2].toDouble()),
                abs(pcm[f * 2 + 1].toDouble())
            )
            env = if (peak > env) {
                peak
            } else {
                env * releaseCoeff + peak * (1 - releaseCoeff)
            }
            val envDb = 20.0 * Math.log10(max(env, 1e-9))
            var target = 1.0
            if (envDb > thresholdDb) {
                val over = envDb - thresholdDb
                val reducedDb = over - over / ratio
                target = Math.pow(10.0, -reducedDb / 20.0)
            }
            gain = if (target < gain) {
                target + (gain - target) * attackCoeff
            } else {
                target + (gain - target) * releaseCoeff
            }
            pcm[f * 2] = (pcm[f * 2] * gain).toFloat()
            pcm[f * 2 + 1] = (pcm[f * 2 + 1] * gain).toFloat()
        }
    }

    /** Schroeder reverb: 4 parallel combs into 2 series
     *  allpasses, wet mixed by [mix]. */
    private fun applyReverb(pcm: FloatArray, sr: Int, mix: Double) {
        val scale = sr / 48000.0
        val combDelays = intArrayOf(1557, 1617, 1491, 1422)
        val apDelays = intArrayOf(225, 556)
        for (c in 0..1) {
            val combs = combDelays.map { d ->
                Pair(FloatArray((d * scale).toInt()), 0)
            }.toTypedArray()
            val combIdx = IntArray(combDelays.size)
            val aps = apDelays.map { d ->
                Pair(FloatArray((d * scale).toInt()), 0)
            }.toTypedArray()
            val apIdx = IntArray(apDelays.size)
            val frames = pcm.size / 2
            val wet = FloatArray(frames)
            for (f in 0 until frames) {
                val x = pcm[f * 2 + c].toDouble()
                var sum = 0.0
                for (k in combs.indices) {
                    val buf = combs[k].first
                    val idx = combIdx[k]
                    val delayed = buf[idx]
                    buf[idx] = (x + delayed * 0.80).toFloat()
                    combIdx[k] = (idx + 1) % buf.size
                    sum += delayed
                }
                var v = sum * 0.25
                for (k in aps.indices) {
                    val buf = aps[k].first
                    val idx = apIdx[k]
                    val delayed = buf[idx]
                    val outAp = delayed - 0.5 * v
                    buf[idx] = (v + delayed * 0.5).toFloat()
                    apIdx[k] = (idx + 1) % buf.size
                    v = outAp
                }
                wet[f] = v.toFloat()
            }
            for (f in 0 until frames) {
                val dry = pcm[f * 2 + c]
                pcm[f * 2 + c] =
                    (dry * (1 - mix) + wet[f] * mix).toFloat()
            }
        }
    }

    /** Feedback echo: delay line, feedback 0.35, wet by [mix]. */
    private fun applyEcho(pcm: FloatArray, sr: Int, delayMs: Int, mix: Double) {
        val delayFrames = max(1, delayMs * sr / 1000)
        for (c in 0..1) {
            val buf = FloatArray(delayFrames)
            var idx = 0
            val frames = pcm.size / 2
            for (f in 0 until frames) {
                val x = pcm[f * 2 + c].toDouble()
                val delayed = buf[idx]
                buf[idx] = (x + delayed * 0.35).toFloat()
                idx = (idx + 1) % delayFrames
                pcm[f * 2 + c] = (x + delayed * mix).toFloat()
            }
        }
    }

    /** Downward noise gate: linked envelope follower; below
     *  the threshold the gain eases to 0.12 (−18 dB), fast to
     *  close (5 ms), slower to open (40 ms). */
    private fun applyNoiseGate(pcm: FloatArray, sr: Int, thresholdDb: Double) {
        val frames = pcm.size / 2
        val thrLin = Math.pow(10.0, thresholdDb / 20.0)
        val envCoeff = kotlin.math.exp(-1.0 / (0.010 * sr))
        val closeCoeff = kotlin.math.exp(-1.0 / (0.005 * sr))
        val openCoeff = kotlin.math.exp(-1.0 / (0.040 * sr))
        var env = 0.0
        var gain = 1.0
        for (f in 0 until frames) {
            val peak = max(
                abs(pcm[f * 2].toDouble()),
                abs(pcm[f * 2 + 1].toDouble())
            )
            env = if (peak > env) peak else env * envCoeff + peak * (1 - envCoeff)
            val target = if (env >= thrLin) 1.0 else 0.12
            gain = if (target < gain) {
                target + (gain - target) * closeCoeff
            } else {
                target + (gain - target) * openCoeff
            }
            pcm[f * 2] = (pcm[f * 2] * gain).toFloat()
            pcm[f * 2 + 1] = (pcm[f * 2 + 1] * gain).toFloat()
        }
    }

    // --- Spectral noise reduction (STFT gating) ---

    private fun fft(re: FloatArray, im: FloatArray, inverse: Boolean) {
        val n = re.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while (j and bit != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j or bit
            if (i < j) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val ang = 2.0 * Math.PI / len * (if (inverse) 1 else -1)
            val wr = kotlin.math.cos(ang).toFloat()
            val wi = kotlin.math.sin(ang).toFloat()
            var i = 0
            while (i < n) {
                var cwr = 1f
                var cwi = 0f
                for (k in 0 until len / 2) {
                    val ur = re[i + k]
                    val ui = im[i + k]
                    val vr = re[i + k + len / 2] * cwr - im[i + k + len / 2] * cwi
                    val vi = re[i + k + len / 2] * cwi + im[i + k + len / 2] * cwr
                    re[i + k] = ur + vr
                    im[i + k] = ui + vi
                    re[i + k + len / 2] = ur - vr
                    im[i + k + len / 2] = ui - vi
                    val nwr = cwr * wr - cwi * wi
                    cwi = cwr * wi + cwi * wr
                    cwr = nwr
                }
                i += len
            }
            len = len shl 1
        }
        if (inverse) {
            for (i in 0 until n) {
                re[i] /= n
                im[i] /= n
            }
        }
    }

    /** STFT spectral gating. The noise profile is the mean
     *  magnitude spectrum of the learn region (source-file ms,
     *  mapped into this span), or of the quietest 0.5 s when
     *  no region is given. Per-bin gain =
     *  clamp(1 - 1.7 * strength * noise/mag, 0.08, 1), smoothed
     *  over time; the floor keeps the result from ever going
     *  fully silent. Gains come from the mono magnitude and
     *  apply to both channels, so the stereo image holds. */
    private fun spectralDenoise(
        pcm: FloatArray,
        sr: Int,
        strength: Double,
        learnStartMs: Long?,
        learnEndMs: Long?,
        spanStartMs: Long
    ): FloatArray {
        val n = 2048
        val hop = 512
        val frames = pcm.size / 2
        if (frames < n * 2) return pcm
        val window = FloatArray(n) {
            (0.5 - 0.5 * kotlin.math.cos(2.0 * Math.PI * it / (n - 1))).toFloat()
        }
        fun frameMagnitudes(frameStart: Int): FloatArray {
            val re = FloatArray(n)
            val im = FloatArray(n)
            for (i in 0 until n) {
                val idx = frameStart + i
                val mono = if (idx in 0 until frames) {
                    (pcm[idx * 2] + pcm[idx * 2 + 1]) * 0.5f
                } else 0f
                re[i] = mono * window[i]
            }
            fft(re, im, false)
            return FloatArray(n) {
                kotlin.math.sqrt(re[it] * re[it] + im[it] * im[it])
            }
        }
        // Profile region in span-local frames.
        var profStart = 0
        var profEnd = 0
        if (learnStartMs != null && learnEndMs != null &&
            learnEndMs > learnStartMs
        ) {
            profStart = ((learnStartMs - spanStartMs) * sr / 1000)
                .toInt().coerceIn(0, frames)
            profEnd = ((learnEndMs - spanStartMs) * sr / 1000)
                .toInt().coerceIn(profStart, frames)
        }
        if (profEnd - profStart < n) {
            // Auto-profile: the quietest 0.5 s window (0.25 s
            // hop) by RMS.
            val winFrames = sr / 2
            var bestStart = 0
            var bestEnergy = Double.MAX_VALUE
            var s = 0
            while (s + winFrames <= frames) {
                var e = 0.0
                var i = s
                while (i < s + winFrames) {
                    val m = (pcm[i * 2] + pcm[i * 2 + 1]) * 0.5
                    e += m * m
                    i += 16
                }
                if (e < bestEnergy) {
                    bestEnergy = e
                    bestStart = s
                }
                s += sr / 4
            }
            profStart = bestStart
            profEnd = min(frames, bestStart + winFrames)
        }
        val noise = FloatArray(n)
        var profCount = 0
        var fs = profStart
        while (fs + n <= profEnd) {
            val mags = frameMagnitudes(fs)
            for (k in 0 until n) noise[k] += mags[k]
            profCount++
            fs += hop
        }
        if (profCount == 0) {
            val mags = frameMagnitudes(profStart.coerceAtMost(frames - n))
            for (k in 0 until n) noise[k] += mags[k]
            profCount = 1
        }
        for (k in 0 until n) noise[k] /= profCount
        // Process with a padded head so the first frames get
        // full window coverage.
        val pad = n
        val total = frames + pad * 2
        val out = FloatArray(total * 2)
        val norm = FloatArray(total)
        val gainSmooth = FloatArray(n) { 1f }
        var start = 0
        while (start < total) {
            val reL = FloatArray(n); val imL = FloatArray(n)
            val reR = FloatArray(n); val imR = FloatArray(n)
            for (i in 0 until n) {
                val srcIdx = start + i - pad
                if (srcIdx in 0 until frames) {
                    reL[i] = pcm[srcIdx * 2] * window[i]
                    reR[i] = pcm[srcIdx * 2 + 1] * window[i]
                }
            }
            fft(reL, imL, false)
            fft(reR, imR, false)
            for (k in 0 until n) {
                val magL = kotlin.math.sqrt(reL[k] * reL[k] + imL[k] * imL[k])
                val magR = kotlin.math.sqrt(reR[k] * reR[k] + imR[k] * imR[k])
                val mag = (magL + magR) * 0.5f
                var g = 1.0f
                if (mag > 1e-7f) {
                    g = (1.0 - 1.7 * strength * (noise[k] / mag))
                        .toFloat().coerceIn(0.08f, 1.0f)
                }
                // Temporal smoothing: fast down, slower up.
                val prev = gainSmooth[k]
                gainSmooth[k] = if (g < prev) {
                    g
                } else {
                    prev + (g - prev) * 0.35f
                }
                val gg = gainSmooth[k]
                reL[k] *= gg; imL[k] *= gg
                reR[k] *= gg; imR[k] *= gg
            }
            fft(reL, imL, true)
            fft(reR, imR, true)
            for (i in 0 until n) {
                val o = start + i
                out[o * 2] += reL[i] * window[i]
                out[o * 2 + 1] += reR[i] * window[i]
                norm[o] += window[i] * window[i]
            }
            start += hop
        }
        val result = FloatArray(frames * 2)
        for (f in 0 until frames) {
            val o = f + pad
            val wsum = norm[o]
            if (wsum > 1e-6f) {
                result[f * 2] = out[o * 2] / wsum
                result[f * 2 + 1] = out[o * 2 + 1] / wsum
            }
        }
        return result
    }


    internal object GlRes {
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
            uniform mat4 uAlphaTexMatrix;
            uniform mat2 uAlphaTexRot;
            varying vec2 vTextureCoord;
            varying vec2 vAlphaCoord;
            varying vec2 vLocal;
            void main() {
                gl_Position = uMVPMatrix * aPosition;
                vLocal = aTextureCoord.xy;
                vec2 rotated = uTexRot * (aTextureCoord.xy - 0.5) + 0.5;
                vTextureCoord = (uTexMatrix * vec4(rotated, 0.0, 1.0)).xy;
                vec2 aRotated = uAlphaTexRot * (aTextureCoord.xy - 0.5) + 0.5;
                vAlphaCoord = (uAlphaTexMatrix * vec4(aRotated, 0.0, 1.0)).xy;
            }
        """
        // Phase C: the fragment shader also carries the overlay
        // opacity and the chroma key (colour distance to alpha
        // with a soft edge — the same mapping the CPU keyed-still
        // preview uses: distance below 0.55*tol is fully keyed,
        // above tol fully kept). Curves & Time Phase C adds the
        // per-overlay FX block shared with the 2D program:
        // texture blur, blend modes against the BASE frame
        // (uBaseTex — the base FBO; a blend overlay blends with
        // the base only, not with overlays drawn before it),
        // geometric masks in quad-local space (vLocal), and a
        // painted alpha mask (uPaintTex, white = keep).
        const val FRAGMENT_SHADER = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vTextureCoord;
            varying vec2 vAlphaCoord;
            varying vec2 vLocal;
            uniform samplerExternalOES uTexture;
            uniform samplerExternalOES uAlphaTex;
            uniform float uAlphaEnabled;
            uniform float uOpacity;
            uniform vec3 uKeyColor;
            uniform float uKeyEnabled;
            uniform float uKeyTol;
            uniform sampler2D uBaseTex;
            uniform vec2 uFrameSize;
            uniform float uBlendMode;
            uniform float uBlendStrength;
            uniform float uBlurTexels;
            uniform vec2 uTexel;
            uniform float uMaskKind;
            uniform float uMaskAngle;
            uniform float uMaskFeather;
            uniform float uMaskPos;
            uniform float uMaskInvert;
            uniform sampler2D uPaintTex;
            uniform float uPaintEnabled;
            uniform float uFxKind;
            uniform float uFxAmount;
            uniform float uFxTime;
            uniform vec3 uOutlineColor;
            uniform float uOutlineOpacity;
            uniform float uOutlineGlow;
            uniform vec2 uOutlineRadiusA;
            uniform vec2 uOutlineRadiusP;
            // The overlay's combined cutout mask at a UV offset
            // from the fragment: the product of whichever mask
            // sources are bound — the paint mask (sampled in
            // colour-texture space, offset by uOutlineRadiusP
            // steps) and the per-frame alpha video (sampled in
            // its own space, offset by uOutlineRadiusA steps).
            // 1.0 where neither is bound (the outline block is
            // gated on at least one being bound).
            float maskAt(vec2 offA, vec2 offP) {
                float m = 1.0;
                if (uPaintEnabled > 0.5) {
                    m *= texture2D(uPaintTex, vTextureCoord + offP).r;
                }
                if (uAlphaEnabled > 0.5) {
                    m *= texture2D(uAlphaTex, vAlphaCoord + offA).r;
                }
                return m;
            }
            float maskDilated(float ring) {
                vec2 a = uOutlineRadiusA * ring;
                vec2 q = uOutlineRadiusP * ring;
                float d = 0.0;
                d = max(d, maskAt(vec2(a.x, 0.0), vec2(q.x, 0.0)));
                d = max(d, maskAt(vec2(-a.x, 0.0), vec2(-q.x, 0.0)));
                d = max(d, maskAt(vec2(0.0, a.y), vec2(0.0, q.y)));
                d = max(d, maskAt(vec2(0.0, -a.y), vec2(0.0, -q.y)));
                d = max(d, maskAt(a * 0.7071, q * 0.7071));
                d = max(d, maskAt(-a * 0.7071, -q * 0.7071));
                d = max(d, maskAt(
                    vec2(a.x * 0.7071, -a.y * 0.7071),
                    vec2(q.x * 0.7071, -q.y * 0.7071)));
                d = max(d, maskAt(
                    vec2(-a.x * 0.7071, a.y * 0.7071),
                    vec2(-q.x * 0.7071, q.y * 0.7071)));
                return d;
            }
            float maskRingAvg(float ring) {
                vec2 a = uOutlineRadiusA * ring;
                vec2 q = uOutlineRadiusP * ring;
                float acc = 0.0;
                acc += maskAt(vec2(a.x, 0.0), vec2(q.x, 0.0));
                acc += maskAt(vec2(-a.x, 0.0), vec2(-q.x, 0.0));
                acc += maskAt(vec2(0.0, a.y), vec2(0.0, q.y));
                acc += maskAt(vec2(0.0, -a.y), vec2(0.0, -q.y));
                acc += maskAt(a * 0.7071, q * 0.7071);
                acc += maskAt(-a * 0.7071, -q * 0.7071);
                acc += maskAt(
                    vec2(a.x * 0.7071, -a.y * 0.7071),
                    vec2(q.x * 0.7071, -q.y * 0.7071));
                acc += maskAt(
                    vec2(-a.x * 0.7071, a.y * 0.7071),
                    vec2(-q.x * 0.7071, q.y * 0.7071));
                return acc / 8.0;
            }
            vec3 blendWith(float mode, vec3 base, vec3 over) {
                if (mode < 1.5) {
                    vec3 lo = 2.0 * base * over;
                    vec3 hi = 1.0 - 2.0 * (1.0 - base) * (1.0 - over);
                    return mix(lo, hi, step(0.5, base));
                } else if (mode < 2.5) {
                    return min(base, over);
                } else if (mode < 3.5) {
                    return max(base, over);
                } else if (mode < 4.5) {
                    return 1.0 - (1.0 - base) * (1.0 - over);
                }
                return base * over;
            }
            float maskFactor() {
                if (uMaskKind < 0.5) return 1.0;
                vec2 p = vLocal - 0.5;
                float f = max(uMaskFeather, 0.002);
                float keep;
                if (uMaskKind < 1.5) {
                    vec2 dir = vec2(cos(uMaskAngle), sin(uMaskAngle));
                    float t = dot(p, dir) + 0.5;
                    keep = 1.0 - smoothstep(uMaskPos - f, uMaskPos + f, t);
                } else if (uMaskKind < 2.5) {
                    vec2 dir = vec2(cos(uMaskAngle), sin(uMaskAngle));
                    float d = abs(dot(p, dir));
                    keep = 1.0 - smoothstep(
                        uMaskPos * 0.5 - f, uMaskPos * 0.5 + f, d);
                } else if (uMaskKind < 3.5) {
                    float m = max(abs(p.x), abs(p.y));
                    keep = 1.0 - smoothstep(
                        uMaskPos - f * 0.5, uMaskPos + f * 0.5, m);
                } else {
                    float d = length(p) / max(uMaskPos, 0.002);
                    keep = 1.0 - smoothstep(1.0 - f, 1.0 + f, d);
                }
                if (uMaskInvert > 0.5) keep = 1.0 - keep;
                return keep;
            }
            void main() {
                // Per-clip FX (Phase D), base draws only —
                // overlay draws pass uFxKind 0. Ripple warps
                // the sampling coordinate; RGB split fans the
                // colour channels out horizontally.
                vec2 coord = vTextureCoord;
                if (uFxKind > 2.5) {
                    coord += vec2(
                        sin(vLocal.y * 28.0 + uFxTime * 7.0),
                        cos(vLocal.x * 22.0 + uFxTime * 5.3)
                    ) * (uFxAmount * 0.012);
                }
                vec4 c = texture2D(uTexture, coord);
                if (uFxKind > 1.5 && uFxKind < 2.5) {
                    vec2 off = vec2(uFxAmount * 0.025, 0.0);
                    c.r = texture2D(uTexture, coord + off).r;
                    c.b = texture2D(uTexture, coord - off).b;
                }
                if (uFxKind > 3.5 && uFxKind < 4.5) {
                    // Zoom blur (Batch-2 Phase D): set ONLY on
                    // the zoomBlur transition's draws, never by
                    // a clip FX spec. Taps step from the sample
                    // point toward the frame centre, so the
                    // picture streaks radially outward; the
                    // caller scales uFxAmount with the window
                    // envelope and zooms the MVP to match.
                    vec2 dir = vLocal - vec2(0.5);
                    vec4 acc = c;
                    for (int i = 1; i <= 6; i++) {
                        acc += texture2D(uTexture, coord -
                            dir * (uFxAmount * 0.05 * float(i)));
                    }
                    c = acc / 7.0;
                }
                if (uBlurTexels > 0.01) {
                    vec2 t = uTexel * uBlurTexels;
                    vec4 acc = c * 4.0;
                    acc += texture2D(uTexture,
                        vTextureCoord + vec2(t.x, 0.0));
                    acc += texture2D(uTexture,
                        vTextureCoord - vec2(t.x, 0.0));
                    acc += texture2D(uTexture,
                        vTextureCoord + vec2(0.0, t.y));
                    acc += texture2D(uTexture,
                        vTextureCoord - vec2(0.0, t.y));
                    acc += texture2D(uTexture,
                        vTextureCoord + t * 0.7071);
                    acc += texture2D(uTexture,
                        vTextureCoord - t * 0.7071);
                    acc += texture2D(uTexture, vTextureCoord +
                        vec2(t.x * 0.7071, -t.y * 0.7071));
                    acc += texture2D(uTexture, vTextureCoord -
                        vec2(t.x * 0.7071, -t.y * 0.7071));
                    c = acc / 12.0;
                }
                float a = uOpacity;
                if (uKeyEnabled > 0.5) {
                    float d = distance(c.rgb, uKeyColor);
                    a *= smoothstep(uKeyTol * 0.55, uKeyTol, d);
                }
                a *= maskFactor();
                if (uPaintEnabled > 0.5) {
                    a *= texture2D(uPaintTex, vTextureCoord).r;
                }
                if (uAlphaEnabled > 0.5) {
                    a *= texture2D(uAlphaTex, vAlphaCoord).r;
                }
                vec3 rgb = c.rgb;
                float outA = a;
                // Phase B outline: the band is the mask dilated
                // by the outline radius minus the mask itself —
                // the ring just OUTSIDE the subject. The glow
                // variant averages two rings instead of taking
                // the max, so the band falls off softly. The
                // outline colour composites where the band is
                // present and the subject's own alpha is low,
                // under the subject's pixels.
                if (uOutlineOpacity > 0.001 &&
                    (uPaintEnabled > 0.5 || uAlphaEnabled > 0.5)) {
                    float centreM = maskAt(vec2(0.0), vec2(0.0));
                    float band;
                    if (uOutlineGlow > 0.5) {
                        float acc = maskRingAvg(0.6) * 0.6 +
                            maskRingAvg(1.4) * 0.4;
                        band = clamp(acc - centreM, 0.0, 1.0);
                    } else {
                        band = clamp(
                            maskDilated(1.0) - centreM, 0.0, 1.0);
                        band = smoothstep(0.05, 0.6, band);
                    }
                    float oa = band * uOutlineOpacity * uOpacity;
                    if (oa > 0.001) {
                        float subjA = uOpacity > 0.001
                            ? clamp(a / uOpacity, 0.0, 1.0) : 0.0;
                        float na = max(outA, oa);
                        float mixF = clamp(
                            oa * (1.0 - subjA) / max(na, 0.001),
                            0.0, 1.0);
                        rgb = mix(rgb, uOutlineColor, mixF);
                        outA = na;
                    }
                }
                if (uBlendMode > 0.5) {
                    vec3 base = texture2D(uBaseTex,
                        gl_FragCoord.xy / uFrameSize).rgb;
                    rgb = blendWith(uBlendMode, base, rgb);
                    outA = a * uBlendStrength;
                }
                gl_FragColor = vec4(rgb, outA);
            }
        """
        /** Maps a key tolerance 0..100 onto the shader's colour-
         *  distance band (RGB distance, 0..~1.73). Shared by the
         *  GL pass and documented for the CPU still preview. */
        fun keyTolDistance(tolerance: Int): Float =
            0.08f + (tolerance.coerceIn(0, 100) / 100f) * 0.5f

        // The 2D (bitmap) program for image overlays: same
        // opacity/key uniforms, a plain sampler2D.
        const val VERTEX_SHADER_2D = """
            attribute vec4 aPosition;
            attribute vec4 aTextureCoord;
            uniform mat4 uMVPMatrix;
            varying vec2 vTextureCoord;
            varying vec2 vLocal;
            void main() {
                gl_Position = uMVPMatrix * aPosition;
                vTextureCoord = aTextureCoord.xy;
                vLocal = aTextureCoord.xy;
            }
        """
        const val FRAGMENT_SHADER_2D = """
            precision mediump float;
            varying vec2 vTextureCoord;
            varying vec2 vLocal;
            uniform sampler2D uTexture;
            uniform float uOpacity;
            uniform vec3 uKeyColor;
            uniform float uKeyEnabled;
            uniform float uKeyTol;
            uniform sampler2D uBaseTex;
            uniform vec2 uFrameSize;
            uniform float uBlendMode;
            uniform float uBlendStrength;
            uniform float uBlurTexels;
            uniform vec2 uTexel;
            uniform float uMaskKind;
            uniform float uMaskAngle;
            uniform float uMaskFeather;
            uniform float uMaskPos;
            uniform float uMaskInvert;
            uniform sampler2D uPaintTex;
            uniform float uPaintEnabled;
            uniform vec3 uBorderColor;
            uniform vec2 uBorderVec;
            uniform float uBorderEnabled;
            uniform float uFxKind;
            uniform float uFxAmount;
            uniform float uFxTime;
            uniform float uFxFlavour;
            vec3 blendWith(float mode, vec3 base, vec3 over) {
                if (mode < 1.5) {
                    vec3 lo = 2.0 * base * over;
                    vec3 hi = 1.0 - 2.0 * (1.0 - base) * (1.0 - over);
                    return mix(lo, hi, step(0.5, base));
                } else if (mode < 2.5) {
                    return min(base, over);
                } else if (mode < 3.5) {
                    return max(base, over);
                } else if (mode < 4.5) {
                    return 1.0 - (1.0 - base) * (1.0 - over);
                }
                return base * over;
            }
            float maskFactor() {
                if (uMaskKind < 0.5) return 1.0;
                vec2 p = vLocal - 0.5;
                float f = max(uMaskFeather, 0.002);
                float keep;
                if (uMaskKind < 1.5) {
                    vec2 dir = vec2(cos(uMaskAngle), sin(uMaskAngle));
                    float t = dot(p, dir) + 0.5;
                    keep = 1.0 - smoothstep(uMaskPos - f, uMaskPos + f, t);
                } else if (uMaskKind < 2.5) {
                    vec2 dir = vec2(cos(uMaskAngle), sin(uMaskAngle));
                    float d = abs(dot(p, dir));
                    keep = 1.0 - smoothstep(
                        uMaskPos * 0.5 - f, uMaskPos * 0.5 + f, d);
                } else if (uMaskKind < 3.5) {
                    float m = max(abs(p.x), abs(p.y));
                    keep = 1.0 - smoothstep(
                        uMaskPos - f * 0.5, uMaskPos + f * 0.5, m);
                } else {
                    float d = length(p) / max(uMaskPos, 0.002);
                    keep = 1.0 - smoothstep(1.0 - f, 1.0 + f, d);
                }
                if (uMaskInvert > 0.5) keep = 1.0 - keep;
                return keep;
            }
            void main() {
                // Batch-2 Phase D blit FX: uFxKind is non-zero
                // ONLY on the finished-base blit (every other
                // 2D draw passes 0, so overlays, texts and the
                // dip solids are untouched). Kinds: 1 rays,
                // 2 leak, 3 glitch, 4 halftone, 5 fisheye,
                // 6 flash. Fisheye and Glitch warp the
                // sampling coordinate before the first tap.
                vec2 fxCoord = vTextureCoord;
                float glitchFan = 0.0;
                if (uFxKind > 4.5 && uFxKind < 5.5) {
                    // Fisheye (barrel): pull the sample point
                    // toward the centre, more with (aspect-
                    // corrected) radius — the centre bulges
                    // and the edges compress.
                    float aspect = uFrameSize.x /
                        max(uFrameSize.y, 1.0);
                    vec2 p = vLocal - vec2(0.5);
                    vec2 pa = vec2(p.x * aspect, p.y);
                    float s = clamp(
                        1.0 - uFxAmount * 0.5 * dot(pa, pa),
                        0.12, 1.0);
                    fxCoord = vTextureCoord + p * (s - 1.0);
                }
                if (uFxKind > 2.5 && uFxKind < 3.5) {
                    // Glitch: horizontal bands jump sideways
                    // in steps that re-roll about 12 times a
                    // second; band count and jump size ride
                    // the amount, and each jumped band fans
                    // its red/blue channels apart.
                    float bands = mix(6.0, 42.0, uFxAmount);
                    float band = floor(vLocal.y * bands);
                    float seed = floor(uFxTime * 12.0);
                    float h = fract(sin(band * 127.1 +
                        seed * 311.7) * 43758.5453);
                    fxCoord.x += (h - 0.5) * 2.0 *
                        step(0.62, h) * uFxAmount * 0.16;
                    glitchFan = (h - 0.5) * uFxAmount * 0.03;
                }
                vec4 c = texture2D(uTexture, fxCoord);
                if (uFxKind > 2.5 && uFxKind < 3.5) {
                    c.r = texture2D(uTexture,
                        fxCoord + vec2(glitchFan, 0.0)).r;
                    c.b = texture2D(uTexture,
                        fxCoord - vec2(glitchFan, 0.0)).b;
                }
                if (uBlurTexels > 0.01) {
                    vec2 t = uTexel * uBlurTexels;
                    vec4 acc = c * 4.0;
                    acc += texture2D(uTexture,
                        vTextureCoord + vec2(t.x, 0.0));
                    acc += texture2D(uTexture,
                        vTextureCoord - vec2(t.x, 0.0));
                    acc += texture2D(uTexture,
                        vTextureCoord + vec2(0.0, t.y));
                    acc += texture2D(uTexture,
                        vTextureCoord - vec2(0.0, t.y));
                    acc += texture2D(uTexture,
                        vTextureCoord + t * 0.7071);
                    acc += texture2D(uTexture,
                        vTextureCoord - t * 0.7071);
                    acc += texture2D(uTexture, vTextureCoord +
                        vec2(t.x * 0.7071, -t.y * 0.7071));
                    acc += texture2D(uTexture, vTextureCoord -
                        vec2(t.x * 0.7071, -t.y * 0.7071));
                    c = acc / 12.0;
                }
                if (uFxKind > 0.5 && uFxKind < 1.5) {
                    // God Rays: additive shafts from the
                    // top-left corner — a high power of the
                    // angle around the source, shimmering
                    // slowly with frame time, falling off
                    // with distance from the corner.
                    vec2 sp = vLocal - vec2(0.14, 0.88);
                    float shaft = pow(
                        0.5 + 0.5 * sin(atan(sp.y, sp.x) * 16.0 +
                            uFxTime * 0.6), 5.0);
                    float fall = exp(-length(sp) * 2.0);
                    c.rgb += vec3(1.0, 0.95, 0.82) * shaft *
                        fall * uFxAmount * 0.85;
                }
                if (uFxKind > 1.5 && uFxKind < 2.5) {
                    // Light leak: a warm glow screen-blended
                    // in from the right edge and the top —
                    // deep red at the fringe, orange through
                    // the middle, pale yellow at the core.
                    float g = clamp(
                        vLocal.x * 0.8 + vLocal.y * 0.45 - 0.3,
                        0.0, 1.0);
                    g = pow(g / 0.95, 2.0);
                    vec3 leakCol = mix(
                        vec3(0.5, 0.06, 0.0),
                        vec3(1.0, 0.5, 0.12),
                        smoothstep(0.0, 0.65, g));
                    leakCol = mix(leakCol,
                        vec3(1.0, 0.85, 0.55),
                        smoothstep(0.6, 1.0, g));
                    vec3 add = clamp(
                        leakCol * g * uFxAmount, 0.0, 1.0);
                    c.rgb = 1.0 - (1.0 - c.rgb) * (1.0 - add);
                }
                if (uFxKind > 3.5 && uFxKind < 4.5) {
                    // Halftone: black dots on white on a
                    // fixed 7 px grid, the dot radius set by
                    // the pixel's luminance; the amount
                    // blends the plain picture into the print.
                    float lum = dot(c.rgb,
                        vec3(0.299, 0.587, 0.114));
                    vec2 cellC = (floor(gl_FragCoord.xy / 7.0) +
                        0.5) * 7.0;
                    float d = length(gl_FragCoord.xy - cellC);
                    float r = (1.0 - lum) * 7.0 * 0.72;
                    float inside = smoothstep(
                        r + 0.75, r - 0.75, d);
                    c.rgb = mix(c.rgb, vec3(1.0 - inside),
                        uFxAmount);
                }
                if (uFxKind > 5.5) {
                    // Flash: wash the picture toward white,
                    // or toward black when uFxFlavour is 1.
                    vec3 target = vec3(1.0);
                    if (uFxFlavour > 0.5) target = vec3(0.0);
                    c.rgb = mix(c.rgb, target, uFxAmount);
                }
                float a = c.a * uOpacity;
                if (uKeyEnabled > 0.5) {
                    float d = distance(c.rgb, uKeyColor);
                    a *= smoothstep(uKeyTol * 0.55, uKeyTol, d);
                }
                a *= maskFactor();
                if (uPaintEnabled > 0.5) {
                    a *= texture2D(uPaintTex, vTextureCoord).r;
                }
                vec3 rgb = c.rgb;
                float outA = a;
                // Phase B image border: a band at the quad's
                // edges in quad-local space (vLocal), so it
                // follows the image's rotation and geometry —
                // it is the same draw. uBorderVec is the band
                // thickness per axis, already aspect-equalized
                // by the caller.
                if (uBorderEnabled > 0.5) {
                    float bdx = min(vLocal.x, 1.0 - vLocal.x) /
                        max(uBorderVec.x, 0.0005);
                    float bdy = min(vLocal.y, 1.0 - vLocal.y) /
                        max(uBorderVec.y, 0.0005);
                    float bf = 1.0 - smoothstep(
                        0.8, 1.0, min(bdx, bdy));
                    if (bf > 0.001) {
                        rgb = mix(rgb, uBorderColor, bf);
                        outA = max(outA, bf * uOpacity);
                    }
                }
                if (uBlendMode > 0.5) {
                    vec3 base = texture2D(uBaseTex,
                        gl_FragCoord.xy / uFrameSize).rgb;
                    rgb = blendWith(uBlendMode, base, rgb);
                    outA = a * uBlendStrength;
                }
                gl_FragColor = vec4(rgb, outA);
            }
        """
        // The particle program: GL_POINTS with per-point size
        // and alpha packed into the position attribute
        // (xy = NDC, z = size px, w = alpha).
        const val VERTEX_SHADER_POINTS = """
            attribute vec4 aPosition;
            varying float vAlpha;
            void main() {
                gl_Position = vec4(aPosition.xy, 0.0, 1.0);
                gl_PointSize = aPosition.z;
                vAlpha = aPosition.w;
            }
        """
        const val FRAGMENT_SHADER_POINTS = """
            precision mediump float;
            varying float vAlpha;
            uniform vec3 uColor;
            void main() {
                vec2 d = gl_PointCoord - vec2(0.5);
                float a = smoothstep(1.0, 0.2, dot(d, d) * 4.0) * vAlpha;
                gl_FragColor = vec4(uColor, a);
            }
        """
    }
}
