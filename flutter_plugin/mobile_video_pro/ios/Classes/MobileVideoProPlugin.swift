import Flutter
import UIKit
import AVFoundation
import Photos
import VideoToolbox
import CoreMedia
import ImageIO

/// One in-flight export. The Flutter result is completed exactly once
/// (see `completeOnce`), whichever path finishes first.
private final class VideoExportJob {
    let id: String
    let outputPath: String
    let result: FlutterResult
    var reader: AVAssetReader?
    var writer: AVAssetWriter?
    var videoInput: AVAssetWriterInput?
    var audioInput: AVAssetWriterInput?
    var cancelled = false
    var resultCompleted = false
    var durationSeconds: Double = 0
    var lastVideoSeconds: Double = 0
    var timer: Timer?
    private let lock = NSLock()

    init(id: String, outputPath: String, result: @escaping FlutterResult) {
        self.id = id
        self.outputPath = outputPath
        self.result = result
    }

    func completeOnce(_ body: () -> Void) {
        lock.lock()
        if resultCompleted {
            lock.unlock()
            return
        }
        resultCompleted = true
        lock.unlock()
        body()
    }
}

/// Watermark parameters, already resolved from the config map.
private struct WatermarkSpec {
    let image: CGImage
    let x: Double
    let y: Double
    let widthFraction: Double
    let opacity: Double
    let startSeconds: Double
    let endSeconds: Double?
    let marginFraction: Double
}

