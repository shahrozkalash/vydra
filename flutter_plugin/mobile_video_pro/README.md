# Mobile Video Pro (Flutter) — 0.1.0

A cross-platform **video export toolkit** for Flutter apps targeting Android and iOS, with a connected native rendering engine on both platforms.

## Included and working in Dart

- Export profiles for 9:16, 1:1, 16:9 and platform-oriented presets.
- Export configuration validation (dimensions, FPS, bitrate, HDR/10-bit and alpha compatibility checks).
- Safe-zone geometry helpers (guides only; platform UI overlays vary and can change).
- Batch job planning and per-job state model.
- SRT and WebVTT subtitle serialization.
- Watermark/branding configuration model.
- OpenTimelineIO JSON serialization for a basic video timeline.
- CMX-style EDL text export for simple cuts-only timelines.
- XML interchange serialization for a simple timeline representation.
- An AAF object model (`AafModel`) converted from the timeline — see **AAF** below.
- Method-channel API and native capability discovery.

## Native rendering — connected

`export` is implemented on both platforms; there is no `engine_not_configured` state anymore.

- **Android:** Media3 Transformer 1.5.1 (`media3-transformer`, pinned in `android/build.gradle`). Output size comes from a `Presentation` effect, frame rate and video bitrate from the profile/config, codecs from the config map. HDR exports run through a `Composition` with `HDR_MODE_KEEP_HDR`. Progress is polled from Transformer and forwarded to the progress channel; `cancel(jobId)` cancels the matching Transformer export.
- **iOS:** AVFoundation — `AVAssetReader` + `AVAssetWriter`. SDR 8-bit exports go through an `AVMutableVideoComposition` (scale-to-fit, source rotation honoured, frame rate from the profile). The 10-bit pipeline (HDR or 10-bit SDR) is a pass-through reader/writer path with HEVC Main10 settings and explicit colour tags. Progress is derived from the last written frame's timestamp over the asset duration.

The channel contract is `mobile_video_pro/export`:

- `getCapabilities` returns the capability map described below.
- `export` accepts the `ExportConfig.toMap()` map and returns `{jobId, outputPath, status: 'completed'}`.
- `cancel` accepts `{jobId}`.
- `publishToGallery` accepts `{path}` and returns `{path, status: 'published', location}`.
- `shareFile` accepts `{path}` and completes once the share sheet is presented.
- Progress events are emitted on `mobile_video_pro/progress` as `{jobId, progress, state}` with `progress` in `0.0–1.0`.

### Capability honesty

Capabilities are **probed at runtime**, never hardcoded:

- Android probes `MediaCodecList`: codec lists reflect the encoders actually present, and `supportsHdr` requires an HEVC encoder advertising the Main10 profile plus an HDR10 profile and/or the P010 colour format.
- iOS probes VideoToolbox: throwaway compression sessions must accept the HEVC Main10 profile (HDR) and the HEVC-with-alpha channel mode (alpha) before the flags turn true.
- **Alpha on Android is not available.** MediaCodec exposes no alpha-input contract for encoders and Media3 Transformer has no alpha-preserving output path on stock Android, so `supportsAlpha` is `false`, the capabilities map carries a machine-readable `alphaReason` (`no_alpha_capable_encoder` or `media3_no_alpha_preserving_path`), and an alpha request fails with `alpha_not_supported`. The alpha channel is never silently dropped.
- **Alpha on iOS** works through the AVAssetWriter HEVC-with-alpha route when the device probe passes (iOS 14+); ProRes 4444 is attempted only when a VideoToolbox probe says the device can encode it.

### Precise typed failures instead of lesser files

Any request a platform cannot honour fails with a stable error code rather than producing a silently degraded export:

