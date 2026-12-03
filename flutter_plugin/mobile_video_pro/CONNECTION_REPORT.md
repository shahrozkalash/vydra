# Connection Report — mobile_video_pro 0.1.0

All five previously unconnected features are now connected end to end:
native rendering, HDR, alpha, publishing, and AAF. Channel names
(`mobile_video_pro/export`, `mobile_video_pro/progress`) and the existing
method/argument contract are unchanged; the Dart public API only gained
additions. No new Dart package dependencies were added.

> **Verification level: static only.** This work was done on a machine with
> no Flutter/Dart SDK, no working Gradle and no Xcode, so nothing here has
> been compiled or run. Correctness rests on contract discipline (the tables
> in §6 were machine-checked) and careful reading. §8 lists exactly what
> only a first real build on real devices can prove. Do not treat this
> report as a build result.

## 1. Native video rendering — CONNECTED (both platforms)

**Android — Media3 Transformer 1.5.1.**
`android/build.gradle` pins `androidx.media3:media3-transformer:1.5.1`,
`media3-effect:1.5.1`, `media3-common:1.5.1` (plus `androidx.core:core:1.13.1`
for FileProvider). `MobileVideoProPlugin.kt`:

- `startExport` (line 187) consumes the full `ExportConfig.toMap()` map,
  builds a `MediaItem` from the input file URI, an `EditedMediaItem` with
  `setRemoveAudio(!includeAudio)`, `setFrameRate(frameRate)` (line 341) and
  a `Presentation.createForWidthAndHeight(width, height, LAYOUT_SCALE_TO_FIT)`
  effect for sizing, and a `DefaultEncoderFactory` whose requested
  `VideoEncoderSettings` carry the config bitrate.
- Codec selection maps the config strings to Media3 mime types
  (h264/hevc/vp9/av1; aac/opus audio) after a real encoder-presence check.
- A per-job registry (`jobs`, keyed by a generated UUID jobId) holds the
  `Transformer` and the pending Flutter result. The `Transformer.Listener`
  completes the result with `{jobId, outputPath, status: 'completed'}`
  after verifying the output file exists and is non-empty; failures return
  `export_failed` with the `ExportException` message and error code as
  details.
- Progress is polled every 250 ms via `Transformer.getProgress(ProgressHolder)`
  and forwarded to the EventChannel sink as `{jobId, progress, state}`.
- `cancel` sets the job's cancel flag and calls `Transformer.cancel()`;
  the pending export then completes with `export_cancelled` and the partial
  output file is deleted.

**iOS — AVAssetReader + AVAssetWriter.**
`MobileVideoProPlugin.swift`, `startExport` (line 207):

- SDR 8-bit exports use an `AVAssetReaderVideoCompositionOutput` with an
  `AVMutableVideoComposition` (`makeVideoComposition`, line 703) that
  honours the source's `preferredTransform`, scales to fit the profile
  size, and sets `frameDuration` from the profile frame rate. Frames are
  BGRA; the writer encodes with the config codec/profile/bitrate.
- Audio (when `includeAudio` and the source has an audio track) is decoded
  to Linear PCM by an `AVAssetReaderAudioMixOutput` and encoded as AAC
  (or written as PCM when `audioCodec == pcm`).
- Progress comes from the last appended video sample's PTS over the asset
  duration, emitted by a 0.25 s timer as `{jobId, progress, state}`.
- Completion verifies `writer.status == .completed` and a non-zero output
  file before returning `{jobId, outputPath, status: 'completed'}`;
  otherwise `export_failed` with the writer error.
- `cancel` (`cancelJob`, line 677) cancels reading/writing, deletes the
  partial file, and completes the pending result once with
  `export_cancelled` (all completions go through a `completeOnce` guard).
- Watermarks are composited per frame in the SDR path (`drawWatermark`,
  line 733): position anchor, width fraction, opacity, margin clamp and
  the start/end window are all honoured. Metadata is written as QuickTime
  metadata items.

Contract note (pre-existing, unchanged): Dart's `export()` does not send a
jobId — the native side generates it and returns it in the result and in
every progress event, so an app learns the id for `cancel` from the
progress stream while the export runs.