/// iOS implementation backed by AVFoundation (AVAssetReader + AVAssetWriter)
/// and VideoToolbox.
///
/// Capability honesty rules:
///  - supportsHdr / supportsAlpha come from real VideoToolbox probes
///    (a throwaway 64x64 compression session with the Main10 profile /
///    alpha-channel property actually set), never from a device model list.
///  - The 10-bit pipeline (HDR, or 10-bit SDR) is a pass-through
///    reader/writer path: it cannot resize or retime, so a profile that
///    differs from the source fails with `hdr_transform_not_supported` /
///    `ten_bit_transform_not_supported` instead of silently changing the
///    request. SDR 8-bit exports go through a video composition that
///    honours size and frame rate.
///  - Anything this build cannot honour fails with a precise typed error.
public class MobileVideoProPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private var eventSink: FlutterEventSink?
    private var jobs: [String: VideoExportJob] = [:]
    private let jobsLock = NSLock()

    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = MobileVideoProPlugin()
        let methods = FlutterMethodChannel(name: "mobile_video_pro/export", binaryMessenger: registrar.messenger())
        let events = FlutterEventChannel(name: "mobile_video_pro/progress", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(instance, channel: methods)
        events.setStreamHandler(instance)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getCapabilities":
            result(buildCapabilities())
        case "export":
            guard let args = call.arguments as? [String: Any] else {
                result(FlutterError(code: "invalid_arguments", message: "Export arguments must be a map.", details: nil))
                return
            }
            startExport(args: args, result: result)
        case "cancel":
            let args = call.arguments as? [String: Any]
            if let jobId = args?["jobId"] as? String {
                cancelJob(jobId)
            }
            result(nil)
        case "reverseClip":
            // The reverse pre-render pass is Android-only (plain
            // MediaCodec work in NativeMedia.kt); the iOS build is
            // parked and the app does not offer the flow here.
            result(FlutterError(
                code: "reverse_not_supported",
                message: "Reverse rendering is not available in the iOS build.",
                details: nil))
        case "compositeOverlays":
            // The overlay composite pass is Android-only (OpenGL
            // ES + MediaCodec in NativeMedia.kt); the iOS build is
            // parked and the app does not offer the flow here.
            result(FlutterError(
                code: "composite_not_supported",
                message: "Overlay compositing is not available in the iOS build.",
                details: nil))
        case "gradeVideo":
            // The spatial GL grade pass is Android-only (OpenGL
            // ES + MediaCodec in NativeMedia.kt); the iOS build
            // is parked and the app does not offer the flow here.
            result(FlutterError(
                code: "grade_not_supported",
                message: "Spatial grading is not available in the iOS build.",
                details: nil))
        case "motionBlurClip":
            // The motion-blur pre-render is Android-only (plain
            // MediaCodec work in NativeMedia.kt); the iOS build
            // is parked and the app does not offer the flow here.
            result(FlutterError(
                code: "motionblur_not_supported",
                message: "Motion blur rendering is not available in the iOS build.",
                details: nil))
        case "processAudio":
            result(FlutterError(
                code: "audio_process_not_supported",
                message: "Audio processing is not available in the iOS build.",
                details: nil
            ))
        case "analyzeBeats":
            result(FlutterError(
                code: "beat_analysis_not_supported",
                message: "Beat analysis is not available in the iOS build.",
                details: nil
            ))
        case "analyzeReference":
            result(FlutterError(
                code: "reference_analysis_not_supported",
                message: "Reference analysis is not available in the iOS build.",
                details: nil
            ))
        case "startJobService", "updateJobService", "finishJobService":
            result(FlutterError(
                code: "jobs_not_supported",
                message: "Background jobs are not available in the iOS build.",
                details: nil
            ))
        case "compositePhoto":
            result(FlutterError(
                code: "photo_composite_not_supported",
                message: "Photo compositing is not available in the iOS build.",
                details: nil
            ))
        case "computePeaks":
            result(FlutterError(
                code: "audio_peaks_not_supported",
                message: "Waveform peaks are not available in the iOS build.",
                details: nil
            ))
        case "mixAudio":
            result(FlutterError(
                code: "audio_mix_not_supported",
                message: "Audio mixing is not available in the iOS build.",
                details: nil
            ))
        case "renderAudioFx":
            result(FlutterError(
                code: "audio_fx_not_supported",
                message: "Audio effects are not available in the iOS build.",
                details: nil
            ))
        case "blendAudio":
            result(FlutterError(
                code: "blend_not_supported",
                message: "DJ blend is not available in the iOS build.",
                details: nil
            ))
        case "stabilizeClip":
            // The LockSteady pre-render is Android-only (plain
            // MediaCodec work in NativeMedia.kt); the iOS build
            // is parked and the app does not offer the flow here.
            result(FlutterError(
                code: "stabilize_not_supported",
                message: "Stabilize rendering is not available in the iOS build.",
                details: nil))
        case "followClip":
            // The Auto Follow pre-render is Android-only (plain
            // MediaCodec work in NativeMedia.kt); the iOS build
            // is parked and the app does not offer the flow here.
            result(FlutterError(
                code: "follow_not_supported",
                message: "Auto Follow rendering is not available in the iOS build.",
                details: nil))
        case "trackPoint":
            // The 2D point tracker is Android-only (plain
            // MediaCodec work in NativeMedia.kt); the iOS build
            // is parked and the app does not offer the flow here.
            result(FlutterError(
                code: "track_not_supported",
                message: "Point tracking is not available in the iOS build.",
                details: nil))
        case "cutoutClip":
            // The Finder cutout pre-render is Android-only (ONNX
            // Runtime + MediaCodec in NativeMedia.kt); the iOS
            // build is parked and the app does not offer the
            // flow here.
            result(FlutterError(
                code: "cutout_not_supported",
                message: "Cutout rendering is not available in the iOS build.",
                details: nil))
        case "cutoutAlphaClip":
            // The transparent Finder cutout is Android-only
            // (ONNX Runtime + MediaCodec in NativeMedia.kt);
            // the iOS build is parked and the app does not
            // offer the flow here.
            result(FlutterError(
                code: "cutout_alpha_not_supported",
                message: "Transparent cutout rendering is not available in the iOS build.",
                details: nil))
        case "keyedStillPreview":
            // The chroma-key preview still is Android-only (the
            // CPU still pipeline in MobileVideoProPlugin.kt); the
            // iOS build is parked and the app does not offer the
            // flow here.
            result(FlutterError(
                code: "keyed_still_not_supported",
                message: "The chroma key preview is not available in the iOS build.",
                details: nil))
        case "analyzeScopes":
            // The colour scopes analysis is Android-only (plain
            // bitmap work beside the Media3 grade); the iOS build
            // is parked and the app does not offer the flow here.
            result(FlutterError(
                code: "scopes_not_supported",
                message: "Colour scopes are not available in the iOS build.",
                details: nil))
        case "applyLutToImages", "analyzeImage":
            // The colour-grade still pipeline is Android-only
            // (plain bitmap LUT work beside the Media3 grade);
            // the iOS build is parked and the app does not offer
            // the flow here.
            result(FlutterError(
                code: "grade_not_supported",
                message: "Colour grading is not available in the iOS build.",
                details: nil))
        case "scoreFrames":
            result(FlutterError(
                code: "thumbnail_scoring_not_supported",
                message: "Thumbnail scoring is not available in the iOS build.",
                details: nil
            ))
        case "extractFrames":
            let args = call.arguments as? [String: Any]
            extractFrames(
                sourcePath: args?["sourcePath"] as? String,
                timestampsMs: (args?["timestampsMs"] as? [NSNumber])?.map { $0.intValue },
                heightPx: (args?["heightPx"] as? NSNumber)?.intValue ?? 96,
                result: result
            )
        case "publishToGallery":
            let args = call.arguments as? [String: Any]
            publishToGallery(path: args?["path"] as? String, result: result)
        case "shareFile":
            let args = call.arguments as? [String: Any]
            shareFile(path: args?["path"] as? String, result: result)
        case "shareText":
            let args = call.arguments as? [String: Any]
            shareText(text: args?["text"] as? String, result: result)
        case "openUrl":
            let args = call.arguments as? [String: Any]
            if let urlString = args?["url"] as? String,
               let url = URL(string: urlString) {
                UIApplication.shared.open(url)
                result(nil)
            } else {
                result(FlutterError(code: "open_failed",
                                    message: "No URL to open.",
                                    details: nil))
            }
        case "readAiKey":
            // Connect AI keys arrive with the iOS build; "no
            // key" keeps the panel in its honest unconnected
            // state.
            result(nil)
        case "saveAiKey", "deleteAiKey":
            result(FlutterError(code: "ai_keys_not_supported",
                                message: "AI keys arrive with the iOS build.",
                                details: nil))
        case "licenseLoad", "deviceFingerprint", "shieldReport":
            // Vydra Pass arrives with the iOS build; "no state"
            // keeps the premium core in its honest unstarted
            // state, and reads never throw.
            result(nil)
        case "licenseSave", "licenseWipe":
            result(FlutterError(code: "license_not_supported",
                                message: "Vydra Pass arrives with the iOS build.",
                                details: nil))
        case "billingStatus":
            // Pass purchases arrive with the iOS build (and its
            // store billing); reporting unavailable keeps the
            // Premium screen in its honest state.
            result(["available": false, "code": -1])
        case "billingProducts":
            result([])
        case "billingBuy", "billingRestore":
            result(FlutterError(code: "billing_not_supported",
                                message: "Pass purchases arrive with the iOS build.",
                                details: nil))
        case "takePendingPlanLink":
            // Simple Door deep links arrive with the iOS build;
            // the Dart side treats nil as "no link", never an
            // error.
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }

    // ------------------------------------------------------------------
    // Capabilities — probed with real VideoToolbox sessions.
    // ------------------------------------------------------------------

    /// Creates a throwaway encoder session; when `configure` is given, the
    /// probe only passes if that property can actually be set on it.
    private func vtSessionAvailable(
        codec: CMVideoCodecType,
        configure: ((VTCompressionSession) -> OSStatus)? = nil
    ) -> Bool {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 64, height: 64, codecType: codec,
            encoderSpecification: nil, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &session)
        guard status == noErr, let session = session else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        if let configure = configure {
            return configure(session) == noErr
        }
        return true
    }

    private func hevcMain10Available() -> Bool {
        vtSessionAvailable(codec: kCMVideoCodecType_HEVC) { session in
            VTSessionSetProperty(
                session,
                key: kVTCompressionPropertyKey_ProfileLevel,
                value: kVTProfileLevel_HEVC_Main10_AutoLevel)
        }
    }

    private func hevcAlphaAvailable() -> Bool {
        if #available(iOS 14.0, *) {
            return vtSessionAvailable(codec: kCMVideoCodecType_HEVCWithAlpha) { session in
                VTSessionSetProperty(
                    session,
                    key: kVTCompressionPropertyKey_AlphaChannelMode,
                    value: kVTAlphaChannelMode_PremultipliedAlpha)
            }
        }
        return false
    }

    private func buildCapabilities() -> [String: Any] {
        var videoCodecs: [String] = []
        if vtSessionAvailable(codec: kCMVideoCodecType_H264) { videoCodecs.append("h264") }
        if vtSessionAvailable(codec: kCMVideoCodecType_HEVC) { videoCodecs.append("hevc") }
        if vtSessionAvailable(codec: kCMVideoCodecType_AppleProRes422) { videoCodecs.append("proRes") }
        let alpha = hevcAlphaAvailable()
        if alpha { videoCodecs.append("hevcWithAlpha") }
        let reason: String?
        if alpha {
            reason = nil
        } else if #available(iOS 14.0, *) {
            reason = "hevc_alpha_encoder_unavailable"
        } else {
            reason = "ios_version_below_14"
        }
        return [
            "platform": "ios",
            // The AVFoundation pipeline below is compiled into this plugin,
            // so export is genuinely wired.
            "engineConfigured": true,
            "videoCodecs": videoCodecs,
            "audioCodecs": ["aac", "pcm"],
            "supportsHdr": hevcMain10Available(),
            "supportsAlpha": alpha,
            "aafAvailable": false,
            "alphaReason": reason ?? NSNull(),
        ]
    }

    // ------------------------------------------------------------------
    // Argument helpers (Flutter delivers numbers/bools as NSNumber).
    // ------------------------------------------------------------------

    private func stringValue(_ value: Any?) -> String? { value as? String }
    private func intValue(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }
    private func doubleValue(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
    private func boolValue(_ value: Any?) -> Bool? { (value as? NSNumber)?.boolValue }

    // ------------------------------------------------------------------
    // Export — AVAssetReader + AVAssetWriter.
    // ------------------------------------------------------------------

    private func startExport(args: [String: Any], result: @escaping FlutterResult) {
        func fail(_ code: String, _ message: String) {
            result(FlutterError(code: code, message: message, details: nil))
        }

        // Every key of ExportConfig.toMap() is consumed here.
        let inputPath = stringValue(args["inputPath"]) ?? ""
        let outputPath = stringValue(args["outputPath"]) ?? ""
        let profile = args["profile"] as? [String: Any] ?? [:]
        let videoCodec = stringValue(args["videoCodec"]) ?? "h264"
        let audioCodec = stringValue(args["audioCodec"]) ?? "aac"
        let dynamicRange = stringValue(args["dynamicRange"]) ?? "sdr"
        let pixelDepth = stringValue(args["pixelDepth"]) ?? "eightBit"
        let preserveAlpha = boolValue(args["preserveAlpha"]) ?? false
        // muteAudio (sent only when true) silences the export the
        // same way includeAudio=false does: the audio reader/writer
        // pipeline below is simply never built, so the output file
        // carries no audio track.
        let includeAudio = (boolValue(args["includeAudio"]) ?? true) &&
            !(boolValue(args["muteAudio"]) ?? false)
        let watermarkMap = args["watermark"] as? [String: Any]
        let metadata = args["metadata"] as? [String: Any] ?? [:]

        // Trim keys are part of the ExportConfig contract and the Android
        // build honours them (Media3 clipping). This iOS reader/writer
        // pipeline cannot apply a trim range yet, so refuse rather than
        // silently export the untrimmed file.
        if args["trimStartMs"] != nil || args["trimEndMs"] != nil {
            fail("trim_not_supported",
                 "Trimmed export is not connected in the iOS build; " +
                 "export without a trim range or use Android.")
            return
        }

        // Segmented export (several kept ranges of the same input,
        // concatenated) is part of the ExportConfig contract and the
        // Android build honours it (Media3 sequence). This iOS
        // pipeline renders a single pass over one asset, so refuse
        // rather than silently export only part of the edit.
        if args["segments"] != nil {
            fail("segments_not_supported",
                 "Segmented export is not connected in the iOS build; " +
                 "export a single range or use Android.")
            return
        }

        // Multi-clip export (a timeline of clips, each a range of
        // its own source file, concatenated) is part of the
        // ExportConfig contract and the Android build honours it
        // (Media3 sequence of per-source items). This iOS pipeline
        // renders a single pass over one asset, so refuse rather
        // than silently export only the first clip. (The app only
        // sends `clips` for real edits; an untouched single clip
        // still exports through the plain path above.)
        if args["clips"] != nil {
            fail("clips_not_supported",
                 "Multi-clip export is not connected in the iOS build; " +
                 "export an untouched single clip or use Android.")
            return
        }

        // Text overlays are part of the ExportConfig contract and
        // the Android build honours them (Media3 TextOverlay items
        // split at window boundaries). This iOS pipeline has no
        // overlay compositing yet, so refuse rather than silently
        // export the video without its text.
        if args["texts"] != nil {
            fail("texts_not_supported",
                 "Text overlays are not connected in the iOS build; " +
                 "export without text overlays or use Android.")
            return
        }

        // Platform export presets (an explicit target frame) are
        // part of the ExportConfig contract and the Android build
        // honours them (Media3 Presentation, crop-to-fill). This
        // iOS pipeline renders at the profile's frame only, so
        // refuse rather than silently export the source frame at
        // the wrong size.
        if args["targetWidth"] != nil || args["targetHeight"] != nil {
            fail("preset_not_supported",
                 "Platform export presets are not connected in the iOS build; " +
                 "export at the source size or use Android.")
            return
        }

        // Extra audio tracks are part of the ExportConfig
        // contract and the Android build honours them (one
        // gap-led Media3 sequence per track, mixed by the
        // Composition). This iOS pipeline renders a single
        // asset's audio only, so refuse rather than silently
        // export without the extra tracks.
        if args["audioTracks"] != nil {
            fail("audio_tracks_not_supported",
                 "Extra audio tracks are not connected in the iOS build; " +
                 "export without extra audio tracks or use Android.")
            return
        }

        // A colour grade (a 3D LUT) is part of the ExportConfig
        // contract and the Android build honours it (Media3
        // SingleColorLut on every item). This iOS pipeline has
        // no LUT stage yet, so refuse rather than silently
        // export the ungraded picture.
        if args["lutCube"] != nil {
            fail("grade_not_supported",
                 "Colour grading is not connected in the iOS build; " +
                 "export without a colour grade or use Android.")
            return
        }

        _ = stringValue(profile["id"]) // profile id: read per the contract
        let targetWidth = intValue(profile["width"]) ?? 0
        let targetHeight = intValue(profile["height"]) ?? 0
        let frameRate = intValue(profile["frameRate"]) ?? 30
        let videoBitrate = intValue(profile["videoBitrate"]) ?? 10_000_000

        let fileManager = FileManager.default
        if inputPath.isEmpty || !fileManager.fileExists(atPath: inputPath) {
            fail("input_missing", "Input file does not exist: \(inputPath)")
            return
        }
        if outputPath.isEmpty {
            fail("missing_output", "Output path is required.")
            return
        }
        if targetWidth <= 0 || targetHeight <= 0 {
            fail("invalid_arguments", "Profile width/height must be positive.")
            return
        }
        if audioCodec == "opus" {
            fail("codec_not_supported", "Opus encoding is not available through AVAssetWriter.")
            return
        }

        let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            fail("export_failed", "Input has no video track.")
            return
        }

        let wantsHdr = dynamicRange == "hdr10" || dynamicRange == "hlg"
        let wantsTenBitPipeline = wantsHdr || pixelDepth == "tenBit"
        let wantsAlpha = preserveAlpha || videoCodec == "hevcWithAlpha"
        let main10 = hevcMain10Available()

        // --- Typed boundaries first: never silently produce a lesser file.
        if wantsAlpha {
            if wantsHdr {
                fail("hdr_not_supported", "HDR with alpha is not supported by the iOS pipeline.")
                return
            }
            if videoCodec != "hevcWithAlpha" && videoCodec != "proRes" {
                fail("alpha_not_supported", "Codec \(videoCodec) cannot preserve alpha.")
                return
            }
            if videoCodec == "hevcWithAlpha" && !hevcAlphaAvailable() {
                fail("alpha_not_supported",
                     "HEVC-with-alpha encoding is unavailable on this device.")
                return
            }
        }
        if wantsHdr {
            if videoCodec != "hevc" {
                fail("hdr_not_supported",
                     "HDR export requires the HEVC codec in this toolkit (requested: \(videoCodec)).")
                return
            }
            if !main10 {
                fail("hdr_not_supported", "This device cannot encode HEVC Main10 (HDR).")
                return
            }
            // Refuse to re-tag material whose transfer function differs.
            if let sourceTransfer = sourceTransferFunction(of: videoTrack),
               let expected = expectedTransferFunction(for: dynamicRange),
               sourceTransfer != (expected as String) {
                fail("hdr_not_supported",
                     "Source transfer function (\(sourceTransfer)) does not match the requested \(dynamicRange).")
                return
            }
        }
        if pixelDepth == "tenBit" && !wantsHdr {
            if videoCodec != "hevc" {
                fail("pixel_depth_not_supported",
                     "10-bit output requires the HEVC Main10 pipeline (requested: \(videoCodec)).")
                return
            }
            if !main10 {
                fail("pixel_depth_not_supported", "This device cannot encode HEVC Main10 (10-bit).")
                return
            }
        }
        if wantsTenBitPipeline {
            // The 10-bit path passes frames through: no resize, no retime,
            // no watermark compositing. Refuse rather than approximate.
            let naturalWidth = Int(videoTrack.naturalSize.width)
            let naturalHeight = Int(videoTrack.naturalSize.height)
            let sourceFps = Double(videoTrack.nominalFrameRate)
            if targetWidth != naturalWidth || targetHeight != naturalHeight ||
                abs(sourceFps - Double(frameRate)) > 0.51 {
                fail(wantsHdr ? "hdr_transform_not_supported" : "ten_bit_transform_not_supported",
                     "The iOS 10-bit pipeline does not resize or convert frame rate; " +
                     "the profile must match the source (\(naturalWidth)x\(naturalHeight) @ \(sourceFps) fps).")
                return
            }
            if watermarkMap != nil {
                fail("watermark_not_supported",
                     "Watermarks are not available in the 10-bit/HDR pipeline.")
                return
            }
        }

        // Resolve the SDR writer codec and profile level.
        var writerCodec: AVVideoCodecType = .h264
        var writerProfileLevel: String?
        if !wantsTenBitPipeline {
            switch videoCodec {
            case "h264":
                writerCodec = .h264
                writerProfileLevel = AVVideoProfileLevelH264HighAutoLevel
            case "hevc":
                writerCodec = .hevc
                writerProfileLevel = AVVideoProfileLevelH265MainAutoLevel
            case "hevcWithAlpha":
                writerCodec = .hevcWithAlpha
            case "proRes":
                let cmType: CMVideoCodecType = preserveAlpha
                    ? kCMVideoCodecType_AppleProRes4444
                    : kCMVideoCodecType_AppleProRes422
                guard vtSessionAvailable(codec: cmType) else {
                    fail("codec_not_supported", "ProRes encoding is not available on this device.")
                    return
                }
                writerCodec = preserveAlpha ? .proRes4444 : .proRes422
            default:
                fail("codec_not_supported",
                     "Video codec '\(videoCodec)' has no iOS encoder path in this toolkit.")
                return
            }
        }

        // Watermark: load the image up front so a bad asset fails fast.
        var watermark: WatermarkSpec?
        if let wm = watermarkMap {
            let assetPath = stringValue(wm["assetPath"]) ?? ""
            guard let image = loadCGImage(path: assetPath) else {
                fail("input_missing",
                     "Watermark asset does not exist or is not an image: \(assetPath)")
                return
            }
            watermark = WatermarkSpec(
                image: image,
                x: doubleValue(wm["x"]) ?? 0.88,
                y: doubleValue(wm["y"]) ?? 0.92,
                widthFraction: doubleValue(wm["widthFraction"]) ?? 0.12,
                opacity: doubleValue(wm["opacity"]) ?? 0.8,
                startSeconds: Double(intValue(wm["startMs"]) ?? 0) / 1000.0,
                endSeconds: intValue(wm["endMs"]).map { Double($0) / 1000.0 },
                marginFraction: doubleValue(wm["marginFraction"]) ?? 0.03)
        }

        // --- Build reader/writer. ---
        let jobId = UUID().uuidString
        let job = VideoExportJob(id: jobId, outputPath: outputPath, result: result)
        job.durationSeconds = CMTimeGetSeconds(asset.duration)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            fail("export_failed", "Could not create the asset reader: \(error.localizedDescription)")
            return
        }
        let writer: AVAssetWriter
        do {
            if fileManager.fileExists(atPath: outputPath) {
                try? fileManager.removeItem(atPath: outputPath)
            }
            let parent = (outputPath as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                try? fileManager.createDirectory(atPath: parent, withIntermediateDirectories: true)
            }
            writer = try AVAssetWriter(
                url: URL(fileURLWithPath: outputPath),
                fileType: fileType(forPath: outputPath))
        } catch {
            fail("export_failed", "Could not create the asset writer: \(error.localizedDescription)")
            return
        }
        if !metadata.isEmpty {
            writer.metadata = metadataItems(from: metadata)
        }
        job.reader = reader
        job.writer = writer

        let videoOutput: AVAssetReaderOutput
        let videoSettings: [String: Any]
        if wantsTenBitPipeline {
            let output = AVAssetReaderTrackOutput(
                track: videoTrack,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String:
                        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                ])
            output.alwaysCopiesSampleData = false
            videoOutput = output
            let colorProperties: [String: Any]
            switch dynamicRange {
            case "hdr10":
                colorProperties = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
                ]
            case "hlg":
                colorProperties = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
                ]
            default: // 10-bit SDR keeps BT.709 tags.
                colorProperties = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ]
            }
            videoSettings = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: targetWidth,
                AVVideoHeightKey: targetHeight,
                // Color tags belong at the top level of the writer
                // settings; nested inside the compression properties
                // they are ignored and HDR output would be mistagged.
                AVVideoColorPropertiesKey: colorProperties,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: videoBitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH265Main10AutoLevel,
                    AVVideoExpectedSourceFrameRateKey: frameRate,
                ] as [String: Any],
            ]
        } else {
            guard let composition = makeVideoComposition(
                track: videoTrack, asset: asset,
                width: targetWidth, height: targetHeight, frameRate: frameRate)
            else {
                fail("export_failed", "Could not build the video composition.")
                return
            }
            let output = AVAssetReaderVideoCompositionOutput(
                videoTracks: [videoTrack],
                videoSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ])
            output.videoComposition = composition
            output.alwaysCopiesSampleData = false
            videoOutput = output
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: videoBitrate,
                AVVideoExpectedSourceFrameRateKey: frameRate,
            ]
            if let writerProfileLevel = writerProfileLevel {
                compression[AVVideoProfileLevelKey] = writerProfileLevel
            }
            videoSettings = [
                AVVideoCodecKey: writerCodec,
                AVVideoWidthKey: targetWidth,
                AVVideoHeightKey: targetHeight,
                AVVideoCompressionPropertiesKey: compression,
            ]
        }
        guard reader.canAdd(videoOutput) else {
            fail("export_failed", "The reader rejected the video output.")
            return
        }
        reader.add(videoOutput)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            fail("export_failed", "The writer rejected the video settings (codec/size unsupported).")
            return
        }
        writer.add(videoInput)
        job.videoInput = videoInput

        var audioOutput: AVAssetReaderOutput?
        var audioInput: AVAssetWriterInput?
        if includeAudio, let audioTrack = asset.tracks(withMediaType: .audio).first {
            let output = AVAssetReaderAudioMixOutput(
                audioTracks: [audioTrack],
                audioSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsNonInterleaved: false,
                ])
            let settings: [String: Any]
            if audioCodec == "pcm" {
                settings = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsFloatKey: false,
                ]
            } else { // aac
                settings = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 192_000,
                ]
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(output), writer.canAdd(input) else {
                fail("export_failed", "The audio pipeline rejected the requested settings.")
                return
            }
            reader.add(output)
            writer.add(input)
            audioOutput = output
            audioInput = input
            job.audioInput = input
        }

        jobsLock.lock()
        jobs[jobId] = job
        jobsLock.unlock()

        guard writer.startWriting() else {
            removeJob(job)
            fail("export_failed",
                 "The asset writer failed to start: \(writer.error?.localizedDescription ?? "unknown error")")
            return
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            removeJob(job)
            fail("export_failed",
                 "The asset reader failed to start: \(reader.error?.localizedDescription ?? "unknown error")")
            return
        }
        writer.startSession(atSourceTime: .zero)

        job.timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self, weak job] _ in
            guard let self = self, let job = job, !job.cancelled else { return }
            let duration = job.durationSeconds
            let progress = duration > 0
                ? min(1.0, max(0.0, job.lastVideoSeconds / duration))
                : 0.0
            self.eventSink?(["jobId": job.id, "progress": progress, "state": "running"])
        }

        let group = DispatchGroup()
        let videoQueue = DispatchQueue(label: "dev.mobilevideopro.export.video.\(jobId)")
        group.enter()
        videoInput.requestMediaDataWhenReady(on: videoQueue) {
            while videoInput.isReadyForMoreMediaData {
                if job.cancelled {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                guard let sample = videoOutput.copyNextSampleBuffer() else {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                job.lastVideoSeconds = CMTimeGetSeconds(pts)
                if let watermark = watermark,
                   let buffer = CMSampleBufferGetImageBuffer(sample) {
                    let t = CMTimeGetSeconds(pts)
                    if t >= watermark.startSeconds &&
                        (watermark.endSeconds == nil || t <= watermark.endSeconds!) {
                        self.drawWatermark(into: buffer, spec: watermark)
                    }
                }
                if !videoInput.append(sample) {
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }
            }
        }
        if let audioInput = audioInput, let audioOutput = audioOutput {
            let audioQueue = DispatchQueue(label: "dev.mobilevideopro.export.audio.\(jobId)")
            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    if job.cancelled {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    guard let sample = audioOutput.copyNextSampleBuffer() else {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                    if !audioInput.append(sample) {
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.finishExport(job)
        }
    }

    private func removeJob(_ job: VideoExportJob) {
        jobsLock.lock()
        jobs.removeValue(forKey: job.id)
        jobsLock.unlock()
    }

    private func finishExport(_ job: VideoExportJob) {
        job.timer?.invalidate()
        removeJob(job)
        if job.cancelled {
            try? FileManager.default.removeItem(atPath: job.outputPath)
            job.completeOnce {
                job.result(FlutterError(code: "export_cancelled", message: "Export was cancelled.", details: nil))
            }
            return
        }
        guard let writer = job.writer else { return }
        writer.finishWriting {
            DispatchQueue.main.async {
                if writer.status == .completed {
                    let size = (try? FileManager.default.attributesOfItem(atPath: job.outputPath))?[.size] as? NSNumber
                    if let size = size, size.intValue > 0 {
                        self.eventSink?(["jobId": job.id, "progress": 1.0, "state": "completed"])
                        job.completeOnce {
                            job.result([
                                "jobId": job.id,
                                "outputPath": job.outputPath,
                                "status": "completed",
                            ])
                        }
                    } else {
                        job.completeOnce {
                            job.result(FlutterError(
                                code: "export_failed",
                                message: "The writer completed but the output file is missing or empty.",
                                details: nil))
                        }
                    }
                } else {
                    job.completeOnce {
                        job.result(FlutterError(
                            code: "export_failed",
                            message: writer.error?.localizedDescription ?? "Export failed.",
                            details: nil))
                    }
                }
            }
        }
    }

    private func cancelJob(_ jobId: String) {
        jobsLock.lock()
        let job = jobs[jobId]
        jobsLock.unlock()
        guard let job = job else { return }
        job.cancelled = true
        job.timer?.invalidate()
        job.reader?.cancelReading()
        job.videoInput?.markAsFinished()
        job.audioInput?.markAsFinished()
        job.writer?.cancelWriting()
        removeJob(job)
        try? FileManager.default.removeItem(atPath: job.outputPath)
        // Complete immediately: the media loops drain asynchronously and
        // finishExport's completion is guarded by completeOnce.
        job.completeOnce {
            job.result(FlutterError(code: "export_cancelled", message: "Export was cancelled.", details: nil))
        }
    }

    // ------------------------------------------------------------------
    // Export helpers.
    // ------------------------------------------------------------------

    /// Scale-to-fit composition honouring the source's preferred transform
    /// (rotation), the target render size and the target frame rate.
    private func makeVideoComposition(
        track: AVAssetTrack, asset: AVAsset,
        width: Int, height: Int, frameRate: Int
    ) -> AVMutableVideoComposition? {
        let composition = AVMutableVideoComposition()
        composition.renderSize = CGSize(width: width, height: height)
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let naturalRect = CGRect(origin: .zero, size: track.naturalSize)
        let corrected = naturalRect.applying(track.preferredTransform)
        var transform = track.preferredTransform
        transform = transform.concatenating(
            CGAffineTransform(translationX: -corrected.minX, y: -corrected.minY))
        let scale = min(
            CGFloat(width) / abs(corrected.width),
            CGFloat(height) / abs(corrected.height))
        transform = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        transform = transform.concatenating(CGAffineTransform(
            translationX: (CGFloat(width) - abs(corrected.width) * scale) / 2,
            y: (CGFloat(height) - abs(corrected.height) * scale) / 2))
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        composition.instructions = [instruction]
        return composition
    }

    /// Draws the watermark into a BGRA frame. The context is flipped so the
    /// image lands upright at the config's top-origin anchor point.
    private func drawWatermark(into pixelBuffer: CVPixelBuffer, spec: WatermarkSpec) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue |
            CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: baseAddress, width: width, height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo)
        else { return }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let image = spec.image
        let wmWidth = Double(width) * spec.widthFraction
        let wmHeight = wmWidth * Double(image.height) / Double(max(1, image.width))
        let margin = spec.marginFraction
        let centerX = min(max(spec.x, margin), 1.0 - margin) * Double(width)
        let centerY = min(max(spec.y, margin), 1.0 - margin) * Double(height)
        let rect = CGRect(
            x: centerX - wmWidth / 2, y: centerY - wmHeight / 2,
            width: wmWidth, height: wmHeight)
        context.setAlpha(CGFloat(spec.opacity))
        context.draw(image, in: rect)
    }

    private func loadCGImage(path: String) -> CGImage? {
        guard !path.isEmpty,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return image
    }

    private func sourceTransferFunction(of track: AVAssetTrack) -> String? {
        let descriptions = track.formatDescriptions as? [CMFormatDescription] ?? []
        guard let description = descriptions.first,
              let extensions = CMFormatDescriptionGetExtensions(description) as? [String: Any]
        else { return nil }
        return extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
    }

    private func expectedTransferFunction(for dynamicRange: String) -> CFString? {
        switch dynamicRange {
        case "hdr10": return kCMTransferFunction_SMPTE_ST_2084_PQ
        case "hlg": return kCMTransferFunction_ITU_R_2100_HLG
        default: return nil
        }
    }

    private func metadataItems(from metadata: [String: Any]) -> [AVMetadataItem] {
        metadata.compactMap { key, value in
            guard let stringValue = value as? String else { return nil }
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = key as NSString
            item.value = stringValue as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
    }

    private func fileType(forPath path: String) -> AVFileType {
        switch (path as NSString).pathExtension.lowercased() {
        case "mov": return .mov
        case "m4v": return .m4v
        default: return .mp4
        }
    }

    // ------------------------------------------------------------------
    // Frame extraction — AVAssetImageGenerator stills for the
    // timeline filmstrip. One batched call: every requested
    // timestamp becomes one JPEG in the app's cache directory
    // (frames/<source key>/<timestampMs>.jpg), and the result is
    // the paths in request order with nulls where a frame could
    // not be grabbed. The key folds in the file size, so a
    // replaced source file never serves stale frames, while an
    // unchanged source is a pure cache hit. The work runs on a
    // background queue; only the result returns on the main
    // queue, so the channel never blocks the UI.
    // ------------------------------------------------------------------

    /// A deterministic string hash (DJB2 over the UTF-8 bytes).
    /// Swift's own hashValue is randomised per process, which
    /// would defeat an on-disk cache keyed by it.
    private func stableSourceKey(_ path: String, fileSize: Int) -> String {
        var hash: UInt64 = 5381
        for byte in path.utf8 {
            hash = (hash &* 33) &+ UInt64(byte)
        }
        return String(hash, radix: 16) + "_" + String(fileSize)
    }

    private func extractFrames(
        sourcePath: String?,
        timestampsMs: [Int]?,
        heightPx: Int,
        result: @escaping FlutterResult
    ) {
        guard let sourcePath = sourcePath, !sourcePath.isEmpty,
              FileManager.default.fileExists(atPath: sourcePath)
        else {
            result(FlutterError(code: "input_missing",
                                message: "Source file does not exist: \(sourcePath ?? "")",
                                details: nil))
            return
        }
        guard let timestampsMs = timestampsMs else {
            result(FlutterError(code: "invalid_arguments",
                                message: "timestampsMs is required.",
                                details: nil))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = self.extractFramesBlocking(
                sourcePath: sourcePath,
                timestampsMs: timestampsMs,
                heightPx: heightPx
            )
            DispatchQueue.main.async {
                result(paths)
            }
        }
    }

    private func extractFramesBlocking(
        sourcePath: String,
        timestampsMs: [Int],
        heightPx: Int
    ) -> [Any] {
        let fileManager = FileManager.default
        let fileSize = (try? fileManager.attributesOfItem(atPath: sourcePath))?[.size]
            as? Int ?? 0
        let sourceKey = stableSourceKey(sourcePath, fileSize: fileSize)
        guard let caches = fileManager.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first else {
            return timestampsMs.map { _ in NSNull() }
        }
        let framesDir = caches
            .appendingPathComponent("frames", isDirectory: true)
            .appendingPathComponent(sourceKey, isDirectory: true)
        try? fileManager.createDirectory(
            at: framesDir, withIntermediateDirectories: true
        )

        let asset = AVURLAsset(url: URL(fileURLWithPath: sourcePath))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Nearest-keyframe grabs: the same speed/accuracy tradeoff
        // as Android's OPTION_CLOSEST_SYNC thumbnails.
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        // Scale to the requested height, keeping the source's
        // aspect ratio (derived from the first video track).
        if let track = asset.tracks(withMediaType: .video).first {
            let natural = track.naturalSize.applying(track.preferredTransform)
            let naturalHeight = abs(natural.height)
            let naturalWidth = abs(natural.width)
            if naturalHeight > 0 && naturalWidth > 0 {
                let scale = Double(heightPx) / Double(naturalHeight)
                generator.maximumSize = CGSize(
                    width: (Double(naturalWidth) * scale).rounded(),
                    height: Double(heightPx)
                )
            }
        }

        var paths: [Any] = []
        paths.reserveCapacity(timestampsMs.count)
        for timestampMs in timestampsMs {
            let outURL = framesDir.appendingPathComponent("\(timestampMs).jpg")
            if fileManager.fileExists(atPath: outURL.path),
               (try? fileManager.attributesOfItem(atPath: outURL.path))?[.size]
                   as? Int ?? 0 > 0 {
                paths.append(outURL.path)
                continue
            }
            let time = CMTime(value: CMTimeValue(timestampMs), timescale: 1000)
            guard let cgImage = try? generator.copyCGImage(at: time, actualTime: nil),
                  let data = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8)
            else {
                paths.append(NSNull())
                continue
            }
            do {
                try data.write(to: outURL, options: .atomic)
                paths.append(outURL.path)
            } catch {
                paths.append(NSNull())
            }
        }
        return paths
    }

    // ------------------------------------------------------------------
    // Publishing — Photos library + share sheet.
    // ------------------------------------------------------------------

    private func publishToGallery(path: String?, result: @escaping FlutterResult) {
        guard let path = path, !path.isEmpty,
              FileManager.default.fileExists(atPath: path)
        else {
            result(FlutterError(code: "input_missing",
                                message: "No file exists at path: \(path ?? "")",
                                details: nil))
            return
        }
        let url = URL(fileURLWithPath: path)
        // Phase 7e: the Photos library holds images and videos
        // only — an audio mixdown cannot be published there.
        // Refuse with a typed error (Share still works for
        // audio via the activity sheet).
        let audioExtensions: Set<String> = [
            "m4a", "wav", "aac", "mp3", "ogg", "flac", "aif", "aiff",
        ]
        if audioExtensions.contains(url.pathExtension.lowercased()) {
            result(FlutterError(
                code: "gallery_audio_not_supported",
                message: "The Photos library cannot store audio files. Use Share to send the mixdown instead.",
                details: nil))
            return
        }
        let performSave: () -> Void = {
            var localIdentifier: String?
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                localIdentifier = request.placeholderForCreatedAsset?.localIdentifier
            }) { success, error in
                DispatchQueue.main.async {
                    if success {
                        result([
                            "path": path,
                            "status": "published",
                            "location": localIdentifier ?? "",
                        ])
                    } else {
                        result(FlutterError(
                            code: "publish_failed",
                            message: error?.localizedDescription ?? "Saving to Photos failed.",
                            details: nil))
                    }
                }
            }
        }
        let denied = {
            result(FlutterError(code: "publish_permission_denied",
                                message: "Photo library add access was denied.",
                                details: nil))
        }
        if #available(iOS 14.0, *) {
            switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
            case .authorized, .limited:
                performSave()
            case .notDetermined:
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    DispatchQueue.main.async {
                        if status == .authorized || status == .limited {
                            performSave()
                        } else {
                            denied()
                        }
                    }
                }
            default:
                denied()
            }
        } else {
            switch PHPhotoLibrary.authorizationStatus() {
            case .authorized:
                performSave()
            case .notDetermined:
                PHPhotoLibrary.requestAuthorization { status in
                    DispatchQueue.main.async {
                        if status == .authorized {
                            performSave()
                        } else {
                            denied()
                        }
                    }
                }
            default:
                denied()
            }
        }
    }

    private func shareFile(path: String?, result: @escaping FlutterResult) {
        guard let path = path, !path.isEmpty,
              FileManager.default.fileExists(atPath: path)
        else {
            result(FlutterError(code: "input_missing",
                                message: "No file exists at path: \(path ?? "")",
                                details: nil))
            return
        }
        DispatchQueue.main.async {
            let url = URL(fileURLWithPath: path)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            guard let presenter = Self.topViewController() else {
                result(FlutterError(code: "share_failed",
                                    message: "No view controller is available to present the share sheet.",
                                    details: nil))
                return
            }
            if let popover = activity.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(
                    x: presenter.view.bounds.midX, y: presenter.view.bounds.midY,
                    width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            presenter.present(activity, animated: true) {
                result(nil)
            }
        }
    }

    /// Simple Door "Ask my AI" hand-off: the share sheet
    /// carrying plain text (mirrors shareFile's presenter).
    private func shareText(text: String?, result: @escaping FlutterResult) {
        guard let text = text, !text.isEmpty else {
            result(FlutterError(code: "share_failed",
                                message: "There is no text to share.",
                                details: nil))
            return
        }
        DispatchQueue.main.async {
            let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            guard let presenter = Self.topViewController() else {
                result(FlutterError(code: "share_failed",
                                    message: "No view controller is available to present the share sheet.",
                                    details: nil))
                return
            }
            if let popover = activity.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(
                    x: presenter.view.bounds.midX, y: presenter.view.bounds.midY,
                    width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            presenter.present(activity, animated: true) {
                result(nil)
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let keyWindow = windows.first { $0.isKeyWindow } ?? windows.first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