| Code | Meaning |
| --- | --- |
| `input_missing` | Input (or watermark asset, or publish/share file) does not exist. |
| `missing_input` / `missing_output` | Required path argument was empty. |
| `invalid_arguments` | Malformed channel arguments or non-positive dimensions. |
| `codec_not_supported` | The requested codec has no encoder path on this platform/device (e.g. ProRes or PCM output on Android, VP9/AV1 or Opus on iOS). |
| `hdr_not_supported` | HDR requested but the device cannot encode HEVC Main10 HDR, the codec is not HEVC, or the source transfer function does not match the request. |
| `hdr_transform_not_supported` / `ten_bit_transform_not_supported` | iOS 10-bit pipeline only: the profile asks for a resize or frame-rate change the pass-through path cannot do. Match the profile to the source. |
| `pixel_depth_not_supported` | 10-bit output requested where the pipeline cannot guarantee it (Android 10-bit SDR; iOS 10-bit with a non-HEVC codec or no Main10 encoder). |
| `alpha_not_supported` | Alpha requested where no alpha-preserving path exists. |
| `watermark_not_supported` | Watermark requested where it cannot be composited (Android for now; iOS in the 10-bit pipeline). On iOS SDR exports the watermark is rendered per-frame, honouring position, width, opacity, margin and the start/end window. |
| `metadata_not_supported` | Custom metadata tags requested on Android (Media3 has no tag-writing API). iOS writes them as QuickTime metadata items. |
| `export_failed` | The engine failed mid-export; the message carries the engine error. |
| `export_cancelled` | The export was cancelled via `cancel`. Partial output is deleted. |
| `publish_permission_denied` | The user denied media-library access. |
| `publish_failed` / `share_failed` | Publishing/sharing failed for another reason. |
| `aaf_converter_not_registered` | Dart-side `AafException` code from `exportAaf` when no converter is registered (see AAF). |

## Publishing

`MobileVideoPublisher` (in `src/publisher.dart`) covers the two on-device destinations:

- `publishToGallery(path)` — Android: MediaStore insert into `Movies/MobileVideoPro` with the `IS_PENDING` flow (API 29+, no permission needed); on API 23–28 it copies into the public Movies directory and media-scans it (the plugin manifest declares `WRITE_EXTERNAL_STORAGE` with `maxSdkVersion="28"` for this). iOS: `PHPhotoLibrary` creation request for the video.
- `shareFile(path)` — Android: `ACTION_SEND` chooser via the plugin's `FileProvider` (declared in the plugin manifest; authority `<applicationId>.mobile_video_pro.fileprovider`). iOS: `UIActivityViewController` from the key window's top view controller.

**Host app setup for iOS publishing:** add `NSPhotoLibraryAddUsageDescription` to the app's `Info.plist`, explaining why the app saves videos to Photos. Without it, iOS terminates the app on the first publish attempt.

Publishing to TikTok/Meta/YouTube is **not** included: those require the platforms' approved APIs, OAuth scopes and app review, and remain the host app's job.

## AAF

AAF is a complex binary interchange format, so this package splits the problem honestly:

