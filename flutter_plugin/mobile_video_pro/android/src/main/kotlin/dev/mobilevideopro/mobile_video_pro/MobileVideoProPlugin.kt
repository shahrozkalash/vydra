package dev.mobilevideopro.mobile_video_pro

import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Typeface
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
import android.provider.Settings
import android.text.SpannableString
import android.text.Spanned
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import androidx.core.content.FileProvider
import androidx.media3.common.Effect
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.SpeedProvider
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.OverlaySettings
import androidx.media3.effect.SingleColorLut
import androidx.media3.effect.TextOverlay
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.KeyStore
import java.security.MessageDigest
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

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
class MobileVideoProPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler, ActivityAware {
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private lateinit var appContext: Context
    private var sink: EventChannel.EventSink? = null

    /** Simple Door (Phase 8): the latest `vydra://plan` link a
     *  VIEW intent carried, held until Dart takes it via
     *  `takePendingPlanLink`. The stash survives the Dart side
     *  not being ready (cold start, no editor open yet). */
    private var pendingPlanLink: String? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Vydra Pass billing (M5): the current Activity (the Play
     *  purchase sheet needs one) and the lazily built billing
     *  manager. */
    private var activity: Activity? = null
    private var billingManager: BillingManager? = null

    private fun billing(): BillingManager {
        var m = billingManager
        if (m == null) {
            m = BillingManager(appContext, { activity }) { purchase ->
                try {
                    methods.invokeMethod("onPassPurchase", purchase)
                } catch (ignored: Exception) {
                    // Dart not ready: the purchase stays owned
                    // in Play and a later restore re-reads it.
                }
            }
            billingManager = m
        }
        return m
    }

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
     *  source file plus the playback rate to apply to it and its
     *  per-part mute (that item renders with its audio removed). */
    private data class ClipSpec(
        val sourcePath: String,
        val startMs: Long,
        val endMs: Long,
        val speed: Double,
        val muted: Boolean,
        val lut: SingleColorLut? = null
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

    /** One parsed text overlay: its window is on the EDIT (output)
     *  clock; x/y are the text centre as frame fractions (y down);
     *  sizeScale 1.0 ≈ 7% of the frame height. [animPreset] /
     *  [animDurationMs] are the Animation tool's shared spec and
     *  [trackPath] a 2D point track's samples on the EDIT clock —
     *  both render STEPPED through the item splitter below (see
     *  steppedText). */
    private data class TextSpec(
        val text: String,
        val startMs: Long,
        val endMs: Long,
        val x: Float,
        val y: Float,
        val sizeScale: Float,
        val colorArgb: Int,
        val bold: Boolean,
        val animPreset: String = "none",
        val animDurationMs: Long = 600,
        val trackPath: List<Triple<Long, Double, Double>>? = null
    )

    /** animation_tools.py's ease_out: 1 − (1−t)³ (the text
     *  stepper's copy of the shared animation spec — Dart's
     *  evaluateAnim and NativeMedia.kt's evaluateAnim are the
     *  other two copies; keep all three in step). */
    private fun animEaseOut(t: Double): Double {
        val c = t.coerceIn(0.0, 1.0)
        return 1 - (1 - c) * (1 - c) * (1 - c)
    }

    private fun animEaseOutBounce(t: Double): Double {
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

    /** Evaluates [spec]'s animation + track offset at EDIT time
     *  [tMs] and returns the stepped spec for the sub-item
     *  starting there: anchor shifted, size scaled, colour alpha
     *  multiplied. Media3 text overlays cannot rotate, so
     *  spinIn's rotation is dropped here (its scale still
     *  applies) — text animation is STEPPED, image-overlay
     *  animation in the GL composite pass is smooth; that is
     *  the documented difference between the two paths. */
    private fun steppedText(spec: TextSpec, tMs: Long): TextSpec {
        var dx = 0.0
        var dy = 0.0
        var scaleMul = 1.0
        var opacityMul = 1.0
        val path = spec.trackPath
        if (!path.isNullOrEmpty() && tMs >= path[0].first) {
            var best = path[0]
            for (p in path) {
                if (p.first <= tMs) best = p else break
            }
            dx += best.second
            dy += best.third
        }
        if (spec.animPreset != "none" && spec.animDurationMs > 0 &&
            spec.endMs > spec.startMs
        ) {
            val window = spec.endMs - spec.startMs
            val dur = minOf(spec.animDurationMs, window)
            if (spec.animPreset == "fadeOut") {
                opacityMul = animEaseOut(
                    (spec.endMs - tMs).toDouble() / dur
                )
            } else {
                val raw = (tMs - spec.startMs).toDouble() / dur
                val e = animEaseOut(raw)
                when (spec.animPreset) {
                    "fadeIn" -> opacityMul = e
                    "slideUp" -> dy += (1 - e) * 0.25
                    "slideDown" -> dy -= (1 - e) * 0.25
                    "slideLeft" -> dx += (1 - e) * 0.25
                    "slideRight" -> dx -= (1 - e) * 0.25
                    "scaleIn" -> scaleMul = 0.5 + 0.5 * e
                    "spinIn" -> scaleMul = 0.6 + 0.4 * e
                    "bounce" -> scaleMul =
                        0.3 + 0.7 * animEaseOutBounce(raw)
                }
            }
        }
        if (dx == 0.0 && dy == 0.0 && scaleMul == 1.0 && opacityMul == 1.0) {
            return spec
        }
        val alpha = ((spec.colorArgb ushr 24) * opacityMul)
            .toInt().coerceIn(0, 255)
        return spec.copy(
            x = (spec.x + dx).coerceIn(0.0, 1.0).toFloat(),
            y = (spec.y + dy).coerceIn(0.0, 1.0).toFloat(),
            sizeScale = (spec.sizeScale * scaleMul).toFloat(),
            colorArgb = (alpha shl 24) or (spec.colorArgb and 0x00FFFFFF)
        )
    }

    /** The extra item-split points one text needs inside an
     *  item's edit span: its animation ramp sampled at ≤12 steps
     *  and its track path's sample times. Points outside
     *  (spanStart, spanEnd) are dropped by the caller. */
    private fun textStepCuts(spec: TextSpec): List<Long> {
        val cuts = mutableListOf<Long>()
        if (spec.animPreset != "none" && spec.animDurationMs > 0) {
            val steps = 12
            if (spec.animPreset == "fadeOut") {
                val rampStart = spec.endMs - spec.animDurationMs
                for (i in 1 until steps) {
                    cuts.add(rampStart + spec.animDurationMs * i / steps)
                }
            } else {
                for (i in 1 until steps) {
                    cuts.add(spec.startMs + spec.animDurationMs * i / steps)
                }
            }
        }
        spec.trackPath?.forEach { cuts.add(it.first) }
        return cuts
    }

    /** The uniform shape every timeline form (trim, segments,
     *  clips) is normalised into before items are built: one kept
     *  range of one source at one rate. Bounds are nullable only
     *  for the plain path's open-ended trim. [muted] is the
     *  per-part mute — only clips entries can carry it. */
    private data class ItemSpec(
        val sourcePath: String,
        val sourceStartMs: Long?,
        val sourceEndMs: Long?,
        val speed: Double,
        val muted: Boolean = false,
        val lut: SingleColorLut? = null
    )

    /** One parsed extra-audio-track entry: the source range
     *  starting at sourceInMs, lasting durationMs, placed at
     *  startOffsetMs on the edit clock. */
    private data class AudioClipSpec(
        val sourcePath: String,
        val startOffsetMs: Long,
        val durationMs: Long,
        val sourceInMs: Long
    )

    /** Builds the Media3 [TextOverlay] for one text spec against
     *  an output frame [frameHeight] px tall. The string carries
     *  its styling as spans (colour, bold, absolute size in px —
     *  the overlay rasterises at frame scale, so px map 1:1 onto
     *  the output frame). Position: OverlaySettings anchors
     *  are normalised device coordinates (x right, y UP, centre
     *  0,0, edges ±1); the spec's fractions (y DOWN) convert as
     *  ndcX = 2x − 1, ndcY = 1 − 2y, and anchoring the overlay's
     *  own centre (0,0) on that point centres the text there. */
    private fun textOverlayFor(spec: TextSpec, frameHeight: Int): TextOverlay {
        val spanned = SpannableString(spec.text)
        val length = spec.text.length
        if (length > 0) {
            spanned.setSpan(
                ForegroundColorSpan(spec.colorArgb),
                0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
            )
            if (spec.bold) {
                spanned.setSpan(
                    StyleSpan(Typeface.BOLD),
                    0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                )
            }
            val px = (spec.sizeScale * frameHeight * 0.07f)
                .roundToInt()
                .coerceIn(8, maxOf(frameHeight, 8))
            spanned.setSpan(
                AbsoluteSizeSpan(px),
                0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
            )
        }
        val settings = OverlaySettings.Builder()
            .setBackgroundFrameAnchor(spec.x * 2f - 1f, 1f - spec.y * 2f)
            .setOverlayFrameAnchor(0f, 0f)
            .build()
        return TextOverlay.createStaticTextOverlay(spanned, settings)
    }

    /** A media file's duration in milliseconds via the metadata
     *  retriever, or 0 when it cannot be read. Used to resolve an
     *  open-ended item range when text timing needs a concrete
     *  edit span. */
    private fun probeDurationMs(path: String): Long {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION
            )?.toLongOrNull() ?: 0L
        } catch (e: Exception) {
            0L
        } finally {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
        }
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
            "videoToGif" -> videoToGif(call, result)
            "scoreFrames" -> scoreFrames(call, result)
            "applyLutToImages" -> applyLutToImages(call, result)
            "compositePhoto" -> compositePhoto(call, result)
            "analyzeImage" -> analyzeImage(call, result)
            "reverseClip" -> reverseClip(call, result)
            "compositeOverlays" -> compositeOverlays(call, result)
            "gradeVideo" -> gradeVideo(call, result)
            "motionBlurClip" -> motionBlurClip(call, result)
            "speedRemapClip" -> speedRemapClip(call, result)
            "processAudio" -> processAudio(call, result)
            "analyzeBeats" -> analyzeBeats(call, result)
            "computePeaks" -> computePeaks(call, result)
            "mixAudio" -> mixAudio(call, result)
            "renderAudioFx" -> renderAudioFx(call, result)
            "analyzeReference" -> analyzeReference(call, result)
            "startJobService" -> {
                startJobService(call)
                result.success(null)
            }
            "updateJobService" -> {
                updateJobService(call)
                result.success(null)
            }
            "finishJobService" -> {
                finishJobService(call)
                result.success(null)
            }
            "blendAudio" -> blendAudio(call, result)
            "stabilizeClip" -> stabilizeClip(call, result)
            "followClip" -> followClip(call, result)
            "trackPoint" -> trackPoint(call, result)
            "cutoutClip" -> cutoutClip(call, result)
            "cutoutAlphaClip" -> cutoutAlphaClip(call, result)
            "subjectMaskStill" -> subjectMaskStill(call, result)
            "keyedStillPreview" -> keyedStillPreview(call, result)
            "analyzeScopes" -> analyzeScopes(call, result)
            "publishToGallery" -> publishToGallery(call.argument<String>("path"), result)
            "shareFile" -> shareFile(call.argument<String>("path"), result)
            "shareText" -> shareText(call.argument<String>("text"), result)
            "openUrl" -> openUrl(call.argument<String>("url"), result)
            "saveAiKey" -> saveAiKey(
                call.argument<String>("provider"),
                call.argument<String>("key"),
                result
            )
            "readAiKey" -> readAiKey(call.argument<String>("provider"), result)
            "deleteAiKey" -> deleteAiKey(call.argument<String>("provider"), result)
            "licenseLoad" -> licenseLoad(result)
            "licenseSave" -> licenseSave(call.argument<String>("blob"), result)
            "licenseWipe" -> {
                licensePrefs().edit().clear().apply()
                result.success(null)
            }
            "deviceFingerprint" -> result.success(deviceFingerprint())
            "shieldReport" -> result.success(shieldReport())
            "billingStatus" -> billing().status(result)
            "billingProducts" -> billing().products(
                call.argument<List<String>>("subIds") ?: emptyList(),
                call.argument<String>("lifetimeId"),
                result
            )
            "billingBuy" -> billing().buy(
                call.argument<String>("productId"),
                call.argument<Boolean>("isSub") ?: false,
                result
            )
            "billingRestore" -> billing().restore(result)
            "takePendingPlanLink" -> {
                val link = pendingPlanLink
                pendingPlanLink = null
                result.success(link)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { sink = events }
    override fun onCancel(arguments: Any?) { sink = null }

    // ------------------------------------------------------------------
    // Simple Door deep links (Phase 8): capture vydra:// VIEW
    // intents — the launching intent on attach, fresh intents
    // while running — into [pendingPlanLink], and nudge Dart
    // with an `onPlanLink` call so an open editor can consume
    // the stash right away.
    // ------------------------------------------------------------------

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        capturePlanLink(binding.activity.intent)
        binding.addOnNewIntentListener { intent ->
            if (capturePlanLink(intent)) {
                try {
                    methods.invokeMethod("onPlanLink", pendingPlanLink)
                } catch (ignored: Exception) {
                    // Dart not ready: the stash still holds the
                    // link for the next takePendingPlanLink call.
                }
            }
            false
        }
    }

    override fun onDetachedFromActivity() {
        activity = null
    }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivityForConfigChanges() {}

    /** Stashes [intent]'s data when it is a `vydra://` VIEW
     *  intent. Returns true when a link was captured. */
    private fun capturePlanLink(intent: Intent?): Boolean {
        if (intent == null || intent.action != Intent.ACTION_VIEW) {
            return false
        }
        val data = intent.data ?: return false
        if (data.scheme != "vydra") return false
        pendingPlanLink = data.toString()
        return true
    }

    /** Opens a URL in the device browser — Connect AI's
     *  "Get a free key" button. */
    private fun openUrl(url: String?, result: MethodChannel.Result) {
        if (url.isNullOrBlank()) {
            result.error("open_failed", "No URL to open.", null)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("open_failed", e.message, null)
        }
    }

    // ------------------------------------------------------------------
    // Connect AI key store (Phase 8 revised): the user's own
    // provider API keys, encrypted at rest with an Android
    // Keystore AES/GCM key. The ciphertext lives in a private
    // SharedPreferences file; the plaintext exists only in
    // memory during a call and is never logged.
    // ------------------------------------------------------------------

    private fun aiSecretKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply {
            load(null)
        }
        (ks.getKey("vydra_ai_key_v1", null) as? SecretKey)?.let {
            return it
        }
        val gen = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore"
        )
        gen.init(
            KeyGenParameterSpec.Builder(
                "vydra_ai_key_v1",
                KeyProperties.PURPOSE_ENCRYPT or
                    KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(
                    KeyProperties.ENCRYPTION_PADDING_NONE
                )
                .build()
        )
        return gen.generateKey()
    }

    private fun aiKeyPrefs() = appContext.getSharedPreferences(
        "vydra_ai_keys", Context.MODE_PRIVATE
    )