## 2. HDR — CONNECTED (both platforms, device-gated)

- **Android:** when `dynamicRange` is `hdr10`/`hlg`, the export runs a
  Media3 `Composition` with `HDR_MODE_KEEP_HDR` (line 423) and the HEVC
  mime type. `supportsHdr()` (line 124) is a real `MediaCodecList` query:
  an HEVC encoder must advertise `HEVCProfileMain10` plus
  `HEVCProfileMain10HDR10`/`HDR10Plus` and/or the `COLOR_FormatYUVP010`
  colour format. If HDR is requested without HEVC or without that encoder,
  the export fails with `hdr_not_supported` before anything is written.
- **iOS:** HDR (and 10-bit SDR) uses a pass-through reader/writer path:
  10-bit 420 BiPlanar reader output, HEVC writer with
  `AVVideoProfileLevelH265Main10AutoLevel` and explicit
  `AVVideoColorPropertiesKey` — BT.2020 primaries/matrix with PQ
  (`AVVideoTransferFunction_SMPTE_ST_2084_PQ`) for `hdr10`, HLG
  (`AVVideoTransferFunction_ITU_R_2100_HLG`) for `hlg`, BT.709 tags for
  10-bit SDR. `supportsHdr` comes from a VideoToolbox probe that creates a
  throwaway compression session and actually sets the Main10 profile
  (`hevcMain10Available`, line 144). The source's transfer function is read
  from its format description and a mismatch with the request fails with
  `hdr_not_supported` rather than re-tagging the material.
- **Boundary (deliberate):** the iOS 10-bit path cannot resize or retime.
  A profile whose size/FPS differ from the source fails with
  `hdr_transform_not_supported` (HDR) or `ten_bit_transform_not_supported`
  (10-bit SDR). Android 10-bit SDR fails with `pixel_depth_not_supported`
  (Media3 cannot guarantee 10-bit SDR output). No path silently falls back
  to SDR.

## 3. Alpha — CONNECTED on iOS; honest typed boundary on Android

- **iOS:** `hevcWithAlpha` exports use `AVVideoCodecType.hevcWithAlpha`
  through the BGRA composition path. `supportsAlpha` is a real probe
  (`hevcAlphaAvailable`, line 153): a VideoToolbox session for
  `kCMVideoCodecType_HEVCWithAlpha` must accept
  `kVTCompressionPropertyKey_AlphaChannelMode` (iOS 14+). ProRes with
  `preserveAlpha` uses ProRes 4444, gated by the matching VT probe.
- **Android:** there is no alpha-preserving path on stock Android —
  MediaCodec exposes no alpha-input contract for encoders and Media3
  Transformer has no alpha output. So `supportsAlpha` is `false`, the
  capabilities map carries the machine-readable `alphaReason` computed from
  the encoders present (`alphaReason()`, line 143:
  `no_alpha_capable_encoder` when no VP9/AV1 encoder exists, otherwise
  `media3_no_alpha_preserving_path`), and any alpha request fails with
  `alpha_not_supported` (reason included as error details). The channel is
  never silently dropped.
- **Dart:** `ExportCapabilities` parses `alphaReason` (and `aafAvailable`)
  in `fromMap` with backwards-compatible defaults
  (`lib/src/exporter.dart`, lines 15–16, 41–42).

## 4. Publishing — CONNECTED (new methods, both platforms)

New channel methods `publishToGallery` / `shareFile`, exposed in Dart by
`MobileVideoPublisher` (`lib/src/publisher.dart`): `publishToGallery(path)`
returns a `PublishResult {path, status, location}`; `shareFile(path)`
completes when the share sheet has been presented. Failures are
`PlatformException`s with stable codes (`input_missing`,
`publish_permission_denied`, `publish_failed`, `share_failed`).

