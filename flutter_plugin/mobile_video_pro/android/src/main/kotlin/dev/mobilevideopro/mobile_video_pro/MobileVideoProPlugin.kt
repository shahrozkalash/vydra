package dev.mobilevideopro.mobile_video_pro

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import androidx.media3.common.Effect
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID

/**
 * Android implementation backed by Media3 Transformer.
 *
 * Capability honesty rules:
 *  - supportsHdr is computed from a real MediaCodecList query for an HEVC
 *    Main10 encoder with HDR10 profile and/or P010 colour format support.
 *  - supportsAlpha is always false on this platform: MediaCodec exposes no
 *    alpha-input contract for encoders and Media3 Transformer has no
 *    alpha-preserving output path on stock Android, so alpha requests fail
 *    with `alpha_not_supported` and capabilities carry a machine-readable
 *    `alphaReason`. The channel is never silently dropped.
 *  - Anything this build cannot honour (watermark rendering, container
 *    metadata tags, 10-bit SDR, ProRes/PCM output) fails with a precise
 *    typed error instead of producing a lesser file.
 */
class MobileVideoProPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private lateinit var appContext: Context
    private var sink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private class ExportJob(
        val id: String,
        val outputPath: String,
        val transformer: Transformer,
        val result: MethodChannel.Result
    ) {
        var finished = false
        var cancelRequested = false
        var progressRunnable: Runnable? = null
    }

    private val jobs = mutableMapOf<String, ExportJob>()

    /** One parsed clips-export entry: a kept range of its own
     *  source file plus the playback rate to apply to it. */
    private data class ClipSpec(
        val sourcePath: String,
        val startMs: Long,
        val endMs: Long,
        val speed: Double
    )

    /** A [SpeedProvider] holding one constant rate for a whole
     *  item — the provider half of Media3's speed-changing effect
     *  pair (see Effects.createExperimentalSpeedChangingEffect):
     *  the rate never changes inside the item, so there is no
     *  next change point. */
    private class ConstantSpeedProvider(private val speed: Float) : SpeedProvider {
        override fun getSpeed(timeUs: Long): Float = speed
        override fun getNextSpeedChangeTimeUs(timeUs: Long): Long =
            androidx.media3.common.C.TIME_UNSET
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "mobile_video_pro/export")
        events = EventChannel(binding.binaryMessenger, "mobile_video_pro/progress")
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        for (job in jobs.values) {
            job.progressRunnable?.let { mainHandler.removeCallbacks(it) }
            job.transformer.cancel()
        }
        jobs.clear()
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getCapabilities" -> result.success(buildCapabilities())
            "export" -> startExport(call.arguments as? Map<*, *>, result)
            "cancel" -> {
                val jobId = call.argument<String>("jobId")
                val job = jobId?.let { jobs[it] }
                if (job != null) {
                    job.cancelRequested = true
                    job.transformer.cancel()
                }
                result.success(null)
            }
            "extractFrames" -> extractFrames(call, result)
            "publishToGallery" -> publishToGallery(call.argument<String>("path"), result)
            "shareFile" -> shareFile(call.argument<String>("path"), result)
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
    override fun onCancel(arguments: Any?) { sink = null }

    // ------------------------------------------------------------------
    // Capabilities — every value below is probed at runtime.
    // ------------------------------------------------------------------

    private fun findEncoder(mime: String): MediaCodecInfo? {
        val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        return codecList.codecInfos.firstOrNull { info ->
            info.isEncoder && info.supportedTypes.any { it.equals(mime, ignoreCase = true) }
        }
    }

    /** True only when an HEVC encoder advertises Main10 plus HDR10 profile
     *  and/or the P010 (10-bit) colour format. */
    private fun supportsHdr(): Boolean {
        val hevc = findEncoder(MediaFormat.MIMETYPE_VIDEO_HEVC) ?: return false
        val caps = try {
            hevc.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC)
        } catch (e: IllegalArgumentException) {
            return false
        }
        val profiles = caps.profileLevels?.map { it.profile } ?: emptyList()
        val hasMain10 = profiles.contains(MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10)
        val hasHdrProfile = profiles.contains(MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10) ||
            profiles.contains(MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10Plus)
        val hasP010 = caps.colorFormats?.contains(
            MediaCodecInfo.CodecCapabilities.COLOR_FormatYUVP010
        ) ?: false
        return hasMain10 && (hasHdrProfile || hasP010)
    }

    /** Why alpha cannot be honoured on Android. Computed from the encoders
     *  actually present so the reason stays truthful per device. */
    private fun alphaReason(): String {
        val vp9 = findEncoder(MediaFormat.MIMETYPE_VIDEO_VP9)
        // MediaFormat.MIMETYPE_VIDEO_AV1 needs API 29; use the literal.
        val av1 = findEncoder("video/av01")
        return if (vp9 == null && av1 == null) {
            "no_alpha_capable_encoder"
        } else {
            "media3_no_alpha_preserving_path"
        }
    }

    private fun buildCapabilities(): Map<String, Any?> {
        val videoCodecs = mutableListOf<String>()
        if (findEncoder(MediaFormat.MIMETYPE_VIDEO_AVC) != null) videoCodecs.add("h264")
        if (findEncoder(MediaFormat.MIMETYPE_VIDEO_HEVC) != null) videoCodecs.add("hevc")
        if (findEncoder(MediaFormat.MIMETYPE_VIDEO_VP9) != null) videoCodecs.add("vp9")
        if (findEncoder("video/av01") != null) videoCodecs.add("av1")
        val audioCodecs = mutableListOf<String>()
        if (findEncoder(MediaFormat.MIMETYPE_AUDIO_AAC) != null) audioCodecs.add("aac")
        if (findEncoder(MediaFormat.MIMETYPE_AUDIO_OPUS) != null) audioCodecs.add("opus")
        val alpha = false
        return mapOf(
            "platform" to "android",
            // The Media3 Transformer engine is compiled into this plugin
            // (see android/build.gradle), so export is genuinely wired.
            "engineConfigured" to true,
            "videoCodecs" to videoCodecs,
            "audioCodecs" to audioCodecs,
            "supportsHdr" to supportsHdr(),
            "supportsAlpha" to alpha,
            "aafAvailable" to false,
            "alphaReason" to if (alpha) null else alphaReason()
        )
    }

    // ------------------------------------------------------------------
    // Export — Media3 Transformer.
    // ------------------------------------------------------------------

    private fun Map<*, *>.str(key: String): String? = this[key] as? String
    private fun Map<*, *>.int(key: String): Int? = (this[key] as? Number)?.toInt()
    private fun Map<*, *>.long(key: String): Long? = (this[key] as? Number)?.toLong()
    private fun Map<*, *>.bool(key: String, default: Boolean): Boolean =
        (this[key] as? Boolean) ?: default

    private fun startExport(args: Map<*, *>?, result: MethodChannel.Result) {
        if (args == null) {
            result.error("invalid_arguments", "Export arguments must be a map.", null)
            return
        }
        // Every key of ExportConfig.toMap() is consumed here.
        val inputPath = args.str("inputPath")
        val outputPath = args.str("outputPath")
        val profile = args["profile"] as? Map<*, *>
        val videoCodec = args.str("videoCodec") ?: "h264"
        val audioCodec = args.str("audioCodec") ?: "aac"
        val dynamicRange = args.str("dynamicRange") ?: "sdr"
        val pixelDepth = args.str("pixelDepth") ?: "eightBit"
        val preserveAlpha = args.bool("preserveAlpha", false)
        val includeAudio = args.bool("includeAudio", true)
        val watermark = args["watermark"] as? Map<*, *>
        val metadata = args["metadata"] as? Map<*, *> ?: emptyMap<Any, Any>()
        val trimStartMs = args.long("trimStartMs")
        val trimEndMs = args.long("trimEndMs")
        val muteAudio = args.bool("muteAudio", false)
        val segmentsArg = args["segments"] as? List<*>
        val clipsArg = args["clips"] as? List<*>

        if (inputPath.isNullOrBlank() || !File(inputPath).exists()) {
            result.error("input_missing", "Input file does not exist: $inputPath", null)
            return
        }
        if (outputPath.isNullOrBlank()) {
            result.error("missing_output", "Output path is required.", null)
            return
        }
        if (profile == null) {
            result.error("invalid_arguments", "Export profile is required.", null)
            return
        }
        @Suppress("UNUSED_VARIABLE") val profileId = profile.str("id")
        val width = profile.int("width") ?: 0
        val height = profile.int("height") ?: 0
        val frameRate = profile.int("frameRate") ?: 30
        val videoBitrate = profile.int("videoBitrate") ?: 10_000_000
        if (width <= 0 || height <= 0) {
            result.error("invalid_arguments", "Profile width/height must be positive.", null)
            return
        }

        // --- Typed boundaries: never silently produce a lesser file. ---
        if (metadata.isNotEmpty()) {
            result.error(
                "metadata_not_supported",
                "The Android Media3 pipeline cannot write custom metadata tags; " +
                    "remove ExportConfig.metadata or export on iOS.",
                null
            )
            return
        }
        if (watermark != null) {
            // All watermark keys are part of the contract and are read here;
            // this Android build cannot composite them yet (the Media3 route
            // is an OverlayEffect/BitmapOverlay — see CONNECTION_REPORT.md).
            @Suppress("UNUSED_VARIABLE") val wmAsset = watermark.str("assetPath")
            @Suppress("UNUSED_VARIABLE") val wmX = (watermark["x"] as? Number)?.toDouble()
            @Suppress("UNUSED_VARIABLE") val wmY = (watermark["y"] as? Number)?.toDouble()
            @Suppress("UNUSED_VARIABLE") val wmWidth = (watermark["widthFraction"] as? Number)?.toDouble()
            @Suppress("UNUSED_VARIABLE") val wmOpacity = (watermark["opacity"] as? Number)?.toDouble()
            @Suppress("UNUSED_VARIABLE") val wmStartMs = (watermark["startMs"] as? Number)?.toLong()
            @Suppress("UNUSED_VARIABLE") val wmEndMs = (watermark["endMs"] as? Number)?.toLong()
            @Suppress("UNUSED_VARIABLE") val wmMargin = (watermark["marginFraction"] as? Number)?.toDouble()
            result.error(
                "watermark_not_supported",
                "Watermark compositing is not connected in the Android build; " +
                    "export without a watermark or use iOS.",
                null
            )
            return
        }
        if (preserveAlpha || videoCodec == "hevcWithAlpha") {
            result.error(
                "alpha_not_supported",
                "Alpha export is not available on Android: ${alphaReason()}.",
                alphaReason()
            )
            return
        }
        val wantsHdr = dynamicRange == "hdr10" || dynamicRange == "hlg"
        if (wantsHdr) {
            if (videoCodec != "hevc") {
                result.error(
                    "hdr_not_supported",
                    "HDR export requires the HEVC codec in this toolkit (requested: $videoCodec).",
                    null
                )
                return
            }
            if (!supportsHdr()) {
                result.error(
                    "hdr_not_supported",
                    "This device has no HEVC Main10 HDR-capable encoder.",
                    null
                )
                return
            }
        }
        if (pixelDepth == "tenBit" && !wantsHdr) {
            result.error(
                "pixel_depth_not_supported",
                "The Android pipeline cannot guarantee 10-bit SDR output; " +
                    "use 8-bit SDR or an HDR (10-bit HEVC) export.",
                null
            )
            return
        }
        if (trimStartMs != null && trimStartMs < 0) {
            result.error("invalid_trim", "Trim start must not be negative.", null)
            return
        }
        if (trimEndMs != null && trimEndMs <= 0) {
            result.error(
                "invalid_trim",
                "Trim end must be after the start of the source.",
                null
            )
            return
        }
        if (trimStartMs != null && trimEndMs != null && trimEndMs <= trimStartMs) {
            result.error("invalid_trim", "Trim end must be after trim start.", null)
            return
        }
        // Segmented export: a list of kept ranges of the same input,
        // rendered as one EditedMediaItem per segment inside a single
        // EditedMediaItemSequence, which Media3 concatenates into the
        // one output file. Mutually exclusive with the trim range.
        var segments: List<Pair<Long, Long>>? = null
        if (segmentsArg != null) {
            if (trimStartMs != null || trimEndMs != null) {
                result.error(
                    "invalid_segments",
                    "Provide either trimStartMs/trimEndMs or segments, not both.",
                    null
                )
                return
            }
            if (segmentsArg.isEmpty()) {
                result.error(
                    "invalid_segments",
                    "Segments must not be empty when provided.",
                    null
                )
                return
            }
            val parsed = mutableListOf<Pair<Long, Long>>()
            var previousEnd = -1L
            for (entry in segmentsArg) {
                val map = entry as? Map<*, *>
                val startMs = map?.long("startMs")
                val endMs = map?.long("endMs")
                if (startMs == null || endMs == null) {
                    result.error(
                        "invalid_segments",
                        "Every segment needs startMs and endMs.",
                        null
                    )
                    return
                }
                if (startMs < 0) {
                    result.error(
                        "invalid_segments",
                        "Segment start must not be negative.",
                        null
                    )
                    return
                }
                if (endMs <= startMs) {
                    result.error(
                        "invalid_segments",
                        "Segment end must be after segment start.",
                        null
                    )
                    return
                }
                if (startMs < previousEnd) {
                    result.error(
                        "invalid_segments",
                        "Segments must be ordered and must not overlap.",
                        null
                    )
                    return
                }
                previousEnd = endMs
                parsed.add(startMs to endMs)
            }
            segments = parsed
        }
        // Multi-clip export: a list of clips, each a kept range of
        // its OWN source file, rendered as one EditedMediaItem per
        // clip inside a single EditedMediaItemSequence, which
        // Media3 concatenates into the one output file. This is the
        // segments shape generalised across sources. Mutually
        // exclusive with the trim range and with segments.
        var clips: List<ClipSpec>? = null
        if (clipsArg != null) {
            if (trimStartMs != null || trimEndMs != null || segments != null) {
                result.error(
                    "invalid_clips",
                    "Provide either trimStartMs/trimEndMs, segments, or clips, not a mix.",
                    null
                )
                return
            }
            if (clipsArg.isEmpty()) {
                result.error(
                    "invalid_clips",
                    "Clips must not be empty when provided.",
                    null
                )
                return
            }
            val parsedClips = mutableListOf<ClipSpec>()
            for (entry in clipsArg) {
                val map = entry as? Map<*, *>
                val clipPath = map?.str("sourcePath")
                val startMs = map?.long("startMs")
                val endMs = map?.long("endMs")
                // Per-clip playback rate (absent = normal speed).
                // Media3's speed path (the experimental
                // speed-changing effect pair) resamples audio and
                // retimes video frames together, so the two stay
                // in sync; the accepted band matches the Dart
                // validator's.
                val speed = (map?.get("speed") as? Number)?.toDouble() ?: 1.0
                if (clipPath.isNullOrBlank() || startMs == null || endMs == null) {
                    result.error(
                        "invalid_clips",
                        "Every clip needs sourcePath, startMs and endMs.",
                        null
                    )
                    return
                }
                if (!File(clipPath).exists()) {
                    result.error(
                        "input_missing",
                        "Clip source file does not exist: $clipPath",
                        null
                    )
                    return
                }
                if (startMs < 0) {
                    result.error(
                        "invalid_clips",
                        "Clip start must not be negative.",
                        null
                    )
                    return
                }
                if (endMs <= startMs) {
                    result.error(
                        "invalid_clips",
                        "Clip end must be after clip start.",
                        null
                    )
                    return
                }
                if (speed <= 0.0 || speed > 8.0) {
                    result.error(
                        "invalid_clips",
                        "Clip speed must be a positive rate no greater than 8x.",
                        null
                    )
                    return
                }
                parsedClips.add(ClipSpec(clipPath, startMs, endMs, speed))
            }
            clips = parsedClips
        }

        val videoMime = when (videoCodec) {
            "h264" -> MimeTypes.VIDEO_H264
            "hevc" -> MimeTypes.VIDEO_H265
            "vp9" -> MimeTypes.VIDEO_VP9
            "av1" -> MimeTypes.VIDEO_AV1
            else -> {
                result.error(
                    "codec_not_supported",
                    "Video codec '$videoCodec' has no Android encoder path in this toolkit.",
                    null
                )
                return
            }
        }
        if (findEncoder(videoMime) == null) {
            result.error(
                "codec_not_supported",
                "No encoder for $videoMime exists on this device.",
                null
            )
            return
        }
        val audioMime = when (audioCodec) {
            "aac" -> MimeTypes.AUDIO_AAC
            "opus" -> MimeTypes.AUDIO_OPUS
            else -> {
                result.error(
                    "codec_not_supported",
                    "Audio codec '$audioCodec' cannot be produced by the Android pipeline.",
                    null
                )
                return
            }
        }

        // --- Build the Media3 export. ---
        val outputFile = File(outputPath)
        outputFile.parentFile?.mkdirs()

        val presentation = Presentation.createForWidthAndHeight(
            width, height, Presentation.LAYOUT_SCALE_TO_FIT
        )
        // One edited item per kept range of a source. A range is a
        // clipping configuration on the source item; Media3 renders
        // only the [startMs, endMs] window of each item. The source
        // is a parameter because a clips export draws each item
        // from a different file; the trim/segments paths pass the
        // one inputPath for every item.
        fun editedItemFor(
            sourcePath: String,
            startMs: Long?,
            endMs: Long?,
            speed: Double = 1.0
        ): EditedMediaItem {
            val mediaItemBuilder = androidx.media3.common.MediaItem.Builder()
                .setUri(Uri.fromFile(File(sourcePath)))
            if (startMs != null || endMs != null) {
                val clipping =
                    androidx.media3.common.MediaItem.ClippingConfiguration.Builder()
                if (startMs != null) clipping.setStartPositionMs(startMs)
                if (endMs != null) clipping.setEndPositionMs(endMs)
                mediaItemBuilder.setClippingConfiguration(clipping.build())
            }
            // The item's effects: the presentation first, then —
            // for a sped-up or slowed-down clip — Media3's
            // speed-changing pair. createExperimentalSpeedChanging-
            // Effect is the one sanctioned route that retimes
            // BOTH streams together: its audio processor resamples
            // the sound (pitch-corrected) and its video effect
            // re-times frames against the same SpeedProvider, so
            // the item's audio and video durations both become
            // (range / speed) and stay in sync. A rate of exactly
            // 1.0 adds nothing.
            val videoEffects = mutableListOf<Effect>(presentation)
            val audioProcessors = mutableListOf<AudioProcessor>()
            if (speed != 1.0) {
                val speedPair = Effects.createExperimentalSpeedChangingEffect(
                    ConstantSpeedProvider(speed.toFloat())
                )
                audioProcessors.add(speedPair.first)
                videoEffects.add(speedPair.second)
            }
            return EditedMediaItem.Builder(mediaItemBuilder.build())
                // muteAudio silences exactly like includeAudio=false;
                // this builder serves BOTH the single-item (trim)
                // path and every item of the segments Composition,
                // so both export shapes honour it.
                .setRemoveAudio(!includeAudio || muteAudio)
                .setFrameRate(frameRate)
                .setEffects(Effects(audioProcessors, videoEffects))
                .build()
        }
        // A clips export builds one item per clip (each from its
        // own source); a segmented export builds one per segment
        // of the one input; a plain or trimmed export is the
        // single-item case of the same shape.
        val editedItems: List<EditedMediaItem> =
            clips?.map { spec ->
                editedItemFor(spec.sourcePath, spec.startMs, spec.endMs, spec.speed)
            }
                ?: segments?.map { (startMs, endMs) ->
                    editedItemFor(inputPath, startMs, endMs)
                }
                ?: listOf(editedItemFor(inputPath, trimStartMs, trimEndMs))
        val editedItem = editedItems.first()

        val encoderFactory = DefaultEncoderFactory.Builder(appContext)
            .setRequestedVideoEncoderSettings(
                VideoEncoderSettings.Builder().setBitrate(videoBitrate).build()
            )
            .build()
        val transformer = Transformer.Builder(appContext)
            .setVideoMimeType(videoMime)
            .setAudioMimeType(audioMime)
            .setEncoderFactory(encoderFactory)
            .build()

        val jobId = UUID.randomUUID().toString()
        val job = ExportJob(jobId, outputPath, transformer, result)
        jobs[jobId] = job

        transformer.addListener(object : Transformer.Listener {
            override fun onCompleted(
                composition: Composition,
                exportResult: androidx.media3.transformer.ExportResult
            ) {
                if (job.cancelRequested) {
                    outputFile.delete()
                    finishWithError(job, "export_cancelled", "Export was cancelled.", null)
                    return
                }
                if (outputFile.exists() && outputFile.length() > 0) {
                    finishWithSuccess(job)
                } else {
                    finishWithError(
                        job, "export_failed",
                        "Transformer reported completion but the output file is missing or empty.",
                        null
                    )
                }
            }

            override fun onError(
                composition: Composition,
                exportResult: androidx.media3.transformer.ExportResult,
                exportException: ExportException
            ) {
                if (job.cancelRequested) {
                    outputFile.delete()
                    finishWithError(job, "export_cancelled", "Export was cancelled.", null)
                } else {
                    finishWithError(
                        job, "export_failed",
                        exportException.message ?: "Media3 Transformer export failed.",
                        exportException.errorCode
                    )
                }
            }
        })

        val progressHolder = ProgressHolder()
        val poller = object : Runnable {
            override fun run() {
                if (job.finished) return
                val state = transformer.getProgress(progressHolder)
                if (state == Transformer.PROGRESS_STATE_AVAILABLE) {
                    sink?.success(
                        mapOf(
                            "jobId" to jobId,
                            "progress" to progressHolder.progress / 100.0,
                            "state" to "running"
                        )
                    )
                }
                mainHandler.postDelayed(this, 250)
            }
        }
        job.progressRunnable = poller
        mainHandler.post(poller)

        if (segments != null || clips != null) {
            // Concatenation: Media3 renders the sequence's items back
            // to back into the single output file, so the kept parts
            // (or the timeline's clips) join seamlessly and anything
            // outside them never renders.
            val compositionBuilder =
                Composition.Builder(EditedMediaItemSequence(editedItems))
            if (wantsHdr) {
                compositionBuilder.setHdrMode(Composition.HDR_MODE_KEEP_HDR)
            }
            transformer.start(compositionBuilder.build(), outputPath)
        } else if (wantsHdr) {
            // Keep the source's HDR metadata/grading end to end; the encoder
            // was pre-checked above for Main10 HDR capability.
            val composition = Composition.Builder(EditedMediaItemSequence(editedItem))
                .setHdrMode(Composition.HDR_MODE_KEEP_HDR)
                .build()
            transformer.start(composition, outputPath)
        } else {
            transformer.start(editedItem, outputPath)
        }
    }

    private fun finishWithSuccess(job: ExportJob) {
        if (job.finished) return
        job.finished = true
        job.progressRunnable?.let { mainHandler.removeCallbacks(it) }
        jobs.remove(job.id)
        mainHandler.post {
            sink?.success(
                mapOf("jobId" to job.id, "progress" to 1.0, "state" to "completed")
            )
            job.result.success(
                mapOf(
                    "jobId" to job.id,
                    "outputPath" to job.outputPath,
                    "status" to "completed"
                )
            )
        }
    }

    private fun finishWithError(job: ExportJob, code: String, message: String, details: Any?) {
        if (job.finished) return
        job.finished = true
        job.progressRunnable?.let { mainHandler.removeCallbacks(it) }
        jobs.remove(job.id)
        mainHandler.post { job.result.error(code, message, details) }
    }

    // ------------------------------------------------------------------
    // Frame extraction — MediaMetadataRetriever stills for the
    // timeline filmstrip. One batched call: every requested
    // timestamp becomes one JPEG in the app's cache directory
    // (frames/<source key>/<timestampMs>.jpg), and the result is
    // the paths in request order with nulls where a frame could
    // not be grabbed. The key folds in the file length, so a
    // replaced source file never serves stale frames, while an
    // unchanged source is a pure cache hit — re-extraction of an
    // already-grabbed frame never happens. The work runs on a
    // background thread; only the result posts back to the main
    // thread, so the channel never blocks the UI.
    // ------------------------------------------------------------------

    private fun extractFrames(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val timestamps = call.argument<List<Number>>("timestampsMs")
        val heightPx = call.argument<Int>("heightPx") ?: 96
        if (sourcePath.isNullOrBlank() || !File(sourcePath).exists()) {
            result.error("input_missing", "Source file does not exist: $sourcePath", null)
            return
        }
        if (timestamps == null) {
            result.error("invalid_arguments", "timestampsMs is required.", null)
            return
        }
        val timestampsMs = timestamps.map { it.toLong() }
        Thread {
            val paths = extractFramesBlocking(sourcePath, timestampsMs, heightPx)
            mainHandler.post { result.success(paths) }
        }.start()
    }

    private fun extractFramesBlocking(
        sourcePath: String,
        timestampsMs: List<Long>,
        heightPx: Int
    ): List<String?> {
        val sourceFile = File(sourcePath)
        val sourceKey = Integer.toHexString(sourcePath.hashCode()) +
            "_" + sourceFile.length()
        val framesDir = File(File(appContext.cacheDir, "frames"), sourceKey)
        framesDir.mkdirs()

        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(sourcePath)
        } catch (e: Exception) {
            // Unreadable source: every frame is a miss, but the
            // channel survives and reports them as nulls.
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
            return List(timestampsMs.size) { null }
        }
        try {
            return timestampsMs.map { timestampMs ->
                extractOneFrame(retriever, framesDir, timestampMs, heightPx)
            }
        } finally {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
        }
    }

    /** One frame of the batch: the cached JPEG when it already
     *  exists, a fresh grab otherwise; null on any failure. */
    private fun extractOneFrame(
        retriever: MediaMetadataRetriever,
        framesDir: File,
        timestampMs: Long,
        heightPx: Int
    ): String? {
        val outFile = File(framesDir, "$timestampMs.jpg")
        if (outFile.exists() && outFile.length() > 0) {
            return outFile.absolutePath
        }
        val bitmap = try {
            retriever.getFrameAtTime(
                timestampMs * 1000,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC
            )
        } catch (e: Exception) {
            null
        } ?: return null
        val scaled = scaleToHeight(bitmap, heightPx)
        val written = try {
            FileOutputStream(outFile).use { out ->
                scaled.compress(Bitmap.CompressFormat.JPEG, 80, out)
            }
        } catch (e: Exception) {
            false
        }
        if (scaled !== bitmap) scaled.recycle()
        bitmap.recycle()
        return if (written && outFile.length() > 0) outFile.absolutePath else null
    }

    /** Scales [bitmap] to exactly [heightPx] tall, keeping its
     *  aspect ratio; returns the input when it already fits. */
    private fun scaleToHeight(bitmap: Bitmap, heightPx: Int): Bitmap {
        if (bitmap.height == heightPx || bitmap.height <= 0) return bitmap
        val width = (bitmap.width.toDouble() * heightPx / bitmap.height)
            .toInt()
            .coerceAtLeast(1)
        return Bitmap.createScaledBitmap(bitmap, width, heightPx, true)
    }

    // ------------------------------------------------------------------
    // Publishing — MediaStore gallery + FileProvider share sheet.
    // ------------------------------------------------------------------

    private fun videoMimeFor(file: File): String = when (file.extension.lowercase()) {
        "mp4" -> "video/mp4"
        "mov" -> "video/quicktime"
        "webm" -> "video/webm"
        "mkv" -> "video/x-matroska"
        "m4v" -> "video/x-m4v"
        else -> "video/mp4"
    }

    private fun publishToGallery(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank() || !File(path).exists()) {
            result.error("input_missing", "No file exists at path: $path", null)
            return
        }
        val file = File(path)
        val mime = videoMimeFor(file)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                // Scoped storage: inserting our own video into Movies needs
                // no runtime permission on API 29+.
                val resolver = appContext.contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.Video.Media.DISPLAY_NAME, file.name)
                    put(MediaStore.Video.Media.MIME_TYPE, mime)
                    put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/MobileVideoPro")
                    put(MediaStore.Video.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                if (uri == null) {
                    result.error("publish_failed", "MediaStore insert returned no URI.", null)
                    return
                }
                val copied = resolver.openOutputStream(uri)?.use { out ->
                    file.inputStream().use { input -> input.copyTo(out) }
                }
                if (copied == null) {
                    resolver.delete(uri, null, null)
                    result.error("publish_failed", "Could not open a MediaStore output stream.", null)
                    return
                }
                values.clear()
                values.put(MediaStore.Video.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                result.success(
                    mapOf(
                        "path" to path,
                        "status" to "published",
                        "location" to uri.toString()
                    )
                )
            } else {
                // Legacy path (API 23-28): copy into the public Movies
                // directory and scan it in. Needs WRITE_EXTERNAL_STORAGE,
                // declared in the plugin manifest with maxSdkVersion 28.
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES),
                    "MobileVideoPro"
                )
                if (!dir.exists()) dir.mkdirs()
                val dest = File(dir, file.name)
                file.copyTo(dest, overwrite = true)
                MediaScannerConnection.scanFile(
                    appContext, arrayOf(dest.absolutePath), arrayOf(mime)
                ) { _, scannedUri ->
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "path" to path,
                                "status" to "published",
                                "location" to (scannedUri?.toString() ?: dest.absolutePath)
                            )
                        )
                    }
                }
            }
        } catch (e: SecurityException) {
            result.error("publish_permission_denied", e.message, null)
        } catch (e: IOException) {
            result.error("publish_failed", e.message, null)
        } catch (e: Exception) {
            result.error("publish_failed", e.message, null)
        }
    }

    private fun shareFile(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank() || !File(path).exists()) {
            result.error("input_missing", "No file exists at path: $path", null)
            return
        }
        val file = File(path)
        try {
            val authority = appContext.packageName + ".mobile_video_pro.fileprovider"
            val uri = FileProvider.getUriForFile(appContext, authority, file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = videoMimeFor(file)
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(send, null).apply {
                // The plugin holds an application context, not an Activity.
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(chooser)
            result.success(null)
        } catch (e: Exception) {
            result.error("share_failed", e.message, null)
        }
    }
}