    private fun saveAiKey(
        provider: String?,
        key: String?,
        result: MethodChannel.Result
    ) {
        if (provider.isNullOrBlank() || key.isNullOrBlank()) {
            result.error(
                "ai_key_invalid",
                "A provider and a non-empty key are required.",
                null
            )
            return
        }
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, aiSecretKey())
            val ct = cipher.doFinal(key.toByteArray(Charsets.UTF_8))
            val packed =
                Base64.encodeToString(cipher.iv, Base64.NO_WRAP) +
                    ":" +
                    Base64.encodeToString(ct, Base64.NO_WRAP)
            aiKeyPrefs().edit()
                .putString("key_$provider", packed).apply()
            result.success(null)
        } catch (e: Exception) {
            result.error("ai_key_failed", e.message, null)
        }
    }

    private fun readAiKey(
        provider: String?,
        result: MethodChannel.Result
    ) {
        if (provider.isNullOrBlank()) {
            result.success(null)
            return
        }
        val packed = aiKeyPrefs().getString("key_$provider", null)
        if (packed == null) {
            result.success(null)
            return
        }
        try {
            val parts = packed.split(":")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                aiSecretKey(),
                GCMParameterSpec(
                    128,
                    Base64.decode(parts[0], Base64.NO_WRAP)
                )
            )
            val plain =
                cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP))
            result.success(String(plain, Charsets.UTF_8))
        } catch (e: Exception) {
            // Corrupt entry or a rotated Keystore key: wipe it
            // and report "no key" rather than failing the panel.
            aiKeyPrefs().edit().remove("key_$provider").apply()
            result.success(null)
        }
    }

    private fun deleteAiKey(
        provider: String?,
        result: MethodChannel.Result
    ) {
        if (!provider.isNullOrBlank()) {
            aiKeyPrefs().edit().remove("key_$provider").apply()
        }
        result.success(null)
    }

    // ------------------------------------------------------------------
    // Vydra Pass license store (M5): the entitlement blob (trial
    // start, store purchases, card grants) encrypted at rest with
    // the same Keystore AES/GCM key as the AI keys, in its own
    // private SharedPreferences file. The plaintext is never
    // logged. FAIL CLOSED (fixed 2026-12-18): a tampered
    // ciphertext fails GCM decryption and is reported as
    // license_corrupt with a persistent marker — it used to
    // read back as "no state", which silently restarted the
    // free trial, so corrupting prefs was a trial-reset button.
    // ------------------------------------------------------------------

    private fun licensePrefs() = appContext.getSharedPreferences(
        "vydra_license", Context.MODE_PRIVATE
    )

    private fun licenseSave(
        blob: String?,
        result: MethodChannel.Result
    ) {
        if (blob.isNullOrBlank()) {
            result.error(
                "license_invalid",
                "A non-empty license blob is required.",
                null
            )
            return
        }
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, aiSecretKey())
            val ct = cipher.doFinal(blob.toByteArray(Charsets.UTF_8))
            val packed =
                Base64.encodeToString(cipher.iv, Base64.NO_WRAP) +
                    ":" +
                    Base64.encodeToString(ct, Base64.NO_WRAP)
            licensePrefs().edit().putString("blob_v1", packed).apply()
            result.success(null)
        } catch (e: Exception) {
            result.error("license_failed", e.message, null)
        }
    }

    private fun licenseLoad(result: MethodChannel.Result) {
        val packed = licensePrefs().getString("blob_v1", null)
        if (packed == null) {
            result.success(null)
            return
        }
        if (packed == "corrupt_v1") {
            result.error(
                "license_corrupt",
                "The stored license data could not be read.",
                null
            )
            return
        }
        try {
            val parts = packed.split(":")
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                aiSecretKey(),
                GCMParameterSpec(
                    128,
                    Base64.decode(parts[0], Base64.NO_WRAP)
                )
            )
            val plain =
                cipher.doFinal(Base64.decode(parts[1], Base64.NO_WRAP))
            result.success(String(plain, Charsets.UTF_8))
        } catch (e: Exception) {
            // Corrupt or tampered entry: leave a persistent
            // marker (so the next launch reaches the same
            // verdict) and report license_corrupt. The Dart
            // core answers with the safe tamper response and
            // overwrites the marker with an encrypted tombstone.
            // Never report "no state" here — that restarted the
            // trial (fixed 2026-12-18).
            licensePrefs().edit().putString("blob_v1", "corrupt_v1").apply()
            result.error(
                "license_corrupt",
                "The stored license data could not be read.",
                null
            )
        }
    }

    /** Shield observations (M5 P5): this build's signing-cert
     *  SHA-256 and its installer package, reported to the Dart
     *  side's scattered verification. Observation only — the
     *  verdict and its pin live in Dart, and the pin is set at
     *  store time (M6): with no pin configured, observations
     *  are recorded and nothing locks. A Play Integrity verdict
     *  needs a Play project, so integrity reports honestly as
     *  "unavailable" until M6 wires it. */
    private fun shieldReport(): Map<String, Any?> {
        var signatureSha: String? = null
        try {
            val pm = appContext.packageManager
            val pkg = appContext.packageName
            val certs: List<ByteArray> =
                if (Build.VERSION.SDK_INT >= 28) {
                    val info = pm.getPackageInfo(
                        pkg, PackageManager.GET_SIGNING_CERTIFICATES
                    )
                    info.signingInfo?.apkContentsSigners
                        ?.map { it.toByteArray() } ?: emptyList()
                } else {
                    @Suppress("DEPRECATION")
                    val info = pm.getPackageInfo(
                        pkg, PackageManager.GET_SIGNATURES
                    )
                    @Suppress("DEPRECATION")
                    info.signatures?.map { it.toByteArray() }
                        ?: emptyList()
                }
            if (certs.isNotEmpty()) {
                val digest = MessageDigest.getInstance("SHA-256")
                    .digest(certs[0])
                signatureSha =
                    digest.joinToString("") { "%02x".format(it) }
            }
        } catch (e: Exception) {
            signatureSha = null
        }
        var installer: String? = null
        try {
            installer = if (Build.VERSION.SDK_INT >= 30) {
                appContext.packageManager
                    .getInstallSourceInfo(appContext.packageName)
                    .installingPackageName
            } else {
                @Suppress("DEPRECATION")
                appContext.packageManager
                    .getInstallerPackageName(appContext.packageName)
            }
        } catch (e: Exception) {
            installer = null
        }
        return mapOf(
            "signatureSha256" to signatureSha,
            "installerPackage" to installer,
            "integrity" to "unavailable"
        )
    }

    /** SHA-256 of this device's ANDROID_ID and the app package:
     *  the value the license blob binds to. It also leaves the
     *  phone in exactly one place: as the quota identity sent
     *  to Vydra's own AI server when the built-in Vydra AI door
     *  is connected (see ai_connect.dart). Nowhere else. */
    private fun deviceFingerprint(): String {
        val androidId = Settings.Secure.getString(
            appContext.contentResolver, Settings.Secure.ANDROID_ID
        ) ?: ""
        val raw = androidId + "|" + appContext.packageName
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(raw.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    /** ACTION_SEND chooser carrying plain text — the Simple
     *  Door's "Ask my AI" hand-off. */
    private fun shareText(text: String?, result: MethodChannel.Result) {
        if (text.isNullOrBlank()) {
            result.error("share_failed", "There is no text to share.", null)
            return
        }
        try {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
            }
            val chooser = Intent.createChooser(send, null).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(chooser)
            result.success(null)
        } catch (e: Exception) {
            result.error("share_failed", e.message, null)
        }
    }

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
        val textsArg = args["texts"] as? List<*>
        val targetWidth = args.int("targetWidth")
        val targetHeight = args.int("targetHeight")
        val audioTracksArg = args["audioTracks"] as? List<*>
        val lutCubeArg = args["lutCube"] as? List<*>
        val lutSizeArg = args.int("lutSize")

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
        // Platform preset frame: both dimensions or neither, and
        // positive even numbers (the Dart validator enforces the
        // same; this is the native backstop).
        if ((targetWidth == null) != (targetHeight == null)) {
            result.error(
                "invalid_arguments",
                "Target width and height must be provided together.",
                null
            )
            return
        }
        if (targetWidth != null && targetHeight != null &&
            (targetWidth <= 0 || targetHeight <= 0 ||
                targetWidth % 2 != 0 || targetHeight % 2 != 0)
        ) {
            result.error(
                "invalid_arguments",
                "Target dimensions must be positive even numbers.",
                null
            )
            return
        }
        // Builds Media3's nested-cube LUT from the flat
        // R-major transport (shared by the config-wide grade
        // below and the per-clip grades in the clips parsing).
        fun buildLut(flatCube: List<*>, size: Int): SingleColorLut {
            val cube = Array(size) { Array(size) { IntArray(size) } }
            var flat = 0
            for (r in 0 until size) {
                for (g in 0 until size) {
                    for (b in 0 until size) {
                        cube[r][g][b] =
                            (flatCube[flat] as? Number)?.toInt() ?: 0
                        flat++
                    }
                }
            }
            return SingleColorLut.createFromCube(cube)
        }

        // Colour grade: the Dart side sends a 3D LUT as a flat
        // list of packed ARGB ints in R-major order
        // (index = (r × size + g) × size + b). Media3's
        // SingleColorLut wants the nested cube[r][g][b] shape;
        // it then runs as a GL effect on every item (see
        // editedItemFor), grading the picture ahead of the text
        // overlays. Malformed cubes are refused typed, never
        // silently dropped.
        val gradeLut: SingleColorLut? = if (lutCubeArg == null) {
            null
        } else {
            val size = lutSizeArg ?: 0
            if (size < 2 || lutCubeArg.size != size * size * size) {
                result.error(
                    "invalid_grade",
                    "The colour LUT cube must hold exactly size³ entries " +
                        "with a size of at least 2.",
                    null
                )
                return
            }
            buildLut(lutCubeArg, size)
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
                // Per-part mute (absent = the clip keeps its
                // sound): this clip's item is built with its
                // audio removed; the rest of the composition is
                // unaffected.
                val muted = map?.get("muted") as? Boolean ?: false
                // Per-clip LUT (Smart Continuity, absent = the
                // clip uses the config-wide grade): the app sends
                // the COMPOSED cube (project grade, then the
                // clip's correction) for clips that carry one.
                val clipLutCube = map?.get("lutCube") as? List<*>
                val clipLutSize = (map?.get("lutSize") as? Number)?.toInt() ?: 0
                val clipLut: SingleColorLut? = if (clipLutCube == null) {
                    null
                } else {
                    if (clipLutSize < 2 ||
                        clipLutCube.size != clipLutSize * clipLutSize * clipLutSize
                    ) {
                        result.error(
                            "invalid_grade",
                            "A per-clip colour LUT cube must hold exactly " +
                                "size³ entries with a size of at least 2.",
                            null
                        )
                        return
                    }
                    buildLut(clipLutCube, clipLutSize)
                }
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
                parsedClips.add(
                    ClipSpec(clipPath, startMs, endMs, speed, muted, clipLut)
                )
            }
            clips = parsedClips
        }
        // Text overlays: windows on the EDIT clock, composited by
        // the effect pipeline (see the item builder below, which
        // splits items at window boundaries). They compose with
        // every timeline shape, so there is no exclusivity check
        // against trim/segments/clips here.
        var texts: List<TextSpec> = emptyList()
        if (textsArg != null) {
            val parsedTexts = mutableListOf<TextSpec>()
            for (entry in textsArg) {
                val map = entry as? Map<*, *>
                val text = map?.str("text")
                val startMs = map?.long("startMs")
                val endMs = map?.long("endMs")
                val x = (map?.get("x") as? Number)?.toDouble()
                val y = (map?.get("y") as? Number)?.toDouble()
                val sizeScale = (map?.get("sizeScale") as? Number)?.toDouble()
                val colorArgb = (map?.get("colorArgb") as? Number)?.toInt()
                val bold = map?.get("bold") as? Boolean ?: false
                if (text.isNullOrBlank() || startMs == null || endMs == null ||
                    x == null || y == null || sizeScale == null ||
                    colorArgb == null
                ) {
                    result.error(
                        "invalid_texts",
                        "Every text overlay needs text, startMs, endMs, x, y, " +
                            "sizeScale and colorArgb.",
                        null
                    )
                    return
                }
                if (startMs < 0 || endMs <= startMs) {
                    result.error(
                        "invalid_texts",
                        "A text overlay window must start at or after zero " +
                            "and end after it starts.",
                        null
                    )
                    return
                }
                if (x < 0.0 || x > 1.0 || y < 0.0 || y > 1.0) {
                    result.error(
                        "invalid_texts",
                        "Text overlay positions must be fractions between 0 and 1.",
                        null
                    )
                    return
                }
                if (sizeScale <= 0.0) {
                    result.error(
                        "invalid_texts",
                        "Text overlay size must be positive.",
                        null
                    )
                    return
                }
                val animPreset = map?.get("animPreset") as? String ?: "none"
                val animDurationMs =
                    (map?.get("animDurationMs") as? Number)?.toLong() ?: 600
                val trackPath = (map?.get("trackPath") as? List<*>)
                    ?.mapNotNull { entry ->
                        val p = entry as? Map<*, *>
                        val t = (p?.get("tMs") as? Number)?.toLong()
                        val dx = (p?.get("dx") as? Number)?.toDouble()
                        val dy = (p?.get("dy") as? Number)?.toDouble()
                        if (t == null || dx == null || dy == null) {
                            null
                        } else {
                            Triple(t, dx, dy)
                        }
                    }
                parsedTexts.add(
                    TextSpec(
                        text, startMs, endMs,
                        x.toFloat(), y.toFloat(), sizeScale.toFloat(),
                        colorArgb, bold,
                        animPreset, animDurationMs,
                        trackPath?.takeIf { it.isNotEmpty() }
                    )
                )
            }
            texts = parsedTexts
        }
        // Extra audio tracks (A2, A3, …): each becomes one
        // gap-led sequence in the Composition (built below); the
        // Composition's audio mixer sums them with the main
        // track. Video overlay tracks are NOT part of this
        // contract — no key carries them, and the app keeps them
        // preview-only (see the export card's note).
        var audioTracks: List<List<AudioClipSpec>> = emptyList()
        if (audioTracksArg != null) {
            val parsedTracks = mutableListOf<List<AudioClipSpec>>()
            for (trackEntry in audioTracksArg) {
                val trackMap = trackEntry as? Map<*, *>
                val clipsList = trackMap?.get("clips") as? List<*>
                if (clipsList == null) {
                    result.error(
                        "invalid_audio_tracks",
                        "Every audio track needs a clips list.",
                        null
                    )
                    return
                }
                val parsedClips = mutableListOf<AudioClipSpec>()
                for (clipEntry in clipsList) {
                    val map = clipEntry as? Map<*, *>
                    val clipPath = map?.str("sourcePath")
                    val startOffsetMs = map?.long("startOffsetMs")
                    val durationMs = map?.long("durationMs")
                    val sourceInMs = map?.long("sourceInMs")
                    if (clipPath.isNullOrBlank() || startOffsetMs == null ||
                        durationMs == null || sourceInMs == null
                    ) {
                        result.error(
                            "invalid_audio_tracks",
                            "Every audio-track entry needs sourcePath, " +
                                "startOffsetMs, durationMs and sourceInMs.",
                            null
                        )
                        return
                    }
                    if (!File(clipPath).exists()) {
                        result.error(
                            "input_missing",
                            "Audio-track source file does not exist: $clipPath",
                            null
                        )
                        return
                    }
                    if (startOffsetMs < 0 || sourceInMs < 0 || durationMs <= 0) {
                        result.error(
                            "invalid_audio_tracks",
                            "Audio-track offsets must not be negative and " +
                                "durations must be positive.",
                            null
                        )
                        return
                    }
                    parsedClips.add(
                        AudioClipSpec(clipPath, startOffsetMs, durationMs, sourceInMs)
                    )
                }
                if (parsedClips.isNotEmpty()) parsedTracks.add(parsedClips)
            }
            audioTracks = parsedTracks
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

        // The output frame: the profile's (source-matched) size by
        // default, or the preset's explicit target size. A target
        // size uses SCALE_TO_FIT_WITH_CROP — the picture fills the
        // whole target frame, cropping whatever overflows the
        // aspect (what a Reels/TikTok upload expects; no bars).
        // The source path keeps SCALE_TO_FIT into its own frame,
        // which is a no-op reshape for matched sizes.
        val outWidth = targetWidth ?: width
        val outHeight = targetHeight ?: height
        val presentation = if (targetWidth != null && targetHeight != null) {
            Presentation.createForWidthAndHeight(
                outWidth, outHeight, Presentation.LAYOUT_SCALE_TO_FIT_WITH_CROP
            )
        } else {
            Presentation.createForWidthAndHeight(
                width, height, Presentation.LAYOUT_SCALE_TO_FIT
            )
        }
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
            speed: Double = 1.0,
            activeTexts: List<TextSpec> = emptyList(),
            removeAudio: Boolean = false,
            lut: SingleColorLut? = gradeLut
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
            // The colour grade rides right after the
            // presentation: it is a per-pixel colour transform
            // of the presented picture, and it must land BEFORE
            // the text overlays below so captions stay the
            // colour they were authored in. Every timeline
            // shape funnels through this builder, so one
            // insertion grades the whole V1 composition.
            if (lut != null) {
                videoEffects.add(lut)
            }
            if (speed != 1.0) {
                val speedPair = Effects.createExperimentalSpeedChangingEffect(
                    ConstantSpeedProvider(speed.toFloat())
                )
                audioProcessors.add(speedPair.first)
                videoEffects.add(speedPair.second)
            }
            // Text overlays ride LAST in the effect chain: they
            // composite over the final, presented frame, so their
            // pixel size and anchor math are in output-frame
            // terms. An item only ever carries the texts whose
            // windows cover its whole edit span (the caller splits
            // items at window boundaries), because an
            // OverlayEffect applies for the item's full duration —
            // per-window timing inside one item is not expressible
            // in the 1.5.1 effect API.
            if (activeTexts.isNotEmpty()) {
                videoEffects.add(
                    OverlayEffect(
                        activeTexts.map { textOverlayFor(it, outHeight) }
                    )
                )
            }
            return EditedMediaItem.Builder(mediaItemBuilder.build())
                // muteAudio silences exactly like includeAudio=false;
                // this builder serves BOTH the single-item (trim)
                // path and every item of the segments Composition,
                // so both export shapes honour it. [removeAudio] is
                // the per-part mute: it silences THIS item only.
                .setRemoveAudio(!includeAudio || muteAudio || removeAudio)
                .setFrameRate(frameRate)
                .setEffects(Effects(audioProcessors, videoEffects))
                .build()
        }
        // Every timeline shape normalises to item specs: a clips
        // export draws each spec from its own source; a segmented
        // export's specs are ranges of the one input; a plain or
        // trimmed export is the single-spec case.
        val itemSpecs: List<ItemSpec> =
            clips?.map { spec ->
                ItemSpec(
                    spec.sourcePath, spec.startMs, spec.endMs,
                    spec.speed, spec.muted, spec.lut
                )
            }
                ?: segments?.map { (startMs, endMs) ->
                    ItemSpec(inputPath, startMs, endMs, 1.0)
                }
                ?: listOf(ItemSpec(inputPath, trimStartMs, trimEndMs, 1.0))
        // Without text overlays each spec renders as one item,
        // exactly as before. With overlays, an item can only
        // carry a text for its WHOLE span (see editedItemFor), so
        // each spec is SPLIT at every text boundary inside its
        // edit span: edit spans come from the specs in order
        // (source span / speed), boundaries map back into source
        // time through the spec's rate, and each sub-item carries
        // the texts whose windows cover it. Items are cheap; the
        // concatenation is seamless.
        val editedItems: List<EditedMediaItem> = if (texts.isEmpty()) {
            itemSpecs.map { spec ->
                editedItemFor(
                    spec.sourcePath, spec.sourceStartMs, spec.sourceEndMs,
                    // A spec's own LUT is a per-clip cube (Smart
                    // Continuity's composed correction); without
                    // one the item takes the project-wide grade —
                    // never NO grade while a grade is set.
                    spec.speed, removeAudio = spec.muted,
                    lut = spec.lut ?: gradeLut
                )
            }
        } else {
            // Splitting needs concrete ends: resolve the plain
            // path's open end from the file itself, and refuse if
            // even that fails (a guessed end would mistime every
            // text after it).
            val resolvedSpecs = itemSpecs.map { spec ->
                if (spec.sourceEndMs != null) {
                    spec
                } else {
                    val durationMs = probeDurationMs(spec.sourcePath)
                    if (durationMs <= 0L) {
                        result.error(
                            "input_missing",
                            "Could not read the duration of " +
                                "${spec.sourcePath}, which text timing needs.",
                            null
                        )
                        return
                    }
                    spec.copy(sourceEndMs = durationMs)
                }
            }
            val built = mutableListOf<EditedMediaItem>()
            var editCursorMs = 0L
            for (spec in resolvedSpecs) {
                val srcStartMs = spec.sourceStartMs ?: 0L
                val srcEndMs = spec.sourceEndMs!!
                val editSpanMs = ((srcEndMs - srcStartMs) / spec.speed)
                    .roundToLong()
                val editStartMs = editCursorMs
                val editEndMs = editCursorMs + editSpanMs
                val cuts = sortedSetOf(editStartMs, editEndMs)
                for (text in texts) {
                    if (text.startMs > editStartMs && text.startMs < editEndMs) {
                        cuts.add(text.startMs)
                    }
                    if (text.endMs > editStartMs && text.endMs < editEndMs) {
                        cuts.add(text.endMs)
                    }
                    // Animated / tracked texts also cut at their
                    // step points inside this span, so each
                    // sub-item can carry that step's evaluated
                    // spec (the STEPPED animation render).
                    for (cut in textStepCuts(text)) {
                        if (cut > editStartMs && cut < editEndMs) {
                            cuts.add(cut)
                        }
                    }
                }
                val points = cuts.toList()
                for (i in 0 until points.size - 1) {
                    val subStartMs = points[i]
                    val subEndMs = points[i + 1]
                    if (subEndMs <= subStartMs) continue
                    val subSrcStartMs = srcStartMs +
                        ((subStartMs - editStartMs) * spec.speed).roundToLong()
                    val subSrcEndMs = srcStartMs +
                        ((subEndMs - editStartMs) * spec.speed).roundToLong()
                    if (subSrcEndMs <= subSrcStartMs) continue
                    val active = texts.filter {
                        it.startMs <= subStartMs && it.endMs >= subEndMs
                    }.map { steppedText(it, subStartMs) }
                    built.add(
                        editedItemFor(
                            spec.sourcePath, subSrcStartMs, subSrcEndMs,
                            spec.speed, active, removeAudio = spec.muted,
                            // Per-clip cube when the spec carries
                            // one, else the project-wide grade (see
                            // the texts-empty branch above).
                            lut = spec.lut ?: gradeLut
                        )
                    )
                }
                editCursorMs = editEndMs
            }
            built
        }
        if (editedItems.isEmpty()) {
            result.error(
                "export_failed",
                "The edit produced no renderable items.",
                null
            )
            return
        }
        val editedItem = editedItems.first()

        // The extra audio tracks, one sequence each. A sequence
        // is a single timeline, so a track's entries become
        // clipped AUDIO-ONLY items separated by gaps — a leading
        // gap is silence before the entry, which is exactly the
        // entry's placement on the edit clock (gaps are the
        // sequence API's own silence, not a placeholder). Entries
        // are placed in start order; one that would overlap the
        // previous entry is trimmed to begin where the previous
        // ends, mirroring the preview, which plays one entry of
        // a track at a time. The Composition's audio mixer
        // (DefaultAudioMixer) sums every sequence's audio.
        fun audioItemFor(spec: AudioClipSpec): EditedMediaItem {
            val mediaItem = androidx.media3.common.MediaItem.Builder()
                .setUri(Uri.fromFile(File(spec.sourcePath)))
                .setClippingConfiguration(
                    androidx.media3.common.MediaItem.ClippingConfiguration
                        .Builder()
                        .setStartPositionMs(spec.sourceInMs)
                        .setEndPositionMs(spec.sourceInMs + spec.durationMs)
                        .build()
                )
                .build()
            return EditedMediaItem.Builder(mediaItem)
                .setRemoveVideo(true)
                .build()
        }
        fun audioSequenceFor(
            track: List<AudioClipSpec>
        ): EditedMediaItemSequence? {
            // forceAudioTrack (+85 bug 7a): an entry placed
            // after a silent leading gap (separated audio
            // starting mid-edit) makes the sequence's first
            // item a Gap, and Media3 refuses to build that
            // sequence unless the audio track is forced —
            // the gap is then filled with silence, which is
            // exactly the entry's placement. Set on every
            // extra-audio sequence, leading gap or not, so
            // the track also renders silence where an
            // entry's source carries no audio of its own.
            // (The main video sequence needs no flag: its
            // items are back-to-back, it never opens with
            // a Gap.)
            // (Media3 1.5.1 has no per-sequence force flag;
            // forceAudioTrack lives on Composition.Builder and
            // is set where the composition is assembled below.)
            val builder = EditedMediaItemSequence.Builder(emptyList())
            var cursorMs = 0L
            var itemCount = 0
            for (entry in track.sortedBy { it.startOffsetMs }) {
                var startMs = entry.startOffsetMs
                var inMs = entry.sourceInMs
                var durMs = entry.durationMs
                if (startMs < cursorMs) {
                    val overlapMs = cursorMs - startMs
                    if (overlapMs >= durMs) continue
                    startMs = cursorMs
                    inMs += overlapMs
                    durMs -= overlapMs
                }
                if (startMs > cursorMs) {
                    builder.addGap((startMs - cursorMs) * 1000L)
                }
                builder.addItem(
                    audioItemFor(
                        AudioClipSpec(entry.sourcePath, startMs, durMs, inMs)
                    )
                )
                itemCount++
                cursorMs = startMs + durMs
            }
            return if (itemCount > 0) builder.build() else null
        }
        val audioSequences: List<EditedMediaItemSequence> =
            audioTracks.mapNotNull { audioSequenceFor(it) }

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

        if (audioSequences.isNotEmpty()) {
            // The full Composition: the main sequence (the edit
            // itself) plus one gap-led sequence per extra audio
            // track. The mixer sums the audio across sequences;
            // only the main sequence carries video.
            val compositionBuilder = Composition.Builder(
                listOf(EditedMediaItemSequence(editedItems)) + audioSequences
            )
            // +85 bug 7a: an extra-audio sequence may open with
            // a Gap (entry placed mid-edit); Media3 1.5.1
            // refuses that unless the composition forces an
            // audio track — the leading gap then renders as
            // silence, which is the entry's placement.
            compositionBuilder.experimentalSetForceAudioTrack(true)
            if (wantsHdr) {
                compositionBuilder.setHdrMode(Composition.HDR_MODE_KEEP_HDR)
            }
            transformer.start(compositionBuilder.build(), outputPath)
        } else if (segments != null || clips != null || editedItems.size > 1) {
            // Concatenation: Media3 renders the sequence's items back
            // to back into the single output file, so the kept parts
            // (or the timeline's clips) join seamlessly and anything
            // outside them never renders. (editedItems.size > 1 is
            // the text-split plain export: several items from the
            // one input, still a concatenation.)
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
    // Native passes (see NativeMedia.kt): reverse + overlay
    // composite — the two steps Media3 1.5.1 cannot do. Both run
    // on a background thread; progress lands on the SAME progress
    // event channel the exporter uses, keyed by the caller's
    // operationId with a "phase" of "reverse" / "composite".
    // ------------------------------------------------------------------

    private val nativeEngine: NativeMediaEngine by lazy {
        NativeMediaEngine(appContext) { operationId, phase, progress ->
            mainHandler.post {
                sink?.success(
                    mapOf(
                        "jobId" to operationId,
                        "phase" to phase,
                        "progress" to progress,
                        "state" to "running"
                    )
                )
            }
        }
    }

    private fun reverseClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null) {
            result.error(
                "invalid_arguments",
                "reverseClip needs sourcePath, startMs and endMs.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.reverseClip(
                    sourcePath, startMs, endMs, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioReversed" to outcome.audioReversed
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "reverse_failed",
                        e.message ?: "The reverse render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    /** Parses a keyframe point list in the wire form the app
     *  sends ({tMs, easing, v} maps — see _kfToMaps in the
     *  app): null when the value is absent or not a list, so
     *  specs without keyframes keep their old shape. */
    private fun parseKfPoints(
        raw: Any?
    ): List<NativeMediaEngine.KfPoint>? {
        val list = raw as? List<*> ?: return null
        return list.mapNotNull { e ->
            val p = e as? Map<*, *>
            val t = (p?.get("tMs") as? Number)?.toLong()
            val rawV = p?.get("v") as? Map<*, *>
            if (t == null || rawV == null) {
                null
            } else {
                val values = mutableMapOf<String, Double>()
                for ((k, v) in rawV) {
                    if (v is Number) values[k.toString()] = v.toDouble()
                }
                NativeMediaEngine.KfPoint(
                    t,
                    p["easing"] as? String ?: "linear",
                    values
                )
            }
        }
    }

    private fun compositeOverlays(call: MethodCall, result: MethodChannel.Result) {
        val basePath = call.argument<String>("basePath")
        val outputPath = call.argument<String>("outputPath")
        val operationId = call.argument<String>("operationId") ?: ""
        val overlaysArg = call.argument<List<*>>("overlays")
        if (basePath.isNullOrBlank() || outputPath.isNullOrBlank() ||
            overlaysArg == null
        ) {
            result.error(
                "invalid_arguments",
                "compositeOverlays needs basePath, outputPath and overlays.",
                null
            )
            return
        }
        val specs = mutableListOf<NativeMediaEngine.OverlaySpec>()
        for (entry in overlaysArg) {
            val map = entry as? Map<*, *>
            val path = map?.get("sourcePath") as? String
            val start = (map?.get("startOffsetMs") as? Number)?.toLong()
            val duration = (map?.get("durationMs") as? Number)?.toLong()
            val sourceIn = (map?.get("sourceInMs") as? Number)?.toLong()
            val x = (map?.get("x") as? Number)?.toDouble()
            val y = (map?.get("y") as? Number)?.toDouble()
            val w = (map?.get("width") as? Number)?.toDouble()
            val h = (map?.get("height") as? Number)?.toDouble()
            if (path == null || start == null || duration == null ||
                sourceIn == null || x == null || y == null ||
                w == null || h == null
            ) {
                result.error(
                    "invalid_arguments",
                    "Every overlay needs sourcePath, startOffsetMs, " +
                        "durationMs, sourceInMs, x, y, width and height.",
                    null
                )
                return
            }
            // Phase C extras, all optional: kind ('video' default;
            // 'image' reads x/y as centre fractions and width as
            // a width fraction), rotation/opacity, the chroma
            // key, the animation spec, and a track path.
            val trackPath = (map?.get("trackPath") as? List<*>)
                ?.mapNotNull { e ->
                    val p = e as? Map<*, *>
                    val t = (p?.get("tMs") as? Number)?.toLong()
                    val dx = (p?.get("dx") as? Number)?.toDouble()
                    val dy = (p?.get("dy") as? Number)?.toDouble()
                    if (t == null || dx == null || dy == null) {
                        null
                    } else {
                        Triple(t, dx, dy)
                    }
                }
            // Curves & Time extras (Phase A): keyframes — a
            // list of {tMs, easing, v} maps on the overlay's
            // own window clock, v holding absolute channel
            // values — and the 'text' kind's content fields.
            val kf = (map?.get("kf") as? List<*>)
                ?.mapNotNull { e ->
                    val p = e as? Map<*, *>
                    val t = (p?.get("tMs") as? Number)?.toLong()
                    val rawV = p?.get("v") as? Map<*, *>
                    if (t == null || rawV == null) {
                        null
                    } else {
                        val values = mutableMapOf<String, Double>()
                        for ((k, v) in rawV) {
                            if (v is Number) values[k.toString()] = v.toDouble()
                        }
                        NativeMediaEngine.KfPoint(
                            t,
                            p["easing"] as? String ?: "linear",
                            values
                        )
                    }
                }
            specs.add(
                NativeMediaEngine.OverlaySpec(
                    path, start, duration, sourceIn, x, y, w, h,
                    kind = map?.get("kind") as? String ?: "video",
                    rotationDeg =
                        (map?.get("rotationDeg") as? Number)?.toDouble() ?: 0.0,
                    opacity =
                        (map?.get("opacity") as? Number)?.toDouble() ?: 1.0,
                    keyColorArgb =
                        (map?.get("keyColorArgb") as? Number)?.toLong(),
                    keyTolerance =
                        (map?.get("keyTolerance") as? Number)?.toInt() ?: 50,
                    animPreset =
                        map?.get("animPreset") as? String ?: "none",
                    animDurationMs =
                        (map?.get("animDurationMs") as? Number)?.toLong()
                            ?: 600,
                    trackPath = trackPath?.takeIf { it.isNotEmpty() },
                    kf = kf?.takeIf { it.isNotEmpty() },
                    text = map?.get("text") as? String,
                    textSize =
                        (map?.get("textSize") as? Number)?.toDouble() ?: 0.07,
                    colorArgb =
                        (map?.get("colorArgb") as? Number)?.toLong()
                            ?: 0xFFFFFFFFL,
                    bold = map?.get("bold") as? Boolean ?: false,
                    // Batch-2 Phase E: text glow — colour
                    // (absent = no glow) + strength 0..1.
                    glowColorArgb =
                        (map?.get("glowColorArgb") as? Number)?.toLong(),
                    glowStrength =
                        (map?.get("glowStrength") as? Number)?.toDouble()
                            ?.coerceIn(0.0, 1.0) ?: 0.6,
                    // Manual Captions: the caption pill colour
                    // (absent = no pill).
                    captionBgArgb =
                        (map?.get("captionBgArgb") as? Number)?.toLong(),
                    // Curves & Time (Phase C): free geometry,
                    // blend mode, per-overlay blur, mask and the
                    // brush-cutout paint mask.
                    fracGeom = map?.get("fracGeom") as? Boolean ?: false,
                    blendMode =
                        map?.get("blendMode") as? String ?: "normal",
                    blur = (map?.get("blur") as? Number)?.toInt() ?: 0,
                    maskKind = map?.get("maskKind") as? String,
                    maskAngleDeg =
                        (map?.get("maskAngleDeg") as? Number)?.toDouble()
                            ?: 0.0,
                    maskFeather =
                        (map?.get("maskFeather") as? Number)?.toDouble()
                            ?: 0.15,
                    maskPos =
                        (map?.get("maskPos") as? Number)?.toDouble() ?: 0.5,
                    maskInvert =
                        map?.get("maskInvert") as? Boolean ?: false,
                    paintPath = map?.get("paintPath") as? String,
                    // Batch-2 transparent cutout: the per-frame
                    // mask video paired with this overlay's
                    // colour source.
                    alphaMaskPath = map?.get("alphaMaskPath") as? String,
                    // Batch-2 Phase B: the cutout outline
                    // (video overlays with a mask source) and
                    // the image border.
                    outlineColorArgb =
                        (map?.get("outlineColorArgb") as? Number)?.toLong(),
                    outlineWidth =
                        (map?.get("outlineWidth") as? Number)?.toDouble()
                            ?: 0.35,
                    outlineOpacity =
                        (map?.get("outlineOpacity") as? Number)?.toDouble()
                            ?: 1.0,
                    outlineGlow =
                        map?.get("outlineGlow") as? Boolean ?: false,
                    borderColorArgb =
                        (map?.get("borderColorArgb") as? Number)?.toLong(),
                    borderWidth =
                        (map?.get("borderWidth") as? Number)?.toDouble()
                            ?: 0.3
                )
            )
        }
        val particleSpecs = mutableListOf<NativeMediaEngine.ParticleSpec>()
        for (entry in call.argument<List<*>>("particles") ?: emptyList<Any>()) {
            val map = entry as? Map<*, *>
            val preset = map?.get("preset") as? String
            val start = (map?.get("startOffsetMs") as? Number)?.toLong()
            val duration = (map?.get("durationMs") as? Number)?.toLong()
            val intensity = (map?.get("intensity") as? Number)?.toInt()
            if (preset == null || start == null || duration == null ||
                intensity == null
            ) {
                result.error(
                    "invalid_arguments",
                    "Every particle layer needs preset, startOffsetMs, " +
                        "durationMs and intensity.",
                    null
                )
                return
            }
            particleSpecs.add(
                NativeMediaEngine.ParticleSpec(preset, start, duration, intensity)
            )
        }
        val splitArg = call.argument<Map<*, *>>("split")
        val splitSpec = if (splitArg == null) {
            null
        } else {
            val layout = splitArg["layout"] as? String
            val partnerIndex = (splitArg["partnerIndex"] as? Number)?.toInt()
            if (layout == null || partnerIndex == null) {
                result.error(
                    "invalid_arguments",
                    "The split spec needs layout and partnerIndex.",
                    null
                )
                return
            }
            NativeMediaEngine.SplitSpec(layout, partnerIndex)
        }
        // Curves & Time (Phase C): between-clip transitions —
        // {atMs, durationMs, kind} maps on the base clock.
        // Batch-2 Phase D adds one optional key: 'flavour'
        // (the tremble flavour; absent = 'both').
        val transitionSpecs =
            mutableListOf<NativeMediaEngine.TransitionSpec>()
        for (entry in call.argument<List<*>>("transitions")
            ?: emptyList<Any>()) {
            val map = entry as? Map<*, *>
            val atMs = (map?.get("atMs") as? Number)?.toLong()
            val durationMs = (map?.get("durationMs") as? Number)?.toLong()
            val kind = map?.get("kind") as? String
            if (atMs == null || durationMs == null || kind == null) {
                result.error(
                    "invalid_arguments",
                    "Every transition needs atMs, durationMs and kind.",
                    null
                )
                return
            }
            transitionSpecs.add(
                NativeMediaEngine.TransitionSpec(
                    atMs, durationMs, kind,
                    flavour = map?.get("flavour") as? String ?: "both"
                )
            )
        }
        // Per-clip video effects (Phase D): {startMs, endMs,
        // kind, intensity} maps on the base clock. Batch-2
        // Phase C adds two optional keys: 'flavour' (the shake
        // flavour; absent = 'both', the original shake) and
        // 'kf' (the 'fx' strength keyframes over the span).
        val fxSpecs = mutableListOf<NativeMediaEngine.FxSpec>()
        for (entry in call.argument<List<*>>("fx") ?: emptyList<Any>()) {
            val map = entry as? Map<*, *>
            val startMs = (map?.get("startMs") as? Number)?.toLong()
            val endMs = (map?.get("endMs") as? Number)?.toLong()
            val kind = map?.get("kind") as? String
            val intensity = (map?.get("intensity") as? Number)?.toInt()
            if (startMs == null || endMs == null || kind == null ||
                intensity == null
            ) {
                result.error(
                    "invalid_arguments",
                    "Every clip effect needs startMs, endMs, kind " +
                        "and intensity.",
                    null
                )
                return
            }
            fxSpecs.add(
                NativeMediaEngine.FxSpec(
                    startMs, endMs, kind, intensity,
                    flavour = map?.get("flavour") as? String ?: "both",
                    kf = parseKfPoints(map?.get("kf"))
                )
            )
        }
        // V1 clip transform keyframes (Batch-2 Phase C):
        // {startMs, endMs, kf} maps on the base clock — the
        // span is the clip's edit span, the points are local
        // to it and drive 'x' / 'y' / 'scale' / 'rot'.
        val clipTransformSpecs =
            mutableListOf<NativeMediaEngine.ClipTransformSpec>()
        for (entry in call.argument<List<*>>("clipTransforms")
            ?: emptyList<Any>()) {
            val map = entry as? Map<*, *>
            val startMs = (map?.get("startMs") as? Number)?.toLong()
            val endMs = (map?.get("endMs") as? Number)?.toLong()
            if (startMs == null || endMs == null) {
                result.error(
                    "invalid_arguments",
                    "Every clip transform needs startMs and endMs.",
                    null
                )
                return
            }
            clipTransformSpecs.add(
                NativeMediaEngine.ClipTransformSpec(
                    startMs, endMs,
                    kf = parseKfPoints(map?.get("kf"))
                )
            )
        }
        Thread {
            try {
                nativeEngine.compositeOverlays(
                    basePath, specs, outputPath, operationId,
                    particleSpecs, splitSpec, transitionSpecs, fxSpecs,
                    clipTransformSpecs
                )
                mainHandler.post {
                    result.success(
                        mapOf("outputPath" to outputPath, "status" to "completed")
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "composite_failed",
                        e.message ?: "The overlay composite failed.",
                        null
                    )
                }
            }
        }.start()
    }


    // ------------------------------------------------------------------
    // Grade pass + pre-renders (grade round 2) — the native
    // engine's GL grade pass and the motion-blur / LockSteady
    // pre-renders, on background threads like reverse/composite,
    // with progress on the shared progress channel under the
    // caller's operationId (phases "grade" / "motionblur" /
    // "stabilize").
    // ------------------------------------------------------------------

    private fun gradeVideo(call: MethodCall, result: MethodChannel.Result) {
        val inputPath = call.argument<String>("inputPath")
        val outputPath = call.argument<String>("outputPath")
        val operationId = call.argument<String>("operationId") ?: ""
        val spatial = parseSpatial(call.argument<Map<*, *>>("spatial"))
        if (inputPath.isNullOrBlank() || outputPath.isNullOrBlank() ||
            spatial == null
        ) {
            result.error(
                "invalid_arguments",
                "gradeVideo needs inputPath, outputPath and spatial.",
                null
            )
            return
        }
        Thread {
            try {
                nativeEngine.gradeVideo(inputPath, outputPath, spatial, operationId)
                mainHandler.post {
                    result.success(
                        mapOf("outputPath" to outputPath, "status" to "completed")
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "grade_failed",
                        e.message ?: "The grade render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun processAudio(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val keepVideo = call.argument<Boolean>("keepVideo") ?: false
        val operationId = call.argument<String>("operationId") ?: ""
        @Suppress("UNCHECKED_CAST")
        val specMap = call.argument<Map<String, Any?>>("spec")
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            specMap == null
        ) {
            result.error(
                "invalid_arguments",
                "processAudio needs sourcePath, startMs, endMs and spec.",
                null
            )
            return
        }
        val envelope = ArrayList<Pair<Long, Double>>()
        val rawEnv = specMap["envelope"] as? List<*>
        if (rawEnv != null) {
            for (e in rawEnv) {
                val m = e as? Map<*, *> ?: continue
                val tMs = (m["t"] as? Number)?.toLong() ?: continue
                val db = (m["db"] as? Number)?.toDouble() ?: continue
                envelope.add(Pair(tMs, db))
            }
        }
        @Suppress("UNCHECKED_CAST")
        val pump = specMap["beatPump"] as? Map<String, Any?>
        val muteRanges = ArrayList<Pair<Long, Long>>()
        val rawMutes = specMap["muteRanges"] as? List<*>
        if (rawMutes != null) {
            for (e in rawMutes) {
                val m = e as? Map<*, *> ?: continue
                val s = (m["startMs"] as? Number)?.toLong() ?: continue
                val en = (m["endMs"] as? Number)?.toLong() ?: continue
                if (en > s) muteRanges.add(Pair(s, en))
            }
        }
        val spec = NativeMediaEngine.AudioSpec(
            volume = (specMap["volume"] as? Number)?.toDouble() ?: 1.0,
            fadeInMs = (specMap["fadeInMs"] as? Number)?.toLong() ?: 0L,
            fadeOutMs = (specMap["fadeOutMs"] as? Number)?.toLong() ?: 0L,
            envelope = envelope,
            pump = pump,
            gridBpm = (specMap["gridBpm"] as? Number)?.toDouble(),
            gridOffsetMs = (specMap["gridOffsetMs"] as? Number)?.toLong() ?: 0L,
            normalize = specMap["normalize"] as? Boolean ?: false,
            voiceEnhance = specMap["voiceEnhance"] as? Boolean ?: false,
            noiseStrength = (specMap["noiseStrength"] as? Number)
                ?.toDouble()?.coerceIn(0.0, 1.0) ?: 0.0,
            noiseGateDb = (specMap["noiseGateDb"] as? Number)?.toDouble(),
            muteRanges = muteRanges,
            // Batch-2 Phase E: the voice-preset shelf's DSP —
            // 3-band EQ, compressor, room reverb (the FX
            // chain's own sections, now honoured here too).
            eqLowDb = (specMap["eqLowDb"] as? Number)
                ?.toDouble()?.coerceIn(-15.0, 15.0) ?: 0.0,
            eqMidDb = (specMap["eqMidDb"] as? Number)
                ?.toDouble()?.coerceIn(-15.0, 15.0) ?: 0.0,
            eqHighDb = (specMap["eqHighDb"] as? Number)
                ?.toDouble()?.coerceIn(-15.0, 15.0) ?: 0.0,
            compThresholdDb = (specMap["compThresholdDb"] as? Number)
                ?.toDouble(),
            compRatio = (specMap["compRatio"] as? Number)
                ?.toDouble()?.coerceIn(1.0, 10.0) ?: 3.0,
            reverbMix = (specMap["reverbMix"] as? Number)
                ?.toDouble()?.coerceIn(0.0, 0.7) ?: 0.0
        )
        val signature = specMap.toString()
        Thread {
            try {
                val outcome = nativeEngine.processAudio(
                    sourcePath, startMs, endMs, keepVideo, spec, signature, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "hasVideo" to outcome.hasVideo,
                            "normalizeGainDb" to outcome.normalizeGainDb
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "audio_process_failed",
                        e.message ?: "The audio render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun computePeaks(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val buckets = call.argument<Number>("buckets")?.toInt()
        if (sourcePath.isNullOrBlank() || startMs == null ||
            endMs == null || buckets == null
        ) {
            result.error(
                "invalid_arguments",
                "computePeaks needs sourcePath, startMs, endMs and buckets.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.computePeaks(
                    sourcePath, startMs, endMs, buckets
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "peaks" to outcome.peaks,
                            "durationMs" to outcome.durationMs,
                            "sampleRate" to outcome.sampleRate
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "peaks_failed",
                        e.message ?: "Peak computation failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun mixAudio(call: MethodCall, result: MethodChannel.Result) {
        @Suppress("UNCHECKED_CAST")
        val rawTracks = call.argument<List<Map<String, Any?>>>("tracks")
        val totalMs = call.argument<Number>("totalMs")?.toLong()
        val outputPath = call.argument<String>("outputPath")
        val format = call.argument<String>("format") ?: "m4a"
        val operationId = call.argument<String>("operationId") ?: ""
        if (rawTracks == null || totalMs == null ||
            outputPath.isNullOrBlank()
        ) {
            result.error(
                "invalid_arguments",
                "mixAudio needs tracks, totalMs and outputPath.",
                null
            )
            return
        }
        val tracks = ArrayList<NativeMediaEngine.MixTrackSpec>()
        for (t in rawTracks) {
            val clips = ArrayList<NativeMediaEngine.MixClipSpec>()
            @Suppress("UNCHECKED_CAST")
            val rawClips = t["clips"] as? List<Map<String, Any?>>
            if (rawClips != null) {
                for (c in rawClips) {
                    val path = c["path"] as? String ?: continue
                    clips.add(
                        NativeMediaEngine.MixClipSpec(
                            path = path,
                            startMs = (c["startMs"] as? Number)
                                ?.toLong() ?: 0L,
                            sourceStartMs = (c["sourceStartMs"] as? Number)
                                ?.toLong() ?: 0L,
                            sourceEndMs = (c["sourceEndMs"] as? Number)
                                ?.toLong() ?: 0L,
                            volume = (c["volume"] as? Number)
                                ?.toDouble() ?: 1.0,
                            fadeInMs = (c["fadeInMs"] as? Number)
                                ?.toLong() ?: 0L,
                            fadeOutMs = (c["fadeOutMs"] as? Number)
                                ?.toLong() ?: 0L
                        )
                    )
                }
            }
            tracks.add(
                NativeMediaEngine.MixTrackSpec(
                    volume = (t["volume"] as? Number)?.toDouble() ?: 1.0,
                    pan = (t["pan"] as? Number)?.toDouble() ?: 0.0,
                    clips = clips
                )
            )
        }
        Thread {
            try {
                val outcome = nativeEngine.mixAudio(
                    tracks, totalMs, outputPath, format, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "audio_mix_failed",
                        e.message ?: "The mix failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun renderAudioFx(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val outputPath = call.argument<String>("outputPath")
        val operationId = call.argument<String>("operationId") ?: ""
        @Suppress("UNCHECKED_CAST")
        val fxMap = call.argument<Map<String, Any?>>("fx")
        if (sourcePath.isNullOrBlank() || startMs == null ||
            endMs == null || outputPath.isNullOrBlank() || fxMap == null
        ) {
            result.error(
                "invalid_arguments",
                "renderAudioFx needs sourcePath, startMs, endMs, fx and outputPath.",
                null
            )
            return
        }
        fun d(key: String, def: Double): Double =
            (fxMap[key] as? Number)?.toDouble() ?: def
        fun b(key: String): Boolean = fxMap[key] as? Boolean ?: false
        val fx = NativeMediaEngine.AudioFxSpec(
            pitch = d("pitch", 0.0),
            tempo = d("tempo", 1.0),
            eqLow = d("eqLow", 0.0),
            eqMid = d("eqMid", 0.0),
            eqHigh = d("eqHigh", 0.0),
            compOn = b("compOn"),
            compThresholdDb = d("compThresholdDb", -18.0),
            compRatio = d("compRatio", 3.0),
            reverbMix = d("reverbMix", 0.0),
            echoDelayMs = (fxMap["echoDelayMs"] as? Number)?.toInt() ?: 0,
            echoMix = d("echoMix", 0.0),
            reverse = b("reverse"),
            normalize = b("normalize"),
            voiceEnhance = b("voiceEnhance"),
            noiseStrength = d("noiseStrength", 0.0),
            noiseGateDb = (fxMap["noiseGateDb"] as? Number)?.toDouble(),
            noiseLearnStartMs = (fxMap["noiseLearnStartMs"] as? Number)
                ?.toLong(),
            noiseLearnEndMs = (fxMap["noiseLearnEndMs"] as? Number)?.toLong()
        )
        Thread {
            try {
                val outcome = nativeEngine.renderAudioFx(
                    sourcePath, startMs, endMs, fx, outputPath, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "audio_fx_failed",
                        e.message ?: "The effect render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun analyzeBeats(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        if (sourcePath.isNullOrBlank()) {
            result.error("invalid_arguments", "analyzeBeats needs sourcePath.", null)
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.analyzeBeats(sourcePath)
                mainHandler.post {
                    result.success(
                        mapOf(
                            "bpm" to outcome.bpm,
                            "offsetMs" to outcome.offsetMs
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "beat_analysis_failed",
                        e.message ?: "Beat analysis failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun analyzeReference(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        if (sourcePath.isNullOrBlank()) {
            result.error(
                "invalid_arguments",
                "analyzeReference needs sourcePath.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.analyzeReference(sourcePath)
                mainHandler.post {
                    result.success(
                        mapOf(
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "fps" to outcome.fps,
                            "analysisFps" to outcome.analysisFps,
                            "hasAudio" to outcome.hasAudio,
                            "shots" to outcome.shots.map { shot ->
                                mapOf(
                                    "startMs" to shot.startMs,
                                    "endMs" to shot.endMs,
                                    "joinAfter" to shot.joinAfter,
                                    "joinDurationMs" to shot.joinDurationMs
                                )
                            }
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "reference_analysis_failed",
                        e.message ?: "Reference analysis failed.",
                        null
                    )
                }
            }
        }.start()
    }

    // --------------------------------------------------------------
    // Background jobs (M4): drive JobService's foreground-service
    // lifecycle from Dart. The service only keeps the process
    // alive and posts notifications; the export itself runs in
    // the app exactly as a foreground export does.
    // --------------------------------------------------------------

    private fun jobServiceIntent(
        action: String,
        call: MethodCall
    ): Intent {
        val intent = Intent(appContext, JobService::class.java)
        intent.action = action
        call.argument<String>("title")?.let {
            intent.putExtra(JobService.EXTRA_TITLE, it)
        }
        call.argument<String>("text")?.let {
            intent.putExtra(JobService.EXTRA_TEXT, it)
        }
        call.argument<Number>("progress")?.let {
            intent.putExtra(JobService.EXTRA_PROGRESS, it.toInt())
        }
        call.argument<Boolean>("success")?.let {
            intent.putExtra(JobService.EXTRA_SUCCESS, it)
        }
        return intent
    }

    private fun startJobService(call: MethodCall) {
        val intent = jobServiceIntent(JobService.ACTION_START, call)
        if (Build.VERSION.SDK_INT >= 26) {
            appContext.startForegroundService(intent)
        } else {
            appContext.startService(intent)
        }
    }

    private fun updateJobService(call: MethodCall) {
        val intent = jobServiceIntent(JobService.ACTION_UPDATE, call)
        // The service is already foreground; a plain startService
        // delivers the update.
        appContext.startService(intent)
    }

    private fun finishJobService(call: MethodCall) {
        val intent = jobServiceIntent(JobService.ACTION_FINISH, call)
        appContext.startService(intent)
    }

    private fun blendAudio(call: MethodCall, result: MethodChannel.Result) {
        val sourceA = call.argument<String>("sourceA")
        val sourceB = call.argument<String>("sourceB")
        val beats = call.argument<Number>("beats")?.toInt()
        val tempoMatch = call.argument<Boolean>("tempoMatch") ?: false
        val aVolume = call.argument<Number>("aVolume")?.toDouble() ?: 1.0
        val bVolume = call.argument<Number>("bVolume")?.toDouble() ?: 1.0
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourceA.isNullOrBlank() || sourceB.isNullOrBlank() || beats == null) {
            result.error(
                "invalid_arguments",
                "blendAudio needs sourceA, sourceB and beats.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.blendAudio(
                    sourceA, sourceB, beats, tempoMatch, aVolume, bVolume, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "bpmA" to outcome.bpmA,
                            "bpmB" to outcome.bpmB,
                            "tempoMatched" to outcome.tempoMatched,
                            "note" to outcome.note
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "blend_failed",
                        e.message ?: "The DJ blend failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun motionBlurClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val shutter = call.argument<Number>("shutter")?.toInt()
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            shutter == null
        ) {
            result.error(
                "invalid_arguments",
                "motionBlurClip needs sourcePath, startMs, endMs and shutter.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.motionBlurClip(
                    sourcePath, startMs, endMs, shutter, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioCopied" to outcome.audioCopied
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "prerender_failed",
                        e.message ?: "The motion blur render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun speedRemapClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val operationId = call.argument<String>("operationId") ?: ""
        val pointsArg = call.argument<List<*>>("points")
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            pointsArg == null
        ) {
            result.error(
                "invalid_arguments",
                "speedRemapClip needs sourcePath, startMs, endMs and points.",
                null
            )
            return
        }
        val points = mutableListOf<Pair<Long, Double>>()
        for (entry in pointsArg) {
            val map = entry as? Map<*, *>
            val at = (map?.get("atMs") as? Number)?.toLong()
            val speed = (map?.get("speed") as? Number)?.toDouble()
            if (at == null || speed == null) {
                result.error(
                    "invalid_arguments",
                    "Every speed point needs atMs and speed.",
                    null
                )
                return
            }
            points.add(at to speed)
        }
        Thread {
            try {
                val outcome = nativeEngine.speedRemapClip(
                    sourcePath, startMs, endMs, points, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioCopied" to outcome.audioCopied
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "prerender_failed",
                        e.message ?: "The speed curve render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun stabilizeClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null) {
            result.error(
                "invalid_arguments",
                "stabilizeClip needs sourcePath, startMs and endMs.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.stabilizeClip(
                    sourcePath, startMs, endMs, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioCopied" to outcome.audioCopied
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "prerender_failed",
                        e.message ?: "The stabilize render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    // ------------------------------------------------------------------
    // Effects & Tracking passes (Phase C): Auto Follow and
    // Cutout are pre-renders in the motionblur/stabilize family
    // (phases "follow" / "cutout"); trackPoint returns a 2D
    // point track's path (phase "track"); keyedStillPreview is
    // the Chroma Key panel's CPU-keyed still.
    // ------------------------------------------------------------------

    private fun followClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val aspectW = call.argument<Number>("aspectW")?.toInt()
        val aspectH = call.argument<Number>("aspectH")?.toInt()
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            aspectW == null || aspectH == null
        ) {
            result.error(
                "invalid_arguments",
                "followClip needs sourcePath, startMs, endMs, aspectW and aspectH.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.followClip(
                    sourcePath, startMs, endMs, aspectW, aspectH, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioCopied" to outcome.audioCopied
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "prerender_failed",
                        e.message ?: "The Auto Follow render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun trackPoint(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val pointX = call.argument<Number>("pointX")?.toDouble()
        val pointY = call.argument<Number>("pointY")?.toDouble()
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            pointX == null || pointY == null
        ) {
            result.error(
                "invalid_arguments",
                "trackPoint needs sourcePath, startMs, endMs, pointX and pointY.",
                null
            )
            return
        }
        Thread {
            try {
                val path = nativeEngine.trackPoint(
                    sourcePath, startMs, endMs, pointX, pointY, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to path.map { p ->
                                mapOf(
                                    "tMs" to p.first,
                                    "dx" to p.second,
                                    "dy" to p.third
                                )
                            }
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "track_failed",
                        e.message ?: "The point track failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun subjectMaskStill(call: MethodCall, result: MethodChannel.Result) {
        val imagePath = call.argument<String>("imagePath")
        val modelPath = call.argument<String>("modelPath")
        val outputPath = call.argument<String>("outputPath")
        if (imagePath.isNullOrBlank() || modelPath.isNullOrBlank() ||
            outputPath.isNullOrBlank()
        ) {
            result.error(
                "invalid_arguments",
                "subjectMaskStill needs imagePath, modelPath and " +
                    "outputPath.",
                null
            )
            return
        }
        Thread {
            try {
                nativeEngine.subjectMaskStill(imagePath, modelPath, outputPath)
                mainHandler.post { result.success(true) }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "mask_failed",
                        e.message ?: "The subject mask failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun cutoutClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val modelPath = call.argument<String>("modelPath")
        val mode = call.argument<String>("mode") ?: "subject"
        val bgColorArgb = call.argument<Number>("bgColorArgb")?.toLong()
            ?: 0xFF000000L
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            modelPath.isNullOrBlank()
        ) {
            result.error(
                "invalid_arguments",
                "cutoutClip needs sourcePath, startMs, endMs and modelPath.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.cutoutClip(
                    sourcePath, startMs, endMs, modelPath, mode,
                    bgColorArgb, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioCopied" to outcome.audioCopied
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "cutout_failed",
                        e.message ?: "The cutout render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun cutoutAlphaClip(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val startMs = call.argument<Number>("startMs")?.toLong()
        val endMs = call.argument<Number>("endMs")?.toLong()
        val modelPath = call.argument<String>("modelPath")
        val operationId = call.argument<String>("operationId") ?: ""
        if (sourcePath.isNullOrBlank() || startMs == null || endMs == null ||
            modelPath.isNullOrBlank()
        ) {
            result.error(
                "invalid_arguments",
                "cutoutAlphaClip needs sourcePath, startMs, endMs and modelPath.",
                null
            )
            return
        }
        Thread {
            try {
                val outcome = nativeEngine.cutoutAlphaClip(
                    sourcePath, startMs, endMs, modelPath, operationId
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outcome.path,
                            "maskPath" to outcome.maskPath,
                            "durationMs" to outcome.durationMs,
                            "width" to outcome.width,
                            "height" to outcome.height,
                            "audioCopied" to outcome.audioCopied
                        )
                    )
                }
            } catch (e: NativeMediaEngine.NativeException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "cutout_failed",
                        e.message ?: "The transparent cutout render failed.",
                        null
                    )
                }
            }
        }.start()
    }

    /** The Chroma Key panel's preview still: the overlay frame
     *  keyed on the CPU with the SAME colour-distance mapping
     *  the GL composite shader uses (see GlRes.keyTolDistance),
     *  composited over the base frame at the caller's pixel
     *  rectangle, saved as a PNG in the cache. The live PiP
     *  preview cannot be shader-keyed from Flutter, so this
     *  still — labelled as such in the panel — is the preview. */
    private fun keyedStillPreview(call: MethodCall, result: MethodChannel.Result) {
        val basePath = call.argument<String>("basePath")
        val baseTimeMs = call.argument<Number>("baseTimeMs")?.toLong()
        val overlayPath = call.argument<String>("overlayPath")
        val overlayTimeMs = call.argument<Number>("overlayTimeMs")?.toLong()
        val keyColorArgb = call.argument<Number>("keyColorArgb")?.toLong()
        val keyTolerance = call.argument<Number>("keyTolerance")?.toInt() ?: 50
        val x = (call.argument<Number>("x"))?.toDouble()
        val y = (call.argument<Number>("y"))?.toDouble()
        val w = (call.argument<Number>("width"))?.toDouble()
        val h = (call.argument<Number>("height"))?.toDouble()
        if (basePath.isNullOrBlank() || overlayPath.isNullOrBlank() ||
            baseTimeMs == null || overlayTimeMs == null ||
            keyColorArgb == null || x == null || y == null ||
            w == null || h == null
        ) {
            result.error(
                "invalid_arguments",
                "keyedStillPreview needs base/overlay paths and times, " +
                    "the key colour and the target rectangle.",
                null
            )
            return
        }
        Thread {
            try {
                val baseStill = extractFramesBlocking(
                    basePath, listOf(baseTimeMs), 720
                ).firstOrNull()
                val overlayStill = extractFramesBlocking(
                    overlayPath, listOf(overlayTimeMs), 720
                ).firstOrNull()
                if (baseStill == null || overlayStill == null) {
                    throw IllegalStateException(
                        "A frame could not be grabbed for the key preview."
                    )
                }
                val baseBitmap = BitmapFactory.decodeFile(baseStill)
                val overlayBitmap = BitmapFactory.decodeFile(overlayStill)
                if (baseBitmap == null || overlayBitmap == null) {
                    throw IllegalStateException(
                        "A preview frame could not be decoded."
                    )
                }
                // Key the overlay bitmap in place (mutable copy):
                // alpha *= smoothstep(0.55*tol, tol, distance).
                val keyed = overlayBitmap.copy(
                    Bitmap.Config.ARGB_8888, true
                )
                val kr = ((keyColorArgb shr 16) and 0xFF).toInt()
                val kg = ((keyColorArgb shr 8) and 0xFF).toInt()
                val kb = (keyColorArgb and 0xFF).toInt()
                val tol = NativeMediaEngine.GlRes.keyTolDistance(keyTolerance)
                    .toDouble()
                val pixels = IntArray(keyed.width * keyed.height)
                keyed.getPixels(pixels, 0, keyed.width, 0, 0, keyed.width, keyed.height)
                for (i in pixels.indices) {
                    val px = pixels[i]
                    val r = (px shr 16) and 0xFF
                    val g = (px shr 8) and 0xFF
                    val b = px and 0xFF
                    val dr = (r - kr) / 255.0
                    val dg = (g - kg) / 255.0
                    val db = (b - kb) / 255.0
                    val d = kotlin.math.sqrt(dr * dr + dg * dg + db * db)
                    val t = ((d - tol * 0.55) / (tol - tol * 0.55))
                        .coerceIn(0.0, 1.0)
                    val smooth = t * t * (3 - 2 * t)
                    val a = ((px ushr 24) * smooth).toInt().coerceIn(0, 255)
                    pixels[i] = (a shl 24) or (px and 0x00FFFFFF)
                }
                keyed.setPixels(pixels, 0, keyed.width, 0, 0, keyed.width, keyed.height)
                // Composite over the base at the caller's rect,
                // which the app passes in STILL pixels (the
                // still pipeline renders the base frame exactly
                // 720 px tall, aspect preserved).
                val canvasBitmap = baseBitmap.copy(
                    Bitmap.Config.ARGB_8888, true
                )
                val canvas = android.graphics.Canvas(canvasBitmap)
                val dest = android.graphics.RectF(
                    x.toFloat(), y.toFloat(),
                    (x + w).toFloat(), (y + h).toFloat()
                )
                canvas.drawBitmap(keyed, null, dest, null)
                val dir = File(appContext.cacheDir, "keyed")
                dir.mkdirs()
                val outFile = File(
                    dir,
                    "key_${basePath.hashCode()}_${overlayPath.hashCode()}" +
                        "_${baseTimeMs}_${overlayTimeMs}_$keyTolerance.png"
                )
                FileOutputStream(outFile).use { out ->
                    canvasBitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                }
                baseBitmap.recycle()
                overlayBitmap.recycle()
                keyed.recycle()
                canvasBitmap.recycle()
                mainHandler.post {
                    result.success(mapOf("path" to outFile.absolutePath))
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "keyed_still_failed",
                        e.message ?: "The key preview failed.",
                        null
                    )
                }
            }
        }.start()
    }

    // ------------------------------------------------------------------
    // Colour scopes — per-column luma + RGB histograms of one
    // still, the data form of color_scopes.py's waveform / RGB
    // parade renders. 96 columns; counts normalised to 0..255
    // against each histogram's own peak, so the app paints
    // density directly as brightness.
    // ------------------------------------------------------------------

    private fun analyzeScopes(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("imagePath")
        if (path.isNullOrBlank() || !File(path).exists()) {
            result.error("input_missing", "No file exists at path: $path", null)
            return
        }
        Thread {
            val scopes = try {
                computeScopes(path)
            } catch (e: Exception) {
                null
            }
            Handler(Looper.getMainLooper()).post {
                if (scopes == null) {
                    result.error(
                        "analysis_failed",
                        "Could not decode the image for scopes.",
                        null
                    )
                } else {
                    result.success(scopes)
                }
            }
        }.start()
    }

    private fun computeScopes(path: String): Map<String, Any>? {
        val bitmap = BitmapFactory.decodeFile(path) ?: return null
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) {
            bitmap.recycle()
            return null
        }
        val pixels = IntArray(w * h)
        bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
        bitmap.recycle()
        val columns = 96
        val lumaBins = 32
        val channelBins = 16
        val lumaHist = IntArray(columns * lumaBins)
        val rHist = IntArray(columns * channelBins)
        val gHist = IntArray(columns * channelBins)
        val bHist = IntArray(columns * channelBins)
        // Stride rows so a full-resolution still costs a bounded
        // number of samples per column (~512).
        var rowStride = 1
        while (h / rowStride > 512 && rowStride < 64) rowStride++
        var y = 0
        while (y < h) {
            val row = y * w
            for (x in 0 until w) {
                val px = pixels[row + x]
                val r = Color.red(px)
                val g = Color.green(px)
                val b = Color.blue(px)
                val col = (x * columns / w).coerceIn(0, columns - 1)
                val luma = (0.2126 * r + 0.7152 * g + 0.0722 * b)
                    .toInt().coerceIn(0, 255)
                lumaHist[col * lumaBins + luma * lumaBins / 256]++
                rHist[col * channelBins + r * channelBins / 256]++
                gHist[col * channelBins + g * channelBins / 256]++
                bHist[col * channelBins + b * channelBins / 256]++
            }
            y += rowStride
        }
        fun normalised(hist: IntArray): List<Int> {
            var peak = 1
            for (v in hist) if (v > peak) peak = v
            return hist.map { (it * 255 / peak) }
        }
        return mapOf(
            "columns" to columns,
            "lumaBins" to lumaBins,
            "channelBins" to channelBins,
            "lumaHist" to normalised(lumaHist),
            "rHist" to normalised(rHist),
            "gHist" to normalised(gHist),
            "bHist" to normalised(bHist)
        )
    }

    // ------------------------------------------------------------------
    // GIF Export (+95): the finished export converted to an
    // animated GIF — frames pulled with MediaMetadataRetriever
    // (so every edit, grade and overlay in the export is in
    // the GIF), each frame median-cut to its own 256-colour
    // local palette, GIF89a LZW. The LZW core is validated
    // by a Python twin round-tripped through PIL (exact,
    // including the dictionary-reset path).
    // ------------------------------------------------------------------

    private fun videoToGif(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val outputPath = call.argument<String>("outputPath")
        val fps = (call.argument<Int>("fps") ?: 10).coerceIn(2, 24)
        val widthPx = (call.argument<Int>("widthPx") ?: 480)
            .coerceIn(96, 960)
        val maxSeconds = (call.argument<Int>("maxSeconds") ?: 15)
            .coerceIn(1, 60)
        if (sourcePath.isNullOrBlank() || !File(sourcePath).exists()) {
            result.error(
                "input_missing",
                "Source file does not exist: $sourcePath", null
            )
            return
        }
        if (outputPath.isNullOrBlank()) {
            result.error(
                "invalid_arguments", "outputPath is required.", null
            )
            return
        }
        Thread {
            try {
                val info = videoToGifBlocking(
                    sourcePath, outputPath, fps, widthPx, maxSeconds
                )
                mainHandler.post { result.success(info) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("gif_failed", e.message, null)
                }
            }
        }.start()
    }

    private fun videoToGifBlocking(
        sourcePath: String,
        outputPath: String,
        fps: Int,
        widthPx: Int,
        maxSeconds: Int
    ): Map<String, Any?> {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(sourcePath)
            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION
            )?.toLongOrNull() ?: 0L
            if (durationMs <= 0) {
                throw IOException("Could not read the video duration")
            }
            val frameCount = min(
                maxSeconds * fps,
                max(1, (durationMs * fps / 1000).toInt())
            )
            val delayCs = max(2, (100.0 / fps).roundToInt())
            var gifW = 0
            var gifH = 0
            val outFile = File(outputPath)
            outFile.parentFile?.mkdirs()
            FileOutputStream(outFile).buffered().use { out ->
                var headerWritten = false
                var written = 0
                for (f in 0 until frameCount) {
                    val tMs = (f * 1000L / fps)
                        .coerceAtMost(durationMs - 1)
                    val bitmap = retriever.getFrameAtTime(
                        tMs * 1000,
                        MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                    ) ?: continue
                    val scaled = if (bitmap.width == widthPx) {
                        bitmap
                    } else {
                        val h = max(
                            1,
                            (bitmap.height.toDouble() * widthPx /
                                bitmap.width).roundToInt()
                        )
                        Bitmap.createScaledBitmap(
                            bitmap, widthPx, h, true
                        )
                    }
                    if (!headerWritten) {
                        gifW = scaled.width
                        gifH = scaled.height
                        out.write("GIF89a".toByteArray(Charsets.US_ASCII))
                        writeShortLE(out, gifW)
                        writeShortLE(out, gifH)
                        // No global palette; local per frame.
                        out.write(0x70)
                        out.write(0)
                        out.write(0)
                        // Loop forever.
                        out.write(
                            byteArrayOf(
                                0x21, 0xFF.toByte(), 11,
                                *"NETSCAPE2.0".toByteArray(
                                    Charsets.US_ASCII
                                ),
                                3, 1, 0, 0, 0
                            )
                        )
                        headerWritten = true
                    }
                    val pixels = IntArray(gifW * gifH)
                    val frame = if (scaled.width == gifW &&
                        scaled.height == gifH
                    ) {
                        scaled
                    } else {
                        Bitmap.createScaledBitmap(
                            scaled, gifW, gifH, true
                        )
                    }
                    frame.getPixels(pixels, 0, gifW, 0, 0, gifW, gifH)
                    val palette = medianCutPalette(pixels)
                    val indices = mapToPalette(pixels, palette)
                    // Graphic Control Extension.
                    out.write(
                        byteArrayOf(0x21, 0xF9.toByte(), 4, 0)
                    )
                    writeShortLE(out, delayCs)
                    out.write(0)
                    out.write(0)
                    // Image descriptor + local colour table.
                    out.write(0x2C)
                    writeShortLE(out, 0)
                    writeShortLE(out, 0)
                    writeShortLE(out, gifW)
                    writeShortLE(out, gifH)
                    out.write(0x87) // local table, 256 colours
                    for (c in palette) {
                        out.write((c shr 16) and 0xFF)
                        out.write((c shr 8) and 0xFF)
                        out.write(c and 0xFF)
                    }
                    out.write(8) // LZW minimum code size
                    val compressed = gifLzwEncode(indices)
                    var offset = 0
                    while (offset < compressed.size) {
                        val chunk = min(255, compressed.size - offset)
                        out.write(chunk)
                        out.write(compressed, offset, chunk)
                        offset += chunk
                    }
                    out.write(0)
                    written++
                }
                if (!headerWritten || written == 0) {
                    throw IOException("No frames could be read")
                }
                out.write(0x3B)
                return mapOf(
                    "path" to outputPath,
                    "frames" to written,
                    "width" to gifW,
                    "height" to gifH,
                    "bytes" to outFile.length()
                )
            }
        } finally {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
        }
    }

    private fun writeShortLE(
        out: java.io.OutputStream,
        value: Int
    ) {
        out.write(value and 0xFF)
        out.write((value shr 8) and 0xFF)
    }

    /** Median-cut 256-colour palette over a 15-bit colour
     *  histogram (5 bits per channel — the GIF palette is
     *  8-bit, the histogram bins just make the cut cheap and
     *  stable); palette entries are the count-weighted mean
     *  colour of each box. */
    private fun medianCutPalette(pixels: IntArray): IntArray {
        val hist = IntArray(32768)
        val sumR = LongArray(32768)
        val sumG = LongArray(32768)
        val sumB = LongArray(32768)
        for (px in pixels) {
            val r = (px shr 16) and 0xFF
            val g = (px shr 8) and 0xFF
            val b = px and 0xFF
            val bin = ((r shr 3) shl 10) or
                ((g shr 3) shl 5) or (b shr 3)
            hist[bin]++
            sumR[bin] += r
            sumG[bin] += g
            sumB[bin] += b
        }
        data class Box(val bins: MutableList<Int>) {
            var count: Long = 0
            var rMin = 31; var rMax = 0
            var gMin = 31; var gMax = 0
            var bMin = 31; var bMax = 0
        }
        fun measure(box: Box) {
            box.count = 0
            box.rMin = 31; box.rMax = 0
            box.gMin = 31; box.gMax = 0
            box.bMin = 31; box.bMax = 0
            for (bin in box.bins) {
                box.count += hist[bin]
                val r = (bin shr 10) and 31
                val g = (bin shr 5) and 31
                val b = bin and 31
                if (r < box.rMin) box.rMin = r
                if (r > box.rMax) box.rMax = r
                if (g < box.gMin) box.gMin = g
                if (g > box.gMax) box.gMax = g
                if (b < box.bMin) box.bMin = b
                if (b > box.bMax) box.bMax = b
            }
        }
        val allBins = ArrayList<Int>()
        for (bin in hist.indices) {
            if (hist[bin] > 0) allBins.add(bin)
        }
        val boxes = ArrayList<Box>()
        if (allBins.isNotEmpty()) {
            val first = Box(allBins)
            measure(first)
            boxes.add(first)
        }
        while (boxes.size < 256) {
            // Split the box with the largest population whose
            // widest channel still spans more than one bin.
            var best: Box? = null
            var bestScore = -1L
            for (box in boxes) {
                val span = max(
                    box.rMax - box.rMin,
                    max(box.gMax - box.gMin, box.bMax - box.bMin)
                )
                if (span <= 0 || box.bins.size < 2) continue
                val score = box.count * span
                if (score > bestScore) {
                    bestScore = score
                    best = box
                }
            }
            val box = best ?: break
            val rSpan = box.rMax - box.rMin
            val gSpan = box.gMax - box.gMin
            val bSpan = box.bMax - box.bMin
            val channel = when {
                rSpan >= gSpan && rSpan >= bSpan -> 10
                gSpan >= bSpan -> 5
                else -> 0
            }
            box.bins.sortBy { (it shr channel) and 31 }
            var acc = 0L
            var splitAt = box.bins.size / 2
            for (i in box.bins.indices) {
                acc += hist[box.bins[i]]
                if (acc >= box.count / 2) {
                    splitAt = (i + 1).coerceIn(1, box.bins.size - 1)
                    break
                }
            }
            val upper = Box(
                box.bins.subList(splitAt, box.bins.size)
                    .toMutableList()
            )
            val lower = Box(
                box.bins.subList(0, splitAt).toMutableList()
            )
            measure(lower)
            measure(upper)
            boxes.remove(box)
            boxes.add(lower)
            boxes.add(upper)
        }
        val palette = IntArray(256)
        for (i in boxes.indices) {
            var count = 0L
            var r = 0L
            var g = 0L
            var b = 0L
            for (bin in boxes[i].bins) {
                count += hist[bin]
                r += sumR[bin]
                g += sumG[bin]
                b += sumB[bin]
            }
            if (count > 0) {
                palette[i] = ((r / count).toInt() shl 16) or
                    ((g / count).toInt() shl 8) or
                    (b / count).toInt()
            }
        }
        return palette
    }

    /** Nearest-palette mapping with a 15-bit colour cache. */
    private fun mapToPalette(
        pixels: IntArray,
        palette: IntArray
    ): ByteArray {
        val cache = IntArray(32768) { -1 }
        val out = ByteArray(pixels.size)
        for (i in pixels.indices) {
            val px = pixels[i]
            val r = (px shr 16) and 0xFF
            val g = (px shr 8) and 0xFF
            val b = px and 0xFF
            val bin = ((r shr 3) shl 10) or
                ((g shr 3) shl 5) or (b shr 3)
            var best = cache[bin]
            if (best < 0) {
                var bestDist = Int.MAX_VALUE
                best = 0
                for (p in palette.indices) {
                    val c = palette[p]
                    val dr = r - ((c shr 16) and 0xFF)
                    val dg = g - ((c shr 8) and 0xFF)
                    val db = b - (c and 0xFF)
                    val dist = dr * dr + dg * dg + db * db
                    if (dist < bestDist) {
                        bestDist = dist
                        best = p
                        if (dist == 0) break
                    }
                }
                cache[bin] = best
            }
            out[i] = best.toByte()
        }
        return out
    }

    /** GIF LZW (minimum code size 8): clear code, growing
     *  code width to 12 bits, dictionary reset at 4096.
     *  Validated by a Python twin round-tripped through PIL
     *  exactly, dictionary-reset path included. */
    private fun gifLzwEncode(indices: ByteArray): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        var bitBuffer = 0
        var bitCount = 0
        fun emit(code: Int, size: Int) {
            bitBuffer = bitBuffer or (code shl bitCount)
            bitCount += size
            while (bitCount >= 8) {
                out.write(bitBuffer and 0xFF)
                bitBuffer = bitBuffer ushr 8
                bitCount -= 8
            }
        }
        val clear = 256
        val eoi = 257
        var table = HashMap<Int, Int>()
        var nextCode = eoi + 1
        var codeSize = 9
        emit(clear, codeSize)
        var prefix = indices[0].toInt() and 0xFF
        for (i in 1 until indices.size) {
            val px = indices[i].toInt() and 0xFF
            val key = (prefix shl 8) or px
            val existing = table[key]
            if (existing != null) {
                prefix = existing
                continue
            }
            emit(prefix, codeSize)
            if (nextCode < 4096) {
                table[key] = nextCode
                nextCode++
                if (nextCode - 1 >= (1 shl codeSize) &&
                    codeSize < 12
                ) {
                    codeSize++
                }
            } else {
                emit(clear, codeSize)
                table = HashMap()
                nextCode = eoi + 1
                codeSize = 9
            }
            prefix = px
        }
        emit(prefix, codeSize)
        emit(eoi, codeSize)
        if (bitCount > 0) {
            out.write(bitBuffer and 0xFF)
        }
        return out.toByteArray()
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

    /**
     * Best Thumbnail scoring (M4): for each requested timestamp,
     * grab the frame, score it, and write it as a JPEG in a
     * sibling cache dir (frames/<key>_scored — separate from the
     * filmstrip cache so the two heights never mix).
     *
     * The score mirrors the toolbox's best_thumbnail (Laplacian
     * variance sharpness) plus an exposure term (mean luma near
     * mid-grey, few clipped pixels) and a light composition
     * term (gradient energy concentrated in the frame's inner
     * area rather than its edges) — face-agnostic heuristics,
     * labelled as such in the app. Sharpness is log-normalised
     * across the batch before combining, so scores compare
     * within one request: score = 0.6 sharp + 0.25 exposure +
     * 0.15 composition, each in 0..1.
     */
    private fun scoreFrames(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val timestamps = call.argument<List<Number>>("timestampsMs")
        if (sourcePath.isNullOrBlank() || !File(sourcePath).exists()) {
            result.error(
                "input_missing",
                "Source file does not exist: $sourcePath",
                null
            )
            return
        }
        if (timestamps == null) {
            result.error(
                "invalid_arguments",
                "timestampsMs is required.",
                null
            )
            return
        }
        val timestampsMs = timestamps.map { it.toLong() }
        Thread {
            val scored = scoreFramesBlocking(sourcePath, timestampsMs)
            mainHandler.post { result.success(scored) }
        }.start()
    }

    private fun scoreFramesBlocking(
        sourcePath: String,
        timestampsMs: List<Long>
    ): List<Map<String, Any?>?> {
        val sourceFile = File(sourcePath)
        val sourceKey = Integer.toHexString(sourcePath.hashCode()) +
            "_" + sourceFile.length() + "_scored"
        val framesDir = File(File(appContext.cacheDir, "frames"), sourceKey)
        framesDir.mkdirs()
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(sourcePath)
        } catch (e: Exception) {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
            return List(timestampsMs.size) { null }
        }
        // First pass: raw measurements per timestamp.
        data class Raw(
            val path: String?,
            val sharp: Double,
            val exposure: Double,
            val composition: Double
        )
        val raw = ArrayList<Raw?>(timestampsMs.size)
        try {
            for (timestampMs in timestampsMs) {
                val bitmap = try {
                    retriever.getFrameAtTime(
                        timestampMs * 1000,
                        MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                    )
                } catch (e: Exception) {
                    null
                }
                if (bitmap == null) {
                    raw.add(null)
                    continue
                }
                val scaled = scaleToHeight(bitmap, 256)
                val w = scaled.width
                val h = scaled.height
                val pixels = IntArray(w * h)
                scaled.getPixels(pixels, 0, w, 0, 0, w, h)
                val gray = FloatArray(w * h)
                var lumaSum = 0.0
                var clipped = 0
                for (i in pixels.indices) {
                    val px = pixels[i]
                    val lum = 0.299f * ((px shr 16) and 0xFF) +
                        0.587f * ((px shr 8) and 0xFF) +
                        0.114f * (px and 0xFF)
                    gray[i] = lum
                    lumaSum += lum
                    if (lum < 8f || lum > 247f) clipped++
                }
                val mean = lumaSum / pixels.size
                val exposure = (1.0 - kotlin.math.abs(mean - 128.0) / 128.0) *
                    (1.0 - clipped.toDouble() / pixels.size)
                // Laplacian variance (sharpness).
                var lapSum = 0.0
                var lapSq = 0.0
                var lapCount = 0
                for (y in 1 until h - 1) {
                    val row = y * w
                    for (x in 1 until w - 1) {
                        val lap = 4 * gray[row + x] -
                            gray[row + x - 1] - gray[row + x + 1] -
                            gray[row - w + x] - gray[row + w + x]
                        lapSum += lap
                        lapSq += lap * lap
                        lapCount++
                    }
                }
                val sharp = if (lapCount > 0) {
                    val m = lapSum / lapCount
                    lapSq / lapCount - m * m
                } else {
                    0.0
                }
                // Composition: gradient energy in the inner 60%
                // rect vs the whole frame.
                var innerEnergy = 0.0
                var totalEnergy = 0.0
                val ix0 = (w * 0.2).toInt()
                val ix1 = (w * 0.8).toInt()
                val iy0 = (h * 0.2).toInt()
                val iy1 = (h * 0.8).toInt()
                for (y in 1 until h) {
                    val row = y * w
                    val prev = (y - 1) * w
                    for (x in 1 until w) {
                        val g = kotlin.math.abs(gray[row + x] - gray[row + x - 1]) +
                            kotlin.math.abs(gray[row + x] - gray[prev + x])
                        totalEnergy += g
                        if (x in ix0 until ix1 && y in iy0 until iy1) {
                            innerEnergy += g
                        }
                    }
                }
                val composition = if (totalEnergy > 0) {
                    (innerEnergy / totalEnergy).coerceIn(0.0, 1.0)
                } else {
                    0.0
                }
                // The candidate JPEG (display height matches the
                // scoring grab).
                val outFile = File(framesDir, "$timestampMs.jpg")
                val written = try {
                    FileOutputStream(outFile).use { out ->
                        scaled.compress(
                            Bitmap.CompressFormat.JPEG, 80, out)
                    }
                } catch (e: Exception) {
                    false
                }
                if (scaled !== bitmap) scaled.recycle()
                bitmap.recycle()
                raw.add(
                    Raw(
                        if (written && outFile.length() > 0) {
                            outFile.absolutePath
                        } else {
                            null
                        },
                        sharp, exposure, composition
                    )
                )
            }
        } finally {
            try {
                retriever.release()
            } catch (ignored: Exception) {
            }
        }
        var maxLog = 0.0
        for (r in raw) {
            if (r != null) {
                val l = kotlin.math.ln(1.0 + kotlin.math.max(0.0, r.sharp))
                if (l > maxLog) maxLog = l
            }
        }
        return timestampsMs.mapIndexed { index, tMs ->
            val r = raw[index] ?: return@mapIndexed null
            val sharpNorm = if (maxLog > 0) {
                kotlin.math.ln(1.0 + kotlin.math.max(0.0, r.sharp)) / maxLog
            } else {
                0.0
            }
            mapOf<String, Any?>(
                "tMs" to tMs,
                "path" to r.path,
                "score" to 0.6 * sharpNorm + 0.25 * r.exposure +
                    0.15 * r.composition,
                "sharpness" to r.sharp,
                "exposure" to r.exposure
            )
        }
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
    // Colour grade stills — the export LUT applied to still images
    // on disk (the editor's graded preview frame + graded
    // filmstrip thumbnails), and the frame statistics behind Auto
    // Grade. Plain CPU bitmap work on a background thread; preview
    // sizes keep it cheap. The LUT transport matches the export:
    // size³ packed ARGB ints in R-major order, trilinear sampling.
    // ------------------------------------------------------------------

    private fun applyLutToImages(call: MethodCall, result: MethodChannel.Result) {
        val paths = call.argument<List<String>>("imagePaths") ?: emptyList()
        val cubeArg = call.argument<List<Number>>("lutCube")
        val size = call.argument<Int>("lutSize") ?: 0
        val spatial = parseSpatial(call.argument<Map<*, *>>("spatial"))
        if (cubeArg == null || size < 2 || cubeArg.size != size * size * size) {
            result.error(
                "invalid_grade",
                "The colour LUT cube must hold exactly size³ entries " +
                    "with a size of at least 2.",
                null
            )
            return
        }
        val cube = IntArray(cubeArg.size) { cubeArg[it].toInt() }
        Thread {
            val outputs = paths.map { path -> gradeStill(path, cube, size, spatial) }
            Handler(Looper.getMainLooper()).post { result.success(outputs) }
        }.start()
    }

    /** Parses the flat spatial map (GradeSpatial.toMap on the
     *  Dart side) into the engine's spec; null map → null spec
     *  (nothing spatial active). */
    private fun parseSpatial(
        map: Map<*, *>?
    ): NativeMediaEngine.SpatialSpec? {
        if (map == null) return null
        fun dbl(key: String): Double =
            (map[key] as? Number)?.toDouble() ?: 0.0
        val maskMap = map["mask"] as? Map<*, *>
        val mask = if (maskMap == null) {
            null
        } else {
            fun mdbl(key: String): Double =
                (maskMap[key] as? Number)?.toDouble() ?: 0.0
            NativeMediaEngine.MaskSpec(
                shape = maskMap["shape"] as? String ?: "rect",
                x = mdbl("x"), y = mdbl("y"),
                w = mdbl("w"), h = mdbl("h"),
                feather = mdbl("feather"), strength = mdbl("strength"),
                mode = maskMap["mode"] as? String ?: "mask"
            )
        }
        return NativeMediaEngine.SpatialSpec(
            vignette = dbl("vignette"),
            grain = dbl("grain"),
            clarity = dbl("clarity"),
            noiseReduction = dbl("noiseReduction"),
            sharpen = dbl("sharpen"),
            perspectiveH = dbl("perspectiveH"),
            perspectiveV = dbl("perspectiveV"),
            mask = mask,
            nrLuminance = if (map.containsKey("nrLuminance")) {
                dbl("nrLuminance")
            } else {
                dbl("noiseReduction")
            },
            nrColor = dbl("nrColor"),
            nrDetail = if (map.containsKey("nrDetail")) {
                dbl("nrDetail")
            } else {
                0.5
            },
            shadowGuard = dbl("shadowGuard"),
            texture = dbl("texture"),
            dehaze = dbl("dehaze"),
            glow = dbl("glow"),
            vignetteMidpoint = if (map.containsKey("vignetteMidpoint")) dbl("vignetteMidpoint") else 0.5,
            vignetteFeather = if (map.containsKey("vignetteFeather")) dbl("vignetteFeather") else 0.5,
            vignetteRoundness = dbl("vignetteRoundness"),
            grainSize = if (map.containsKey("grainSize")) dbl("grainSize") else 0.25,
            grainRoughness = if (map.containsKey("grainRoughness")) dbl("grainRoughness") else 0.5,
            defringe = dbl("defringe"),
            nrAuto = dbl("nrAuto"),
            sharpenRadius = if (map.containsKey("sharpenRadius")) dbl("sharpenRadius") else 1.0,
            sharpenDetail = if (map.containsKey("sharpenDetail")) dbl("sharpenDetail") else 0.25,
            sharpenMasking = dbl("sharpenMasking"),
            caRed = dbl("caRed"),
            caBlue = dbl("caBlue")
        )
    }

    /** A short stable key for a spatial spec, folded into the
     *  graded-still cache directory so differently-graded copies
     *  of one still never collide. */
    private fun spatialKey(spec: NativeMediaEngine.SpatialSpec?): String {
        if (spec == null) return "plain"
        val m = spec.mask
        val maskPart = if (m == null) {
            "nomask"
        } else {
            "${m.shape}_${(m.x * 1000).toInt()}_${(m.y * 1000).toInt()}_" +
                "${(m.w * 1000).toInt()}_${(m.h * 1000).toInt()}_" +
                "${(m.feather * 100).toInt()}_${(m.strength * 100).toInt()}_${m.mode}"
        }
        return "sp_${(spec.vignette * 100).toInt()}_${(spec.grain * 100).toInt()}_" +
            "${(spec.clarity * 100).toInt()}_${(spec.noiseReduction * 100).toInt()}_" +
            "${(spec.nrLuminance * 100).toInt()}_${(spec.nrColor * 100).toInt()}_" +
            "${(spec.nrDetail * 100).toInt()}_${(spec.shadowGuard * 100).toInt()}_" +
            "${(spec.sharpen * 100).toInt()}_${(spec.perspectiveH * 100).toInt()}_" +
            "${(spec.perspectiveV * 100).toInt()}_" +
            "${(spec.texture * 100).toInt()}_${(spec.dehaze * 100).toInt()}_" +
            "${(spec.glow * 100).toInt()}_${(spec.vignetteMidpoint * 100).toInt()}_" +
            "${(spec.vignetteFeather * 100).toInt()}_${(spec.vignetteRoundness * 100).toInt()}_" +
            "${(spec.grainSize * 100).toInt()}_${(spec.grainRoughness * 100).toInt()}_" +
            "${(spec.defringe * 100).toInt()}_${(spec.nrAuto * 100).toInt()}_" +
            "${(spec.sharpenRadius * 10).toInt()}_${(spec.sharpenDetail * 100).toInt()}_" +
            "${(spec.sharpenMasking * 100).toInt()}_${(spec.caRed * 100).toInt()}_" +
            "${(spec.caBlue * 100).toInt()}_$maskPart"
    }

    /** Grades one still through the LUT and returns the graded
     *  copy's path (cached under cacheDir/graded/<lutHash>/), or
     *  null when the image cannot be decoded or written. When
     *  [spatial] is given, the CPU spatial pass runs over the
     *  LUT-graded pixels too — the same math spec as the GL
     *  grade pass (see NativeMedia.kt's grade section), so the
     *  preview still matches the export's spatial render. */
    private fun gradeStill(
        sourcePath: String,
        cube: IntArray,
        size: Int,
        spatial: NativeMediaEngine.SpatialSpec? = null
    ): String? {
        val source = File(sourcePath)
        if (!source.exists()) return null
        val cacheDir = File(
            appContext.cacheDir,
            "graded/${lutHash(cube)}_${spatialKey(spatial)}"
        )
        if (!cacheDir.exists()) cacheDir.mkdirs()
        val outFile = File(
            cacheDir,
            "${Integer.toHexString(sourcePath.hashCode())}_${source.length()}.jpg"
        )
        if (outFile.exists() && outFile.length() > 0) return outFile.absolutePath
        val bitmap = try {
            BitmapFactory.decodeFile(sourcePath)
        } catch (e: Exception) {
            null
        } ?: return null
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) {
            bitmap.recycle()
            return null
        }
        val pixels = IntArray(w * h)
        bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
        bitmap.recycle()
        if (spatial != null &&
            (spatial.shadowGuard > 0.0 ||
                spatial.nrLuminance > 1e-9 || spatial.nrColor > 1e-9 ||
                spatial.nrAuto > 1e-9)
        ) {
            // Pre-LUT stages (color_grade.py's order: noise
            // reduction, then the shadow chroma guard's early
            // pass) run on the SOURCE pixels, before the LUT —
            // the noise they remove lives in the source and
            // the grade stages would amplify it.
            val pr = DoubleArray(w * h)
            val pg = DoubleArray(w * h)
            val pb = DoubleArray(w * h)
            for (i in pixels.indices) {
                val px = pixels[i]
                pr[i] = Color.red(px) / 255.0
                pg[i] = Color.green(px) / 255.0
                pb[i] = Color.blue(px) / 255.0
            }
            noiseReductionPlanes(pr, pg, pb, w, h, spatial)
            shadowGuardPlanes(pr, pg, pb, w, h, spatial.shadowGuard)
            for (i in pixels.indices) {
                pixels[i] = (0xFF shl 24) or
                    ((pr[i] * 255).roundToInt().coerceIn(0, 255) shl 16) or
                    ((pg[i] * 255).roundToInt().coerceIn(0, 255) shl 8) or
                    (pb[i] * 255).roundToInt().coerceIn(0, 255)
            }
        }
        val span = (size - 1).toDouble()
        for (i in pixels.indices) {
            val px = pixels[i]
            pixels[i] = lutSample(
                cube, size,
                Color.red(px) / 255.0 * span,
                Color.green(px) / 255.0 * span,
                Color.blue(px) / 255.0 * span
            )
        }
        if (spatial != null) {
            applySpatialStill(pixels, w, h, spatial)
        }
        val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(pixels, 0, w, 0, 0, w, h)
        val written = try {
            FileOutputStream(outFile).use { stream ->
                out.compress(Bitmap.CompressFormat.JPEG, 88, stream)
            }
        } catch (e: Exception) {
            false
        }
        out.recycle()
        return if (written && outFile.length() > 0) outFile.absolutePath else null
    }

    /** Trilinear sample of the flat R-major cube at fractional
     *  lattice coordinates; returns a packed opaque ARGB int. */
    private fun lutSample(
        cube: IntArray,
        size: Int,
        fr: Double,
        fg: Double,
        fb: Double
    ): Int {
        val r0 = fr.toInt().coerceIn(0, size - 2)
        val g0 = fg.toInt().coerceIn(0, size - 2)
        val b0 = fb.toInt().coerceIn(0, size - 2)
        val tr = fr - r0
        val tg = fg - g0
        val tb = fb - b0
        fun corner(dr: Int, dg: Int, db: Int): Int =
            cube[((r0 + dr) * size + (g0 + dg)) * size + (b0 + db)]
        fun channel(dr: Int, dg: Int, db: Int, shift: Int): Double =
            ((corner(dr, dg, db) shr shift) and 0xFF).toDouble()
        fun blend(shift: Int): Int {
            val c00 = channel(0, 0, 0, shift) * (1 - tb) + channel(0, 0, 1, shift) * tb
            val c10 = channel(1, 0, 0, shift) * (1 - tb) + channel(1, 0, 1, shift) * tb
            val c01 = channel(0, 1, 0, shift) * (1 - tb) + channel(0, 1, 1, shift) * tb
            val c11 = channel(1, 1, 0, shift) * (1 - tb) + channel(1, 1, 1, shift) * tb
            val c0 = c00 * (1 - tg) + c01 * tg
            val c1 = c10 * (1 - tg) + c11 * tg
            return (c0 * (1 - tr) + c1 * tr).roundToInt().coerceIn(0, 255)
        }
        return (0xFF shl 24) or (blend(16) shl 16) or (blend(8) shl 8) or blend(0)
    }

    // ------------------------------------------------------------------
    // Photo compositor (Phase 6, Photo Editor): renders a layer
    // stack to a still at the requested canvas size — the SAME
    // code path for the screen preview (small canvas) and the
    // full-resolution export, so the preview is the export.
    //
    // Layer kinds:
    //  - "image": a bitmap file (photo layers, and the PNGs the
    //    app rasterizes text/shape layers into), placed by its
    //    transform: centre (cx, cy as canvas fractions), width
    //    (widthFrac of the canvas width, aspect preserved),
    //    rotationDeg, flipH/flipV. Bilinear sampling.
    //  - "solid": a flat colour over the whole canvas.
    //  - "adjustment": a grade LUT (the buildGradeLut cube,
    //    sampled with this class's lutSample) applied to
    //    everything below it; alpha is preserved.
    // Every bitmap layer carries opacity, one of the ten blend
    // modes (the W3C separable formulas + addition, per-pixel),
    // and an optional mask: a grayscale PNG whose ALPHA is the
    // reveal amount (white strokes on transparency, rasterized
    // by the app from the persisted brush strokes), optionally
    // inverted. Compositing is the W3C blend + source-over
    // formula on straight-alpha colours.
    // ------------------------------------------------------------------

    private fun compositePhoto(call: MethodCall, result: MethodChannel.Result) {
        val canvasW = call.argument<Number>("canvasWidth")?.toInt() ?: 0
        val canvasH = call.argument<Number>("canvasHeight")?.toInt() ?: 0
        val outputPath = call.argument<String>("outputPath")
        val format = call.argument<String>("format") ?: "png"
        val quality = call.argument<Number>("quality")?.toInt() ?: 92
        @Suppress("UNCHECKED_CAST")
        val layers = call.argument<List<Map<String, Any?>>>("layers")
        if (canvasW < 1 || canvasH < 1 || canvasW > 8192 ||
            canvasH > 8192 || outputPath.isNullOrBlank() ||
            layers == null
        ) {
            result.error(
                "invalid_arguments",
                "compositePhoto needs canvasWidth/canvasHeight, layers and outputPath.",
                null
            )
            return
        }
        val background = call.argument<Number>("backgroundArgb")?.toLong()
        // Export-time canvas geometry (Phase 6d): exact
        // rotation, straighten and a crop rectangle, applied to
        // the composited bitmap. The stage preview passes none
        // of these — it shows the full canvas.
        val cropList = call.argument<List<Number>>("crop")
        val crop: List<Double>? = if (cropList != null &&
            cropList.size == 4
        ) {
            cropList.map { it.toDouble() }
        } else {
            null
        }
        val straightenDeg = call.argument<Number>("straightenDeg")
            ?.toDouble() ?: 0.0
        val rotateDeg = call.argument<Number>("rotateDeg")
            ?.toInt() ?: 0
        Thread {
            try {
                val (outW, outH) = compositePhotoBlocking(
                    canvasW, canvasH, background, layers,
                    outputPath, format, quality,
                    crop, straightenDeg, rotateDeg
                )
                mainHandler.post {
                    result.success(
                        mapOf(
                            "path" to outputPath,
                            "width" to outW,
                            "height" to outH
                        )
                    )
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "photo_composite_failed",
                        e.message ?: "Photo composite failed.",
                        null
                    )
                }
            }
        }.start()
    }

    private fun compositePhotoBlocking(
        w: Int,
        h: Int,
        backgroundArgb: Long?,
        layers: List<Map<String, Any?>>,
        outputPath: String,
        format: String,
        quality: Int,
        crop: List<Double>? = null,
        straightenDeg: Double = 0.0,
        rotateDeg: Int = 0
    ): Pair<Int, Int> {
        val acc = IntArray(w * h)
        if (backgroundArgb != null) {
            acc.fill(backgroundArgb.toInt())
        }
        for (layer in layers) {
            val kind = layer["kind"] as? String ?: continue
            when (kind) {
                "adjustment" -> applyAdjustmentLayer(acc, w, h, layer)
                "solid" -> {
                    val color = (layer["colorArgb"] as? Number)
                        ?.toLong()?.toInt() ?: continue
                    applyBitmapLayer(
                        acc, w, h,
                        IntArray(1) { color }, 1, 1,
                        layer, isSolid = true
                    )
                }
                "image" -> {
                    val path = layer["path"] as? String ?: continue
                    val decoded = decodeLayerBitmap(path, w, h)
                        ?: continue
                    val (bmp, bw, bh) = decoded
                    val pixels = IntArray(bw * bh)
                    bmp.getPixels(pixels, 0, bw, 0, 0, bw, bh)
                    bmp.recycle()
                    applyBitmapLayer(acc, w, h, pixels, bw, bh, layer,
                        isSolid = false)
                }
            }
        }
        // JPEG has no alpha: flatten transparency onto white.
        if (format == "jpg") {
            for (i in acc.indices) {
                val a = (acc[i] ushr 24) and 0xFF
                if (a < 255) {
                    val f = a / 255.0
                    val r = (((acc[i] shr 16) and 0xFF) * f +
                        255 * (1 - f)).roundToInt()
                    val g = (((acc[i] shr 8) and 0xFF) * f +
                        255 * (1 - f)).roundToInt()
                    val b = ((acc[i] and 0xFF) * f +
                        255 * (1 - f)).roundToInt()
                    acc[i] = (0xFF shl 24) or (r shl 16) or
                        (g shl 8) or b
                }
            }
        }
        var out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        out.setPixels(acc, 0, w, 0, 0, w, h)
        // Canvas geometry, in order: exact rotation, straighten
        // (rotate + crop to the inscribed rectangle), then the
        // crop rectangle (fractions of what remains).
        val normalizedRotate = ((rotateDeg % 360) + 360) % 360
        if (normalizedRotate != 0) {
            val matrix = android.graphics.Matrix()
            matrix.postRotate(normalizedRotate.toFloat())
            val rotated = Bitmap.createBitmap(
                out, 0, 0, out.width, out.height, matrix, true
            )
            if (rotated !== out) {
                out.recycle()
                out = rotated
            }
        }
        if (straightenDeg != 0.0) {
            val matrix = android.graphics.Matrix()
            matrix.postRotate(straightenDeg.toFloat())
            val rotated = Bitmap.createBitmap(
                out, 0, 0, out.width, out.height, matrix, true
            )
            // The largest axis-aligned rectangle inscribed in
            // the rotated frame: rotating by theta and centre-
            // cropping to (w*cos - h*sin) x (h*cos - w*sin)
            // keeps every kept pixel inside the source.
            val rad = Math.toRadians(kotlin.math.abs(straightenDeg))
            val cosT = kotlin.math.cos(rad)
            val sinT = kotlin.math.sin(rad)
            val iw = (out.width * cosT - out.height * sinT)
                .toInt().coerceAtLeast(1)
            val ih = (out.height * cosT - out.width * sinT)
                .toInt().coerceAtLeast(1)
            val cropped = Bitmap.createBitmap(
                rotated,
                ((rotated.width - iw) / 2).coerceAtLeast(0),
                ((rotated.height - ih) / 2).coerceAtLeast(0),
                min(iw, rotated.width),
                min(ih, rotated.height)
            )
            if (rotated !== out) out.recycle()
            if (cropped !== rotated) rotated.recycle()
            out = cropped
        }
        if (crop != null) {
            val left = (crop[0] * out.width).toInt()
                .coerceIn(0, out.width - 1)
            val top = (crop[1] * out.height).toInt()
                .coerceIn(0, out.height - 1)
            val right = (crop[2] * out.width).toInt()
                .coerceIn(left + 1, out.width)
            val bottom = (crop[3] * out.height).toInt()
                .coerceIn(top + 1, out.height)
            val cropped = Bitmap.createBitmap(
                out, left, top, right - left, bottom - top
            )
            if (cropped !== out) {
                out.recycle()
                out = cropped
            }
        }
        val file = File(outputPath)
        file.parentFile?.mkdirs()
        val written = try {
            FileOutputStream(file).use { stream ->
                out.compress(
                    if (format == "jpg") {
                        Bitmap.CompressFormat.JPEG
                    } else {
                        Bitmap.CompressFormat.PNG
                    },
                    quality, stream
                )
            }
        } catch (e: Exception) {
            false
        }
        val outW = out.width
        val outH = out.height
        out.recycle()
        if (!written || !file.exists() || file.length() == 0L) {
            throw IllegalStateException(
                "The composite could not be written.")
        }
        return Pair(outW, outH)
    }

    /** Decodes a layer bitmap, sampled down toward the canvas
     *  size (never up): a layer never needs more than ~2x the
     *  canvas in either dimension. */
    private fun decodeLayerBitmap(
        path: String,
        canvasW: Int,
        canvasH: Int
    ): Triple<Bitmap, Int, Int>? {
        val file = File(path)
        if (!file.exists()) return null
        val bounds = BitmapFactory.Options()
        bounds.inJustDecodeBounds = true
        try {
            BitmapFactory.decodeFile(path, bounds)
        } catch (e: Exception) {
            return null
        }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= canvasW * 2 &&
            bounds.outHeight / (sample * 2) >= canvasH * 2
        ) {
            sample *= 2
        }
        val opts = BitmapFactory.Options()
        opts.inSampleSize = sample
        val bmp = try {
            BitmapFactory.decodeFile(path, opts)
        } catch (e: Exception) {
            null
        } ?: return null
        return Triple(bmp, bmp.width, bmp.height)
    }

    /** An adjustment layer: the grade LUT over the accumulated
     *  stack. Transparent pixels keep their (invisible) colour —
     *  the LUT would force them opaque via lutSample's alpha,
     *  so only pixels with alpha > 0 are graded, and their alpha
     *  is restored afterwards.
     *
     *  With a Qualifier map (+85) the pass is per-pixel exact:
     *  the LUT sent alongside is the BASE grade only (the app
     *  strips the qualifier from it), the mask is computed
     *  from the layer's INPUT pixels with color_grade.py's
     *  range-mask maths, the matte is Gaussian-blurred
     *  (sigma = blur * 0.01 * short side, replicate borders —
     *  cv2.GaussianBlur's BORDER_REPLICATE in the toolbox),
     *  and out = mask*mini(base) + (1-mask)*base. With
     *  qualifierMatte the selection itself is written as a
     *  black-and-white matte (preview only).
     *
     *  Recolour (+86) then dyes the result toward its target
     *  colour with recolor_tools.py v3's maths (see
     *  applyRecolour), and the layer's painted mask plus Blend
     *  If (+86) gate the WHOLE adjustment — grade, qualifier
     *  and dye — as one effect weight per pixel:
     *  out = acc*(1-w) + stage*w. With no mask and no Blend If
     *  w is exactly 1 and the stage is copied through, so
     *  pre-+86 adjustment layers render bit-identically. */
    private fun applyAdjustmentLayer(
        acc: IntArray,
        w: Int,
        h: Int,
        layer: Map<String, Any?>
    ) {
        @Suppress("UNCHECKED_CAST")
        val cubeList = layer["lutCube"] as? List<Number>
        val size = (layer["lutSize"] as? Number)?.toInt() ?: 0
        val cube: IntArray? =
            if (cubeList != null && size >= 2 &&
                cubeList.size >= size * size * size
            ) {
                IntArray(cubeList.size) { cubeList[it].toInt() }
            } else {
                null
            }
        @Suppress("UNCHECKED_CAST")
        val qual = layer["qualifier"] as? Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val recolour = layer["recolour"] as? Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val vanish = layer["vanish"] as? Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val liquify = layer["liquify"] as? Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val warp = layer["warp"] as? Map<String, Any?>
        val clarity = ((layer["clarity"] as? Number)
            ?.toDouble() ?: 0.0).coerceIn(-1.0, 1.0)
        val spatial = parseSpatial(layer["spatial"] as? Map<*, *>)
        @Suppress("UNCHECKED_CAST")
        val bgErase = layer["bgErase"] as? Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val enhancer = layer["enhancer"] as? Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val skinRetouch = layer["skinRetouch"] as? Map<String, Any?>
        val blendIf = parseBlendIf(layer)
        val maskPath = layer["maskPath"] as? String
        if (cube == null && qual == null && recolour == null &&
            vanish == null && liquify == null && warp == null &&
            clarity == 0.0 && spatial == null &&
            bgErase == null && enhancer == null &&
            skinRetouch == null
        ) return
        val matte = layer["qualifierMatte"] == true && qual != null
        val span = (size - 1).toDouble()
        // Base-graded pixels (or the input itself when the
        // layer carries only a qualifier / recolour over a
        // neutral base).
        var stage = IntArray(acc.size)
        for (i in acc.indices) {
            val px = acc[i]
            val a = (px ushr 24) and 0xFF
            if (a == 0 || cube == null) {
                stage[i] = px
                continue
            }
            val graded = lutSample(
                cube, size,
                ((px shr 16) and 0xFF) / 255.0 * span,
                ((px shr 8) and 0xFF) / 255.0 * span,
                (px and 0xFF) / 255.0 * span
            )
            stage[i] = (a shl 24) or (graded and 0x00FFFFFF)
        }
        if (qual != null) {
            fun qd(key: String, fallback: Double): Double =
                (qual[key] as? Number)?.toDouble() ?: fallback
            val hueCenter = qd("hueCenter", -1.0)
            val hueWidth = qd("hueWidth", 60.0)
            val satMin = qd("satMin", 0.0)
            val satMax = qd("satMax", 1.0)
            val lumaMin = qd("lumaMin", 0.0)
            val lumaMax = qd("lumaMax", 1.0)
            val feather = qd("feather", 0.2)
            val blur = qd("blur", 0.0)
            val miniExposure = qd("exposure", 0.0)
            val miniSaturation = qd("saturation", 0.0)
            val miniHueShift = qd("hueShift", 0.0)
            // The matte, from the INPUT pixels (acc, pre-grade).
            var mask = FloatArray(acc.size)
            for (i in acc.indices) {
                val px = acc[i]
                if (((px ushr 24) and 0xFF) == 0) continue
                mask[i] = qualifierMaskWeight(
                    ((px shr 16) and 0xFF) / 255.0,
                    ((px shr 8) and 0xFF) / 255.0,
                    (px and 0xFF) / 255.0,
                    hueCenter, hueWidth, satMin, satMax,
                    lumaMin, lumaMax, feather
                ).toFloat()
            }
            val sigma = blur * 0.01 * min(w, h)
            if (sigma > 0.05) {
                mask = gaussianBlurMask(mask, w, h, sigma)
            }
            val out = IntArray(acc.size)
            for (i in acc.indices) {
                val px = stage[i]
                val a = (px ushr 24) and 0xFF
                if (a == 0) {
                    out[i] = px
                    continue
                }
                val m = mask[i].toDouble().coerceIn(0.0, 1.0)
                if (matte) {
                    val grey = (m * 255.0).roundToInt()
                        .coerceIn(0, 255)
                    out[i] = (a shl 24) or (grey shl 16) or
                        (grey shl 8) or grey
                    continue
                }
                if (m <= 0.0) {
                    out[i] = px
                    continue
                }
                val br = ((px shr 16) and 0xFF) / 255.0
                val bg = ((px shr 8) and 0xFF) / 255.0
                val bb = (px and 0xFF) / 255.0
                val mini = qualifierMini(
                    br, bg, bb,
                    miniExposure, miniSaturation, miniHueShift
                )
                val outR = ((m * mini[0] + (1.0 - m) * br) * 255.0)
                    .roundToInt().coerceIn(0, 255)
                val outG = ((m * mini[1] + (1.0 - m) * bg) * 255.0)
                    .roundToInt().coerceIn(0, 255)
                val outB = ((m * mini[2] + (1.0 - m) * bb) * 255.0)
                    .roundToInt().coerceIn(0, 255)
                out[i] = (a shl 24) or (outR shl 16) or
                    (outG shl 8) or outB
            }
            stage = out
            if (matte) {
                stage.copyInto(acc)
                return
            }
        }
        // The layer's painted mask (alpha = reveal), shared by
        // the recolour statistics (hard selection) and the
        // final effect weight (feathered when recolouring).
        var maskAlpha: FloatArray? = null
        if (maskPath != null) {
            maskAlpha = loadMask(maskPath, w, h)
            if (maskAlpha != null &&
                layer["maskInverted"] == true
            ) {
                for (i in maskAlpha.indices) {
                    maskAlpha[i] = 1f - maskAlpha[i]
                }
            }
        }
        if (enhancer != null) {
            // Enhancer (+96) trained restoration over the
            // graded / qualified stage, before Clarity so
            // Clarity can add bite back over the restored
            // picture. No-ops safely on a missing model.
            stage = applyEnhancer(stage, w, h, enhancer)
        }
        if (skinRetouch != null) {
            // Skin Retouch (+98) professional retouch over
            // the graded / qualified / enhanced stage, before
            // Clarity. Manual tool only, never Passport.
            // No-ops safely with no face / missing model.
            stage = applySkinRetouch(stage, w, h, skinRetouch)
        }
        if (spatial != null) {
            // Full spatial grade (texture/clarity/dehaze/
            // vignette/grain/glow) — includes clarity, so
            // applyClarity must not also run.
            applySpatialStill(stage, w, h, spatial)
        } else if (clarity != 0.0) {
            stage = applyClarity(stage, w, h, clarity)
        }
        if (recolour != null) {
            stage = applyRecolour(
                stage, w, h, maskAlpha, recolour
            )
        }
        if (bgErase != null) {
            // Background Eraser (+95) recovers alpha against
            // the sampled background colour; geometry warps
            // below carry the cutout with them.
            stage = applyBgErase(stage, w, h, bgErase)
        }
        if (vanish != null) {
            // Perspective Stretch (+87) warps the stage
            // geometry along the pinned plane, carrying the
            // graded / recoloured facade up with it.
            stage = applyVanish(stage, w, h, vanish)
        }
        if (liquify != null) {
            // Liquify / Reshape (+89) forward-warps the stage
            // geometry last; the layer's mask / Blend If below
            // then gate the warped result against the unwarped
            // stack (mask over the jawline = only the reshaped
            // jawline shows, the double-chin workflow).
            stage = applyLiquify(stage, w, h, liquify)
        }
        if (warp != null) {
            // Warp (+96) grid / puppet warp, last in geometry
            // order after vanish and liquify. For puppet the
            // painted mask is the deform region itself
            // (applyWarp feathers the field by the mask
            // interior and leaves outside pixels untouched),
            // so it must not ALSO reveal-gate below; grid
            // keeps the usual reveal-gating. Blend If still
            // gates either way.
            stage = applyWarp(stage, w, h, warp, maskAlpha)
        }
        val gateMask =
            if (warp != null && warpPuppetActive(warp)) null
            else maskAlpha
        if (gateMask == null && blendIf == null) {
            stage.copyInto(acc)
            return
        }
        var weightMask = gateMask
        if (recolour != null && weightMask != null) {
            val feather = ((recolour["feather"] as? Number)
                ?.toDouble() ?: 0.15).coerceIn(0.0, 1.0)
            val sigma = feather * 0.01 * min(w, h)
            if (sigma > 0.05) {
                weightMask = gaussianBlurMask(weightMask, w, h, sigma)
            }
        }
        for (i in acc.indices) {
            val dst = acc[i]
            val a = (dst ushr 24) and 0xFF
            if (a == 0) continue
            var weight = weightMask?.get(i)?.toDouble() ?: 1.0
            if (blendIf != null) {
                val src = stage[i]
                weight *= blendIfWeight(
                    blendIf,
                    lumaOf(src),
                    lumaOf(dst)
                )
            }
            weight = weight.coerceIn(0.0, 1.0)
            if (weight >= 1.0) {
                acc[i] = stage[i]
            } else if (weight > 0.0) {
                val src = stage[i]
                fun mix(shift: Int): Int {
                    val d = ((dst shr shift) and 0xFF).toDouble()
                    val s = ((src shr shift) and 0xFF).toDouble()
                    return (d + (s - d) * weight).roundToInt()
                        .coerceIn(0, 255)
                }
                acc[i] = (a shl 24) or (mix(16) shl 16) or
                    (mix(8) shl 8) or mix(0)
            }
        }
    }


    // Enhancer (+96) session cache: model load is not
    // per-render work (the Finder cutoutSession pattern in
    // NativeMedia.kt). Guarded by enhancerLock — preview
    // and export composites can overlap, and one session
    // must not run two inferences at once.
    private var enhancerEnv: ai.onnxruntime.OrtEnvironment? = null
    private var enhancerSession: ai.onnxruntime.OrtSession? = null
    private var enhancerModelPath: String? = null
    private val enhancerLock = Any()

    private fun enhancerSessionFor(
        modelPath: String
    ): ai.onnxruntime.OrtSession {
        val existing = enhancerSession
        if (existing != null && enhancerModelPath == modelPath) {
            return existing
        }
        val env = enhancerEnv
            ?: ai.onnxruntime.OrtEnvironment.getEnvironment()
                .also { enhancerEnv = it }
        val options = ai.onnxruntime.OrtSession.SessionOptions()
        val session = env.createSession(modelPath, options)
        enhancerSession = session
        enhancerModelPath = modelPath
        return session
    }

    /** Tile origins along one axis for the Enhancer: 512px
     *  tiles on a 448px stride (64px overlap), the last tile
     *  clamped flush to the far edge; an axis shorter than
     *  one tile gets a single origin at 0 and edge-replicated
     *  sampling inside the tile. */
    private fun enhancerOrigins(dim: Int): IntArray {
        if (dim <= 512) return intArrayOf(0)
        val origins = ArrayList<Int>()
        var o = 0
        while (o + 512 < dim) {
            origins.add(o)
            o += 448
        }
        val last = dim - 512
        if (origins.isEmpty() || origins[origins.size - 1] != last) {
            origins.add(last)
        }
        return origins.toIntArray()
    }

    /** Feather weight of tile-local coordinate [t] (0..511)
     *  for a tile at [origin] on an axis of length [dim]:
     *  ramps 0->1 across the 64px overlap at each interior
     *  edge, 1 at an edge that is the image edge itself.
     *  The tile weight is wx * wy, so the normaliser over
     *  the whole grid separates into Wx(x) * Wy(y). */
    private fun enhancerAxisWeight(
        t: Int,
        origin: Int,
        dim: Int
    ): Float {
        var weight = 1.0f
        if (origin > 0) {
            weight = min(weight, (t + 1) / 64.0f)
        }
        if (origin + 512 < dim) {
            weight = min(weight, (512 - t) / 64.0f)
        }
        return weight.coerceIn(0.0f, 1.0f)
    }

    /** Laplacian-variance sharpness of a luma field built on
     *  the fly: luma(i) = origLuma(i) + s * (enhLuma(i) -
     *  origLuma(i)). Interior pixels with alpha 0 (or a
     *  transparent neighbour) are skipped, matching the
     *  pass leaving a == 0 pixels untouched. Returns 0 when
     *  there is nothing measurable. */
    private fun enhancerSharpness(
        stage: IntArray,
        origLuma: FloatArray,
        enhLuma: FloatArray,
        w: Int,
        h: Int,
        s: Double
    ): Double {
        if (w < 3 || h < 3) return 0.0
        fun luma(i: Int): Double =
            origLuma[i] + s * (enhLuma[i] - origLuma[i])
        var count = 0L
        var sum = 0.0
        var sumSq = 0.0
        for (y in 1 until h - 1) {
            val row = y * w
            for (x in 1 until w - 1) {
                val i = row + x
                if (((stage[i] ushr 24) and 0xFF) == 0 ||
                    ((stage[i - 1] ushr 24) and 0xFF) == 0 ||
                    ((stage[i + 1] ushr 24) and 0xFF) == 0 ||
                    ((stage[i - w] ushr 24) and 0xFF) == 0 ||
                    ((stage[i + w] ushr 24) and 0xFF) == 0
                ) {
                    continue
                }
                val lap = luma(i - 1) + luma(i + 1) +
                    luma(i - w) + luma(i + w) - 4.0 * luma(i)
                count++
                sum += lap
                sumSq += lap * lap
            }
        }
        if (count == 0L) return 0.0
        val mean = sum / count
        return sumSq / count - mean * mean
    }

    /** Enhancer (+96): tiled MobileEnhanceNet restoration.
     *  Contract (VERIFICATION_enhancer_trained.md): input
     *  `degraded_rgb` float [1,3,512,512], RGB 0..1; output
     *  `clean_rgb` [1,3,512,512], clamped 0..1. Tiles run at
     *  native resolution with 64px feathered overlap, edge
     *  tiles clamped (edge-replicated when the canvas is
     *  smaller than a tile). The restored picture blends
     *  with the original by strength under a SHARPNESS GATE:
     *  full strength over-smooths decent photos (measured
     *  sunset sharpness 6.45 -> 4.93), so the effective
     *  strength halves repeatedly until the blend's
     *  Laplacian-variance sharpness is at least the
     *  original's (or strength reaches ~0, an exact no-op).
     *  Alpha is preserved; a == 0 pixels are untouched. A
     *  missing/unreadable model or any inference failure
     *  returns the input unchanged — never crash a composite. */
    private fun applyEnhancer(
        stage: IntArray,
        w: Int,
        h: Int,
        enhancer: Map<String, Any?>
    ): IntArray {
        val strength = ((enhancer["strength"] as? Number)
            ?.toDouble() ?: 0.0).coerceIn(0.0, 1.0)
        val modelPath = enhancer["modelPath"] as? String
        if (strength <= 0.0 || modelPath.isNullOrEmpty() ||
            w <= 0 || h <= 0
        ) {
            return stage
        }
        val modelFile = File(modelPath)
        if (!modelFile.isFile || modelFile.length() <= 0L) {
            return stage
        }
        return try {
            synchronized(enhancerLock) {
                enhancerTiled(stage, w, h, strength, modelPath)
            }
        } catch (t: Throwable) {
            stage
        }
    }

    private fun enhancerTiled(
        stage: IntArray,
        w: Int,
        h: Int,
        strength: Double,
        modelPath: String
    ): IntArray {
        val session = enhancerSessionFor(modelPath)
        val env = enhancerEnv
            ?: ai.onnxruntime.OrtEnvironment.getEnvironment()
        val tile = 512
        val plane = tile * tile
        val originsX = enhancerOrigins(w)
        val originsY = enhancerOrigins(h)
        // Separable normaliser Wx(x) * Wy(y).
        val weightX = FloatArray(w)
        for (ox in originsX) {
            for (tx in 0 until tile) {
                val x = ox + tx
                if (x >= w) break
                weightX[x] += enhancerAxisWeight(tx, ox, w)
            }
        }
        val weightY = FloatArray(h)
        for (oy in originsY) {
            for (ty in 0 until tile) {
                val y = oy + ty
                if (y >= h) break
                weightY[y] += enhancerAxisWeight(ty, oy, h)
            }
        }
        // Weighted restored RGB numerator, 0..255 scale.
        val accum = FloatArray(3 * w * h)
        val input = FloatArray(3 * plane)
        for (oy in originsY) {
            for (ox in originsX) {
                for (ty in 0 until tile) {
                    val sy = min(oy + ty, h - 1)
                    val rowBase = sy * w
                    val tileRow = ty * tile
                    for (tx in 0 until tile) {
                        val sx = min(ox + tx, w - 1)
                        val px = stage[rowBase + sx]
                        val o = tileRow + tx
                        input[o] =
                            ((px shr 16) and 0xFF) / 255.0f
                        input[plane + o] =
                            ((px shr 8) and 0xFF) / 255.0f
                        input[2 * plane + o] =
                            (px and 0xFF) / 255.0f
                    }
                }
                val tensor = ai.onnxruntime.OnnxTensor.createTensor(
                    env,
                    java.nio.FloatBuffer.wrap(input),
                    longArrayOf(1, 3, 512, 512)
                )
                val clean: Array<Array<Array<FloatArray>>> = try {
                    val result = session.run(
                        mapOf("degraded_rgb" to tensor)
                    )
                    try {
                        @Suppress("UNCHECKED_CAST")
                        result[0].value
                            as Array<Array<Array<FloatArray>>>
                    } finally {
                        result.close()
                    }
                } finally {
                    tensor.close()
                }
                val channels = clean[0]
                for (ty in 0 until tile) {
                    val y = oy + ty
                    if (y >= h) break
                    val wy = enhancerAxisWeight(ty, oy, h)
                    if (wy <= 0.0f) continue
                    val rowBase = y * w
                    for (tx in 0 until tile) {
                        val x = ox + tx
                        if (x >= w) break
                        val weight = wy *
                            enhancerAxisWeight(tx, ox, w)
                        if (weight <= 0.0f) continue
                        val i = rowBase + x
                        accum[i] += weight *
                            channels[0][ty][tx]
                                .coerceIn(0.0f, 1.0f) * 255.0f
                        accum[w * h + i] += weight *
                            channels[1][ty][tx]
                                .coerceIn(0.0f, 1.0f) * 255.0f
                        accum[2 * w * h + i] += weight *
                            channels[2][ty][tx]
                                .coerceIn(0.0f, 1.0f) * 255.0f
                    }
                }
            }
        }
        // Luma fields for the sharpness gate.
        val origLuma = FloatArray(w * h)
        val enhLuma = FloatArray(w * h)
        for (y in 0 until h) {
            val rowBase = y * w
            for (x in 0 until w) {
                val i = rowBase + x
                val px = stage[i]
                origLuma[i] = (0.2126f * ((px shr 16) and 0xFF) +
                    0.7152f * ((px shr 8) and 0xFF) +
                    0.0722f * (px and 0xFF))
                val norm = weightX[x] * weightY[y]
                enhLuma[i] = if (norm > 0.0f) {
                    (0.2126f * accum[i] +
                        0.7152f * accum[w * h + i] +
                        0.0722f * accum[2 * w * h + i]) / norm
                } else {
                    origLuma[i]
                }
            }
        }
        // The gate: halve until no softer than the original.
        val originalSharpness = enhancerSharpness(
            stage, origLuma, enhLuma, w, h, 0.0
        )
        var effective = strength
        while (effective >= 0.001 &&
            enhancerSharpness(
                stage, origLuma, enhLuma, w, h, effective
            ) < originalSharpness
        ) {
            effective /= 2.0
        }
        if (effective < 0.001) return stage
        val out = IntArray(stage.size)
        for (y in 0 until h) {
            val rowBase = y * w
            for (x in 0 until w) {
                val i = rowBase + x
                val px = stage[i]
                val a = (px ushr 24) and 0xFF
                val norm = weightX[x] * weightY[y]
                if (a == 0 || norm <= 0.0f) {
                    out[i] = px
                    continue
                }
                fun blend(shift: Int, channel: Int): Int {
                    val original =
                        ((px shr shift) and 0xFF).toDouble()
                    val restored =
                        (accum[channel * w * h + i] / norm)
                            .toDouble()
                    return (original +
                        (restored - original) * effective)
                        .roundToInt().coerceIn(0, 255)
                }
                out[i] = (a shl 24) or (blend(16, 0) shl 16) or
                    (blend(8, 1) shl 8) or blend(0, 2)
            }
        }
        return out
    }

    /** Rec.709 luma of a packed ARGB pixel, 0..1. */
    private fun lumaOf(px: Int): Double =
        (0.2126 * ((px shr 16) and 0xFF) +
            0.7152 * ((px shr 8) and 0xFF) +
            0.0722 * (px and 0xFF)) / 255.0

    /** Parses a layer's Blend If map (+86) into
     *  [thisBlack, thisBlackFeather, thisWhite,
     *  thisWhiteFeather, underBlack, underBlackFeather,
     *  underWhite, underWhiteFeather], or null when absent or
     *  exactly default — the default gate passes every pixel,
     *  so null keeps untouched layers bit-exact and fast. */
    private fun parseBlendIf(
        layer: Map<String, Any?>
    ): DoubleArray? {
        @Suppress("UNCHECKED_CAST")
        val map = layer["blendIf"] as? Map<String, Any?>
            ?: return null
        fun d(key: String, fallback: Double): Double =
            ((map[key] as? Number)?.toDouble() ?: fallback)
                .coerceIn(0.0, 1.0)
        val values = doubleArrayOf(
            d("thisBlack", 0.0), d("thisBlackFeather", 0.0),
            d("thisWhite", 1.0), d("thisWhiteFeather", 0.0),
            d("underBlack", 0.0), d("underBlackFeather", 0.0),
            d("underWhite", 1.0), d("underWhiteFeather", 0.0)
        )
        val isDefault = values[0] == 0.0 && values[1] == 0.0 &&
            values[2] == 1.0 && values[3] == 0.0 &&
            values[4] == 0.0 && values[5] == 0.0 &&
            values[6] == 1.0 && values[7] == 0.0
        return if (isDefault) null else values
    }

    /** One Blend If gate: weight 1 between the black and
     *  white points, smoothstep-ramping across each point's
     *  split feather ([point - feather/2, point + feather/2]
     *  — Photoshop's alt-drag split as point + feather, the
     *  touch pattern). Feather 0 is a hard step. */
    private fun blendIfGate(
        luma: Double,
        black: Double,
        blackFeather: Double,
        white: Double,
        whiteFeather: Double
    ): Double {
        val up = if (blackFeather <= 1e-9) {
            if (luma >= black) 1.0 else 0.0
        } else {
            qualifierSmoothstep(
                (luma - (black - blackFeather / 2)) / blackFeather
            )
        }
        val down = if (whiteFeather <= 1e-9) {
            if (luma <= white) 1.0 else 0.0
        } else {
            1.0 - qualifierSmoothstep(
                (luma - (white - whiteFeather / 2)) / whiteFeather
            )
        }
        return up * down
    }

    /** This Layer gate on [thisLuma] times Underlying Layer
     *  gate on [underLuma] — recolor_math.dart's twin. */
    private fun blendIfWeight(
        blendIf: DoubleArray,
        thisLuma: Double,
        underLuma: Double
    ): Double =
        blendIfGate(
            thisLuma,
            blendIf[0], blendIf[1], blendIf[2], blendIf[3]
        ) * blendIfGate(
            underLuma,
            blendIf[4], blendIf[5], blendIf[6], blendIf[7]
        )

    /** RGB (0..1) to HSV (hue degrees, saturation, value) —
     *  recolor_tools.py's rgb_to_hsv. */
    private fun recolourRgbToHsv(
        r: Double,
        g: Double,
        b: Double
    ): DoubleArray {
        val mx = max(r, max(g, b))
        val mn = min(r, min(g, b))
        val d = mx - mn
        var h = 0.0
        if (d > 1e-12) {
            h = when (mx) {
                r -> (60.0 * ((g - b) / d) + 360.0) % 360.0
                g -> 60.0 * ((b - r) / d) + 120.0
                else -> 60.0 * ((r - g) / d) + 240.0
            }
        }
        val s = if (mx > 1e-12) d / max(mx, 1e-12) else 0.0
        return doubleArrayOf(h, s, mx)
    }

    /** HSV (hue degrees, saturation, value) to RGB (0..1) —
     *  recolor_tools.py's hsv_to_rgb. */
    private fun recolourHsvToRgb(
        hDeg: Double,
        s: Double,
        v: Double
    ): DoubleArray {
        val h = (hDeg % 360.0) / 60.0
        val i = kotlin.math.floor(h).toInt() % 6
        val f = h - kotlin.math.floor(h)
        val p = v * (1.0 - s)
        val q = v * (1.0 - s * f)
        val t = v * (1.0 - s * (1.0 - f))
        return when (i) {
            0 -> doubleArrayOf(v, t, p)
            1 -> doubleArrayOf(q, v, p)
            2 -> doubleArrayOf(p, v, t)
            3 -> doubleArrayOf(p, q, v)
            4 -> doubleArrayOf(t, p, v)
            else -> doubleArrayOf(v, p, q)
        }
    }

    /** Soft-walls a luminance deviation around [base] —
     *  recolor_tools.py's _squash_deviation. */
    private fun recolourSquash(
        dev: Double,
        base: Double,
        cap: Double
    ): Double {
        val hi = max(cap - base, 0.01)
        val lo = max(base, 0.01)
        val kneeHi = 0.8 * hi
        val kneeLo = 0.8 * lo
        return when {
            dev > kneeHi -> kneeHi + (hi - kneeHi) *
                Math.tanh((dev - kneeHi) / (hi - kneeHi))
            dev < -kneeLo -> -(kneeLo + (lo - kneeLo) *
                Math.tanh((-dev - kneeLo) / (lo - kneeLo)))
            else -> dev
        }
    }

    /** Median of a 4096-bin histogram over 0..1 (bin centre;
     *  error <= 1/8192 — the statistics feed a dye reference,
     *  not a measurement, and a full-res export must not
     *  materialise per-pixel double arrays to sort). */
    private fun histogramMedian(
        hist: IntArray,
        total: Long
    ): Double {
        if (total <= 0) return 0.0
        val half = (total + 1) / 2
        var cumulative = 0L
        for (bin in hist.indices) {
            cumulative += hist[bin]
            if (cumulative >= half) {
                return (bin + 0.5) / hist.size
            }
        }
        return 1.0
    }

    /** The Recolour dye (+86): recolor_tools.py v3 over the
     *  accumulated stack, as an adjustment stage. Reference
     *  statistics (median luminance; median saturation of
     *  clearly-coloured pixels) are measured over the hard
     *  mask selection (maskAlpha > 0.5; no mask = whole
     *  frame), exactly as recolor_object measures them. The
     *  dye blends by strength * highlight-preservation here;
     *  the mask itself is applied by the caller's final
     *  effect weight, so the painted selection scopes the
     *  whole adjustment layer, grade included. */
    private fun applyRecolour(
        stage: IntArray,
        w: Int,
        h: Int,
        maskAlpha: FloatArray?,
        recolour: Map<String, Any?>
    ): IntArray {
        fun d(key: String, fallback: Double): Double =
            (recolour[key] as? Number)?.toDouble() ?: fallback
        val strength = d("strength", 1.0).coerceIn(0.0, 1.0)
        if (strength <= 0.0) return stage
        val gamma = d("gamma", 1.0).coerceIn(0.2, 3.0)
        val preserveHighlights =
            d("preserveHighlights", 0.5).coerceIn(0.0, 1.0)
        val saturationScale =
            d("saturationScale", 1.0).coerceIn(0.0, 2.0)
        val saturationMatch =
            d("saturationMatch", 0.5).coerceIn(0.0, 1.0)
        val colorArgb = (recolour["color"] as? Number)
            ?.toLong()?.toInt() ?: 0xFFD81F3E.toInt()
        var tr = ((colorArgb shr 16) and 0xFF) / 255.0
        var tg = ((colorArgb shr 8) and 0xFF) / 255.0
        var tb = (colorArgb and 0xFF) / 255.0
        if (kotlin.math.abs(saturationScale - 1.0) > 1e-9) {
            val hsv = recolourRgbToHsv(tr, tg, tb)
            val rgb = recolourHsvToRgb(
                hsv[0],
                (hsv[1] * saturationScale).coerceIn(0.0, 1.0),
                hsv[2]
            )
            tr = rgb[0]
            tg = rgb[1]
            tb = rgb[2]
        }
        // Reference statistics over the hard selection.
        val lumHist = IntArray(4096)
        val satHist = IntArray(4096)
        val colouredSatHist = IntArray(4096)
        var hardCount = 0L
        var colouredCount = 0L
        var lumSum = 0.0
        for (i in stage.indices) {
            val px = stage[i]
            if (((px ushr 24) and 0xFF) == 0) continue
            if (maskAlpha != null && maskAlpha[i] <= 0.5f) continue
            val r = ((px shr 16) and 0xFF) / 255.0
            val g = ((px shr 8) and 0xFF) / 255.0
            val b = (px and 0xFF) / 255.0
            val lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            val sat = recolourRgbToHsv(r, g, b)[1]
            lumHist[(lum * 4095).toInt().coerceIn(0, 4095)]++
            satHist[(sat * 4095).toInt().coerceIn(0, 4095)]++
            if (sat >= 0.25) {
                colouredSatHist[
                    (sat * 4095).toInt().coerceIn(0, 4095)]++
                colouredCount++
            }
            hardCount++
            lumSum += lum
        }
        if (hardCount == 0L) return stage
        var refLum = histogramMedian(lumHist, hardCount)
        if (refLum < 1e-4) {
            refLum = lumSum / hardCount
            if (refLum < 1e-4) refLum = 1e-4
        }
        val refSat = if (colouredCount >= 16) {
            histogramMedian(colouredSatHist, colouredCount)
        } else {
            histogramMedian(satHist, hardCount)
        }
        val cap = 0.99 // soft_clip_cap
        val kneeParam = 0.90 // soft_clip_knee
        val targetLum = 0.2126 * tr + 0.7152 * tg + 0.0722 * tb
        val sTarget = recolourRgbToHsv(tr, tg, tb)[1]
        val chR = tr - targetLum
        val chG = tg - targetLum
        val chB = tb - targetLum
        val chMax = max(chR, max(chG, chB))
        val chMin = min(chR, min(chG, chB))
        val chRange = chMax - chMin
        val tmax = max(tr, max(tg, tb))
        val knee = if (tmax > 1e-6) min(kneeParam, tmax)
            else kneeParam
        val out = IntArray(stage.size)
        for (i in stage.indices) {
            val px = stage[i]
            val a = (px ushr 24) and 0xFF
            if (a == 0) {
                out[i] = px
                continue
            }
            val r = ((px shr 16) and 0xFF) / 255.0
            val g = ((px shr 8) and 0xFF) / 255.0
            val b = (px and 0xFF) / 255.0
            val lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            val dev = if (kotlin.math.abs(gamma - 1.0) > 1e-9) {
                refLum * (Math.pow(
                    max(lum, 0.0) / refLum, 1.0 / gamma
                ) - 1.0)
            } else {
                lum - refLum
            }
            val lumOut = targetLum +
                recolourSquash(dev, targetLum, cap)
            val satOrig = recolourRgbToHsv(r, g, b)[1]
            var chromaR = 0.0
            var chromaG = 0.0
            var chromaB = 0.0
            if (sTarget >= 1e-6 && chRange >= 1e-9) {
                val sDes = if (refSat < 0.05) {
                    sTarget
                } else {
                    val ratio = (satOrig / refSat)
                        .coerceIn(0.0, 1.6)
                    (sTarget * Math.pow(
                        ratio, 1.0 + saturationMatch
                    )).coerceIn(0.0, 0.98)
                }
                val denom = chRange - sDes * chMax
                val k = if (denom > 1e-9) {
                    sDes * max(lumOut, 0.0) / max(denom, 1e-9)
                } else {
                    0.0
                }
                chromaR = chR * k
                chromaG = chG * k
                chromaB = chB * k
            }
            val chromaTop = max(chromaR, max(chromaG, chromaB))
            val chromaBot = min(chromaR, min(chromaG, chromaB))
            var scale = 1.0
            val top = lumOut + chromaTop
            if (top > knee) {
                val shaped = knee + (cap - knee) *
                    Math.tanh((top - knee) / (cap - knee))
                val denom = max(top - lumOut, 1e-9)
                scale = ((shaped - lumOut) / denom)
                    .coerceIn(0.0, 1.0)
            }
            val bot = lumOut + chromaBot
            if (bot < 0.0) {
                val denom = max(lumOut - bot, 1e-9)
                scale = min(
                    scale,
                    (lumOut / denom).coerceIn(0.0, 1.0)
                )
            }
            var weightFactor = 1.0
            if (preserveHighlights > 0.0) {
                val bright = ((lum - refLum) /
                    max(1.0 - refLum, 1e-6)).coerceIn(0.0, 1.0)
                val colourless = ((0.18 - satOrig) / 0.18)
                    .coerceIn(0.0, 1.0)
                weightFactor = 1.0 -
                    preserveHighlights * bright * colourless
            }
            val blend = (strength * weightFactor)
                .coerceIn(0.0, 1.0)
            fun mix(orig: Double, dyed: Double): Int =
                ((orig * (1.0 - blend) + dyed * blend) * 255.0)
                    .roundToInt().coerceIn(0, 255)
            out[i] = (a shl 24) or
                (mix(r, lumOut + chromaR * scale) shl 16) or
                (mix(g, lumOut + chromaG * scale) shl 8) or
                mix(b, lumOut + chromaB * scale)
        }
        return out
    }

    /** Clamped smoothstep — color_grade.py's _smoothstep01. */
    /** Perspective Stretch / Vanishing Point (+87): warp
     *  the stage along a pinned facade plane in true
     *  perspective — tools/warp_tools.py
     *  `perspective_stretch` maths, vanish_math.dart's twin.
     *  Corners arrive as canvas fractions [tl, tr, br, bl];
     *  plane u runs left->right, v bottom->top; the
     *  homography H maps plane to pixels through BL=(0,0),
     *  BR=(1,0), TR=(1,1), TL=(0,1). Extending by e plane
     *  heights grows the quad to v in [0, 1+e]; each output
     *  pixel inverse-maps to (u, v) and samples H(u, v_s),
     *  v_s = v/(1+e) (stretch) or the mirrored tile
     *  (repeat). Feather alpha ramps inside the extended
     *  quad by plane distance to its side/top edges and is
     *  exactly 0 outside it, so surrounding pixels return
     *  byte-identical. Degenerate quad / zero extension
     *  returns the stage untouched. */
    private fun applyVanish(
        stage: IntArray,
        w: Int,
        h: Int,
        vanish: Map<String, Any?>
    ): IntArray {
        @Suppress("UNCHECKED_CAST")
        val rawCorners = vanish["corners"] as? List<Number>
            ?: return stage
        if (rawCorners.size < 8) return stage
        val extension = ((vanish["extension"] as? Number)
            ?.toDouble() ?: 0.0).coerceIn(0.0, 2.0)
        if (extension <= 0.001) return stage
        val stretch = vanish["mode"] == "stretch"
        val feather = ((vanish["feather"] as? Number)
            ?.toDouble() ?: 0.3).coerceIn(0.0, 1.0)
        // Corner pixels, TL TR BR BL.
        val cx = DoubleArray(4) {
            rawCorners[it * 2].toDouble() * w
        }
        val cy = DoubleArray(4) {
            rawCorners[it * 2 + 1].toDouble() * h
        }
        // Plane points for BL, BR, TR, TL.
        val planeU = doubleArrayOf(0.0, 1.0, 1.0, 0.0)
        val planeV = doubleArrayOf(0.0, 0.0, 1.0, 1.0)
        val imgX = doubleArrayOf(cx[3], cx[2], cx[1], cx[0])
        val imgY = doubleArrayOf(cy[3], cy[2], cy[1], cy[0])
        val hom = vanishHomography(planeU, planeV, imgX, imgY)
            ?: return stage
        val inv = vanishInvert(hom) ?: return stage
        fun mapX(hm: DoubleArray, x: Double, y: Double): Double {
            val ww = hm[6] * x + hm[7] * y + hm[8]
            return if (ww == 0.0) Double.NaN
            else (hm[0] * x + hm[1] * y + hm[2]) / ww
        }
        fun mapY(hm: DoubleArray, x: Double, y: Double): Double {
            val ww = hm[6] * x + hm[7] * y + hm[8]
            return if (ww == 0.0) Double.NaN
            else (hm[3] * x + hm[4] * y + hm[5]) / ww
        }
        // Extended-quad bounding box, clamped to the canvas.
        var minX = Double.MAX_VALUE
        var minY = Double.MAX_VALUE
        var maxX = -Double.MAX_VALUE
        var maxY = -Double.MAX_VALUE
        for ((pu, pv) in listOf(
            0.0 to 0.0, 1.0 to 0.0,
            1.0 to 1.0 + extension, 0.0 to 1.0 + extension
        )) {
            val qx = mapX(hom, pu, pv)
            val qy = mapY(hom, pu, pv)
            if (qx.isNaN() || qy.isNaN()) return stage
            minX = min(minX, qx); maxX = max(maxX, qx)
            minY = min(minY, qy); maxY = max(maxY, qy)
        }
        val x0 = max(0, minX.toInt() - 1)
        val y0 = max(0, minY.toInt() - 1)
        val x1 = min(w - 1, maxX.toInt() + 1)
        val y1 = min(h - 1, maxY.toInt() + 1)
        if (x1 < x0 || y1 < y0) return stage
        val out = stage.copyOf()
        val featherWidth = feather * 0.08
        for (y in y0..y1) {
            for (x in x0..x1) {
                val u = mapX(inv, x.toDouble(), y.toDouble())
                val v = mapY(inv, x.toDouble(), y.toDouble())
                if (u.isNaN() || v.isNaN()) continue
                if (u < 0.0 || u > 1.0 || v < 0.0 ||
                    v > 1.0 + extension
                ) continue
                val alpha = if (featherWidth <= 0.0) {
                    1.0
                } else {
                    val d = min(u, min(1.0 - u, 1.0 + extension - v))
                    qualifierSmoothstep(d / featherWidth)
                }
                if (alpha <= 0.0) continue
                val vs = if (stretch) {
                    v / (1.0 + extension)
                } else {
                    val t = v % 2.0
                    if (t <= 1.0) t else 2.0 - t
                }
                val sx = mapX(hom, u, vs)
                val sy = mapY(hom, u, vs)
                if (sx.isNaN() || sy.isNaN()) continue
                val sampled = vanishSample(stage, w, h, sx, sy)
                val i = y * w + x
                val dst = stage[i]
                if (alpha >= 1.0) {
                    out[i] = sampled
                } else {
                    fun mix(shift: Int): Int {
                        val dch = ((dst shr shift) and 0xFF).toDouble()
                        val sch = ((sampled shr shift) and 0xFF).toDouble()
                        return (dch + (sch - dch) * alpha)
                            .roundToInt().coerceIn(0, 255)
                    }
                    val dstA = (dst ushr 24) and 0xFF
                    val srcA = (sampled ushr 24) and 0xFF
                    val outA = max(
                        dstA, (alpha * srcA).roundToInt()
                    ).coerceIn(0, 255)
                    out[i] = (outA shl 24) or (mix(16) shl 16) or
                        (mix(8) shl 8) or mix(0)
                }
            }
        }
        return out
    }


    /** Truncated renormalised Gaussian brush falloff
     *  (tools/warp_tools.py liquify_falloff): t = distance /
     *  radius, 1 at the centre, exactly 0 at and beyond the
     *  radius — finite support is what keeps far-field pixels
     *  byte-identical. */
    private fun liquifyFalloff(t: Double): Double {
        if (t >= 1.0) return 0.0
        val edge = 0.011108996538242306 // exp(-4.5)
        val wgt = (Math.exp(-4.5 * t * t) - edge) / (1.0 - edge)
        return if (wgt < 0.0) 0.0 else wgt
    }

    /** Liquify / Forward Warp (+89): tools/warp_tools.py
     *  liquify_warp over the accumulated stack, as an
     *  adjustment stage. Strokes arrive as {radius (fraction
     *  of canvas width), strength, samples flat canvas
     *  fractions [x, y, dx, dy, ...]}. The displacement field
     *  on source pixels is built compositionally — each sample
     *  subdivides into substeps of at most radius/16 (the fold
     *  guard: one substep's Jacobian norm <= 0.115 < 1, so no
     *  drag can tear the mesh), and a point p currently at
     *  q = p + D(p) gains strength * falloff(|q - c| / radius)
     *  * d per substep, so pushed points travel with the
     *  brush. Rendering inverts p + D(p) = q per output pixel
     *  with the damped iteration p += 0.6 * (q - p - D(p)).
     *  Only the affected bbox is touched; outside it the stage
     *  is returned byte-identical. The field lives in a
     *  bbox-local FloatArray so a full-res export does not
     *  materialise a whole-canvas double field. */
    private fun applyLiquify(
        stage: IntArray,
        w: Int,
        h: Int,
        liquify: Map<String, Any?>
    ): IntArray {
        @Suppress("UNCHECKED_CAST")
        val rawStrokes = liquify["strokes"] as? List<Any?>
            ?: return stage
        // Parse + bound: the field's support sits within each
        // stroke's path bbox expanded by radius + total push.
        class Stroke(
            val radius: Double,
            val strength: Double,
            val samples: DoubleArray
        )
        val strokes = ArrayList<Stroke>()
        var boundMinX = Double.MAX_VALUE
        var boundMinY = Double.MAX_VALUE
        var boundMaxX = -Double.MAX_VALUE
        var boundMaxY = -Double.MAX_VALUE
        for (raw in rawStrokes) {
            @Suppress("UNCHECKED_CAST")
            val map = raw as? Map<String, Any?> ?: continue
            val radius = (((map["radius"] as? Number)?.toDouble()
                ?: 0.0) * w)
            val strength = ((map["strength"] as? Number)
                ?.toDouble() ?: 1.0).coerceIn(0.0, 1.0)
            @Suppress("UNCHECKED_CAST")
            val rawSamples = map["samples"] as? List<Number>
                ?: continue
            if (radius <= 0.0 || strength == 0.0 ||
                rawSamples.size < 4
            ) continue
            val samples = DoubleArray(rawSamples.size) {
                rawSamples[it].toDouble()
            }
            var push = 0.0
            var sMinX = Double.MAX_VALUE
            var sMinY = Double.MAX_VALUE
            var sMaxX = -Double.MAX_VALUE
            var sMaxY = -Double.MAX_VALUE
            var i = 0
            while (i + 3 < samples.size) {
                val cx = samples[i] * w
                val cy = samples[i + 1] * h
                val dx = samples[i + 2] * w
                val dy = samples[i + 3] * h
                push += strength *
                    kotlin.math.sqrt(dx * dx + dy * dy)
                sMinX = min(sMinX, cx)
                sMaxX = max(sMaxX, cx)
                sMinY = min(sMinY, cy)
                sMaxY = max(sMaxY, cy)
                i += 4
            }
            if (push == 0.0) continue
            val reach = radius + push + 2.0
            boundMinX = min(boundMinX, sMinX - reach)
            boundMaxX = max(boundMaxX, sMaxX + reach)
            boundMinY = min(boundMinY, sMinY - reach)
            boundMaxY = max(boundMaxY, sMaxY + reach)
            strokes.add(Stroke(radius, strength, samples))
        }
        if (strokes.isEmpty()) return stage
        val fx0 = max(0, kotlin.math.floor(boundMinX).toInt())
        val fy0 = max(0, kotlin.math.floor(boundMinY).toInt())
        val fx1 = min(w - 1, kotlin.math.ceil(boundMaxX).toInt())
        val fy1 = min(h - 1, kotlin.math.ceil(boundMaxY).toInt())
        if (fx1 < fx0 || fy1 < fy0) return stage
        val fw = fx1 - fx0 + 1
        val fh = fy1 - fy0 + 1
        val fieldX = FloatArray(fw * fh)
        val fieldY = FloatArray(fw * fh)
        var maxDisp = 0.0
        for (stroke in strokes) {
            val radius = stroke.radius
            val strength = stroke.strength
            val samples = stroke.samples
            var i = 0
            while (i + 3 < samples.size) {
                val cx = samples[i] * w
                val cy = samples[i + 1] * h
                val dx = samples[i + 2] * w
                val dy = samples[i + 3] * h
                i += 4
                val dist = kotlin.math.sqrt(dx * dx + dy * dy)
                if (dist == 0.0) continue
                val n = max(
                    1,
                    kotlin.math.ceil(dist / (radius / 16.0)).toInt()
                )
                for (k in 0 until n) {
                    val f = (k + 1).toDouble() / n
                    val subCx = cx - dx + dx * f
                    val subCy = cy - dy + dy * f
                    val subDx = dx / n
                    val subDy = dy / n
                    // Source points pushed by this substep sit
                    // within radius of the brush AFTER
                    // displacement, so within radius + maxDisp
                    // of it before. Splat only that bbox.
                    val reach = radius + maxDisp + 1.0
                    val x0 = max(
                        fx0,
                        kotlin.math.floor(subCx - reach).toInt()
                    )
                    val x1 = min(
                        fx1,
                        kotlin.math.ceil(subCx + reach).toInt()
                    )
                    val y0 = max(
                        fy0,
                        kotlin.math.floor(subCy - reach).toInt()
                    )
                    val y1 = min(
                        fy1,
                        kotlin.math.ceil(subCy + reach).toInt()
                    )
                    if (x1 < x0 || y1 < y0) continue
                    for (y in y0..y1) {
                        val rowBase = (y - fy0) * fw - fx0
                        for (x in x0..x1) {
                            val idx = rowBase + x
                            val qx = x + fieldX[idx]
                            val qy = y + fieldY[idx]
                            val ddx = qx - subCx
                            val ddy = qy - subCy
                            val d2 = ddx * ddx + ddy * ddy
                            if (d2 >= radius * radius) continue
                            val wgt = strength * liquifyFalloff(
                                kotlin.math.sqrt(d2) / radius
                            )
                            if (wgt == 0.0) continue
                            fieldX[idx] =
                                (fieldX[idx] + wgt * subDx).toFloat()
                            fieldY[idx] =
                                (fieldY[idx] + wgt * subDy).toFloat()
                            val mag = kotlin.math.sqrt(
                                fieldX[idx].toDouble() *
                                    fieldX[idx] +
                                    fieldY[idx].toDouble() *
                                    fieldY[idx]
                            )
                            if (mag > maxDisp) maxDisp = mag
                        }
                    }
                }
            }
        }
        if (maxDisp == 0.0) return stage
        // Support bbox of the field, expanded by the max
        // displacement: the only region the render may change.
        var supMinX = Int.MAX_VALUE
        var supMinY = Int.MAX_VALUE
        var supMaxX = -1
        var supMaxY = -1
        for (y in 0 until fh) {
            val rowBase = y * fw
            for (x in 0 until fw) {
                val idx = rowBase + x
                if (fieldX[idx] != 0f || fieldY[idx] != 0f) {
                    if (x < supMinX) supMinX = x
                    if (x > supMaxX) supMaxX = x
                    if (y < supMinY) supMinY = y
                    if (y > supMaxY) supMaxY = y
                }
            }
        }
        if (supMaxX < 0) return stage
        val pad = kotlin.math.ceil(maxDisp).toInt() + 2
        val rx0 = max(0, fx0 + supMinX - pad)
        val ry0 = max(0, fy0 + supMinY - pad)
        val rx1 = min(w - 1, fx0 + supMaxX + pad)
        val ry1 = min(h - 1, fy0 + supMaxY + pad)
        fun fieldAt(sx: Double, sy: Double): DoubleArray {
            // Bilinear field sample, 0 outside the field bbox,
            // edge-clamped inside it (the Python engine's
            // _bilinear_sample on the cropped field).
            val lx = (sx - fx0).coerceIn(0.0, (fw - 1).toDouble())
            val ly = (sy - fy0).coerceIn(0.0, (fh - 1).toDouble())
            if (sx < fx0 - 1 || sx > fx1 + 1 ||
                sy < fy0 - 1 || sy > fy1 + 1
            ) {
                return doubleArrayOf(0.0, 0.0)
            }
            val ix = lx.toInt()
            val iy = ly.toInt()
            val jx = min(ix + 1, fw - 1)
            val jy = min(iy + 1, fh - 1)
            val tx = lx - ix
            val ty = ly - iy
            fun sample(field: FloatArray): Double {
                val c00 = field[iy * fw + ix].toDouble()
                val c10 = field[iy * fw + jx].toDouble()
                val c01 = field[jy * fw + ix].toDouble()
                val c11 = field[jy * fw + jx].toDouble()
                val top = c00 * (1 - tx) + c10 * tx
                val bot = c01 * (1 - tx) + c11 * tx
                return top * (1 - ty) + bot * ty
            }
            return doubleArrayOf(sample(fieldX), sample(fieldY))
        }
        val out = stage.copyOf()
        for (y in ry0..ry1) {
            for (x in rx0..rx1) {
                val d0 = fieldAt(x.toDouble(), y.toDouble())
                var px = x - d0[0]
                var py = y - d0[1]
                for (iter in 0 until 40) {
                    val d = fieldAt(px, py)
                    val resX = x - px - d[0]
                    val resY = y - py - d[1]
                    if (kotlin.math.sqrt(
                            resX * resX + resY * resY
                        ) < 0.01
                    ) break
                    px += 0.6 * resX
                    py += 0.6 * resY
                }
                out[y * w + x] = vanishSample(stage, w, h, px, py)
            }
        }
        return out
    }


    /** True when [warp] is an active puppet warp (a pin
     *  whose target moved): its mask is the deform region,
     *  not a reveal gate. */
    private fun warpPuppetActive(
        warp: Map<String, Any?>
    ): Boolean {
        if (warp["mode"] != "puppet") return false
        @Suppress("UNCHECKED_CAST")
        val pins = warp["pins"] as? List<Number> ?: return false
        var i = 0
        while (i + 3 < pins.size) {
            val dx = pins[i + 2].toDouble() -
                pins[i].toDouble()
            val dy = pins[i + 3].toDouble() -
                pins[i + 1].toDouble()
            if (kotlin.math.abs(dx) > 0.0005 ||
                kotlin.math.abs(dy) > 0.0005
            ) return true
            i += 4
        }
        return false
    }

    /** Warp (+96): tools/warp_tools.py grid_warp /
     *  puppet_warp over the accumulated stack. Settings
     *  arrive as canvas fractions; pixel coords run
     *  0..w-1 / 0..h-1, so fractions multiply by
     *  (w - 1) / (h - 1) and the identity grid's edge
     *  points sit on the edge pixels.
     *
     *  GRID: control displacements (destination minus
     *  identity) bilinearly interpolated into a dense
     *  field over the support bbox (the cells touching a
     *  moved control point).
     *
     *  PUPPET: MLS-rigid pins (Schaefer et al. 2006,
     *  alpha = 1) evaluated per pixel into the dense field,
     *  multiplied by the mask-interior weight: the mask
     *  binarised at alpha > 0.5, 0 outside it, ramping to 1
     *  over feather * short side inside it. The interior
     *  distance is a two-pass chamfer (Chebyshev) distance
     *  transform — erosions-survived = distance to the
     *  nearest outside pixel minus 1 — not literal
     *  erosions. No mask = the whole frame is deformable
     *  (weight 1 everywhere). With a mask, only mask pixels
     *  are written, so outside is byte-identical.
     *
     *  Rendering inverts the field like the Python engine:
     *  seed p = q - D(q), three fixed-point iterations
     *  p = q - D(p), bilinear sample (vanishSample). The
     *  field lives in a bbox-local FloatArray pair. An
     *  identity warp returns the stage untouched. */
    private fun applyWarp(
        stage: IntArray,
        w: Int,
        h: Int,
        warp: Map<String, Any?>,
        maskAlpha: FloatArray?
    ): IntArray {
        if (w < 2 || h < 2) return stage
        val puppet = warp["mode"] == "puppet"
        // Field support bbox (inclusive) + field arrays,
        // filled by the mode branches below.
        var fx0 = 0
        var fy0 = 0
        var fx1 = w - 1
        var fy1 = h - 1
        var fieldX: FloatArray
        var fieldY: FloatArray
        var maxDisp = 0.0
        // Puppet-with-mask write restriction.
        var maskBool: BooleanArray? = null
        if (!puppet) {
            val rows = ((warp["rows"] as? Number)?.toInt()
                ?: 4).coerceIn(2, 8)
            val cols = ((warp["cols"] as? Number)?.toInt()
                ?: 4).coerceIn(2, 8)
            @Suppress("UNCHECKED_CAST")
            val rawPoints = warp["points"] as? List<Number>
                ?: return stage
            if (rawPoints.size != rows * cols * 2) return stage
            val ctrlX = DoubleArray(rows * cols)
            val ctrlY = DoubleArray(rows * cols)
            var minRow = rows
            var maxRow = -1
            var minCol = cols
            var maxCol = -1
            for (r in 0 until rows) {
                for (c in 0 until cols) {
                    val i = (r * cols + c) * 2
                    val dx = (rawPoints[i].toDouble() -
                        c.toDouble() / (cols - 1)) * (w - 1)
                    val dy = (rawPoints[i + 1].toDouble() -
                        r.toDouble() / (rows - 1)) * (h - 1)
                    if (!dx.isFinite() || !dy.isFinite()) {
                        return stage
                    }
                    ctrlX[r * cols + c] = dx
                    ctrlY[r * cols + c] = dy
                    val mag = kotlin.math.sqrt(dx * dx + dy * dy)
                    if (mag > maxDisp) maxDisp = mag
                    if (dx != 0.0 || dy != 0.0) {
                        if (r < minRow) minRow = r
                        if (r > maxRow) maxRow = r
                        if (c < minCol) minCol = c
                        if (c > maxCol) maxCol = c
                    }
                }
            }
            if (maxDisp < 0.001 || maxRow < 0) return stage
            // Support: the cells touching a moved control
            // point, i.e. one cell beyond the moved range.
            fx0 = max(
                0,
                kotlin.math.floor(
                    (minCol - 1).coerceAtLeast(0).toDouble() /
                        (cols - 1) * (w - 1)
                ).toInt()
            )
            fx1 = min(
                w - 1,
                kotlin.math.ceil(
                    (maxCol + 1).coerceAtMost(cols - 1)
                        .toDouble() / (cols - 1) * (w - 1)
                ).toInt()
            )
            fy0 = max(
                0,
                kotlin.math.floor(
                    (minRow - 1).coerceAtLeast(0).toDouble() /
                        (rows - 1) * (h - 1)
                ).toInt()
            )
            fy1 = min(
                h - 1,
                kotlin.math.ceil(
                    (maxRow + 1).coerceAtMost(rows - 1)
                        .toDouble() / (rows - 1) * (h - 1)
                ).toInt()
            )
            val fw = fx1 - fx0 + 1
            val fh = fy1 - fy0 + 1
            fieldX = FloatArray(fw * fh)
            fieldY = FloatArray(fw * fh)
            for (y in fy0..fy1) {
                val gy = (y.toDouble() * (rows - 1) / (h - 1))
                    .coerceIn(0.0, (rows - 1).toDouble())
                val r0 = gy.toInt()
                val r1 = min(r0 + 1, rows - 1)
                val ty = gy - r0
                for (x in fx0..fx1) {
                    val gx = (x.toDouble() * (cols - 1) /
                        (w - 1)).coerceIn(
                        0.0, (cols - 1).toDouble()
                    )
                    val c0 = gx.toInt()
                    val c1 = min(c0 + 1, cols - 1)
                    val tx = gx - c0
                    fun bilinear(ctrl: DoubleArray): Double {
                        val top = ctrl[r0 * cols + c0] *
                            (1 - tx) + ctrl[r0 * cols + c1] * tx
                        val bot = ctrl[r1 * cols + c0] *
                            (1 - tx) + ctrl[r1 * cols + c1] * tx
                        return top * (1 - ty) + bot * ty
                    }
                    val idx = (y - fy0) * fw + (x - fx0)
                    fieldX[idx] = bilinear(ctrlX).toFloat()
                    fieldY[idx] = bilinear(ctrlY).toFloat()
                }
            }
        } else {
            @Suppress("UNCHECKED_CAST")
            val rawPins = warp["pins"] as? List<Number>
                ?: return stage
            val pinCount = min(rawPins.size / 4, 24)
            if (pinCount < 1) return stage
            val fromX = DoubleArray(pinCount)
            val fromY = DoubleArray(pinCount)
            val toX = DoubleArray(pinCount)
            val toY = DoubleArray(pinCount)
            var anyMoved = false
            for (i in 0 until pinCount) {
                fromX[i] = rawPins[i * 4].toDouble() * (w - 1)
                fromY[i] =
                    rawPins[i * 4 + 1].toDouble() * (h - 1)
                toX[i] =
                    rawPins[i * 4 + 2].toDouble() * (w - 1)
                toY[i] =
                    rawPins[i * 4 + 3].toDouble() * (h - 1)
                if (!fromX[i].isFinite() ||
                    !fromY[i].isFinite() ||
                    !toX[i].isFinite() || !toY[i].isFinite()
                ) return stage
                if (kotlin.math.abs(toX[i] - fromX[i]) > 0.001 ||
                    kotlin.math.abs(toY[i] - fromY[i]) > 0.001
                ) anyMoved = true
            }
            if (!anyMoved) return stage
            val featherPx = (((warp["feather"] as? Number)
                ?.toDouble() ?: 0.012).coerceIn(0.0, 0.1)) *
                min(w, h)
            // Interior weight over the field bbox; null mask
            // = whole frame, weight 1.
            var weight: FloatArray? = null
            if (maskAlpha != null) {
                val mb = BooleanArray(w * h)
                maskBool = mb
                var mMinX = w
                var mMaxX = -1
                var mMinY = h
                var mMaxY = -1
                for (y in 0 until h) {
                    for (x in 0 until w) {
                        if (maskAlpha[y * w + x] > 0.5f) {
                            mb[y * w + x] = true
                            if (x < mMinX) mMinX = x
                            if (x > mMaxX) mMaxX = x
                            if (y < mMinY) mMinY = y
                            if (y > mMaxY) mMaxY = y
                        }
                    }
                }
                if (mMaxX < 0) return stage
                fx0 = mMinX; fx1 = mMaxX
                fy0 = mMinY; fy1 = mMaxY
                val fw = fx1 - fx0 + 1
                val fh = fy1 - fy0 + 1
                weight = FloatArray(fw * fh)
                if (featherPx <= 0.0) {
                    for (y in fy0..fy1) {
                        for (x in fx0..fx1) {
                            if (mb[y * w + x]) {
                                weight[(y - fy0) * fw +
                                    (x - fx0)] = 1f
                            }
                        }
                    }
                } else {
                    // Two-pass chamfer Chebyshev distance to
                    // the nearest outside pixel (outside the
                    // canvas counts as outside, like the
                    // Python engine's padded erosions).
                    val inf = 1e9f
                    val dist = FloatArray(fw * fh) { inf }
                    for (y in fy0..fy1) {
                        for (x in fx0..fx1) {
                            if (!mb[y * w + x]) {
                                dist[(y - fy0) * fw +
                                    (x - fx0)] = 0f
                            }
                        }
                    }
                    fun distAt(x: Int, y: Int): Float {
                        if (x < 0 || x >= w || y < 0 ||
                            y >= h
                        ) return 0f
                        if (x < fx0 || x > fx1 || y < fy0 ||
                            y > fy1
                        ) {
                            // Outside the mask bbox is
                            // outside the mask by construction.
                            return 0f
                        }
                        return dist[(y - fy0) * fw + (x - fx0)]
                    }
                    for (y in fy0..fy1) {
                        for (x in fx0..fx1) {
                            val idx = (y - fy0) * fw + (x - fx0)
                            if (dist[idx] == 0f) continue
                            var d = dist[idx]
                            d = min(d, distAt(x - 1, y) + 1f)
                            d = min(d, distAt(x - 1, y - 1) + 1f)
                            d = min(d, distAt(x, y - 1) + 1f)
                            d = min(d, distAt(x + 1, y - 1) + 1f)
                            dist[idx] = d
                        }
                    }
                    for (y in fy1 downTo fy0) {
                        for (x in fx1 downTo fx0) {
                            val idx = (y - fy0) * fw + (x - fx0)
                            if (dist[idx] == 0f) continue
                            var d = dist[idx]
                            d = min(d, distAt(x + 1, y) + 1f)
                            d = min(d, distAt(x + 1, y + 1) + 1f)
                            d = min(d, distAt(x, y + 1) + 1f)
                            d = min(d, distAt(x - 1, y + 1) + 1f)
                            dist[idx] = d
                        }
                    }
                    for (i in dist.indices) {
                        // Erosions survived = distance - 1.
                        val survived = dist[i].toDouble() - 1.0
                        weight[i] = (survived / featherPx)
                            .coerceIn(0.0, 1.0).toFloat()
                    }
                }
            }
            val fw = fx1 - fx0 + 1
            val fh = fy1 - fy0 + 1
            fieldX = FloatArray(fw * fh)
            fieldY = FloatArray(fw * fh)
            val wts = DoubleArray(pinCount)
            for (y in fy0..fy1) {
                for (x in fx0..fx1) {
                    val idx = (y - fy0) * fw + (x - fx0)
                    val wgt = weight?.get(idx)?.toDouble()
                        ?: 1.0
                    if (wgt <= 0.0) continue
                    var wsum = 0.0
                    var pStarX = 0.0
                    var pStarY = 0.0
                    var qStarX = 0.0
                    var qStarY = 0.0
                    for (i in 0 until pinCount) {
                        val dx = x - fromX[i]
                        val dy = y - fromY[i]
                        val wi = 1.0 / max(
                            dx * dx + dy * dy, 1e-12
                        )
                        wts[i] = wi
                        wsum += wi
                        pStarX += wi * fromX[i]
                        pStarY += wi * fromY[i]
                        qStarX += wi * toX[i]
                        qStarY += wi * toY[i]
                    }
                    pStarX /= wsum; pStarY /= wsum
                    qStarX /= wsum; qStarY /= wsum
                    var denom = 0.0
                    var aRe = 0.0
                    var aIm = 0.0
                    for (i in 0 until pinCount) {
                        val phx = fromX[i] - pStarX
                        val phy = fromY[i] - pStarY
                        val qhx = toX[i] - qStarX
                        val qhy = toY[i] - qStarY
                        denom += wts[i] *
                            (phx * phx + phy * phy)
                        aRe += wts[i] *
                            (phx * qhx + phy * qhy)
                        aIm += wts[i] *
                            (phx * qhy - phy * qhx)
                    }
                    var rotRe = 1.0
                    var rotIm = 0.0
                    if (denom > 1e-12) {
                        aRe /= denom; aIm /= denom
                        val aAbs = kotlin.math.sqrt(
                            aRe * aRe + aIm * aIm
                        )
                        if (aAbs > 1e-12) {
                            rotRe = aRe / aAbs
                            rotIm = aIm / aAbs
                        }
                    }
                    val vx = x - pStarX
                    val vy = y - pStarY
                    val dispX = (qStarX + rotRe * vx -
                        rotIm * vy - x) * wgt
                    val dispY = (qStarY + rotIm * vx +
                        rotRe * vy - y) * wgt
                    fieldX[idx] = dispX.toFloat()
                    fieldY[idx] = dispY.toFloat()
                    val mag = kotlin.math.sqrt(
                        dispX * dispX + dispY * dispY
                    )
                    if (mag > maxDisp) maxDisp = mag
                }
            }
            if (maxDisp < 0.001) return stage
        }
        val fw = fx1 - fx0 + 1
        val fh = fy1 - fy0 + 1
        fun fieldAt(sx: Double, sy: Double): DoubleArray {
            // Bilinear field sample, 0 outside the support
            // bbox (the field is exactly 0 there), edge-
            // clamped inside it.
            if (sx < fx0 - 1 || sx > fx1 + 1 ||
                sy < fy0 - 1 || sy > fy1 + 1
            ) {
                return doubleArrayOf(0.0, 0.0)
            }
            val lx = (sx - fx0).coerceIn(
                0.0, (fw - 1).toDouble()
            )
            val ly = (sy - fy0).coerceIn(
                0.0, (fh - 1).toDouble()
            )
            val ix = lx.toInt()
            val iy = ly.toInt()
            val jx = min(ix + 1, fw - 1)
            val jy = min(iy + 1, fh - 1)
            val tx = lx - ix
            val ty = ly - iy
            fun sample(field: FloatArray): Double {
                val c00 = field[iy * fw + ix].toDouble()
                val c10 = field[iy * fw + jx].toDouble()
                val c01 = field[jy * fw + ix].toDouble()
                val c11 = field[jy * fw + jx].toDouble()
                val top = c00 * (1 - tx) + c10 * tx
                val bot = c01 * (1 - tx) + c11 * tx
                return top * (1 - ty) + bot * ty
            }
            return doubleArrayOf(sample(fieldX), sample(fieldY))
        }
        val pad = kotlin.math.ceil(maxDisp).toInt() + 2
        val rx0 = max(0, fx0 - pad)
        val ry0 = max(0, fy0 - pad)
        val rx1 = min(w - 1, fx1 + pad)
        val ry1 = min(h - 1, fy1 + pad)
        val out = stage.copyOf()
        val writeMask = maskBool
        for (y in ry0..ry1) {
            for (x in rx0..rx1) {
                // Puppet with a mask writes mask pixels only:
                // outside stays byte-identical.
                if (writeMask != null &&
                    !writeMask[y * w + x]
                ) {
                    continue
                }
                val d0 = fieldAt(x.toDouble(), y.toDouble())
                var px = x - d0[0]
                var py = y - d0[1]
                for (iter in 0 until 3) {
                    val d = fieldAt(px, py)
                    px = x - d[0]
                    py = y - d[1]
                }
                out[y * w + x] =
                    vanishSample(stage, w, h, px, py)
            }
        }
        return out
    }

    /** Bilinear sample of packed ARGB pixels, edge-clamped. */
    private fun vanishSample(
        px: IntArray,
        w: Int,
        h: Int,
        sx: Double,
        sy: Double
    ): Int {
        val cxp = sx.coerceIn(0.0, (w - 1).toDouble())
        val cyp = sy.coerceIn(0.0, (h - 1).toDouble())
        val ix = cxp.toInt()
        val iy = cyp.toInt()
        val jx = min(ix + 1, w - 1)
        val jy = min(iy + 1, h - 1)
        val fx = cxp - ix
        val fy = cyp - iy
        fun channel(shift: Int): Int {
            val c00 = ((px[iy * w + ix] shr shift) and 0xFF).toDouble()
            val c10 = ((px[iy * w + jx] shr shift) and 0xFF).toDouble()
            val c01 = ((px[jy * w + ix] shr shift) and 0xFF).toDouble()
            val c11 = ((px[jy * w + jx] shr shift) and 0xFF).toDouble()
            val top = c00 * (1 - fx) + c10 * fx
            val bot = c01 * (1 - fx) + c11 * fx
            return (top * (1 - fy) + bot * fy)
                .roundToInt().coerceIn(0, 255)
        }
        return (channel(24) shl 24) or (channel(16) shl 16) or
            (channel(8) shl 8) or channel(0)
    }

    /** DLT homography (h8 = 1) from 4 plane->image point
     *  pairs; null when degenerate. vanish_math.dart twin. */
    private fun vanishHomography(
        planeU: DoubleArray,
        planeV: DoubleArray,
        imgX: DoubleArray,
        imgY: DoubleArray
    ): DoubleArray? {
        val a = Array(8) { DoubleArray(8) }
        val b = DoubleArray(8)
        for (i in 0 until 4) {
            val u = planeU[i]
            val v = planeV[i]
            val x = imgX[i]
            val y = imgY[i]
            a[i * 2] = doubleArrayOf(
                u, v, 1.0, 0.0, 0.0, 0.0, -x * u, -x * v
            )
            b[i * 2] = x
            a[i * 2 + 1] = doubleArrayOf(
                0.0, 0.0, 0.0, u, v, 1.0, -y * u, -y * v
            )
            b[i * 2 + 1] = y
        }
        val solved = vanishSolveLinear(a, b) ?: return null
        return doubleArrayOf(
            solved[0], solved[1], solved[2], solved[3],
            solved[4], solved[5], solved[6], solved[7], 1.0
        )
    }

    /** Gaussian elimination with partial pivoting. */
    private fun vanishSolveLinear(
        aIn: Array<DoubleArray>,
        bIn: DoubleArray
    ): DoubleArray? {
        val n = bIn.size
        val a = Array(n) { aIn[it].copyOf() }
        val b = bIn.copyOf()
        for (col in 0 until n) {
            var pivot = col
            var best = kotlin.math.abs(a[col][col])
            for (r in col + 1 until n) {
                val v = kotlin.math.abs(a[r][col])
                if (v > best) {
                    best = v
                    pivot = r
                }
            }
            if (best < 1e-12) return null
            if (pivot != col) {
                val tmpRow = a[col]; a[col] = a[pivot]; a[pivot] = tmpRow
                val tmpB = b[col]; b[col] = b[pivot]; b[pivot] = tmpB
            }
            for (r in col + 1 until n) {
                val f = a[r][col] / a[col][col]
                if (f == 0.0) continue
                for (c in col until n) a[r][c] -= f * a[col][c]
                b[r] -= f * b[col]
            }
        }
        val x = DoubleArray(n)
        for (r in n - 1 downTo 0) {
            var sum = b[r]
            for (c in r + 1 until n) sum -= a[r][c] * x[c]
            x[r] = sum / a[r][r]
        }
        return x
    }

    /** Inverts a 3x3 homography; null when singular. */
    private fun vanishInvert(hm: DoubleArray): DoubleArray? {
        val a = hm[0]; val b = hm[1]; val c = hm[2]
        val d = hm[3]; val e = hm[4]; val f = hm[5]
        val g = hm[6]; val i2 = hm[7]; val k = hm[8]
        val det = a * (e * k - f * i2) -
            b * (d * k - f * g) +
            c * (d * i2 - e * g)
        if (kotlin.math.abs(det) < 1e-15) return null
        val s = 1.0 / det
        return doubleArrayOf(
            (e * k - f * i2) * s, (c * i2 - b * k) * s,
            (b * f - c * e) * s,
            (f * g - d * k) * s, (a * k - c * g) * s,
            (c * d - a * f) * s,
            (d * i2 - e * g) * s, (b * g - a * i2) * s,
            (a * e - b * d) * s
        )
    }

    private fun qualifierSmoothstep(t: Double): Double {
        val tc = t.coerceIn(0.0, 1.0)
        return tc * tc * (3.0 - 2.0 * tc)
    }

    /** Weight 1 inside [lo, hi], smoothstep-feathered outside
     *  it, extent clamped at the [0, 1] ends — the toolbox's
     *  _band_weight. */
    private fun qualifierBandWeight(
        value: Double,
        lo: Double,
        hi: Double,
        featherExtent: Double
    ): Double {
        if (featherExtent <= 1e-9) {
            return if (value >= lo && value <= hi) 1.0 else 0.0
        }
        val belowExtent = min(featherExtent, lo)
        val aboveExtent = min(featherExtent, 1.0 - hi)
        val below = if (belowExtent > 1e-9) {
            qualifierSmoothstep((value - (lo - belowExtent)) / belowExtent)
        } else {
            if (value >= lo) 1.0 else 0.0
        }
        val above = if (aboveExtent > 1e-9) {
            qualifierSmoothstep(((hi + aboveExtent) - value) / aboveExtent)
        } else {
            if (value <= hi) 1.0 else 0.0
        }
        return min(below, above)
    }

    /** RGB (0..1) to HSL (hue degrees, sat, lum) — the same
     *  conversion as grade_lut.dart's _rgbToHsl. */
    private fun qualifierRgbToHsl(
        r: Double,
        g: Double,
        b: Double
    ): DoubleArray {
        val cmax = max(r, max(g, b))
        val cmin = min(r, min(g, b))
        val delta = cmax - cmin
        val lum = 0.5 * (cmax + cmin)
        if (delta <= 1e-7) return doubleArrayOf(0.0, 0.0, lum)
        val denom = 1.0 - kotlin.math.abs(2.0 * lum - 1.0)
        val sat = (delta / max(denom, 1e-7)).coerceIn(0.0, 1.0)
        var hue = when (cmax) {
            r -> 60.0 * (((g - b) / delta) % 6.0)
            g -> 60.0 * (((b - r) / delta) + 2.0)
            else -> 60.0 * (((r - g) / delta) + 4.0)
        }
        hue %= 360.0
        if (hue < 0.0) hue += 360.0
        return doubleArrayOf(hue, sat, lum)
    }

    /** HSL to RGB (0..1) — grade_lut.dart's _hslToRgb twin. */
    private fun qualifierHslToRgb(
        hue: Double,
        sat: Double,
        lum: Double
    ): DoubleArray {
        val c = (1.0 - kotlin.math.abs(2.0 * lum - 1.0)) * sat
        var hp = (hue % 360.0) / 60.0
        if (hp < 0.0) hp += 6.0
        val x = c * (1.0 - kotlin.math.abs((hp % 2.0) - 1.0))
        val m = lum - 0.5 * c
        var r = 0.0
        var g = 0.0
        var b = 0.0
        when (hp.toInt() % 6) {
            0 -> { r = c; g = x }
            1 -> { r = x; g = c }
            2 -> { g = c; b = x }
            3 -> { g = x; b = c }
            4 -> { r = x; b = c }
            else -> { r = c; b = x }
        }
        return doubleArrayOf(
            (r + m).coerceIn(0.0, 1.0),
            (g + m).coerceIn(0.0, 1.0),
            (b + m).coerceIn(0.0, 1.0)
        )
    }

    /** The Qualifier selection weight of one colour — a direct
     *  port of color_grade.py's _compute_range_mask (hueCenter
     *  < 0 = hue unconstrained; chroma gate so neutrals are
     *  never painted by a hue selection). */
    private fun qualifierMaskWeight(
        r: Double,
        g: Double,
        b: Double,
        hueCenter: Double,
        hueWidth: Double,
        satMin: Double,
        satMax: Double,
        lumaMin: Double,
        lumaMax: Double,
        feather: Double
    ): Double {
        var weight = 1.0
        var hsl: DoubleArray? = null
        fun getHsl(): DoubleArray {
            if (hsl == null) hsl = qualifierRgbToHsl(r, g, b)
            return hsl!!
        }
        if (hueCenter >= 0.0 && hueWidth < 360.0) {
            val h = getHsl()
            val half = hueWidth * 0.5
            var dist = kotlin.math.abs(
                ((h[0] - hueCenter + 180.0) % 360.0) - 180.0
            )
            // Kotlin's % keeps the dividend's sign; the toolbox
            // (numpy) and Dart both return a non-negative
            // remainder for a positive divisor.
            if (dist > 180.0) dist = 360.0 - dist
            val featherDeg = feather * 60.0
            val hueW = if (featherDeg > 1e-9) {
                qualifierSmoothstep((half + featherDeg - dist) / featherDeg)
            } else {
                if (dist <= half) 1.0 else 0.0
            }
            val chroma = h[1] * (1.0 - kotlin.math.abs(2.0 * h[2] - 1.0))
            val chromaGate = qualifierSmoothstep((chroma - 0.02) / 0.08)
            weight *= hueW * chromaGate
        }
        if (satMin > 0.0 || satMax < 1.0) {
            weight *= qualifierBandWeight(
                getHsl()[1], satMin, satMax, feather * 0.25
            )
        }
        if (lumaMin > 0.0 || lumaMax < 1.0) {
            val luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            weight *= qualifierBandWeight(
                luma, lumaMin, lumaMax, feather * 0.25
            )
        }
        return weight
    }

    /** The scoped mini-grade — grade_lut.dart's
     *  applyQualifierMini twin: exposure (linear-light gain +
     *  highlight shoulder), saturation (luma mix), hue shift. */
    private fun qualifierMini(
        r0: Double,
        g0: Double,
        b0: Double,
        exposure: Double,
        saturation: Double,
        hueShift: Double
    ): DoubleArray {
        var r = r0
        var g = g0
        var b = b0
        if (exposure != 0.0) {
            val stops = exposure / 50.0
            val gain = Math.pow(2.0, stops)
            fun expose(c: Double): Double {
                var lin = (if (c <= 0.04045) {
                    c / 12.92
                } else {
                    Math.pow((c + 0.055) / 1.055, 2.4)
                }) * gain
                if (stops > 0.0 && lin > 0.70) {
                    lin = 0.70 + 0.30 *
                        (1.0 - Math.exp(-(lin - 0.70) / 0.30))
                }
                val enc = if (lin <= 0.0031308) {
                    12.92 * lin
                } else {
                    1.055 * Math.pow(max(lin, 0.0), 1.0 / 2.4) - 0.055
                }
                return enc.coerceIn(0.0, 1.0)
            }
            r = expose(r)
            g = expose(g)
            b = expose(b)
        }
        if (saturation != 0.0) {
            val l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            val m = 1.0 + saturation / 100.0
            r = (l + (r - l) * m).coerceIn(0.0, 1.0)
            g = (l + (g - l) * m).coerceIn(0.0, 1.0)
            b = (l + (b - l) * m).coerceIn(0.0, 1.0)
        }
        if (hueShift != 0.0) {
            val hsl = qualifierRgbToHsl(r, g, b)
            if (hsl[1] > 1e-7) {
                val rgb = qualifierHslToRgb(
                    hsl[0] + hueShift, hsl[1], hsl[2]
                )
                r = rgb[0]
                g = rgb[1]
                b = rgb[2]
            }
        }
        return doubleArrayOf(r, g, b)
    }

    /** One separable box blur, replicate borders, sliding
     *  window O(n) at any radius. */
    private fun boxBlurPlane(
        src: FloatArray,
        w: Int,
        h: Int,
        radius: Int
    ): FloatArray {
        if (radius <= 0) return src.copyOf()
        val tmp = FloatArray(src.size)
        val win = 2 * radius + 1
        for (y in 0 until h) {
            val row = y * w
            var sum = 0.0
            for (k in -radius..radius) {
                sum += src[row + k.coerceIn(0, w - 1)]
            }
            for (x in 0 until w) {
                tmp[row + x] = (sum / win).toFloat()
                val outX = (x - radius).coerceIn(0, w - 1)
                val inX = (x + radius + 1).coerceIn(0, w - 1)
                sum += src[row + inX] - src[row + outX]
            }
        }
        val out = FloatArray(src.size)
        for (x in 0 until w) {
            var sum = 0.0
            for (k in -radius..radius) {
                sum += tmp[k.coerceIn(0, h - 1) * w + x]
            }
            for (y in 0 until h) {
                out[y * w + x] = (sum / win).toFloat()
                val outY = (y - radius).coerceIn(0, h - 1)
                val inY = (y + radius + 1).coerceIn(0, h - 1)
                sum += tmp[inY * w + x] - tmp[outY * w + x]
            }
        }
        return out
    }

    /** Gaussian blur of one plane, replicate borders (cv2
     *  GaussianBlur BORDER_REPLICATE in the toolbox). Small
     *  sigma: direct kernel truncated at 3 sigma. Large
     *  sigma: three box blurs (standard Gaussian
     *  approximation, O(n) — the wide tone reference at
     *  export resolution must not cost O(n * sigma)). */
    private fun gaussianBlurPlane(
        src: FloatArray,
        w: Int,
        h: Int,
        sigma: Double
    ): FloatArray {
        if (sigma <= 0.05) return src.copyOf()
        if (sigma < 2.0) {
            val radius = max(1, kotlin.math.ceil(3.0 * sigma).toInt())
            val kernel = DoubleArray(2 * radius + 1)
            var kSum = 0.0
            for (i in kernel.indices) {
                val x = (i - radius).toDouble()
                kernel[i] = Math.exp(-(x * x) / (2.0 * sigma * sigma))
                kSum += kernel[i]
            }
            for (i in kernel.indices) kernel[i] /= kSum
            val tmp = FloatArray(src.size)
            for (y in 0 until h) {
                val row = y * w
                for (x in 0 until w) {
                    var accV = 0.0
                    for (k in kernel.indices) {
                        val sx = (x + k - radius).coerceIn(0, w - 1)
                        accV += kernel[k] * src[row + sx]
                    }
                    tmp[row + x] = accV.toFloat()
                }
            }
            val out = FloatArray(src.size)
            for (y in 0 until h) {
                for (x in 0 until w) {
                    var accV = 0.0
                    for (k in kernel.indices) {
                        val sy = (y + k - radius).coerceIn(0, h - 1)
                        accV += kernel[k] * tmp[sy * w + x]
                    }
                    out[y * w + x] = accV.toFloat()
                }
            }
            return out
        }
        // Three-box approximation widths for this sigma.
        val wIdeal = kotlin.math.sqrt(
            12.0 * sigma * sigma / 3.0 + 1.0
        )
        var wl = kotlin.math.floor(wIdeal).toInt()
        if (wl % 2 == 0) wl -= 1
        if (wl < 1) wl = 1
        val wu = wl + 2
        val mIdeal = (12.0 * sigma * sigma - 3.0 * wl * wl -
            12.0 * wl - 3.0) / (-4.0 * wl - 4.0)
        val m = kotlin.math.round(mIdeal).toInt().coerceIn(0, 3)
        var cur = src
        for (i in 0 until 3) {
            val width = if (i < m) wl else wu
            cur = boxBlurPlane(cur, w, h, (width - 1) / 2)
        }
        return cur
    }

    /** 9x9 morphological close (dilate then erode) on a
     *  small locate mask — bridges the pakol-shadow split
     *  in the face skin blob (toolbox locate parity). */
    private fun morphClose9(
        src: BooleanArray,
        w: Int,
        h: Int
    ): BooleanArray {
        fun pass(input: BooleanArray, dilate: Boolean): BooleanArray {
            val out = BooleanArray(input.size)
            for (y in 0 until h) {
                for (x in 0 until w) {
                    var v = !dilate
                    var done = false
                    for (dy in -4..4) {
                        if (done) break
                        val sy = (y + dy).coerceIn(0, h - 1)
                        for (dx in -4..4) {
                            val sx = (x + dx).coerceIn(0, w - 1)
                            val p = input[sy * w + sx]
                            if (dilate && p) {
                                v = true
                                done = true
                                break
                            }
                            if (!dilate && !p) {
                                v = false
                                done = true
                                break
                            }
                        }
                    }
                    out[y * w + x] = v
                }
            }
            return out
        }
        return pass(pass(src, true), false)
    }

    /** Largest plausible face skin blob as
     *  [x, y, width, height] in mask pixels, or null.
     *  Rules measured on the gate set (see applySkinRetouch):
     *  area 0.3-12% of frame, width 8-60% of frame width,
     *  aspect h/w 0.8-2.2, centroid above 60% height, not
     *  touching left/right edges (earth-tone fields do),
     *  fill ratio above 0.35. */
    private fun largestFaceBlob(
        blob: BooleanArray,
        w: Int,
        h: Int
    ): DoubleArray? {
        val label = IntArray(blob.size) { -1 }
        var best: DoubleArray? = null
        var bestArea = 0
        val stack = IntArray(blob.size)
        for (start in blob.indices) {
            if (!blob[start] || label[start] >= 0) continue
            var sp = 0
            stack[sp++] = start
            label[start] = start
            var area = 0
            var minX = w
            var maxX = -1
            var minY = h
            var maxY = -1
            var sumY = 0L
            while (sp > 0) {
                val cur = stack[--sp]
                val cxp = cur % w
                val cyp = cur / w
                area++
                sumY += cyp
                if (cxp < minX) minX = cxp
                if (cxp > maxX) maxX = cxp
                if (cyp < minY) minY = cyp
                if (cyp > maxY) maxY = cyp
                for (dy in -1..1) {
                    for (dx in -1..1) {
                        if (dx == 0 && dy == 0) continue
                        val nx = cxp + dx
                        val ny = cyp + dy
                        if (nx < 0 || nx >= w || ny < 0 || ny >= h) {
                            continue
                        }
                        val ni = ny * w + nx
                        if (blob[ni] && label[ni] < 0) {
                            label[ni] = start
                            stack[sp++] = ni
                        }
                    }
                }
            }
            val bw = maxX - minX + 1
            val bh = maxY - minY + 1
            val areaFrac = area.toDouble() / (w * h)
            val fill = area.toDouble() / (bw * bh)
            val centroidY = sumY.toDouble() / area / h
            val plausible = areaFrac > 0.003 && areaFrac < 0.12 &&
                bw.toDouble() / w > 0.08 && bw.toDouble() / w < 0.6 &&
                bh.toDouble() / bw > 0.8 &&
                bh.toDouble() / bw < 2.2 &&
                centroidY < 0.6 && minX > 2 && maxX < w - 3 &&
                fill > 0.35
            if (plausible && area > bestArea) {
                bestArea = area
                best = doubleArrayOf(
                    minX.toDouble(), minY.toDouble(),
                    bw.toDouble(), bh.toDouble()
                )
            }
        }
        return best
    }

    /** Skin Retouch (+98): professional frequency-separation
     *  retouch, the photo compositor port of
     *  tools/skin_retouch_tools.py. Face locate is a
     *  classical skin-cluster blob (skin weight > 0.45,
     *  morph-close, largest plausible component — measured
     *  on the gate portraits, where the Finder subject
     *  alpha was too weak and GrabCut has no phone twin;
     *  sunset/terrace earth tones reject by component
     *  shape). Two-scale
     *  Lab separation: pore detail (sigma face_w/70) kept
     *  from the original, tone layer corrected underneath —
     *  dodge & burn evening, colour-blotch pull, blemish
     *  outlier clamp, shine compression — mean skin colour
     *  preserved, mask = face ellipse (below forehead, so
     *  pakol/hair protected) x skin weight x gradient
     *  edge-protect. Measured on Sheroz's gate
     *  portraits in VERIFICATION_skin_retouch.md. Manual
     *  creative tool only — never in the Passport pipeline.
     *  No face / any failure returns the
     *  input unchanged; alpha preserved, a == 0 untouched. */
    private fun applySkinRetouch(
        stage: IntArray,
        w: Int,
        h: Int,
        skin: Map<String, Any?>
    ): IntArray {
        val strength = ((skin["strength"] as? Number)
            ?.toDouble() ?: 0.0).coerceIn(0.0, 1.0)
        val detailKeep = ((skin["detailKeep"] as? Number)
            ?.toDouble() ?: 1.0).coerceIn(0.0, 1.2)
        if (strength <= 0.0 || w <= 0 || h <= 0) {
            return stage
        }
        return try {
            skinRetouchStage(stage, w, h, strength, detailKeep)
        } catch (t: Throwable) {
            stage
        }
    }

    private fun skinRetouchStage(
        stage: IntArray,
        w: Int,
        h: Int,
        strength: Double,
        detailKeep: Double
    ): IntArray {
        val n = w * h
        // Skin weight (passport_tools.skin_weight: YCrCb
        // chroma cluster, feathered by distance).
        val skinW = FloatArray(n)
        val gray = FloatArray(n)
        for (i in 0 until n) {
            val px = stage[i]
            val r = ((px shr 16) and 0xFF).toDouble()
            val g = ((px shr 8) and 0xFF).toDouble()
            val b = (px and 0xFF).toDouble()
            val yy = 0.299 * r + 0.587 * g + 0.114 * b
            gray[i] = yy.toFloat()
            val cr = (r - yy) * 0.713 + 128.0
            val cb = (b - yy) * 0.564 + 128.0
            val dcb = (cb - 105.0) / 28.0
            val dcr = (cr - 155.0) / 24.0
            val d = kotlin.math.sqrt(dcb * dcb + dcr * dcr)
            var wgt = (1.15 - d).coerceIn(0.0, 1.0)
            if (yy <= 25.0) wgt *= 0.5
            skinW[i] = wgt.toFloat()
        }
        val skinBlur = gaussianBlurPlane(skinW, w, h, 2.0)
        // Skin-cluster face locate on a <=512-wide mask
        // (toolbox locate also downscales first): threshold,
        // 9x9 morph-close, connected components, keep the
        // largest plausible face blob. Rules measured on
        // the gate set: portraits pass, sunset/terrace
        // earth-tone fields reject (edge-touching / fill /
        // aspect).
        val locScale = min(1.0, 512.0 / w)
        val lw = max(1, (w * locScale).toInt())
        val lh = max(1, (h * locScale).toInt())
        var blob = BooleanArray(lw * lh)
        for (y in 0 until lh) {
            val sy = (y * h / lh).coerceIn(0, h - 1)
            for (x in 0 until lw) {
                val sx = (x * w / lw).coerceIn(0, w - 1)
                blob[y * lw + x] = skinBlur[sy * w + sx] > 0.45f
            }
        }
        blob = morphClose9(blob, lw, lh)
        val comp = largestFaceBlob(blob, lw, lh) ?: return stage
        // Blob -> face box (full-res): expand modestly; the
        // ellipse + forehead fade do the shaping, the skin
        // gate does the protecting.
        val bx = comp[0] / locScale
        val by = comp[1] / locScale
        val bw = comp[2] / locScale
        val bh = comp[3] / locScale
        val x0 = max(0.0, bx - 0.25 * bw)
        val x1 = min(w.toDouble(), bx + 1.25 * bw)
        val y0 = max(0.0, by - 0.55 * bh)
        val y1 = min(h.toDouble(), by + 1.0 * bh)
        if (x1 - x0 < 24 || y1 - y0 < 24) return stage
        val fw = x1 - x0
        val fh = y1 - y0
        val cx = bx + bw / 2

        // Face ellipse mask (face_fix_tools._face_mask,
        // feather 9 -> cv2 sigma 3.2, forehead fade reapplied
        // after blur so it cannot leak into the hat zone).
        val cy = y0 + 0.52 * fh
        val rx = max(4.0, fw * 0.54)
        val ry = max(4.0, fh * 0.52)
        val topLine = y0 + 0.16 * fh
        val faceMask = FloatArray(n)
        val fade = FloatArray(n)
        for (y in 0 until h) {
            val f = ((y - topLine) / max(1.0, 0.06 * fh))
                .coerceIn(0.0, 1.0)
            for (x in 0 until w) {
                val i = y * w + x
                fade[i] = f.toFloat()
                val dx = (x - cx) / rx
                val dy = (y - cy) / ry
                val d = dx * dx + dy * dy
                faceMask[i] =
                    ((1.15 - d).coerceIn(0.0, 1.0) * f).toFloat()
            }
        }
        val faceBlur = gaussianBlurPlane(faceMask, w, h, 3.2)
        for (i in 0 until n) {
            faceBlur[i] = (faceBlur[i] * fade[i])
                .coerceIn(0f, 1f)
        }

        // Gradient edge-protect (eyes/lips/nostrils/beard).
        val edgeRaw = FloatArray(n)
        for (y in 0 until h) {
            val ym = max(0, y - 1)
            val yp = min(h - 1, y + 1)
            for (x in 0 until w) {
                val xm = max(0, x - 1)
                val xp = min(w - 1, x + 1)
                val gx = (gray[ym * w + xp] + 2f * gray[y * w + xp] +
                    gray[yp * w + xp] - gray[ym * w + xm] -
                    2f * gray[y * w + xm] - gray[yp * w + xm])
                val gy = (gray[yp * w + xm] + 2f * gray[yp * w + x] +
                    gray[yp * w + xp] - gray[ym * w + xm] -
                    2f * gray[ym * w + x] - gray[ym * w + xp])
                val grad = kotlin.math.sqrt(
                    (gx * gx + gy * gy).toDouble()
                ) / 4.0
                edgeRaw[y * w + x] =
                    (1.0 - (grad - 18.0) / 40.0)
                        .coerceIn(0.0, 1.0).toFloat()
            }
        }
        val edge = gaussianBlurPlane(edgeRaw, w, h, 2.0)

        // Skin mask: ellipse x skin gate x edge.
        // Gate low enough that red blotches (skin weight
        // ~0.27 measured) stay inside — they are the target.
        val mask = FloatArray(n)
        for (i in 0 until n) {
            val gate = ((skinBlur[i] - 0.15) / 0.4)
                .coerceIn(0.0, 1.0)
            mask[i] = (faceBlur[i] * gate * edge[i])
                .toFloat().coerceIn(0f, 1f)
        }

        // RGB -> Lab (OpenCV scaling: L 0..255, a/b +128).
        val labL = FloatArray(n)
        val labA = FloatArray(n)
        val labB = FloatArray(n)
        for (i in 0 until n) {
            val px = stage[i]
            val lab = rgbToLab(
                (px shr 16) and 0xFF,
                (px shr 8) and 0xFF,
                px and 0xFF
            )
            labL[i] = lab[0]
            labA[i] = lab[1]
            labB[i] = lab[2]
        }
        // Frequency separation: pore detail vs tone base.
        val sd = max(0.8, fw / 70.0)
        val baseL = gaussianBlurPlane(labL, w, h, sd)
        val baseA = gaussianBlurPlane(labA, w, h, sd)
        val baseB = gaussianBlurPlane(labB, w, h, sd)
        // Tone radius slider 0.5 -> face_w/16 (toolbox).
        val r = max(3.0, fw / 16.0)
        val toneL = gaussianBlurPlane(baseL, w, h, r / 2)
        val toneA = gaussianBlurPlane(baseA, w, h, r / 2)
        val toneB = gaussianBlurPlane(baseB, w, h, r / 2)
        // Wider reference tone, masked blur (background/hair
        // must not bleed into the skin reference).
        val wgt = FloatArray(n)
        for (i in 0 until n) {
            val subjW = faceBlur[i] * 0.35f
            wgt[i] = max(mask[i], subjW)
        }
        val sig = r * 1.7
        val den = gaussianBlurPlane(wgt, w, h, sig)
        fun wideOf(tone: FloatArray): FloatArray {
            val num = FloatArray(n) { tone[it] * wgt[it] }
            val numBlur = gaussianBlurPlane(num, w, h, sig)
            return FloatArray(n) {
                numBlur[it] / max(den[it], 1e-3f)
            }
        }
        val wideL = wideOf(toneL)
        val wideA = wideOf(toneA)
        val wideB = wideOf(toneB)

        // Dodge & burn (L) + blotch (a/b) correction with
        // blemish outlier clamp; shine compression on L.
        val corrL = FloatArray(n)
        val corrA = FloatArray(n)
        val corrB = FloatArray(n)
        val compMask = FloatArray(n)
        val thr = doubleArrayOf(6.0, 3.5, 3.5)
        val coef = doubleArrayOf(0.55, 0.50, 0.50)
        for (i in 0 until n) {
            val devL = (toneL[i] - wideL[i]).toDouble()
            val devA = (toneA[i] - wideA[i]).toDouble()
            val devB = (toneB[i] - wideB[i]).toDouble()
            fun corrOf(dev: Double, c: Int): Double {
                val excess = kotlin.math.sign(dev) *
                    max(kotlin.math.abs(dev) - thr[c], 0.0)
                return (dev * coef[c] +
                    excess * (1.0 - coef[c])) * strength
            }
            var cL = corrOf(devL, 0)
            corrA[i] = corrOf(devA, 1).toFloat()
            corrB[i] = corrOf(devB, 2).toFloat()
            // Shine: bright + low chroma vs local tone, still
            // skin-like (shirt/eye-white guard).
            val da = labA[i] - 128f
            val db = labB[i] - 128f
            val chroma = kotlin.math.sqrt(
                (da * da + db * db).toDouble()
            )
            val shineW = ((devL - 9.0) / 16.0).coerceIn(0.0, 1.0) *
                (1.0 - (chroma - 13.0) / 16.0).coerceIn(0.0, 1.0)
            cL += strength * 0.6 * shineW * max(devL - 5.0, 0.0)
            corrL[i] = cL.toFloat()
            val shineGate = ((skinBlur[i] - 0.12) / 0.3)
                .coerceIn(0.0, 1.0)
            val shineZone = faceBlur[i] * edge[i] *
                shineGate.toFloat()
            compMask[i] = max(
                mask[i], (shineZone * shineW * 0.9).toFloat()
            ).coerceIn(0f, 1f)
        }
        // Mean-colour preservation over the skin mask.
        var wSum = 0.0
        var meanL = 0.0
        var meanA = 0.0
        var meanB = 0.0
        for (i in 0 until n) {
            val m = mask[i].toDouble()
            wSum += m
            meanL += corrL[i] * m
            meanA += corrA[i] * m
            meanB += corrB[i] * m
        }
        wSum = max(wSum, 1e-6)
        meanL /= wSum
        meanA /= wSum
        meanB /= wSum

        val out = IntArray(n)
        for (i in 0 until n) {
            val px = stage[i]
            val a = (px ushr 24) and 0xFF
            val m = compMask[i].toDouble()
            if (a == 0 || m <= 0.0) {
                out[i] = px
                continue
            }
            val outL = (baseL[i] - (corrL[i] - meanL)) +
                (labL[i] - baseL[i]) * detailKeep
            val outA = (baseA[i] - (corrA[i] - meanA)) +
                (labA[i] - baseA[i]) * detailKeep
            val outB = (baseB[i] - (corrB[i] - meanB)) +
                (labB[i] - baseB[i]) * detailKeep
            val rgb = labToRgb(
                outL.coerceIn(0.0, 255.0),
                outA.coerceIn(0.0, 255.0),
                outB.coerceIn(0.0, 255.0)
            )
            fun mix(shift: Int, corrected: Int): Int {
                val orig = (px shr shift) and 0xFF
                return (orig + (corrected - orig) * m)
                    .roundToInt().coerceIn(0, 255)
            }
            out[i] = (a shl 24) or (mix(16, rgb[0]) shl 16) or
                (mix(8, rgb[1]) shl 8) or mix(0, rgb[2])
        }
        return out
    }

    /** sRGB -> CIE Lab, OpenCV 8-bit scaling (L*255/100,
     *  a/b +128), D65. */
    private fun rgbToLab(r: Int, g: Int, b: Int): FloatArray {
        fun lin(v: Int): Double {
            val s = v / 255.0
            return if (s <= 0.04045) s / 12.92
            else Math.pow((s + 0.055) / 1.055, 2.4)
        }
        val rl = lin(r)
        val gl = lin(g)
        val bl = lin(b)
        val x = (rl * 0.4124564 + gl * 0.3575761 +
            bl * 0.1804375) / 0.95047
        val y = rl * 0.2126729 + gl * 0.7151522 + bl * 0.0721750
        val z = (rl * 0.0193339 + gl * 0.1191920 +
            bl * 0.9503041) / 1.08883
        fun f(t: Double): Double =
            if (t > 0.008856) Math.cbrt(t)
            else 7.787 * t + 16.0 / 116.0
        val fx = f(x)
        val fy = f(y)
        val fz = f(z)
        val l = 116.0 * fy - 16.0
        val a = 500.0 * (fx - fy)
        val bb = 200.0 * (fy - fz)
        return floatArrayOf(
            (l * 255.0 / 100.0).toFloat(),
            (a + 128.0).toFloat(),
            (bb + 128.0).toFloat()
        )
    }

    /** CIE Lab (OpenCV 8-bit scaling) -> sRGB 0..255. */
    private fun labToRgb(
        lScaled: Double,
        aScaled: Double,
        bScaled: Double
    ): IntArray {
        val l = lScaled * 100.0 / 255.0
        val a = aScaled - 128.0
        val b = bScaled - 128.0
        val fy = (l + 16.0) / 116.0
        val fx = fy + a / 500.0
        val fz = fy - b / 200.0
        fun inv(t: Double): Double {
            val t3 = t * t * t
            return if (t3 > 0.008856) t3
            else (t - 16.0 / 116.0) / 7.787
        }
        val x = inv(fx) * 0.95047
        val y = if (l > 7.9996) {
            val t = (l + 16.0) / 116.0
            t * t * t
        } else {
            l / 903.3
        }
        val z = inv(fz) * 1.08883
        val rl = x * 3.2404542 + y * -1.5371385 + z * -0.4985314
        val gl = x * -0.9692660 + y * 1.8760108 + z * 0.0415560
        val bl = x * 0.0556434 + y * -0.2040259 + z * 1.0572252
        fun enc(v: Double): Int {
            val s = if (v <= 0.0031308) 12.92 * v
            else 1.055 * Math.pow(max(v, 0.0), 1.0 / 2.4) - 0.055
            return (s * 255.0).roundToInt().coerceIn(0, 255)
        }
        return intArrayOf(enc(rl), enc(gl), enc(bl))
    }

    /** Clarity (+95): midtone local contrast, the photo
     *  compositor port of tools/clarity_tools.py
     *  _process_frame_bgr's clarity stage (sharpen stays a
     *  video-spatial tool). Rec.709 luma; broad Gaussian
     *  blur radius max(3, round(shortSide * 0.012)) with
     *  sigma radius/2 truncated at +-radius (the engine's
     *  cv2 ksize=2r+1), replicate borders; detail =
     *  luma - broad, gated by the midtone mask
     *  4*luma*(1-luma), scaled clarity*1.25, clamped to
     *  +-0.1765 and soft-limited by headroom; halo guard
     *  clamps the result to the local min/max of the source
     *  luma widened by 4% of the local range. The engine's
     *  ellipse guard window becomes a separable square of
     *  half-width round(2r*0.85) here — measured against
     *  the engine: step fringe 3.9% of the step (the
     *  engine's own bound), textured mean diff 0.035 LSB
     *  at clarity 1.0. Alpha-weighted throughout: the broad
     *  blur divides blur(luma*a) by blur(a) and the guard
     *  range ignores fully transparent pixels, so colour
     *  hiding under transparency never bleeds into visible
     *  pixels (measured 0 LSB); transparent pixels pass
     *  through untouched. Radius is scale-relative, so
     *  preview and export render the same edit. */
    private fun applyClarity(
        stage: IntArray,
        w: Int,
        h: Int,
        clarity: Double
    ): IntArray {
        val n = w * h
        val luma = FloatArray(n)
        val alpha = FloatArray(n)
        var allOpaque = true
        for (i in 0 until n) {
            val px = stage[i]
            val a = (px ushr 24) and 0xFF
            if (a != 0xFF) allOpaque = false
            alpha[i] = a / 255f
            luma[i] = (0.2126 * ((px shr 16) and 0xFF) +
                0.7152 * ((px shr 8) and 0xFF) +
                0.0722 * (px and 0xFF)).toFloat() / 255f
        }
        val r = max(3, (min(w, h) * 0.012).roundToInt())
        val broad: FloatArray = if (allOpaque) {
            clarityBlur(luma, w, h, r)
        } else {
            val num = FloatArray(n) { luma[it] * alpha[it] }
            val numBlur = clarityBlur(num, w, h, r)
            val denBlur = clarityBlur(alpha, w, h, r)
            FloatArray(n) {
                if (denBlur[it] > 1e-6f) {
                    numBlur[it] / denBlur[it]
                } else {
                    luma[it]
                }
            }
        }
        // Halo-guard range over visible pixels only:
        // transparent seeds sit at the far extreme so they
        // never widen a visible pixel's range.
        val win = max(2, (2.0 * r * 0.85).roundToInt())
        val minSrc = FloatArray(n) {
            if (alpha[it] > 0f) luma[it] else 1f
        }
        val maxSrc = FloatArray(n) {
            if (alpha[it] > 0f) luma[it] else 0f
        }
        val localMin = slidingExtreme(minSrc, w, h, win, true)
        val localMax = slidingExtreme(maxSrc, w, h, win, false)
        val out = IntArray(n)
        val gain = clarity * 1.25
        for (i in 0 until n) {
            val px = stage[i]
            val a = (px ushr 24) and 0xFF
            if (a == 0) {
                out[i] = px
                continue
            }
            val l = luma[i].toDouble()
            val detail = l - broad[i]
            var delta = detail * (4.0 * l * (1.0 - l)) * gain
            delta = delta.coerceIn(-0.1765, 0.1765)
            val headroom = (if (delta >= 0) 1.0 - l else l)
                .coerceIn(0.0, 1.0)
            delta *= 1.0 - (1.0 - headroom) * (1.0 - headroom)
            var cur = (l + delta).coerceIn(0.0, 1.0)
            val lo = localMin[i].toDouble()
            val hi = localMax[i].toDouble()
            val margin = 0.04 * (hi - lo)
            cur = cur.coerceIn(lo - margin, hi + margin)
            val red = ((px shr 16) and 0xFF) / 255.0
            val green = ((px shr 8) and 0xFF) / 255.0
            val blue = (px and 0xFF) / 255.0
            val outR: Double
            val outG: Double
            val outB: Double
            if (l > 1e-5) {
                val ratio = cur / max(l, 1e-5)
                outR = red * ratio
                outG = green * ratio
                outB = blue * ratio
            } else {
                val diff = cur - l
                outR = red + diff
                outG = green + diff
                outB = blue + diff
            }
            out[i] = (a shl 24) or
                ((outR.coerceIn(0.0, 1.0) * 255.0).roundToInt()
                    shl 16) or
                ((outG.coerceIn(0.0, 1.0) * 255.0).roundToInt()
                    shl 8) or
                (outB.coerceIn(0.0, 1.0) * 255.0).roundToInt()
        }
        return out
    }

    /** Separable Gaussian blur with the clarity engine's
     *  kernel: radius r, sigma r/2, truncated at +-r,
     *  replicate borders (cv2.GaussianBlur ksize=2r+1,
     *  BORDER_REPLICATE). No output clamp — the caller
     *  divides alpha-weighted planes. */
    private fun clarityBlur(
        src: FloatArray,
        w: Int,
        h: Int,
        r: Int
    ): FloatArray {
        val sigma = max(0.3, r * 0.5)
        val kernel = DoubleArray(2 * r + 1)
        var kSum = 0.0
        for (i in kernel.indices) {
            val x = (i - r).toDouble()
            kernel[i] = Math.exp(-(x * x) / (2.0 * sigma * sigma))
            kSum += kernel[i]
        }
        for (i in kernel.indices) kernel[i] /= kSum
        val tmp = FloatArray(src.size)
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                var accV = 0.0
                for (k in kernel.indices) {
                    val sx = (x + k - r).coerceIn(0, w - 1)
                    accV += kernel[k] * src[row + sx]
                }
                tmp[row + x] = accV.toFloat()
            }
        }
        val out = FloatArray(src.size)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var accV = 0.0
                for (k in kernel.indices) {
                    val sy = (y + k - r).coerceIn(0, h - 1)
                    accV += kernel[k] * tmp[sy * w + x]
                }
                out[y * w + x] = accV.toFloat()
            }
        }
        return out
    }

    /** Separable sliding-window min (or max) over a square
     *  window of half-width [win], replicate borders —
     *  monotone-deque, O(1) per pixel at any radius. */
    private fun slidingExtreme(
        src: FloatArray,
        w: Int,
        h: Int,
        win: Int,
        isMin: Boolean
    ): FloatArray {
        fun better(a: Float, b: Float): Boolean =
            if (isMin) a <= b else a >= b
        val tmp = FloatArray(src.size)
        val deque = IntArray(max(w, h) + 2 * win + 2)
        for (y in 0 until h) {
            val row = y * w
            var head = 0
            var tail = 0
            for (x in -win until w + win) {
                val cx = x.coerceIn(0, w - 1)
                val v = src[row + cx]
                while (tail > head &&
                    better(v, src[row + deque[tail - 1]
                        .coerceIn(0, w - 1)])
                ) {
                    tail--
                }
                deque[tail++] = x
                if (deque[head] < x - 2 * win) head++
                if (x >= win) {
                    tmp[row + x - win] =
                        src[row + deque[head].coerceIn(0, w - 1)]
                }
            }
        }
        val out = FloatArray(src.size)
        for (x in 0 until w) {
            var head = 0
            var tail = 0
            for (y in -win until h + win) {
                val cy = y.coerceIn(0, h - 1)
                val v = tmp[cy * w + x]
                while (tail > head &&
                    better(v, tmp[deque[tail - 1]
                        .coerceIn(0, h - 1) * w + x])
                ) {
                    tail--
                }
                deque[tail++] = y
                if (deque[head] < y - 2 * win) head++
                if (y >= win) {
                    out[(y - win) * w + x] =
                        tmp[deque[head].coerceIn(0, h - 1) * w + x]
                }
            }
        }
        return out
    }

    /** Background Eraser (+95): solid-colour background
     *  removal with partial-alpha recovery, the photo
     *  compositor port of tools/bg_eraser_tools.py
     *  erase_background. Background colour = median of the
     *  four corner patches (6% of the short side) or of a
     *  patch at the tapped sample point. Per pixel: ray-exit
     *  alpha 1/scale where scale is the smallest s >= 1
     *  putting B + s*(C-B) on the RGB cube surface, faded by
     *  the tolerance ramp (smoothstep over colour distance,
     *  full at 0.02 + 0.30*tolerance), opaque snap at 0.85,
     *  foreground un-blended F = (C - (1-a)B)/a so glass
     *  keeps its own colour. Contiguous mode erases only
     *  the border-connected background (8-connected flood,
     *  the engine's 3x3 dilation growth); an enclosed
     *  background-coloured hole stays opaque. Recovered
     *  alpha multiplies the stage alpha. Measured against
     *  the engine on a synthetic scene (opaque disc, 40%
     *  glass, enclosed hole): 0 LSB max diff in both modes
     *  and with a sample point. */
    private fun applyBgErase(
        stage: IntArray,
        w: Int,
        h: Int,
        spec: Map<String, Any?>
    ): IntArray {
        fun d(key: String, fallback: Double): Double =
            (spec[key] as? Number)?.toDouble() ?: fallback
        val tolerance = d("tolerance", 0.5).coerceIn(0.05, 1.0)
        val contiguous = spec["contiguous"] == true
        val feather = d("feather", 0.0).coerceIn(0.0, 1.0)
        val sampleX = (spec["sampleX"] as? Number)?.toDouble()
        val sampleY = (spec["sampleY"] as? Number)?.toDouble()
        // Background colour sampling (median, engine parity).
        val patch = max(2, (min(w, h) * 0.06).roundToInt())
        val samples = ArrayList<Int>()
        if (sampleX != null && sampleY != null) {
            val cx = (sampleX.coerceIn(0.0, 1.0) * (w - 1))
                .roundToInt()
            val cy = (sampleY.coerceIn(0.0, 1.0) * (h - 1))
                .roundToInt()
            val pp = max(2, patch / 2)
            for (y in max(0, cy - pp) until min(h, cy + pp + 1)) {
                for (x in max(0, cx - pp) until min(w, cx + pp + 1)) {
                    samples.add(stage[y * w + x])
                }
            }
        } else {
            for (y in 0 until patch) {
                for (x in 0 until patch) {
                    samples.add(stage[y * w + x])
                    samples.add(stage[y * w + (w - 1 - x)])
                    samples.add(stage[(h - 1 - y) * w + x])
                    samples.add(stage[(h - 1 - y) * w + (w - 1 - x)])
                }
            }
        }
        fun medianChannel(shift: Int): Double {
            val vals = IntArray(samples.size) {
                (samples[it] shr shift) and 0xFF
            }
            vals.sort()
            val mid = vals.size / 2
            return if (vals.size % 2 == 1) {
                vals[mid] / 255.0
            } else {
                (vals[mid - 1] + vals[mid]) / 2.0 / 255.0
            }
        }
        val bgR = medianChannel(16)
        val bgG = medianChannel(8)
        val bgB = medianChannel(0)
        val n = w * h
        val alpha = FloatArray(n)
        val snapped = BooleanArray(n)
        val dist = FloatArray(n)
        val dFull = 0.02 + 0.30 * tolerance
        for (i in 0 until n) {
            val px = stage[i]
            val dr = ((px shr 16) and 0xFF) / 255.0 - bgR
            val dg = ((px shr 8) and 0xFF) / 255.0 - bgG
            val db = (px and 0xFF) / 255.0 - bgB
            val distance = Math.sqrt(dr * dr + dg * dg + db * db)
            dist[i] = distance.toFloat()
            var scale = Double.POSITIVE_INFINITY
            fun ray(diff: Double, bg: Double) {
                if (diff > 1e-9) {
                    scale = min(scale, (1.0 - bg) / diff)
                } else if (diff < -1e-9) {
                    scale = min(scale, (0.0 - bg) / diff)
                }
            }
            ray(dr, bgR); ray(dg, bgG); ray(db, bgB)
            if (!scale.isFinite()) scale = 1.0
            scale = max(scale, 1.0)
            val t = ((distance - 0.004) /
                max(dFull - 0.004, 1e-6)).coerceIn(0.0, 1.0)
            val ramp = t * t * (3.0 - 2.0 * t)
            var a = (1.0 / scale) * ramp
            if (a >= 0.85) {
                a = 1.0
                snapped[i] = true
            }
            alpha[i] = a.toFloat()
        }
        if (contiguous) {
            // Border-connected background only: 8-connected
            // flood from the frame edge through bg-like pixels.
            val connected = BooleanArray(n)
            val stack = IntArray(n)
            var sp = 0
            fun seed(i: Int) {
                if (!connected[i] && dist[i] <= dFull) {
                    connected[i] = true
                    stack[sp++] = i
                }
            }
            for (x in 0 until w) {
                seed(x)
                seed((h - 1) * w + x)
            }
            for (y in 0 until h) {
                seed(y * w)
                seed(y * w + w - 1)
            }
            while (sp > 0) {
                val i = stack[--sp]
                val x = i % w
                val y = i / w
                for (dy in -1..1) {
                    for (dx in -1..1) {
                        if (dx == 0 && dy == 0) continue
                        val nx = x + dx
                        val ny = y + dy
                        if (nx in 0 until w && ny in 0 until h) {
                            seed(ny * w + nx)
                        }
                    }
                }
            }
            for (i in 0 until n) {
                if (!connected[i]) {
                    alpha[i] = 1f
                    snapped[i] = true
                }
            }
        }
        for (i in 0 until n) {
            if (alpha[i] < 0.02f) alpha[i] = 0f
        }
        var alphaOut = alpha
        val sigma = feather * 0.01 * min(w, h)
        if (sigma > 0.05) {
            alphaOut = gaussianBlurMask(alpha, w, h, sigma)
        }
        val out = IntArray(n)
        for (i in 0 until n) {
            val px = stage[i]
            val aIn = ((px ushr 24) and 0xFF) / 255.0
            var a = alpha[i].toDouble()
            val red = ((px shr 16) and 0xFF) / 255.0
            val green = ((px shr 8) and 0xFF) / 255.0
            val blue = (px and 0xFF) / 255.0
            var fgR = red
            var fgG = green
            var fgB = blue
            if (a >= 0.02 && !snapped[i]) {
                fgR = ((red - (1.0 - a) * bgR) / a)
                    .coerceIn(0.0, 1.0)
                fgG = ((green - (1.0 - a) * bgG) / a)
                    .coerceIn(0.0, 1.0)
                fgB = ((blue - (1.0 - a) * bgB) / a)
                    .coerceIn(0.0, 1.0)
            }
            if (a < 0.02) a = 0.0
            val aFinal = (alphaOut[i].toDouble()
                .coerceIn(0.0, 1.0) * aIn)
            out[i] = ((aFinal * 255.0).roundToInt()
                .coerceIn(0, 255) shl 24) or
                ((fgR * 255.0).roundToInt() shl 16) or
                ((fgG * 255.0).roundToInt() shl 8) or
                (fgB * 255.0).roundToInt()
        }
        return out
    }

    /** Separable Gaussian blur of the matte, replicate borders
     *  (cv2.GaussianBlur BORDER_REPLICATE parity), kernel
     *  radius ceil(3*sigma) like OpenCV's auto kernel. */
    private fun gaussianBlurMask(
        src: FloatArray,
        w: Int,
        h: Int,
        sigma: Double
    ): FloatArray {
        val radius = max(1, kotlin.math.ceil(3.0 * sigma).toInt())
        val kernel = DoubleArray(2 * radius + 1)
        var kSum = 0.0
        for (i in kernel.indices) {
            val x = (i - radius).toDouble()
            kernel[i] = Math.exp(-(x * x) / (2.0 * sigma * sigma))
            kSum += kernel[i]
        }
        for (i in kernel.indices) kernel[i] /= kSum
        val tmp = FloatArray(src.size)
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                var accV = 0.0
                for (k in kernel.indices) {
                    val sx = (x + k - radius).coerceIn(0, w - 1)
                    accV += kernel[k] * src[row + sx]
                }
                tmp[row + x] = accV.toFloat()
            }
        }
        val out = FloatArray(src.size)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var accV = 0.0
                for (k in kernel.indices) {
                    val sy = (y + k - radius).coerceIn(0, h - 1)
                    accV += kernel[k] * tmp[sy * w + x]
                }
                out[y * w + x] =
                    accV.toFloat().coerceIn(0f, 1f)
            }
        }
        return out
    }

    /** Draws one bitmap (or 1x1 solid) layer over [acc] with
     *  its transform, opacity, blend mode and mask. */
    private fun applyBitmapLayer(
        acc: IntArray,
        w: Int,
        h: Int,
        src: IntArray,
        srcW: Int,
        srcH: Int,
        layer: Map<String, Any?>,
        isSolid: Boolean
    ) {
        val opacity = ((layer["opacity"] as? Number)?.toDouble()
            ?: 1.0).coerceIn(0.0, 1.0)
        if (opacity <= 0.0) return
        val blend = layer["blendMode"] as? String ?: "normal"
        // The mask: grayscale PNG, alpha = reveal; scaled to
        // the canvas once per layer.
        var mask: FloatArray? = null
        val maskPath = layer["maskPath"] as? String
        if (maskPath != null) {
            mask = loadMask(maskPath, w, h)
        }
        val maskInverted = layer["maskInverted"] as? Boolean ?: false
        val blendIf = parseBlendIf(layer)
        if (isSolid) {
            compositeRect(
                acc, w, h, src, srcW, srcH,
                0, 0, w - 1, h - 1,
                identity = true,
                opacity = opacity, blend = blend,
                mask = mask, maskInverted = maskInverted,
                blendIf = blendIf
            )
            return
        }
        val cx = (layer["cx"] as? Number)?.toDouble() ?: 0.5
        val cy = (layer["cy"] as? Number)?.toDouble() ?: 0.5
        val widthFrac = (layer["widthFrac"] as? Number)?.toDouble()
            ?: 1.0
        val rotationDeg = (layer["rotationDeg"] as? Number)
            ?.toDouble() ?: 0.0
        val flipH = layer["flipH"] as? Boolean ?: false
        val flipV = layer["flipV"] as? Boolean ?: false
        val drawW = widthFrac * w
        val drawH = drawW * srcH / srcW
        if (drawW < 1 || drawH < 1) return
        val centerX = cx * w
        val centerY = cy * h
        val rad = Math.toRadians(rotationDeg)
        val cos = kotlin.math.cos(rad)
        val sin = kotlin.math.sin(rad)
        // The rotated rect's AABB, clipped to the canvas.
        val hw = drawW / 2
        val hh = drawH / 2
        var minX = Double.MAX_VALUE
        var minY = Double.MAX_VALUE
        var maxX = -Double.MAX_VALUE
        var maxY = -Double.MAX_VALUE
        for (sx in doubleArrayOf(-hw, hw)) {
            for (sy in doubleArrayOf(-hh, hh)) {
                val rx = centerX + sx * cos - sy * sin
                val ry = centerY + sx * sin + sy * cos
                if (rx < minX) minX = rx
                if (ry < minY) minY = ry
                if (rx > maxX) maxX = rx
                if (ry > maxY) maxY = ry
            }
        }
        val x0 = max(0, kotlin.math.floor(minX).toInt())
        val y0 = max(0, kotlin.math.floor(minY).toInt())
        val x1 = min(w - 1, kotlin.math.ceil(maxX).toInt())
        val y1 = min(h - 1, kotlin.math.ceil(maxY).toInt())
        if (x1 < x0 || y1 < y0) return
        val autoBlend = parseAutoBlend(layer)
        if (autoBlend != null) {
            applyAutoBlendLayer(
                acc, w, h, src, srcW, srcH,
                x0, y0, x1, y1,
                centerX, centerY, cos, sin, drawW, drawH,
                flipH, flipV, opacity, blend,
                mask, maskInverted, blendIf, autoBlend
            )
        } else {
            compositeRect(
                acc, w, h, src, srcW, srcH,
                x0, y0, x1, y1,
                identity = false,
                centerX = centerX, centerY = centerY,
                cos = cos, sin = sin,
                drawW = drawW, drawH = drawH,
                flipH = flipH, flipV = flipV,
                opacity = opacity, blend = blend,
                mask = mask, maskInverted = maskInverted,
                blendIf = blendIf
            )
        }
    }

    /** Parses a layer's Auto-Blend map (+88) into
     *  [strength, feather, toneMatch], or null when absent or
     *  strength 0 — null keeps untouched layers on the plain
     *  compositeRect path, bit-exact. */
    private fun parseAutoBlend(
        layer: Map<String, Any?>
    ): DoubleArray? {
        @Suppress("UNCHECKED_CAST")
        val map = layer["autoBlend"] as? Map<String, Any?>
            ?: return null
        fun d(key: String, fallback: Double): Double =
            ((map[key] as? Number)?.toDouble() ?: fallback)
                .coerceIn(0.0, 1.0)
        val values = doubleArrayOf(
            d("strength", 1.0),
            d("feather", 0.35),
            d("toneMatch", 1.0)
        )
        return if (values[0] <= 0.0) null else values
    }

    /** Chamfer distance (px) to the nearest false pixel of
     *  [binary] (0 on false pixels) — tools/blend_tools.py's
     *  _chamfer_dt, same 1/sqrt(2) two-pass neighbour order. */
    private fun blendChamferDt(
        binary: BooleanArray,
        w: Int,
        h: Int
    ): FloatArray {
        val inf = 1e9f
        val diag = kotlin.math.sqrt(2.0).toFloat()
        val d = FloatArray(w * h) { i -> if (binary[i]) inf else 0f }
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                var best = d[row + x]
                if (y > 0) {
                    val up = row - w + x
                    best = min(best, d[up] + 1f)
                    if (x > 0) best = min(best, d[up - 1] + diag)
                    if (x < w - 1) best = min(best, d[up + 1] + diag)
                }
                if (x > 0) best = min(best, d[row + x - 1] + 1f)
                d[row + x] = best
            }
        }
        for (y in h - 1 downTo 0) {
            val row = y * w
            for (x in w - 1 downTo 0) {
                var best = d[row + x]
                if (y < h - 1) {
                    val down = row + w + x
                    best = min(best, d[down] + 1f)
                    if (x > 0) best = min(best, d[down - 1] + diag)
                    if (x < w - 1) {
                        best = min(best, d[down + 1] + diag)
                    }
                }
                if (x < w - 1) best = min(best, d[row + x + 1] + 1f)
                d[row + x] = best
            }
        }
        return d
    }

    /** Signed distance (px) to the coverage boundary:
     *  positive inside, negative outside, boundary pixel
     *  centres at +/-0.5. The shape is coverage > peak/2 (a
     *  selection painted at reduced strength still has a
     *  shape); the rect edge counts as outside.
     *  blend_math.dart / blend_tools.py twin. */
    private fun blendSignedDistance(
        coverage: FloatArray,
        w: Int,
        h: Int,
        peak: Double
    ): FloatArray {
        val threshold = 0.5 * peak
        val pw = w + 2
        val ph = h + 2
        val shape = BooleanArray(pw * ph)
        val inverse = BooleanArray(pw * ph) { true }
        for (y in 0 until h) {
            for (x in 0 until w) {
                val inside = coverage[y * w + x] > threshold
                shape[(y + 1) * pw + x + 1] = inside
                inverse[(y + 1) * pw + x + 1] = !inside
            }
        }
        val insideD = blendChamferDt(shape, pw, ph)
        val outsideD = blendChamferDt(inverse, pw, ph)
        val out = FloatArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                val pi = (y + 1) * pw + x + 1
                out[y * w + x] = if (shape[pi]) {
                    insideD[pi] - 0.5f
                } else {
                    -(outsideD[pi] - 0.5f)
                }
            }
        }
        return out
    }

    /** Separable Gaussian blur of a double plane, replicate
     *  borders — blend_tools.py's gaussian_blur. */
    private fun blendGaussianBlur(
        src: DoubleArray,
        w: Int,
        h: Int,
        sigma: Double
    ): DoubleArray {
        if (sigma <= 0.0) return src.copyOf()
        val radius = max(1, kotlin.math.ceil(3.0 * sigma).toInt())
        val kernel = DoubleArray(2 * radius + 1)
        var kSum = 0.0
        for (i in -radius..radius) {
            val v = kotlin.math.exp(
                -(i * i).toDouble() / (2.0 * sigma * sigma)
            )
            kernel[i + radius] = v
            kSum += v
        }
        for (i in kernel.indices) kernel[i] /= kSum
        val tmp = DoubleArray(w * h)
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                var acc = 0.0
                for (k in -radius..radius) {
                    val sx = (x + k).coerceIn(0, w - 1)
                    acc += kernel[k + radius] * src[row + sx]
                }
                tmp[row + x] = acc
            }
        }
        val out = DoubleArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var acc = 0.0
                for (k in -radius..radius) {
                    val sy = (y + k).coerceIn(0, h - 1)
                    acc += kernel[k + radius] * tmp[sy * w + x]
                }
                out[y * w + x] = acc
            }
        }
        return out
    }

    /** Auto-Blend (+88) for an image layer: Photoshop's
     *  Auto-Blend Layers for a pasted face/lips layer.
     *  (a) Seam: the layer's coverage (source alpha x mask
     *  reveal) is feathered by its signed distance field —
     *  a smoothstep ramp across +/- featherPx following the
     *  mask shape, not a fixed blur. (b) Tone: in a ring
     *  around the boundary the accumulated stack below and
     *  the source are both known, so their difference there
     *  is the tone error; that difference is spread over the
     *  region by normalized convolution (Gaussian-weighted
     *  average of the ring samples, multi-scale downsample
     *  by round(sigma/6)) and added to the source, gated by
     *  the same feather ramp. At the boundary the corrected
     *  source meets the base; inside, the correction is
     *  smooth so the source's detail survives. The measured
     *  equivalent of gradient-domain blending that ports
     *  identically — tools/blend_tools.py auto_blend,
     *  method "boundary". Runs over the layer's rect
     *  expanded past the feather/ring, in this same
     *  per-pixel pass, so preview and export agree. Opacity,
     *  blend mode and Blend If keep their usual meaning
     *  (Blend If's This Layer reads the corrected colour).
     *  Outside the feather band nothing is written. */
    private fun applyAutoBlendLayer(
        acc: IntArray,
        w: Int,
        h: Int,
        src: IntArray,
        srcW: Int,
        srcH: Int,
        rectX0: Int,
        rectY0: Int,
        rectX1: Int,
        rectY1: Int,
        centerX: Double,
        centerY: Double,
        cos: Double,
        sin: Double,
        drawW: Double,
        drawH: Double,
        flipH: Boolean,
        flipV: Boolean,
        opacity: Double,
        blend: String,
        mask: FloatArray?,
        maskInverted: Boolean,
        blendIf: DoubleArray?,
        autoBlend: DoubleArray
    ) {
        val strength = autoBlend[0]
        val toneMatch = autoBlend[2]
        val shortSide = min(w, h).toDouble()
        val featherPx = autoBlend[1] * 0.03 * shortSide
        val ring = (0.02 * shortSide).coerceIn(4.0, 24.0)
        val sigma = (0.06 * shortSide).coerceIn(8.0, 80.0)
        val expand = kotlin.math.ceil(
            max(featherPx, 2.0 * ring)
        ).toInt() + 1
        val x0 = max(0, rectX0 - expand)
        val x1 = min(w - 1, rectX1 + expand)
        val y0 = max(0, rectY0 - expand)
        val y1 = min(h - 1, rectY1 + expand)
        if (x1 < x0 || y1 < y0) return
        val rw = x1 - x0 + 1
        val rh = y1 - y0 + 1

        // Sample the source at a canvas pixel: packed ARGB
        // with the colour clamped to the source edge (so the
        // feather can expand past the rect with edge colour)
        // and alpha 0 outside the source rect.
        fun sample(x: Int, y: Int): Int {
            val dx = x + 0.5 - centerX
            val dy = y + 0.5 - centerY
            val lx = dx * cos + dy * sin
            val ly = -dx * sin + dy * cos
            var u = lx / drawW + 0.5
            var v = ly / drawH + 0.5
            if (flipH) u = 1.0 - u
            if (flipV) v = 1.0 - v
            val px = bilinear(
                src, srcW, srcH,
                u.coerceIn(0.0, 1.0) * srcW - 0.5,
                v.coerceIn(0.0, 1.0) * srcH - 0.5
            )
            return if (u < 0.0 || u >= 1.0 || v < 0.0 || v >= 1.0) {
                px and 0x00FFFFFF
            } else {
                px
            }
        }

        fun reveal(x: Int, y: Int): Double {
            if (mask == null) return 1.0
            val a = mask[y * w + x].toDouble()
            return if (maskInverted) 1.0 - a else a
        }

        val coverage = FloatArray(rw * rh)
        var peak = 0.0
        for (y in y0..y1) {
            for (x in x0..x1) {
                val cov = (((sample(x, y) ushr 24) and 0xFF) / 255.0) *
                    reveal(x, y)
                coverage[(y - y0) * rw + (x - x0)] = cov.toFloat()
                if (cov > peak) peak = cov
            }
        }
        if (peak <= 0.0) return
        val dist = blendSignedDistance(coverage, rw, rh, peak)

        // Boundary tone field by normalized convolution at
        // reduced scale: accumulate ring-weighted (base -
        // source) and weights into factor-sized blocks, blur
        // both, divide. Ring samples are weighted by the
        // backdrop alpha too, so a transparent backdrop
        // contributes no tone opinion.
        val factor = max(1, kotlin.math.round(sigma / 6.0).toInt())
        val sw = (rw + factor - 1) / factor
        val sh = (rh + factor - 1) / factor
        val smallV = Array(3) { DoubleArray(sw * sh) }
        val smallW = DoubleArray(sw * sh)
        val smallCount = DoubleArray(sw * sh)
        if (toneMatch > 0.0) {
            for (y in y0..y1) {
                for (x in x0..x1) {
                    val ri = (y - y0) * rw + (x - x0)
                    val si = ((y - y0) / factor) * sw + ((x - x0) / factor)
                    smallCount[si] += 1.0
                    val d = dist[ri].toDouble()
                    val dstPx = acc[y * w + x]
                    val dstA = ((dstPx ushr 24) and 0xFF) / 255.0
                    val weight = kotlin.math.exp(
                        -(d / ring) * (d / ring)
                    ) * dstA
                    if (weight <= 1e-9) continue
                    val srcPx = sample(x, y)
                    smallW[si] += weight
                    for (c in 0..2) {
                        val shift = 16 - 8 * c
                        val diff = ((dstPx shr shift) and 0xFF) -
                            ((srcPx shr shift) and 0xFF)
                        smallV[c][si] += weight * diff
                    }
                }
            }
            for (i in 0 until sw * sh) {
                val count = max(smallCount[i], 1.0)
                smallW[i] /= count
                for (c in 0..2) smallV[c][i] /= count
            }
        }
        val smallSigma = sigma / factor
        val blurredW = blendGaussianBlur(smallW, sw, sh, smallSigma)
        val field = Array(3) { c ->
            val blurred = blendGaussianBlur(
                smallV[c], sw, sh, smallSigma
            )
            DoubleArray(sw * sh) { i ->
                blurred[i] / max(blurredW[i], 1e-9)
            }
        }

        fun fieldAt(c: Int, x: Int, y: Int): Double {
            val fx = (x - x0 + 0.5) / factor - 0.5
            val fy = (y - y0 + 0.5) / factor - 0.5
            val ix = kotlin.math.floor(fx).toInt()
            val iy = kotlin.math.floor(fy).toInt()
            val tx = fx - ix
            val ty = fy - iy
            fun at(xx: Int, yy: Int): Double = field[c][
                yy.coerceIn(0, sh - 1) * sw + xx.coerceIn(0, sw - 1)
            ]
            val top = at(ix, iy) * (1.0 - tx) + at(ix + 1, iy) * tx
            val bottom = at(ix, iy + 1) * (1.0 - tx) +
                at(ix + 1, iy + 1) * tx
            return top * (1.0 - ty) + bottom * ty
        }

        for (y in y0..y1) {
            for (x in x0..x1) {
                val ri = (y - y0) * rw + (x - x0)
                val cov = coverage[ri].toDouble()
                val d = dist[ri].toDouble()
                val gate = if (featherPx > 0.0) {
                    qualifierSmoothstep(
                        (d + featherPx) / (2.0 * featherPx)
                    )
                } else if (d > 0.0) {
                    1.0
                } else {
                    0.0
                }
                val shape = if (cov > 0.5 * peak) 1.0 else 0.0
                val covFinal = (cov + strength * peak * (gate - shape))
                    .coerceIn(0.0, peak)
                var alpha = covFinal * opacity
                if (alpha <= 0.0) continue
                val srcPx = sample(x, y)
                val corr = IntArray(3)
                for (c in 0..2) {
                    val shift = 16 - 8 * c
                    val base = ((srcPx shr shift) and 0xFF).toDouble()
                    val fixed = base + strength * toneMatch * gate *
                        fieldAt(c, x, y)
                    corr[c] = kotlin.math.round(fixed)
                        .toInt().coerceIn(0, 255)
                }
                val corrected = (0xFF shl 24) or
                    (corr[0] shl 16) or (corr[1] shl 8) or corr[2]
                if (blendIf != null) {
                    alpha *= blendIfWeight(
                        blendIf, lumaOf(corrected), lumaOf(acc[y * w + x])
                    )
                    if (alpha <= 0.0) continue
                }
                acc[y * w + x] = blendOver(
                    acc[y * w + x], corrected, alpha, blend
                )
            }
        }
    }

    private fun loadMask(
        path: String,
        w: Int,
        h: Int
    ): FloatArray? {
        val bmp = try {
            BitmapFactory.decodeFile(path)
        } catch (e: Exception) {
            null
        } ?: return null
        val scaled = if (bmp.width == w && bmp.height == h) {
            bmp
        } else {
            Bitmap.createScaledBitmap(bmp, w, h, true)
        }
        val pixels = IntArray(w * h)
        scaled.getPixels(pixels, 0, w, 0, 0, w, h)
        if (scaled !== bmp) scaled.recycle()
        bmp.recycle()
        return FloatArray(w * h) { i ->
            ((pixels[i] ushr 24) and 0xFF) / 255f
        }
    }

    /** The per-pixel heart: for each canvas pixel in the rect,
     *  inverse-map into the source, bilinear-sample it, and
     *  blend + source-over it onto the accumulator. */
    @Suppress("LongParameterList")
    private fun compositeRect(
        acc: IntArray,
        w: Int,
        h: Int,
        src: IntArray,
        srcW: Int,
        srcH: Int,
        x0: Int,
        y0: Int,
        x1: Int,
        y1: Int,
        identity: Boolean,
        centerX: Double = 0.0,
        centerY: Double = 0.0,
        cos: Double = 1.0,
        sin: Double = 0.0,
        drawW: Double = 1.0,
        drawH: Double = 1.0,
        flipH: Boolean = false,
        flipV: Boolean = false,
        opacity: Double,
        blend: String,
        mask: FloatArray?,
        maskInverted: Boolean,
        blendIf: DoubleArray? = null
    ) {
        for (y in y0..y1) {
            val rowAcc = y * w
            for (x in x0..x1) {
                val sample: Int = if (identity) {
                    src[0]
                } else {
                    // Canvas -> layer-local (unrotate) -> source.
                    val dx = x + 0.5 - centerX
                    val dy = y + 0.5 - centerY
                    val lx = dx * cos + dy * sin
                    val ly = -dx * sin + dy * cos
                    var u = lx / drawW + 0.5
                    var v = ly / drawH + 0.5
                    if (flipH) u = 1.0 - u
                    if (flipV) v = 1.0 - v
                    if (u < 0.0 || u >= 1.0 || v < 0.0 || v >= 1.0) {
                        continue
                    }
                    bilinear(src, srcW, srcH,
                        u * srcW - 0.5, v * srcH - 0.5)
                }
                var srcA = ((sample ushr 24) and 0xFF) / 255.0
                if (srcA <= 0.0) continue
                srcA *= opacity
                if (mask != null) {
                    var m = mask[rowAcc + x].toDouble()
                    if (maskInverted) m = 1.0 - m
                    srcA *= m
                    if (srcA <= 0.0) continue
                }
                val idx = rowAcc + x
                if (blendIf != null) {
                    // Blend If (+86): This Layer gates on the
                    // source pixel's luma, Underlying on the
                    // accumulated backdrop's.
                    srcA *= blendIfWeight(
                        blendIf, lumaOf(sample), lumaOf(acc[idx])
                    )
                    if (srcA <= 0.0) continue
                }
                acc[idx] = blendOver(acc[idx], sample, srcA, blend)
            }
        }
    }

    /** Bilinear sample of a packed-ARGB pixel array at the
     *  fractional position (fx, fy), in pixel-centre coords. */
    private fun bilinear(
        src: IntArray,
        srcW: Int,
        srcH: Int,
        fx: Double,
        fy: Double
    ): Int {
        val x0 = kotlin.math.floor(fx).toInt().coerceIn(0, srcW - 1)
        val y0 = kotlin.math.floor(fy).toInt().coerceIn(0, srcH - 1)
        val x1 = min(srcW - 1, x0 + 1)
        val y1 = min(srcH - 1, y0 + 1)
        val tx = (fx - kotlin.math.floor(fx)).coerceIn(0.0, 1.0)
        val ty = (fy - kotlin.math.floor(fy)).coerceIn(0.0, 1.0)
        fun ch(px: Int, shift: Int) = ((px shr shift) and 0xFF).toDouble()
        fun mix(shift: Int): Int {
            val c00 = ch(src[y0 * srcW + x0], shift)
            val c10 = ch(src[y0 * srcW + x1], shift)
            val c01 = ch(src[y1 * srcW + x0], shift)
            val c11 = ch(src[y1 * srcW + x1], shift)
            val top = c00 * (1 - tx) + c10 * tx
            val bot = c01 * (1 - tx) + c11 * tx
            return (top * (1 - ty) + bot * ty).roundToInt()
                .coerceIn(0, 255)
        }
        return (mix(24) shl 24) or (mix(16) shl 16) or
            (mix(8) shl 8) or mix(0)
    }

    /** W3C blend + source-over of [srcPx] at effective alpha
     *  [srcA] over the backdrop pixel [dstPx]. */
    private fun blendOver(
        dstPx: Int,
        srcPx: Int,
        srcA: Double,
        blend: String
    ): Int {
        val dstA = ((dstPx ushr 24) and 0xFF) / 255.0
        val outA = srcA + dstA * (1 - srcA)
        if (outA <= 0.0) return 0
        fun blendChannel(cb: Double, cs: Double): Double {
            return when (blend) {
                "multiply" -> cb * cs
                "screen" -> 1 - (1 - cb) * (1 - cs)
                "overlay" -> if (cb <= 0.5) {
                    2 * cb * cs
                } else {
                    1 - 2 * (1 - cb) * (1 - cs)
                }
                "soft-light" -> {
                    // W3C soft-light: D(cb) is the curve below.
                    val d = if (cb <= 0.25) {
                        ((16 * cb - 12) * cb + 4) * cb
                    } else {
                        kotlin.math.sqrt(cb)
                    }
                    if (cs <= 0.5) {
                        cb - (1 - 2 * cs) * cb * (1 - cb)
                    } else {
                        cb + (2 * cs - 1) * d
                    }
                }
                "hard-light" -> if (cs <= 0.5) {
                    2 * cb * cs
                } else {
                    1 - 2 * (1 - cb) * (1 - cs)
                }
                "darken" -> min(cb, cs)
                "lighten" -> max(cb, cs)
                "difference" -> kotlin.math.abs(cb - cs)
                "addition" -> min(1.0, cb + cs)
                else -> cs // "normal"
            }
        }
        fun outChannel(shift: Int): Int {
            val cb = ((dstPx shr shift) and 0xFF) / 255.0
            val cs = ((srcPx shr shift) and 0xFF) / 255.0
            val b = blendChannel(cb, cs)
            val co = srcA * (1 - dstA) * cs +
                srcA * dstA * b +
                (1 - srcA) * dstA * cb
            return (co / outA * 255).roundToInt().coerceIn(0, 255)
        }
        val a = (outA * 255).roundToInt().coerceIn(0, 255)
        return (a shl 24) or (outChannel(16) shl 16) or
            (outChannel(8) shl 8) or outChannel(0)
    }

    // ------------------------------------------------------------------
    // CPU spatial still pass — the preview twin of the GL grade
    // pass in NativeMedia.kt, implementing the SAME math spec
    // (documented identically in both places): perspective warp
    // first (bilinear, through the engine's homography), then
    // clarity (broad-blur luma local contrast, midtone-masked,
    // clamped ±0.1765, luma-ratio applied), sharpen (fine-blur
    // unsharp, clamped ±0.1569, applied after clarity — the CPU
    // pass is the sequential reference the shader approximates),
    // mask blur (feathered signed-distance weight, wide blur),
    // vignette (1 - v*0.85*r^2.3 clamped at 0.05), and seeded
    // grain (midtone-weighted, amplitude 0.065 * amount; the
    // seed is fixed, so a still's grain is stable across
    // refreshes — the GL pass seeds per frame instead).
    //
    // Color Studio fix rounds (2026-12-09) change where two
    // stages live in this pass, following color_grade.py's
    // pipeline order: noise reduction (the toolbox's
    // three-parameter bilateral/chroma NR — see
    // noiseReductionPlanes) and the shadow chroma guard's
    // EARLY pass run on the SOURCE pixels in gradeStill,
    // BEFORE the LUT is applied (the noise they remove lives
    // in the source; the grade would amplify it); the guard's
    // POST-TONAL pass then runs here, first, on the
    // LUT-graded pixels (see shadowGuardPlanes). The old
    // post-LUT blur-mix NR is gone.
    // ------------------------------------------------------------------

    /** Separable box blur of a single-channel double image. */
    private fun boxBlurPlane(
        src: DoubleArray,
        w: Int,
        h: Int,
        radius: Int
    ): DoubleArray {
        if (radius <= 0) return src.copyOf()
        val tmp = DoubleArray(src.size)
        val out = DoubleArray(src.size)
        val win = 2 * radius + 1
        for (y in 0 until h) {
            var acc = 0.0
            val row = y * w
            for (x in -radius..radius) {
                acc += src[row + x.coerceIn(0, w - 1)]
            }
            for (x in 0 until w) {
                tmp[row + x] = acc / win
                val outX = (x - radius).coerceIn(0, w - 1)
                val inX = (x + radius + 1).coerceIn(0, w - 1)
                acc += src[row + inX] - src[row + outX]
            }
        }
        for (x in 0 until w) {
            var acc = 0.0
            for (y in -radius..radius) {
                acc += tmp[y.coerceIn(0, h - 1) * w + x]
            }
            for (y in 0 until h) {
                out[y * w + x] = acc / win
                val outY = (y - radius).coerceIn(0, h - 1)
                val inY = (y + radius + 1).coerceIn(0, h - 1)
                acc += tmp[inY * w + x] - tmp[outY * w + x]
            }
        }
        return out
    }

    /** Reflect-101 index (OpenCV's default border for its
     *  filters): mirrors around the edge without repeating
     *  the edge pixel itself. */
    private fun reflect101(i: Int, n: Int): Int {
        if (n <= 1) return 0
        var x = i
        while (x < 0 || x >= n) {
            x = if (x < 0) -x else 2 * (n - 1) - x
        }
        return x
    }

    /** Separable Gaussian blur of a single-channel plane
     *  (OpenCV GaussianBlur semantics: kernel built from
     *  sigma out to 3 sigma, reflect-101 border). */
    private fun gaussianBlurPlane(
        src: DoubleArray,
        w: Int,
        h: Int,
        sigma: Double
    ): DoubleArray {
        if (sigma <= 1e-9) return src.copyOf()
        val radius = maxOf(1, kotlin.math.ceil(sigma * 3.0).toInt())
        val kernel = DoubleArray(2 * radius + 1)
        var ksum = 0.0
        for (i in -radius..radius) {
            val v = kotlin.math.exp(
                -(i * i).toDouble() / (2.0 * sigma * sigma)
            )
            kernel[i + radius] = v
            ksum += v
        }
        for (i in kernel.indices) kernel[i] /= ksum
        val tmp = DoubleArray(src.size)
        val out = DoubleArray(src.size)
        for (y in 0 until h) {
            val row = y * w
            for (x in 0 until w) {
                var acc = 0.0
                for (k in -radius..radius) {
                    acc += kernel[k + radius] *
                        src[row + reflect101(x + k, w)]
                }
                tmp[row + x] = acc
            }
        }
        for (y in 0 until h) {
            for (x in 0 until w) {
                var acc = 0.0
                for (k in -radius..radius) {
                    acc += kernel[k + radius] *
                        tmp[reflect101(y + k, h) * w + x]
                }
                out[y * w + x] = acc
            }
        }
        return out
    }

    /** Per-plane 3x3 median (the shadow guard's coherence
     *  reference; reflect-101 border). */
    private fun median3Plane(
        src: DoubleArray,
        w: Int,
        h: Int
    ): DoubleArray {
        val out = DoubleArray(src.size)
        val vals = DoubleArray(9)
        for (y in 0 until h) {
            for (x in 0 until w) {
                var k = 0
                for (dy in -1..1) {
                    val row = reflect101(y + dy, h) * w
                    for (dx in -1..1) {
                        vals[k++] = src[row + reflect101(x + dx, w)]
                    }
                }
                vals.sort()
                out[y * w + x] = vals[4]
            }
        }
        return out
    }

    /** Immerkaer Laplacian-MAD noise estimate in 8-bit
     *  levels (twin of color_grade.py
     *  estimate_noise_sigma_levels); sampled on a stride so
     *  big stills stay fast. Clean pictures measure < 1. */
    private fun estimateNoiseSigmaLevels(
        r: DoubleArray, g: DoubleArray, b: DoubleArray,
        w: Int, h: Int
    ): Double {
        if (w < 3 || h < 3) return 0.0
        fun luma(x: Int, y: Int): Double {
            val i = y * w + x
            return 0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i]
        }
        val step = maxOf(1, maxOf(w, h) / 1024)
        val resp = ArrayList<Double>()
        var yy = step
        while (yy < h - step) {
            var xx = step
            while (xx < w - step) {
                val v = luma(xx - step, yy - step) -
                    2 * luma(xx, yy - step) + luma(xx + step, yy - step) -
                    2 * luma(xx - step, yy) + 4 * luma(xx, yy) -
                    2 * luma(xx + step, yy) + luma(xx - step, yy + step) -
                    2 * luma(xx, yy + step) + luma(xx + step, yy + step)
                resp.add(kotlin.math.abs(v))
                xx += step
            }
            yy += step
        }
        if (resp.isEmpty()) return 0.0
        resp.sort()
        val med = resp[resp.size / 2]
        val sigma = med * kotlin.math.sqrt(Math.PI / 2.0) /
            (6.0 * 0.67448975)
        return (sigma * 255.0).coerceIn(0.0, 64.0)
    }

    /** (luminance, color, detail) anchors grid-searched on
     *  other pictures; twin of color_grade.py auto_nr_params. */
    private fun autoNrParams(est: Double): Triple<Double, Double, Double> {
        val a = arrayOf(
            doubleArrayOf(1.0, 0.0, 1.0), doubleArrayOf(2.0, 0.4, 1.0),
            doubleArrayOf(3.6, 0.7, 1.0), doubleArrayOf(6.8, 0.85, 1.0),
            doubleArrayOf(12.8, 1.0, 0.75), doubleArrayOf(19.0, 1.0, 0.5),
            doubleArrayOf(30.0, 1.0, 0.35)
        )
        if (est <= a[0][0]) return Triple(0.0, 0.0, 1.0)
        for (i in 0 until a.size - 1) {
            if (est <= a[i + 1][0]) {
                val t = (est - a[i][0]) / (a[i + 1][0] - a[i][0])
                val lum = a[i][1] + (a[i + 1][1] - a[i][1]) * t
                return Triple(lum, lum, a[i][2] + (a[i + 1][2] - a[i][2]) * t)
            }
        }
        return Triple(a.last()[1], a.last()[1], a.last()[2])
    }

    /** The toolbox's three-parameter noise reduction
     *  (color_grade.py's _apply_noise_reduction) on RGB
     *  planes: the frame splits into YCrCb (BT.601, 0.5
     *  chroma offset, as OpenCV computes it); Y is smoothed
     *  with an edge-preserving bilateral filter (d 5,
     *  sigmaSpace 2.0, sigmaColor = 0.45 * (1 - 0.87 *
     *  detail) — Detail spans melt at 0 to edge-protecting
     *  at 1) and blended back by luminance; Cr/Cb are
     *  Gaussian-smoothed (sigma 0.6 + 2.4 * colEff) and
     *  blended by colEff, where colEff = max(color,
     *  0.75 * luminance) is the v8 chroma floor — without
     *  it, Luminance alone left the chroma noise untouched
     *  and the RGB picture barely moved. Strength 0 is an
     *  exact no-op for its channel group. Modifies the
     *  planes in place. */
    private fun noiseReductionPlanes(
        r: DoubleArray,
        g: DoubleArray,
        b: DoubleArray,
        w: Int,
        h: Int,
        spec: NativeMediaEngine.SpatialSpec
    ) {
        var lumAmt = spec.nrLuminance
        var colAmt = spec.nrColor
        var detailAmt = spec.nrDetail
        if (spec.nrAuto > 1e-9) {
            // Noise-aware auto NR (2026-12-24): Immerkaer
            // Laplacian-MAD estimate on luma, mapped through
            // the grid-searched anchors (color_grade.py
            // auto_nr_params). Clean pictures stay exact.
            val est = estimateNoiseSigmaLevels(r, g, b, w, h)
            val (aLum, aCol, aDet) = autoNrParams(est)
            if (aLum <= 0.0 && lumAmt <= 1e-9 && colAmt <= 1e-9) return
            lumAmt = maxOf(lumAmt, aLum * spec.nrAuto)
            colAmt = maxOf(colAmt, aCol * spec.nrAuto)
            detailAmt = aDet
        }
        if (lumAmt <= 1e-9 && colAmt <= 1e-9) return
        val n = w * h
        val y = DoubleArray(n)
        val cr = DoubleArray(n)
        val cb = DoubleArray(n)
        for (i in 0 until n) {
            val yy = 0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i]
            y[i] = yy
            cr[i] = 0.713 * (r[i] - yy) + 0.5
            cb[i] = 0.564 * (b[i] - yy) + 0.5
        }
        if (lumAmt > 1e-9) {
            val sigmaColor = 0.45 * (1.0 - 0.87 * detailAmt)
            val invRange = 1.0 / (2.0 * sigmaColor * sigmaColor)
            val invSpace = 1.0 / (2.0 * 2.0 * 2.0)
            val ys = DoubleArray(n)
            for (yy in 0 until h) {
                for (xx in 0 until w) {
                    val i = yy * w + xx
                    val y0 = y[i]
                    var wsum = 0.0
                    var ysum = 0.0
                    for (dy in -2..2) {
                        val row = reflect101(yy + dy, h) * w
                        for (dx in -2..2) {
                            val j = row + reflect101(xx + dx, w)
                            val d = y[j] - y0
                            val wgt = kotlin.math.exp(
                                -(dx * dx + dy * dy) * invSpace
                            ) * kotlin.math.exp(-(d * d) * invRange)
                            wsum += wgt
                            ysum += wgt * y[j]
                        }
                    }
                    ys[i] = if (wsum > 1e-12) ysum / wsum else y0
                }
            }
            for (i in 0 until n) {
                y[i] = (y[i] * (1.0 - lumAmt) + ys[i] * lumAmt)
                    .coerceIn(0.0, 1.0)
            }
        }
        val colEff = if (lumAmt > 1e-9) {
            maxOf(colAmt, 0.75 * lumAmt)
        } else {
            colAmt
        }
        if (colEff > 1e-9) {
            val sigma = 0.6 + 2.4 * colEff
            val crs = gaussianBlurPlane(cr, w, h, sigma)
            val cbs = gaussianBlurPlane(cb, w, h, sigma)
            for (i in 0 until n) {
                cr[i] = (cr[i] * (1.0 - colEff) + crs[i] * colEff)
                    .coerceIn(0.0, 1.0)
                cb[i] = (cb[i] * (1.0 - colEff) + cbs[i] * colEff)
                    .coerceIn(0.0, 1.0)
            }
        }
        for (i in 0 until n) {
            val crv = cr[i] - 0.5
            val cbv = cb[i] - 0.5
            r[i] = (y[i] + 1.403 * crv).coerceIn(0.0, 1.0)
            g[i] = (y[i] - 0.714 * crv - 0.344 * cbv)
                .coerceIn(0.0, 1.0)
            b[i] = (y[i] + 1.773 * cbv).coerceIn(0.0, 1.0)
        }
    }

    /** The toolbox's shadow chroma guard
     *  (color_grade.py's _apply_shadow_chroma_guard, the
     *  coherence-gated v8 form) on RGB planes: the weight
     *  w = clip(1 - L/0.15) is 1 at pure black and fades to
     *  0 at L = 0.15; inside it, chroma (rgb - luma) is
     *  blended toward the chroma of a sigma-1.5 Gaussian
     *  blur by strength * 0.65 * w and then scaled down by
     *  (1 - strength * 0.95 * w). Two gates shape w: a
     *  chroma dead-zone (suppression ramps in only where
     *  the chroma magnitude passes a 0.01 noise floor, full
     *  at 0.04) and coherence — the crush scales with how
     *  much the pixel's chroma differs from the 3x3 MEDIAN
     *  chroma of its neighbourhood (diff / 0.02), so a
     *  coherent colour field (deliberate shadow colour)
     *  survives while per-pixel blotches (noise) are
     *  crushed. Luma itself is preserved exactly.
     *  Modifies the planes in place. */
    private fun shadowGuardPlanes(
        r: DoubleArray,
        g: DoubleArray,
        b: DoubleArray,
        w: Int,
        h: Int,
        strength: Double
    ) {
        if (strength <= 1e-9) return
        val n = w * h
        val luma = DoubleArray(n)
        var anyW = false
        for (i in 0 until n) {
            luma[i] = 0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i]
            if (luma[i] < 0.15) anyW = true
        }
        if (!anyW) return
        val br = gaussianBlurPlane(r, w, h, 1.5)
        val bg = gaussianBlurPlane(g, w, h, 1.5)
        val bb = gaussianBlurPlane(b, w, h, 1.5)
        val mr = median3Plane(r, w, h)
        val mg = median3Plane(g, w, h)
        val mb = median3Plane(b, w, h)
        for (i in 0 until n) {
            var wgt = (1.0 - luma[i] / 0.15).coerceIn(0.0, 1.0)
            if (wgt <= 1e-9) continue
            val cr = r[i] - luma[i]
            val cg = g[i] - luma[i]
            val cb = b[i] - luma[i]
            val chromaMag = maxOf(
                kotlin.math.abs(cr),
                kotlin.math.abs(cg),
                kotlin.math.abs(cb)
            )
            val gate = ((chromaMag - 0.01) / 0.03).coerceIn(0.0, 1.0)
            val medLuma = 0.2126 * mr[i] + 0.7152 * mg[i] +
                0.0722 * mb[i]
            val diffMag = maxOf(
                kotlin.math.abs(cr - (mr[i] - medLuma)),
                kotlin.math.abs(cg - (mg[i] - medLuma)),
                kotlin.math.abs(cb - (mb[i] - medLuma))
            )
            wgt *= gate * (diffMag / 0.02).coerceIn(0.0, 1.0)
            if (wgt <= 1e-9) continue
            val blurLuma = 0.2126 * br[i] + 0.7152 * bg[i] +
                0.0722 * bb[i]
            val mixAmt = strength * 0.65 * wgt
            val scale = 1.0 - strength * 0.95 * wgt
            val nr = (cr * (1.0 - mixAmt) +
                (br[i] - blurLuma) * mixAmt) * scale
            val ng = (cg * (1.0 - mixAmt) +
                (bg[i] - blurLuma) * mixAmt) * scale
            val nb = (cb * (1.0 - mixAmt) +
                (bb[i] - blurLuma) * mixAmt) * scale
            r[i] = (luma[i] + nr).coerceIn(0.0, 1.0)
            g[i] = (luma[i] + ng).coerceIn(0.0, 1.0)
            b[i] = (luma[i] + nb).coerceIn(0.0, 1.0)
        }
    }

    private fun applySpatialStill(
        pixels: IntArray,
        w: Int,
        h: Int,
        spec: NativeMediaEngine.SpatialSpec
    ) {
        val n = w * h
        val r = DoubleArray(n)
        val g = DoubleArray(n)
        val b = DoubleArray(n)
        for (i in 0 until n) {
            val px = pixels[i]
            r[i] = Color.red(px) / 255.0
            g[i] = Color.green(px) / 255.0
            b[i] = Color.blue(px) / 255.0
        }
        fun lumaAt(i: Int): Double =
            0.2126 * r[i] + 0.7152 * g[i] + 0.0722 * b[i]

        // 0. Shadow chroma guard, post-tonal pass: catches
        // deep-shadow chroma the LUT stages themselves
        // manufactured, before the spatial stages run. (The
        // early pass ran pre-LUT, on the source, in
        // gradeStill.)
        if (spec.shadowGuard > 0.0) {
            shadowGuardPlanes(r, g, b, w, h, spec.shadowGuard)
        }

        // 1. Perspective warp (inverse-mapped, bilinear).
        if (spec.perspectiveH != 0.0 || spec.perspectiveV != 0.0) {
            val hom = nativeEngine.perspectiveHomography(spec)
            val sr = r.copyOf()
            val sg = g.copyOf()
            val sb = b.copyOf()
            fun samplePlane(
                plane: DoubleArray,
                sx: Double,
                sy: Double
            ): Double {
                val x0 = sx.toInt().coerceIn(0, w - 1)
                val y0 = sy.toInt().coerceIn(0, h - 1)
                val x1 = minOf(x0 + 1, w - 1)
                val y1 = minOf(y0 + 1, h - 1)
                val fx = (sx - x0).coerceIn(0.0, 1.0)
                val fy = (sy - y0).coerceIn(0.0, 1.0)
                val top = plane[y0 * w + x0] +
                    (plane[y0 * w + x1] - plane[y0 * w + x0]) * fx
                val bottom = plane[y1 * w + x0] +
                    (plane[y1 * w + x1] - plane[y1 * w + x0]) * fx
                return top + (bottom - top) * fy
            }
            for (y in 0 until h) {
                val oy = if (h > 1) y.toDouble() / (h - 1) else 0.0
                for (x in 0 until w) {
                    val ox = if (w > 1) x.toDouble() / (w - 1) else 0.0
                    val denom = hom[6] * ox + hom[7] * oy + hom[8]
                    if (denom == 0.0) continue
                    val sx = ((hom[0] * ox + hom[1] * oy + hom[2]) / denom)
                        .toDouble() * (w - 1)
                    val sy = ((hom[3] * ox + hom[4] * oy + hom[5]) / denom)
                        .toDouble() * (h - 1)
                    val i = y * w + x
                    r[i] = samplePlane(sr, sx, sy)
                    g[i] = samplePlane(sg, sx, sy)
                    b[i] = samplePlane(sb, sx, sy)
                }
            }
        }

        val minSide = minOf(w, h).toDouble()
        val broadRadius = maxOf(3.0, minSide * 0.012).toInt()
        val fineRadius = maxOf(1.0, minSide / 420.0).toInt()

        // 2. Noise reduction ran pre-LUT (on the source, in
        // gradeStill) — see noiseReductionPlanes. Nothing to
        // do here.

        // 2b. Dehaze (dark-channel prior, mirrors
        // tools/color_grade.py _apply_dehaze).
        if (spec.dehaze != 0.0) {
            val patch = maxOf(3, minOf(15, minOf(w, h) / 16)).let { if (it % 2 == 0) it + 1 else it }
            val rad = patch / 2
            var dark = DoubleArray(n) { minOf(r[it], minOf(g[it], b[it])) }
            // separable erosion (min filter)
            val tmpD = DoubleArray(n)
            for (y in 0 until h) for (x in 0 until w) {
                var m = 1.0
                for (k in -rad..rad) m = minOf(m, dark[y * w + (x + k).coerceIn(0, w - 1)])
                tmpD[y * w + x] = m
            }
            val eroded = DoubleArray(n)
            for (y in 0 until h) for (x in 0 until w) {
                var m = 1.0
                for (k in -rad..rad) m = minOf(m, tmpD[(y + k).coerceIn(0, h - 1) * w + x])
                eroded[y * w + x] = m
            }
            dark = eroded
            // airlight: mean colour of top 0.1% dark pixels
            val sorted = dark.copyOf().also { it.sort() }
            val thr = sorted[maxOf(0, (n * 0.999).toInt() - 1)]
            var ar = 0.0; var ag = 0.0; var ab = 0.0; var cnt = 0
            for (i in 0 until n) if (dark[i] >= thr) { ar += r[i]; ag += g[i]; ab += b[i]; cnt++ }
            if (cnt > 0) { ar /= cnt; ag /= cnt; ab /= cnt }
            ar = ar.coerceIn(0.25, 0.98); ag = ag.coerceIn(0.25, 0.98); ab = ab.coerceIn(0.25, 0.98)
            if (spec.dehaze > 0.0) {
                val omega = 0.85 * spec.dehaze
                for (i in 0 until n) {
                    val dn = (dark[i] / maxOf(ar, maxOf(ag, ab))).coerceIn(0.0, 1.0)
                    var tr = (1.0 - omega * dn).coerceIn(0.18, 1.0)
                    tr = maxOf(tr, 0.60 * dn)
                    r[i] = ((r[i] - ar) / tr + ar).coerceIn(0.0, 1.0)
                    g[i] = ((g[i] - ag) / tr + ag).coerceIn(0.0, 1.0)
                    b[i] = ((b[i] - ab) / tr + ab).coerceIn(0.0, 1.0)
                }
            } else {
                val veil = 0.65 * kotlin.math.abs(spec.dehaze)
                for (i in 0 until n) {
                    r[i] += (ar - r[i]) * veil; g[i] += (ag - g[i]) * veil; b[i] += (ab - b[i]) * veil
                }
            }
        }

        // 3. Texture, clarity, then sharpen — sequential luma deltas.
        var sharpenDelta: DoubleArray? = null
        if (spec.texture != 0.0 || spec.clarity != 0.0 || spec.sharpen > 0.0) {
            var luma = DoubleArray(n) { lumaAt(it) }
            if (spec.texture != 0.0) {
                val fineT = gaussianBlurPlane(luma, w, h, maxOf(0.8, minSide * 0.0017))
                val coarseT = gaussianBlurPlane(luma, w, h, maxOf(2.0, minSide * 0.00625))
                val next = DoubleArray(n)
                for (i in 0 until n) {
                    val l = luma[i]
                    val detail = (l - fineT[i]) + 0.5 * (fineT[i] - coarseT[i])
                    val mid = 4.0 * l * (1.0 - l)
                    val delta = (detail * mid * spec.texture * 0.75).coerceIn(-0.12, 0.12)
                    next[i] = (l + delta).coerceIn(0.0, 1.0)
                }
                luma = next
            }
            if (spec.clarity != 0.0) {
                val broad = boxBlurPlane(luma, w, h, broadRadius)
                val next = DoubleArray(n)
                for (i in 0 until n) {
                    val l = luma[i]
                    val mid = 4.0 * l * (1.0 - l)
                    val delta = ((l - broad[i]) * mid * spec.clarity * 1.25)
                        .coerceIn(-0.1765, 0.1765)
                    next[i] = (l + delta).coerceIn(0.0, 1.0)
                }
                luma = next
            }
            if (spec.sharpen > 0.0) {
                // Amount/Radius/Detail/Masking sharpen
                // (2026-12-25, tools/sharpen_ca_tools.py twin):
                // soft noise-adaptive threshold, halo clamp to
                // the neighbourhood range + Detail allowance,
                // masking gates to edges. v2 high-pass hybrid:
                // dual-band on clean pictures, blending to
                // Richardson-Lucy as measured noise rises.
                // Delta is additive (applied after the
                // luma-ratio recombine).
                val scaleF = maxOf(w, h) / 1080.0
                val sigma = maxOf(
                    0.3,
                    spec.sharpenRadius.coerceIn(0.5, 3.0) * scaleF
                )
                val fine = gaussianBlurPlane(luma, w, h, sigma)
                // Immerkaer noise estimate (sampled).
                var respSum = 0.0
                var respCnt = 0
                val stepN = maxOf(1, maxOf(w, h) / 1024)
                var yy = stepN
                while (yy < h - stepN) {
                    var xx = stepN
                    while (xx < w - stepN) {
                        val i = yy * w + xx
                        val resp = luma[i - stepN * w - stepN] -
                            2 * luma[i - stepN * w] +
                            luma[i - stepN * w + stepN] -
                            2 * luma[i - stepN] + 4 * luma[i] -
                            2 * luma[i + stepN] +
                            luma[i + stepN * w - stepN] -
                            2 * luma[i + stepN * w] +
                            luma[i + stepN * w + stepN]
                        respSum += kotlin.math.abs(resp)
                        respCnt++
                        xx += stepN
                    }
                    yy += stepN
                }
                val noiseSigma = if (respCnt > 0) {
                    kotlin.math.sqrt(kotlin.math.PI / 2.0) *
                        (respSum / respCnt) / 6.0
                } else 0.0
                val det = spec.sharpenDetail.coerceIn(0.0, 1.0)
                // Hybrid high-pass plane (v2).
                val fineHalf = gaussianBlurPlane(luma, w, h, sigma * 0.5)
                val hpPlane = DoubleArray(n) {
                    (luma[it] - fine[it]) +
                        0.5 * (fineHalf[it] - fine[it])
                }
                val rlMix = ((noiseSigma - 1.5 / 255.0) /
                    (2.0 / 255.0)).coerceIn(0.0, 1.0)
                if (rlMix > 0.0) {
                    var est = DoubleArray(n) {
                        luma[it].coerceIn(1e-4, 1.0)
                    }
                    repeat(3) {
                        val conv = gaussianBlurPlane(est, w, h, sigma)
                        val ratio = DoubleArray(n) {
                            luma[it] / maxOf(conv[it], 1e-4)
                        }
                        val corr = gaussianBlurPlane(ratio, w, h, sigma)
                        est = DoubleArray(n) { est[it] * corr[it] }
                    }
                    for (i in 0 until n) {
                        hpPlane[i] = (1.0 - rlMix) * hpPlane[i] +
                            rlMix * (est[i] - luma[i])
                    }
                }
                val thr = 0.012 * (1.0 - det) + 2.0 * noiseSigma
                val t2 = thr * thr + 1e-12
                val over = 0.08 * det * det
                val rad = maxOf(1, kotlin.math.round(sigma).toInt())
                val maskAmt = spec.sharpenMasking.coerceIn(0.0, 1.0)
                val edgePlane = if (maskAmt > 0.0) {
                    val gBlur = gaussianBlurPlane(
                        luma, w, h, maxOf(0.6, 1.2 * scaleF)
                    )
                    val ep = DoubleArray(n)
                    for (y2 in 1 until h - 1) {
                        for (x2 in 1 until w - 1) {
                            val i = y2 * w + x2
                            val gx = gBlur[i - w + 1] + 2 * gBlur[i + 1] +
                                gBlur[i + w + 1] - gBlur[i - w - 1] -
                                2 * gBlur[i - 1] - gBlur[i + w - 1]
                            val gy = gBlur[i + w - 1] + 2 * gBlur[i + w] +
                                gBlur[i + w + 1] - gBlur[i - w - 1] -
                                2 * gBlur[i - w] - gBlur[i - w + 1]
                            ep[i] = kotlin.math.sqrt(gx * gx + gy * gy)
                        }
                    }
                    ep
                } else null
                val deltaArr = DoubleArray(n)
                for (y2 in 0 until h) {
                    for (x2 in 0 until w) {
                        val i = y2 * w + x2
                        val l = luma[i]
                        var hp = hpPlane[i]
                        hp = hp * hp * hp / (hp * hp + t2)
                        var sharp = l + spec.sharpen * 1.6 * 1.5 * hp
                        var lo = 1.0
                        var hi = 0.0
                        for (dy in -rad..rad) {
                            val cy = (y2 + dy).coerceIn(0, h - 1)
                            for (dx in -rad..rad) {
                                val cx = (x2 + dx).coerceIn(0, w - 1)
                                val v = luma[cy * w + cx]
                                if (v < lo) lo = v
                                if (v > hi) hi = v
                            }
                        }
                        sharp = sharp.coerceIn(lo - over, hi + over)
                        var delta = sharp - l
                        if (edgePlane != null) {
                            val mthr = 0.6 * maskAmt
                            delta *= ((edgePlane[i] - 0.5 * mthr) /
                                maxOf(mthr, 1e-4)).coerceIn(0.0, 1.0)
                        }
                        deltaArr[i] = delta
                    }
                }
                sharpenDelta = deltaArr
            }
            for (i in 0 until n) {
                val l = lumaAt(i)
                val nl = luma[i]
                if (l > 1e-5) {
                    val scale = nl / l
                    r[i] = (r[i] * scale).coerceIn(0.0, 1.0)
                    g[i] = (g[i] * scale).coerceIn(0.0, 1.0)
                    b[i] = (b[i] * scale).coerceIn(0.0, 1.0)
                } else {
                    val d = nl - l
                    r[i] = (r[i] + d).coerceIn(0.0, 1.0)
                    g[i] = (g[i] + d).coerceIn(0.0, 1.0)
                    b[i] = (b[i] + d).coerceIn(0.0, 1.0)
                }
            }
        }

        if (sharpenDelta != null) {
            val sd = sharpenDelta
            for (i in 0 until n) {
                if (sd[i] == 0.0) continue
                r[i] = (r[i] + sd[i]).coerceIn(0.0, 1.0)
                g[i] = (g[i] + sd[i]).coerceIn(0.0, 1.0)
                b[i] = (b[i] + sd[i]).coerceIn(0.0, 1.0)
            }
        }

        // 4. Mask blur: feathered region, wide blur inside.
        val mask = spec.mask
        if (mask != null && mask.strength > 0.0) {
            val maskRadius = maxOf(2.0, minSide * 0.06 * mask.strength).toInt()
            // Lens mode (2026-12-25): highlight-boosted blur so
            // bright points bloom into bokeh discs; weight below
            // inverts (region sharp, outside blurred).
            fun boost(plane: DoubleArray): DoubleArray =
                if (mask.mode == "lens") DoubleArray(plane.size) {
                    val v = plane[it]
                    val spec = ((v - 0.70) / 0.30).coerceIn(0.0, 1.0)
                    // No upper clamp (2026-12-25 v2): clamping
                    // the boosted plane to 1.0 threw away the
                    // bloom energy, so bright points blurred
                    // like everything else. Dart/Python twins
                    // keep the >1 values and clamp at output.
                    v * (1.0 + 3.9 * spec * spec)
                } else plane
            val br = boxBlurPlane(boost(r), w, h, maskRadius)
            val bg = boxBlurPlane(boost(g), w, h, maskRadius)
            val bb = boxBlurPlane(boost(b), w, h, maskRadius)
            val aspect = w.toDouble() / h
            val cx = (mask.x + mask.w / 2) * aspect
            val cy = mask.y + mask.h / 2
            val hx = mask.w / 2 * aspect
            val hy = mask.h / 2
            val featherDist = maxOf(mask.feather, 0.001) * minOf(hx, hy)
            val blendScale = 0.25 + 0.75 * mask.strength
            for (y in 0 until h) {
                val oy = if (h > 1) y.toDouble() / (h - 1) else 0.0
                for (x in 0 until w) {
                    val ox = if (w > 1) x.toDouble() / (w - 1) else 0.0
                    val px = ox * aspect
                    val sd: Double = if (mask.shape == "oval") {
                        val qx = (px - cx) / hx
                        val qy = (oy - cy) / hy
                        (kotlin.math.sqrt(qx * qx + qy * qy) - 1.0) *
                            minOf(hx, hy)
                    } else {
                        val qx = kotlin.math.abs(px - cx) - hx
                        val qy = kotlin.math.abs(oy - cy) - hy
                        val ax = maxOf(qx, 0.0)
                        val ay = maxOf(qy, 0.0)
                        kotlin.math.sqrt(ax * ax + ay * ay) +
                            minOf(maxOf(qx, qy), 0.0)
                    }
                    // Smoothstep falloff across the feather band.
                    val t = ((sd + featherDist) / (2 * featherDist))
                        .coerceIn(0.0, 1.0)
                    var weight = 1.0 - t * t * (3.0 - 2.0 * t)
                    if (mask.mode == "lens") weight = 1.0 - weight
                    if (weight <= 0.0) continue
                    val i = y * w + x
                    val amt = weight * blendScale
                    r[i] += (br[i] - r[i]) * amt
                    g[i] += (bg[i] - g[i]) * amt
                    b[i] += (bb[i] - b[i]) * amt
                }
            }
        }

        // 4b. Radial CA correction + purple defringe
        // (2026-12-25, tools/sharpen_ca_tools.py twin). CA
        // resamples red/blue about the frame centre; defringe
        // only mutes purple fringe on hard edges (the old
        // chroma-median version damaged clean edges).
        if (spec.caRed != 0.0 || spec.caBlue != 0.0) {
            val sr = r.copyOf()
            val sb = b.copyOf()
            // Catmull-Rom cubic sampling (v2; bilinear fringe
            // MAE 0.326 vs cubic 0.243, Python Lanczos 0.227).
            fun cubic(
                p0: Double, p1: Double, p2: Double, p3: Double,
                t: Double
            ): Double {
                val t2 = t * t
                val t3 = t2 * t
                return 0.5 * ((2 * p1) + (-p0 + p2) * t +
                    (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 +
                    (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
            }
            fun samplePlane(plane: DoubleArray, sx: Double, sy: Double): Double {
                val x1 = kotlin.math.floor(sx).toInt()
                val y1 = kotlin.math.floor(sy).toInt()
                val fx = sx - x1
                val fy = sy - y1
                fun px(xx: Int, yy: Int): Double =
                    plane[yy.coerceIn(0, h - 1) * w +
                        xx.coerceIn(0, w - 1)]
                val rows = DoubleArray(4) { j ->
                    cubic(
                        px(x1 - 1, y1 + j - 1), px(x1, y1 + j - 1),
                        px(x1 + 1, y1 + j - 1), px(x1 + 2, y1 + j - 1),
                        fx
                    )
                }
                return cubic(rows[0], rows[1], rows[2], rows[3], fy)
            }
            val cxF = (w - 1) / 2.0
            val cyF = (h - 1) / 2.0
            val sRed = 1.0 + spec.caRed.coerceIn(-1.0, 1.0) * 0.006
            val sBlue = 1.0 + spec.caBlue.coerceIn(-1.0, 1.0) * 0.006
            for (y in 0 until h) {
                for (x in 0 until w) {
                    val i = y * w + x
                    if (spec.caRed != 0.0) {
                        r[i] = samplePlane(
                            sr, cxF + (x - cxF) * sRed,
                            cyF + (y - cyF) * sRed
                        )
                    }
                    if (spec.caBlue != 0.0) {
                        b[i] = samplePlane(
                            sb, cxF + (x - cxF) * sBlue,
                            cyF + (y - cyF) * sBlue
                        )
                    }
                }
            }
        }
        if (spec.defringe > 0.0) {
            val luma = DoubleArray(n) { lumaAt(it) }
            val scaleF = maxOf(w, h) / 1080.0
            val rad = maxOf(1, kotlin.math.round(3 * scaleF).toInt())
            val amt = spec.defringe.coerceIn(0.0, 1.0)
            for (y in 0 until h) {
                for (x in 0 until w) {
                    val i = y * w + x
                    val purple = ((minOf(r[i], b[i]) - g[i]) * 6.0)
                        .coerceIn(0.0, 1.0)
                    if (purple <= 0.0) continue
                    var lo = 1.0
                    var hi = 0.0
                    for (dy in -rad..rad) {
                        val cy = (y + dy).coerceIn(0, h - 1)
                        for (dx in -rad..rad) {
                            val cx = (x + dx).coerceIn(0, w - 1)
                            val v = luma[cy * w + cx]
                            if (v < lo) lo = v
                            if (v > hi) hi = v
                        }
                    }
                    val edge = ((hi - lo - 0.25) / 0.25)
                        .coerceIn(0.0, 1.0)
                    val t = amt * edge * purple
                    if (t <= 0.0) continue
                    // Green-anchored target (v2): cap r/b at
                    // g+0.02, fringe MAE 0.442 -> 0.414 vs
                    // desaturate-to-luma.
                    val cap = g[i] + 0.02
                    r[i] = (r[i] * (1 - t) + minOf(r[i], cap) * t)
                        .coerceIn(0.0, 1.0)
                    b[i] = (b[i] * (1 - t) + minOf(b[i], cap) * t)
                        .coerceIn(0.0, 1.0)
                }
            }
        }

        // 5. Vignette (signed; shape midpoint/feather/roundness).
        if (spec.vignette != 0.0) {
            val pp = 2.0 + 1.5 * spec.vignetteRoundness
            val expo = (1.65 - spec.vignetteFeather) / (0.5 + spec.vignetteMidpoint)
            for (y in 0 until h) {
                val dy = if (h > 1) kotlin.math.abs(y.toDouble() / (h - 1) * 2 - 1) else 0.0
                for (x in 0 until w) {
                    val dx = if (w > 1) kotlin.math.abs(x.toDouble() / (w - 1) * 2 - 1) else 0.0
                    val r2 = Math.pow((Math.pow(dx, pp) + Math.pow(dy, pp)) * 0.5, 2.0 / pp)
                    val falloff = (1.0 - spec.vignette * 0.85 *
                        Math.pow(r2, expo)).coerceIn(0.05, 1.6)
                    val i = y * w + x
                    r[i] = (r[i] * falloff).coerceIn(0.0, 1.0)
                    g[i] = (g[i] * falloff).coerceIn(0.0, 1.0)
                    b[i] = (b[i] * falloff).coerceIn(0.0, 1.0)
                }
            }
        }

        // 5b. Glow: bright-pass blur, proportional screen.
        if (spec.glow > 0.0) {
            val glowRadius = maxOf(2.0, minSide * 0.03).toInt()
            fun bright(plane: DoubleArray): DoubleArray =
                DoubleArray(n) { val t = ((plane[it] - 0.55) / 0.4).coerceIn(0.0, 1.0); t * t * (3 - 2 * t) }
            val br = boxBlurPlane(bright(r), w, h, glowRadius)
            val bg = boxBlurPlane(bright(g), w, h, glowRadius)
            val bb = boxBlurPlane(bright(b), w, h, glowRadius)
            for (i in 0 until n) {
                r[i] = (r[i] + (1 - r[i]) * br[i] * spec.glow * 0.6).coerceIn(0.0, 1.0)
                g[i] = (g[i] + (1 - g[i]) * bg[i] * spec.glow * 0.6).coerceIn(0.0, 1.0)
                b[i] = (b[i] + (1 - b[i]) * bb[i] * spec.glow * 0.6).coerceIn(0.0, 1.0)
            }
        }

        // 6. Grain: seeded, midtone-weighted (fixed seed — a
        // still's grain is stable across refreshes).
        if (spec.grain > 0.0) {
            val random = java.util.Random(1337L)
            val cellPx = maxOf(1, (1.0 + spec.grainSize * 7.0).toInt())
            val cellNoise = HashMap<Long, Double>()
            for (i in 0 until n) {
                val cx = (i % w) / cellPx; val cy = (i / w) / cellPx
                val key = cy.toLong() * 100000L + cx
                val cellN = cellNoise.getOrPut(key) {
                    val cr = java.util.Random(1337L + key * 2654435761L)
                    (cr.nextGaussian() + cr.nextGaussian()) / 2.0
                }
                val pixN = (random.nextGaussian() + random.nextGaussian()) / 2.0
                val noise = cellN * (1.0 - spec.grainRoughness * 0.5) + pixN * spec.grainRoughness * 0.5
                val l = lumaAt(i)
                val mid = 0.35 + 0.65 * 4.0 * l * (1.0 - l)
                val d = noise * spec.grain * 0.065 * mid
                r[i] = (r[i] + d).coerceIn(0.0, 1.0)
                g[i] = (g[i] + d).coerceIn(0.0, 1.0)
                b[i] = (b[i] + d).coerceIn(0.0, 1.0)
            }
        }

        for (i in 0 until n) {
            pixels[i] = (0xFF shl 24) or
                ((r[i] * 255).roundToInt().coerceIn(0, 255) shl 16) or
                ((g[i] * 255).roundToInt().coerceIn(0, 255) shl 8) or
                (b[i] * 255).roundToInt().coerceIn(0, 255)
        }
    }

    /** FNV-1a hash of the flat LUT as hex — the cache key that
     *  ties a graded copy to exactly one grade. */
    private fun lutHash(cube: IntArray): String {
        var hash = -3750763034362895579L // FNV-1a 64-bit offset basis
        for (value in cube) {
            hash = hash xor (value.toLong() and 0xFFFFFFFFL)
            hash *= 1099511628211L // FNV prime
        }
        return java.lang.Long.toHexString(hash)
    }

    private fun analyzeImage(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("imagePath")
        if (path.isNullOrBlank() || !File(path).exists()) {
            result.error("input_missing", "No file exists at path: $path", null)
            return
        }
        Thread {
            val stats = try {
                analyzeBitmap(path)
            } catch (e: Exception) {
                null
            }
            Handler(Looper.getMainLooper()).post {
                if (stats == null) {
                    result.error(
                        "analysis_failed",
                        "Could not decode the image for analysis.",
                        null
                    )
                } else {
                    result.success(stats)
                }
            }
        }.start()
    }

    /** Colour statistics of one still: channel means, luma
     *  percentiles from a 256-bin histogram, and mean
     *  (max−min)/max saturation — stride-sampled so a
     *  full-resolution photo costs the same as a frame. */
    private fun analyzeBitmap(path: String): Map<String, Double>? {
        val bitmap = BitmapFactory.decodeFile(path) ?: return null
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) {
            bitmap.recycle()
            return null
        }
        val pixels = IntArray(w * h)
        bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
        bitmap.recycle()
        var stride = 1
        while ((w / stride) * (h / stride) > 262_144 && stride < 64) stride++
        val hist = LongArray(256)
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var sumSat = 0.0
        var count = 0L
        var y = 0
        while (y < h) {
            var x = 0
            val row = y * w
            while (x < w) {
                val px = pixels[row + x]
                val r = Color.red(px)
                val g = Color.green(px)
                val b = Color.blue(px)
                sumR += r
                sumG += g
                sumB += b
                val luma = (0.2126 * r + 0.7152 * g + 0.0722 * b)
                    .toInt()
                    .coerceIn(0, 255)
                hist[luma]++
                val mx = maxOf(r, g, b)
                val mn = minOf(r, g, b)
                if (mx > 0) sumSat += (mx - mn).toDouble() / mx
                count++
                x += stride
            }
            y += stride
        }
        if (count == 0L) return null
        fun percentile(frac: Double): Double {
            val target = frac * count
            var acc = 0L
            for (i in 0..255) {
                acc += hist[i]
                if (acc >= target) return i / 255.0
            }
            return 1.0
        }
        return mapOf(
            "meanR" to sumR / count / 255.0,
            "meanG" to sumG / count / 255.0,
            "meanB" to sumB / count / 255.0,
            "medianLuma" to percentile(0.5),
            "p5Luma" to percentile(0.05),
            "p95Luma" to percentile(0.95),
            "meanSaturation" to sumSat / count
        )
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

    /** The image MIME for still files (Phase 6 photo exports),
     *  or null when the file is not a still we publish. */
    private fun imageMimeFor(file: File): String? =
        when (file.extension.lowercase()) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "webp" -> "image/webp"
            else -> null
        }

    /** Audio MIME by extension (Phase 7e): the export
     *  panel's WAV/M4A mixdowns publish as audio, not video. */
    private fun audioMimeFor(file: File): String? =
        when (file.extension.lowercase()) {
            "m4a" -> "audio/mp4"
            "wav" -> "audio/wav"
            "aac" -> "audio/aac"
            "mp3" -> "audio/mpeg"
            "ogg" -> "audio/ogg"
            "flac" -> "audio/flac"
            else -> null
        }

    /** Subtitle MIME by extension (Manual Captions): an
     *  exported .srt/.vtt shares as text, not as the video
     *  fallback below. */
    private fun subtitleMimeFor(file: File): String? =
        when (file.extension.lowercase()) {
            "srt" -> "application/x-subrip"
            "vtt" -> "text/vtt"
            else -> null
        }

    /** Publishes a still into the gallery's Pictures/Vydra
     *  album — the image twin of the video path below. */
    private fun publishImageToGallery(
        file: File,
        mime: String,
        result: MethodChannel.Result
    ) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = appContext.contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, file.name)
                    put(MediaStore.Images.Media.MIME_TYPE, mime)
                    put(
                        MediaStore.Images.Media.RELATIVE_PATH,
                        "Pictures/Vydra"
                    )
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values
                )
                if (uri == null) {
                    result.error(
                        "publish_failed",
                        "MediaStore insert returned no URI.", null
                    )
                    return
                }
                val copied = resolver.openOutputStream(uri)?.use { out ->
                    file.inputStream().use { input -> input.copyTo(out) }
                }
                if (copied == null) {
                    resolver.delete(uri, null, null)
                    result.error(
                        "publish_failed",
                        "Could not open a MediaStore output stream.",
                        null
                    )
                    return
                }
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                result.success(
                    mapOf(
                        "path" to file.absolutePath,
                        "status" to "published",
                        "location" to uri.toString()
                    )
                )
            } else {
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_PICTURES
                    ),
                    "Vydra"
                )
                if (!dir.exists()) dir.mkdirs()
                val dest = File(dir, file.name)
                file.copyTo(dest, overwrite = true)
                MediaScannerConnection.scanFile(
                    appContext, arrayOf(dest.absolutePath),
                    arrayOf(mime)
                ) { _, scannedUri ->
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "path" to file.absolutePath,
                                "status" to "published",
                                "location" to (scannedUri?.toString()
                                    ?: dest.absolutePath)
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

    /** Publishes an audio file into the device's Music
     *  library (MediaStore.Audio, Music/Vydra) — the audio
     *  twin of the image path above (Phase 7e). */
    private fun publishAudioToGallery(
        file: File,
        mime: String,
        result: MethodChannel.Result
    ) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = appContext.contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.Audio.Media.DISPLAY_NAME, file.name)
                    put(MediaStore.Audio.Media.MIME_TYPE, mime)
                    put(
                        MediaStore.Audio.Media.RELATIVE_PATH,
                        "Music/Vydra"
                    )
                    put(MediaStore.Audio.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values
                )
                if (uri == null) {
                    result.error(
                        "publish_failed",
                        "MediaStore insert returned no URI.", null
                    )
                    return
                }
                val copied = resolver.openOutputStream(uri)?.use { out ->
                    file.inputStream().use { input -> input.copyTo(out) }
                }
                if (copied == null) {
                    resolver.delete(uri, null, null)
                    result.error(
                        "publish_failed",
                        "Could not open a MediaStore output stream.",
                        null
                    )
                    return
                }
                values.clear()
                values.put(MediaStore.Audio.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                result.success(
                    mapOf(
                        "path" to file.absolutePath,
                        "status" to "published",
                        "location" to uri.toString()
                    )
                )
            } else {
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_MUSIC
                    ),
                    "Vydra"
                )
                if (!dir.exists()) dir.mkdirs()
                val dest = File(dir, file.name)
                file.copyTo(dest, overwrite = true)
                MediaScannerConnection.scanFile(
                    appContext, arrayOf(dest.absolutePath),
                    arrayOf(mime)
                ) { _, scannedUri ->
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "path" to file.absolutePath,
                                "status" to "published",
                                "location" to (scannedUri?.toString()
                                    ?: dest.absolutePath)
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

    private fun publishToGallery(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank() || !File(path).exists()) {
            result.error("input_missing", "No file exists at path: $path", null)
            return
        }
        val file = File(path)
        val imageMime = imageMimeFor(file)
        if (imageMime != null) {
            publishImageToGallery(file, imageMime, result)
            return
        }
        val audioMime = audioMimeFor(file)
        if (audioMime != null) {
            publishAudioToGallery(file, audioMime, result)
            return
        }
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
                type = imageMimeFor(file) ?: audioMimeFor(file)
                    ?: subtitleMimeFor(file) ?: videoMimeFor(file)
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