- **Android** (`publishToGallery` line 471, `shareFile` line 546):
  API 29+ inserts into MediaStore `Movies/MobileVideoPro` with the
  `IS_PENDING` flow (no permission needed) and returns the content URI as
  `location`; API 23–28 copies into the public Movies directory and
  media-scans it (plugin manifest declares `WRITE_EXTERNAL_STORAGE`,
  `maxSdkVersion="28"`). Sharing builds an `ACTION_SEND` chooser with a
  `FileProvider` URI — the provider is declared in the plugin's
  `AndroidManifest.xml` with authority
  `${applicationId}.mobile_video_pro.fileprovider` and paths in
  `android/src/main/res/xml/mobile_video_pro_file_paths.xml`. No
  ActivityAware is needed: the chooser is started from the application
  context with `FLAG_ACTIVITY_NEW_TASK`.
- **iOS** (`publishToGallery` line 812, `shareFile` line 886):
  `PHPhotoLibrary.performChanges` with a video creation request (add-only
  authorization on iOS 14+, legacy authorization below; denial →
  `publish_permission_denied`), returning the created asset's local
  identifier as `location`. Sharing presents a
  `UIActivityViewController` from the key window's top view controller
  (popover-anchored on iPad). The podspec now links AVFoundation,
  CoreMedia, VideoToolbox, Photos and ImageIO. **Host apps must add
  `NSPhotoLibraryAddUsageDescription` to Info.plist** (documented in the
  README). PhotosUI is not linked: the plugin presents no picker.
- Social-network publishing (TikTok/Meta/YouTube upload APIs) remains out
  of scope by design — it needs platform-approved APIs/OAuth/app review.

## 5. AAF — model + writer boundary CONNECTED; binary writing delegated

Following the package's own design rule (AAF needs a vetted library or an
external conversion service), the path is connected end to end without
faking a binary writer:

- **Model (new, `lib/src/aaf.dart`):** `AafModel.fromTimeline` (line 357)
  converts a `SimpleTimeline` into a serializable AAF object model:
  Header data (byte order, AAF version, identification); per source file a
  file `AafSourceMob` whose `AafFileDescriptor` carries the sample rate,
  the referenced extent in frames and the source locator (its own slot
  references itself, the layout AAF toolkits produce for file essence) and
  a `AafMasterMob` referencing it; and a timeline `AafCompositionMob` with
  one `AafTimelineMobSlot` per track — edit rate as a rational, origin 0,
  segment a `Sequence` of `SourceClip`s (source mob id, start and length
  in frames) with `Filler`s for gaps — plus a timecode slot (`AafTimecode`:
  start 0, length = timeline duration, fps, non-drop). All frame math uses
  `AafModel.frames` (round-to-nearest at the timeline rate, the same
  rounding as the existing EDL timecode code) and `AafModel.timecode`
  produces `HH:MM:SS:FF`. MobIDs are deterministic UMID-style URNs so the
  model is diffable/testable. One honest data note: the descriptor length
  is the extent the timeline references, because the pure-Dart model does
  not probe media files for their true length.
- **Writer boundary:** `abstract class AafConverter`
  (`lib/src/aaf.dart`, line 27) with
  `Future<String> writeAaf(AafModel model, String outputPath)`.
  `MobileVideoExporter.exportAaf(timeline, outputPath, {converter})`
  (`lib/src/exporter.dart`, line 114) uses the per-call converter or the
  one registered via `MobileVideoExporter.registerAafConverter(...)`;
  with neither it throws `AafException` with code
  `aaf_converter_not_registered` — never a fake file.
- **Capability:** `ExportCapabilities.aafAvailable` is parsed from the
  native map (both natives truthfully report `false` — neither bundles an
  AAF writer) and `getCapabilities()` ORs it with a Dart-side registration,
  so it is true exactly when a converter can actually be invoked.
- **Tests:** `test/mobile_video_pro_test.dart` gained an AAF group
  (frame math/filler insertion, the SourceMob→MasterMob→CompositionMob
  reference chain, descriptor extent, timecode slot, JSON serialization),
  an export-boundary group (typed error with no converter; fake converter
  receives the model and its path is returned; registered converter is
  used), and a mock-channel capabilities group (new fields parse; missing
  fields default safely; registration flips `aafAvailable`).

## 6. Contract tables (machine-checked)

### (i) Method names — identical sets in Dart, Kotlin, Swift