- **Built in:** `AafModel.fromTimeline(timeline)` converts a `SimpleTimeline` into a complete, serializable AAF object model — a Header plus, per source file, a file `SourceMob` (with a `FileDescriptor`: sample rate, referenced extent, locator) and a `MasterMob`; and a timeline `CompositionMob` with one `TimelineMobSlot` per track (edit rate, origin, and a `Sequence` of `SourceClip`s and `Filler`s with exact frame math at the timeline's rate) plus a timecode slot. `AafModel.toMap()`/`toJson()` give you the whole structure as plain data.
- **Not built in:** writing the binary `.aaf` file. That is delegated to a registered, vetted converter behind the `AafConverter` boundary:

```dart
class MyAafConverter implements AafConverter {
  @override
  Future<String> writeAaf(AafModel model, String outputPath) async {
    // Serialize model.toMap()/toJson() and hand it to your vetted writer —
    // e.g. a host-side service using pyaaf2, or an OpenTimelineIO process
    // with an AAF adapter — then return the path it wrote.
  }
}

MobileVideoExporter.registerAafConverter(MyAafConverter());
// or per call: exporter.exportAaf(timeline, path, converter: MyAafConverter());
final aafPath = await exporter.exportAaf(timeline, '/path/to/timeline.aaf');
```

With no converter registered (and none passed), `exportAaf` throws an `AafException` with code `aaf_converter_not_registered` — it never writes a fake file. `ExportCapabilities.aafAvailable` is true exactly when a converter is registered on the Dart side or a native implementation reports one.

The included timeline exporters (EDL/OTIO/XML and the AAF model) cover a deliberately small, documented subset. They are not guaranteed to preserve effects, transitions, color grading, keyframes, or proprietary editor metadata.

## Install

Copy this package into your Flutter workspace, then add to the app's `pubspec.yaml`:

```yaml
dependencies:
  mobile_video_pro:
    path: ../mobile_video_pro
```

Run:

```bash
flutter pub get
flutter test
```

## Quick start

```dart
import 'package:mobile_video_pro/mobile_video_pro.dart';

final profile = ExportProfiles.youtubeShorts;
final config = ExportConfig(
  inputPath: '/path/to/source.mp4',
  outputPath: '/path/to/output.mp4',
  profile: profile,
  videoCodec: VideoCodec.h264,
  audioCodec: AudioCodec.aac,
);

final issues = config.validate();
if (issues.any((i) => i.severity == IssueSeverity.error)) {
  throw ExportValidationException(issues);
}

final exporter = MobileVideoExporter();
final capabilities = await exporter.getCapabilities();
print(capabilities.supportsHdr);   // probed on the device
print(capabilities.alphaReason);   // why alpha is unavailable, if it is

exporter.progressEvents.listen((e) => print('${e['jobId']}: ${e['progress']}'));
final result = await exporter.export(config);

// Publish the finished render:
final publisher = MobileVideoPublisher();
await publisher.publishToGallery(result.outputPath);
await publisher.shareFile(result.outputPath);
```

## First-build verification checklist

This package's native code is written against the Media3 1.5.1 and AVFoundation/VideoToolbox APIs and is statically checked, but only a real build on real toolchains proves it compiles and behaves. On the first build:

1. `flutter pub get && flutter test` — the Dart suite (including the AAF model and mock-channel capability tests) must pass.
2. Build the Android app on a device/emulator. Confirm the Media3 1.5.1 API surface used here compiles as written — in particular `Transformer.addListener`, `EditedMediaItem.Builder.setFrameRate`, `Composition.Builder(...).setHdrMode(Composition.HDR_MODE_KEEP_HDR)`, `EditedMediaItemSequence(EditedMediaItem)`, `DefaultEncoderFactory.Builder.setRequestedVideoEncoderSettings`, and `Transformer.getProgress(ProgressHolder)` / `PROGRESS_STATE_AVAILABLE`.
3. Export a portrait, a square and a landscape clip; inspect each output with `ffprobe` (codec, profile, pixel format, dimensions, frame rate, bitrate) and confirm they match the profile/config.
4. On an HDR-capable Android device and a recent iPhone: export an HDR10 clip and `ffprobe` the result for BT.2020 primaries, PQ (smpte2084) or HLG (arib-std-b67) transfer, and a 10-bit pixel format. On a device without a Main10 HDR encoder, confirm the export fails with `hdr_not_supported` and produces no file.
5. On iOS, export an alpha source with `hevcWithAlpha` + `preserveAlpha` and confirm the output carries an alpha channel; on Android confirm the same request fails with `alpha_not_supported`.
6. Publish to the gallery on both platforms (check the Android item lands in `Movies/MobileVideoPro` and the iOS item appears in Photos), deny the iOS photo permission once and confirm `publish_permission_denied`, and share a render through the share sheet (Android: confirm no `FileUriExposedException` — the FileProvider authority must match).
7. Cancel a long export mid-flight on both platforms: the pending `export()` future must complete with `export_cancelled` and no partial file may remain.
8. Test low-storage, interruption, backgrounding, thermal throttling, audio/video sync and variable-frame-rate inputs, and verify output file existence and non-zero size before reporting success (the plugins check this too).

## Native project setup

After copying into a Flutter app, run `flutter create .` only if platform folders do not exist. Flutter's plugin registrant will discover the plugin. Android uses Kotlin with Media3 dependencies declared in the plugin's own `build.gradle` (no host-app changes needed); iOS uses Swift and links AVFoundation/CoreMedia/VideoToolbox/Photos/ImageIO via the podspec. The host app only needs the iOS `NSPhotoLibraryAddUsageDescription` Info.plist key for gallery publishing.