| Method | Dart invokes | Kotlin handles | Swift handles |
| --- | --- | --- | --- |
| `getCapabilities` | ✓ | ✓ | ✓ |
| `export` | ✓ | ✓ | ✓ |
| `cancel` | ✓ | ✓ | ✓ |
| `publishToGallery` | ✓ | ✓ | ✓ |
| `shareFile` | ✓ | ✓ | ✓ |

Channels unchanged: MethodChannel `mobile_video_pro/export`,
EventChannel `mobile_video_pro/progress`. Progress events on both
platforms: `{jobId: String, progress: Double 0.0–1.0, state: String}`
(`running` while exporting, `completed` as the final event). Export
success result: `{jobId, outputPath, status: 'completed'}` — the exact
keys the existing Dart code reads. Publish success result:
`{path, status: 'published', location}` (`location` = MediaStore content
URI on Android, Photos local identifier on iOS).

### (ii) `ExportConfig.toMap()` keys — every key read by both natives

Top level: `inputPath`, `outputPath`, `profile`, `videoCodec`,
`audioCodec`, `dynamicRange`, `pixelDepth`, `preserveAlpha`,
`includeAudio`, `watermark`, `metadata` — all consumed in Kotlin
`startExport` and Swift `startExport`.
Profile sub-map: `id`, `width`, `height`, `frameRate`, `videoBitrate` —
all read on both platforms.
Watermark sub-map (nullable): `assetPath`, `x`, `y`, `widthFraction`,
`opacity`, `startMs`, `endMs`, `marginFraction` — all read on both
platforms (rendered on iOS SDR; on Android they are parsed and the
request then fails with `watermark_not_supported`, see §7).

### (iii) Capabilities keys — identical in Dart `fromMap`, Kotlin, Swift

`platform`, `engineConfigured`, `videoCodecs`, `audioCodecs`,
`supportsHdr`, `supportsAlpha`, `aafAvailable`, `alphaReason`.
`engineConfigured` is now `true` on both platforms because the engines are
compiled into the plugins (Media3 via gradle; AVFoundation via the
podspec). `videoCodecs`/`audioCodecs` are probed, not hardcoded.

## 7. Deliberate typed-error boundaries (not silently lesser output)

| Boundary | Behaviour |
| --- | --- |
| Android alpha | `alpha_not_supported` + `alphaReason` capability (no stock alpha path exists). |
| Android watermark | All keys parsed; request fails `watermark_not_supported`. The Media3 route (`OverlayEffect` + `BitmapOverlay`) is the follow-up. |
| Android metadata tags | Non-empty `metadata` fails `metadata_not_supported` (Media3 has no tag-writing API). iOS writes them. |
| Android 10-bit SDR | `pixel_depth_not_supported` (cannot be guaranteed). iOS supports it via Main10 + BT.709 tags. |
| iOS 10-bit resize/retime | `hdr_transform_not_supported` / `ten_bit_transform_not_supported` (pass-through path). |
| iOS HDR source mismatch | Source transfer ≠ requested → `hdr_not_supported`. |
| ProRes / VP9 / AV1 / Opus / PCM where no encoder exists | `codec_not_supported` (device-probed where applicable). |
| AAF binary writing | `aaf_converter_not_registered` until a vetted converter is registered (by design). |

## 8. First-real-build checklist (what only a real build can prove)

1. `flutter pub get && flutter test` — full Dart suite passes, including
   the new AAF and mock-channel capability tests.
2. Android build compiles against Media3 1.5.1 as written. API surface to
   confirm first if anything is off: `Transformer.addListener`,
   `Transformer.Listener.onCompleted/onError(Composition, ExportResult,
   ExportException)`, `EditedMediaItem.Builder.setFrameRate`,
   `Composition.Builder(EditedMediaItemSequence(...)).setHdrMode(
   Composition.HDR_MODE_KEEP_HDR)`, `EditedMediaItemSequence(EditedMediaItem)`
   constructor, `DefaultEncoderFactory.Builder.setRequestedVideoEncoderSettings`,
   `Effects(List, List)` constructor, `Presentation.createForWidthAndHeight`,
   `Transformer.getProgress(ProgressHolder)` / `PROGRESS_STATE_AVAILABLE`.
3. iOS build compiles against the current Xcode SDK. API surface to
   confirm first: `VTCompressionSessionCreate` argument bridging,
   `kCMVideoCodecType_HEVCWithAlpha` + `kVTCompressionPropertyKey_AlphaChannelMode`
   (iOS 14+), `AVVideoCodecType.hevcWithAlpha` writer settings,
   `AVVideoColorPropertiesKey` nested inside
   `AVVideoCompressionPropertiesKey`, `track.formatDescriptions`
   bridging to `[CMFormatDescription]`, `PHAssetChangeRequest`
   creation-request return type. (`asset.tracks(withMediaType:)` is
   deprecated on newer SDKs in favour of async `loadTracks`; it still
   compiles — migrating is optional follow-up.)
4. Export portrait/square/landscape clips on devices; `ffprobe` every
   output for codec, profile, pixel format, dimensions, frame rate and
   bitrate against the requested profile/config. Verify A/V sync and a
   variable-frame-rate source.
5. HDR: on an HDR-capable Android device and a recent iPhone, export an
   HDR10 clip and `ffprobe` for BT.2020 primaries, `smpte2084` (or
   `arib-std-b67` for HLG) transfer and a 10-bit pixel format. On a device
   without a Main10 HDR encoder, confirm `hdr_not_supported` and no file.
   Confirm the iOS 10-bit resize refusal fires as designed.
6. Alpha: on iOS, export an alpha source with `hevcWithAlpha` +
   `preserveAlpha` and confirm the output actually carries alpha
   (ffprobe stream/pixel format + a compositing check). On Android,
   confirm `alpha_not_supported` and a non-null `alphaReason`.
7. Publishing: gallery item lands in Android `Movies/MobileVideoPro` /
   iOS Photos; iOS permission denial returns `publish_permission_denied`;
   Android share completes without `FileUriExposedException` (FileProvider
   authority merge); iPad share sheet anchors correctly.
8. Cancel a long export on both platforms: the pending `export()` future
   completes with `export_cancelled`, and no partial output file remains.
9. Watermark on iOS SDR: position/opacity/window visually correct,
   including on a rotated (portrait phone) source.
10. Low-storage, backgrounding/interruption and thermal behaviour on long
    exports (carried over from the original README's production checks).

## 9. Files changed

- `lib/src/aaf.dart` — **new**: AAF model, `AafConverter`, `AafException`.
- `lib/src/publisher.dart` — **new**: `MobileVideoPublisher`, `PublishResult`.
- `lib/src/exporter.dart` — capabilities gain `aafAvailable`/`alphaReason`
  (+ `copyWith`); exporter gains the AAF registry and `exportAaf`.
- `lib/mobile_video_pro.dart` — exports the two new files.
- `test/mobile_video_pro_test.dart` — existing tests untouched; added AAF
  model, AAF boundary and mock-channel capability groups, plus
  `TestWidgetsFlutterBinding.ensureInitialized()`.
- `android/.../MobileVideoProPlugin.kt` — rewritten: Media3 export,
  capability probes, MediaStore publish, FileProvider share.
- `android/build.gradle` — Media3 1.5.1 + androidx.core pins.
- `android/src/main/AndroidManifest.xml` — was a bare `<application/>`;
  now declares the legacy-storage permission and the FileProvider.
- `android/src/main/res/xml/mobile_video_pro_file_paths.xml` — **new**.
- `ios/Classes/MobileVideoProPlugin.swift` — rewritten: AVFoundation
  export (SDR composition + 10-bit pass-through), VT probes, Photos
  publish, share sheet, watermark compositing.
- `ios/mobile_video_pro.podspec` — framework linkage.
- `README.md` — rewritten to the new reality, incl. the error-code table,
  publishing setup and the checklist in §8.
- Untouched: `lib/src/{export_config,export_profiles,export_validation,
  timeline,batch,subtitles,branding,safe_zone}.dart`, `pubspec.yaml`,
  `LICENSE`.
