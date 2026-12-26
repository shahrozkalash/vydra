// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'dart:js_util' as js_util;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:web_audio' as wa;

import 'web_media_types.dart';

export 'web_media_types.dart';

bool get webMediaSupported => true;

Future<List<WebPickedFile>> pickWebFiles({
  required String accept,
  bool multiple = false,
}) async {
  final html.FileUploadInputElement input =
      html.FileUploadInputElement()
        ..accept = accept
        ..multiple = multiple
        ..id = 'vydra-file-input'
        ..setAttribute('aria-label', 'Choose file to import')
        ..style.position = 'fixed'
        ..style.left = '0'
        ..style.bottom = '0'
        ..style.width = '1px'
        ..style.height = '1px'
        ..style.opacity = '0.01'
        ..style.zIndex = '2147483647';
  html.document.body?.append(input);
  final Completer<List<WebPickedFile>> done =
      Completer<List<WebPickedFile>>();
  bool settled = false;

  Future<void> finish() async {
    if (settled) return;
    settled = true;
    final List<html.File> files = input.files ?? const <html.File>[];
    final List<WebPickedFile> picked = <WebPickedFile>[];
    for (final html.File file in files) {
      final html.FileReader reader = html.FileReader();
      reader.readAsArrayBuffer(file);
      await reader.onLoadEnd.first;
      final Object? result = reader.result;
      final Uint8List bytes = result is ByteBuffer
          ? result.asUint8List()
          : result is Uint8List
              ? result
              : Uint8List(0);
      if (bytes.isNotEmpty) {
        picked.add(WebPickedFile(
          name: file.name,
          bytes: bytes,
          mimeType: file.type,
        ));
      }
    }
    input.remove();
    if (!done.isCompleted) done.complete(picked);
  }

  input.onChange.listen((_) => finish());
  input.addEventListener('cancel', (_) => finish());
  // Browsers do not fire change on cancel. When focus returns
  // and no file arrived shortly after, settle as cancelled so
  // the app never hangs in an "Importing…" state.
  html.window.onFocus.first.then((_) async {
    await Future<void>.delayed(const Duration(milliseconds: 2000));
    if ((input.files ?? const <html.File>[]).isEmpty) {
      await finish();
    }
  });
  input.click();
  return done.future;
}

Future<bool> downloadWebBytes(
  Uint8List bytes,
  String filename,
  String mimeType,
) async {
  final html.Blob blob = html.Blob(<Object>[bytes], mimeType);
  final String url = html.Url.createObjectUrlFromBlob(blob);
  final html.AnchorElement anchor = html.AnchorElement(href: url)
    ..download = filename
    ..id = 'vydra-download-link'
    ..style.position = 'fixed'
    ..style.left = '0'
    ..style.bottom = '0'
    ..style.width = '1px'
    ..style.height = '1px'
    ..style.opacity = '0.01';
  html.document.body?.append(anchor);
  anchor.click();
  Future<void>.delayed(
    const Duration(seconds: 2),
    () => anchor.remove(),
  );
  Future<void>.delayed(
    const Duration(seconds: 5),
    () => html.Url.revokeObjectUrl(url),
  );
  return true;
}

Future<Uint8List?> encodeWebImage(
  Uint8List pngBytes,
  String format,
  int quality,
) async {
  if (format.toLowerCase() == 'png') return pngBytes;
  final html.Blob blob = html.Blob(<Object>[pngBytes], 'image/png');
  final String url = html.Url.createObjectUrlFromBlob(blob);
  try {
    final html.ImageElement image = html.ImageElement(src: url);
    await image.onLoad.first;
    final html.CanvasElement canvas = html.CanvasElement(
      width: image.naturalWidth,
      height: image.naturalHeight,
    );
    final html.CanvasRenderingContext2D ctx =
        canvas.context2D;
    // JPEG has no alpha: flatten on white instead of black.
    ctx
      ..fillStyle = '#ffffff'
      ..fillRect(0, 0, canvas.width!, canvas.height!)
      ..drawImage(image, 0, 0);
    final String dataUrl = canvas.toDataUrl(
      'image/jpeg',
      (quality.clamp(1, 100)) / 100.0,
    );
    final int comma = dataUrl.indexOf(',');
    if (comma < 0) return null;
    return base64Decode(dataUrl.substring(comma + 1));
  } catch (_) {
    return null;
  } finally {
    html.Url.revokeObjectUrl(url);
  }
}

Future<wa.AudioBuffer> _decodeAudio(
  wa.BaseAudioContext context,
  Uint8List bytes,
) {
  final ByteBuffer buffer = Uint8List.fromList(bytes).buffer;
  return context.decodeAudioData(buffer);
}

Uint8List _encodeWav(wa.AudioBuffer buffer) {
  final int channels = math.min(2, buffer.numberOfChannels ?? 1);
  final int frames = buffer.length ?? 0;
  final int sampleRate = (buffer.sampleRate ?? 48000).round();
  final List<Float32List> data = <Float32List>[
    for (int c = 0; c < channels; c++) buffer.getChannelData(c),
  ];
  final int bytesPerFrame = channels * 2;
  final Uint8List out = Uint8List(44 + frames * bytesPerFrame);
  final ByteData view = ByteData.sublistView(out);
  void text(int offset, String value) {
    for (int i = 0; i < value.length; i++) {
      out[offset + i] = value.codeUnitAt(i);
    }
  }

  text(0, 'RIFF');
  view.setUint32(4, 36 + frames * bytesPerFrame, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  view.setUint32(16, 16, Endian.little);
  view.setUint16(20, 1, Endian.little);
  view.setUint16(22, channels, Endian.little);
  view.setUint32(24, sampleRate, Endian.little);
  view.setUint32(28, sampleRate * bytesPerFrame, Endian.little);
  view.setUint16(32, bytesPerFrame, Endian.little);
  view.setUint16(34, 16, Endian.little);
  text(36, 'data');
  view.setUint32(40, frames * bytesPerFrame, Endian.little);
  int offset = 44;
  for (int i = 0; i < frames; i++) {
    for (int c = 0; c < channels; c++) {
      final double sample = data[c][i].clamp(-1.0, 1.0).toDouble();
      view.setInt16(
        offset,
        (sample * 32767).round(),
        Endian.little,
      );
      offset += 2;
    }
  }
  return out;
}

Future<Uint8List?> renderWebAudioMixWav({
  required List<WebAudioSegment> clips,
  required int totalMs,
}) async {
  if (clips.isEmpty || totalMs <= 0) return null;
  const int sampleRate = 48000;
  final int frames = math.max(1, (totalMs * sampleRate / 1000).round());
  final wa.OfflineAudioContext context =
      wa.OfflineAudioContext(2, frames, sampleRate);
  for (final WebAudioSegment clip in clips) {
    final wa.AudioBuffer buffer = await _decodeAudio(context, clip.bytes);
    final wa.AudioBufferSourceNode source =
        context.createBufferSource()..buffer = buffer;
    final wa.GainNode gain = context.createGain();
    final double start = clip.timelineStartMs / 1000.0;
    final double duration = clip.durationMs / 1000.0;
    final double volume = clip.volume.clamp(0.0, 2.0).toDouble();
    final wa.AudioParam param = gain.gain!;
    if (clip.fadeInMs > 0) {
      param.setValueAtTime(0, start);
      param.linearRampToValueAtTime(
        volume,
        start + clip.fadeInMs / 1000.0,
      );
    } else {
      param.setValueAtTime(volume, start);
    }
    if (clip.fadeOutMs > 0 && duration > clip.fadeOutMs / 1000.0) {
      param.setValueAtTime(
        volume,
        start + duration - clip.fadeOutMs / 1000.0,
      );
      param.linearRampToValueAtTime(0, start + duration);
    }
    wa.AudioNode tail = gain;
    try {
      final wa.StereoPannerNode panner = context.createStereoPanner();
      panner.pan!.setValueAtTime(
        clip.pan.clamp(-1.0, 1.0).toDouble(),
        start,
      );
      gain.connectNode(panner);
      tail = panner;
    } catch (_) {
      // Older Safari: mono/stereo gain still renders correctly.
    }
    source.connectNode(gain);
    tail.connectNode(context.destination!);
    source.start(start, clip.sourceStartMs / 1000.0, duration);
  }
  final wa.AudioBuffer rendered = await context.startRendering();
  return _encodeWav(rendered);
}

Future<List<double>?> webAudioPeaks({
  required Uint8List bytes,
  required int buckets,
  required int startMs,
  required int endMs,
}) async {
  if (buckets <= 0 || endMs <= startMs) return null;
  final wa.AudioContext context = wa.AudioContext();
  try {
    final wa.AudioBuffer buffer = await _decodeAudio(context, bytes);
    final Float32List left = buffer.getChannelData(0);
    final Float32List? right =
        (buffer.numberOfChannels ?? 1) > 1 ? buffer.getChannelData(1) : null;
    final int start = (startMs * (buffer.sampleRate ?? 48000) / 1000)
        .floor()
        .clamp(0, buffer.length ?? 0)
        .toInt();
    final int end = (endMs * (buffer.sampleRate ?? 48000) / 1000)
        .ceil()
        .clamp(start, buffer.length ?? 0)
        .toInt();
    final List<double> peaks = List<double>.filled(buckets, 0);
    final int span = math.max(1, end - start);
    for (int i = start; i < end; i++) {
      final int bucket =
          math.min(buckets - 1, ((i - start) * buckets) ~/ span);
      double value = left[i].abs();
      if (right != null) value = math.max(value, right[i].abs());
      if (value > peaks[bucket]) peaks[bucket] = value;
    }
    return peaks;
  } catch (_) {
    return null;
  } finally {
    await context.close();
  }
}

Future<WebExportResult?> exportWebVideo({
  required List<WebVideoSegment> segments,
  required List<WebAudioSegment> audio,
  required List<WebTextOverlay> texts,
  required int width,
  required int height,
}) async {
  Object? firstError;
  try {
    final WebExportResult? withAudio = await _exportWebVideoOnce(
      segments: segments,
      audio: audio,
      texts: texts,
      width: width,
      height: height,
      includeAudio: true,
    );
    if (withAudio != null) return withAudio;
  } catch (e) {
    firstError = e;
  }
  // Some browsers produce no MediaRecorder data when a canvas
  // stream is combined with a WebAudio track. Retry video-only
  // rather than failing the whole export; caller labels it.
  WebExportResult? silent;
  try {
    silent = await _exportWebVideoOnce(
      segments: segments,
      audio: const <WebAudioSegment>[],
      texts: texts,
      width: width,
      height: height,
      includeAudio: false,
    );
  } catch (e) {
    throw StateError('with sound: $firstError; silent retry: $e');
  }
  if (silent == null) return null;
  return WebExportResult(
    bytes: silent.bytes,
    mimeType: silent.mimeType,
    extension: silent.extension,
    silentFallback: true,
  );
}

Future<WebExportResult?> _exportWebVideoOnce({
  required List<WebVideoSegment> segments,
  required List<WebAudioSegment> audio,
  required List<WebTextOverlay> texts,
  required int width,
  required int height,
  required bool includeAudio,
}) async {
  if (segments.isEmpty || width <= 0 || height <= 0) return null;
  final html.CanvasElement canvas =
      html.CanvasElement(width: width, height: height)
        ..style.position = 'fixed'
        ..style.right = '12px'
        ..style.bottom = '12px'
        ..style.width = '192px'
        ..style.height = '108px'
        ..style.opacity = '1'
        ..style.zIndex = '2147483646'
        ..style.borderRadius = '8px'
        ..style.pointerEvents = 'none';
  html.document.body?.append(canvas);
  final html.CanvasRenderingContext2D ctx = canvas.context2D;
  ctx
    ..fillStyle = '#000000'
    ..fillRect(0, 0, width, height);

  Object stream;
  try {
    stream = js_util.callMethod<Object>(canvas, 'captureStream', const <Object>[]);
  } catch (_) {
    throw StateError(
      'This browser cannot record a canvas video stream. '
      'Try Chrome or Edge for browser video export.',
    );
  }

  // WebAudio graph for clip + extra-track sound.
  Object? audioContext;
  Object? audioDestination;
  if (includeAudio) try {
    final Object ctor = js_util.getProperty<Object>(
      html.window,
      'AudioContext',
    );
    audioContext = js_util.callConstructor<Object>(ctor, const <Object>[]);
    try {
      await js_util.promiseToFuture<Object?>(
        js_util.callMethod<Object>(audioContext, 'resume', const <Object>[]),
      );
    } catch (_) {}
    audioDestination = js_util.callMethod<Object>(
      audioContext,
      'createMediaStreamDestination',
      const <Object>[],
    );
    final Object audioStream =
        js_util.getProperty<Object>(audioDestination, 'stream');
    final List<Object?> tracks = js_util.callMethod<List<Object?>>(
      audioStream,
      'getAudioTracks',
      const <Object>[],
    );
    if (tracks.isNotEmpty && tracks.first != null) {
      js_util.callMethod<Object>(
        stream,
        'addTrack',
        <Object>[tracks.first!],
      );
    }
  } catch (_) {
    audioContext = null;
    audioDestination = null;
  }

  final Object recorderCtor =
      js_util.getProperty<Object>(html.window, 'MediaRecorder');
  String mime = '';
  for (final String candidate in includeAudio
      ? const <String>[
          'video/webm;codecs=vp8,opus',
          'video/webm',
          'video/webm;codecs=vp9,opus',
          'video/mp4',
        ]
      : const <String>[
          'video/webm;codecs=vp8',
          'video/webm',
          'video/mp4',
        ]) {
    try {
      final bool ok = js_util.callMethod<bool>(
        recorderCtor,
        'isTypeSupported',
        <Object>[candidate],
      );
      if (ok) {
        mime = candidate;
        break;
      }
    } catch (_) {}
  }
  final Object recorder = mime.isEmpty
      ? js_util.callConstructor<Object>(recorderCtor, <Object>[stream])
      : js_util.callConstructor<Object>(
          recorderCtor,
          <Object>[
            stream,
            js_util.jsify(<String, Object>{
              'mimeType': mime,
              'videoBitsPerSecond': 8000000,
              'audioBitsPerSecond': 192000,
            }),
          ],
        );
  if (mime.isEmpty) {
    mime = js_util.getProperty<String>(recorder, 'mimeType');
  }

  final List<Object> chunks = <Object>[];
  final Completer<void> stopped = Completer<void>();
  js_util.setProperty(
    recorder,
    'ondataavailable',
    js_util.allowInterop((Object event) {
      final Object? data = js_util.getProperty<Object?>(event, 'data');
      if (data != null) {
        final num size =
            js_util.getProperty<num?>(data, 'size') ?? 0;
        if (size > 0) chunks.add(data);
      }
    }),
  );
  js_util.setProperty(
    recorder,
    'onstop',
    js_util.allowInterop((Object _) {
      if (!stopped.isCompleted) stopped.complete();
    }),
  );

  final html.VideoElement video = html.VideoElement()
    ..muted = true
    ..setAttribute('playsinline', '')
    ..preload = 'auto'
    ..style.position = 'fixed'
    ..style.right = '12px'
    ..style.bottom = '128px'
    ..style.width = '192px'
    ..style.height = '108px'
    ..style.opacity = '1'
    ..style.zIndex = '2147483646'
    ..style.pointerEvents = 'none';
  html.document.body?.append(video);

  Object? clipGain;
  if (audioContext != null && audioDestination != null) {
    try {
      final Object source = js_util.callMethod<Object>(
        audioContext,
        'createMediaElementSource',
        <Object>[video],
      );
      clipGain = js_util.callMethod<Object>(
        audioContext,
        'createGain',
        const <Object>[],
      );
      js_util.callMethod<Object>(source, 'connect', <Object>[clipGain]);
      js_util.callMethod<Object>(
        clipGain,
        'connect',
        <Object>[audioDestination],
      );
    } catch (_) {
      clipGain = null;
    }
  }

  // Extra audio tracks, decoded and scheduled against the
  // export clock once recording starts.
  final List<void Function(double)> scheduleAudio =
      <void Function(double)>[];
  if (audioContext != null && audioDestination != null) {
    for (final WebAudioSegment clip in audio) {
      try {
        final ByteBuffer buffer = Uint8List.fromList(clip.bytes).buffer;
        final Object decoded = await js_util.promiseToFuture<Object>(
          js_util.callMethod<Object>(
            audioContext,
            'decodeAudioData',
            <Object>[buffer],
          ),
        );
        scheduleAudio.add((double exportStart) {
          final Object source = js_util.callMethod<Object>(
            audioContext!,
            'createBufferSource',
            const <Object>[],
          );
          js_util.setProperty(source, 'buffer', decoded);
          final Object gain = js_util.callMethod<Object>(
            audioContext,
            'createGain',
            const <Object>[],
          );
          final Object param =
              js_util.getProperty<Object>(gain, 'gain');
          js_util.setProperty(param, 'value', clip.volume);
          js_util.callMethod<Object>(source, 'connect', <Object>[gain]);
          js_util.callMethod<Object>(
            gain,
            'connect',
            <Object>[audioDestination!],
          );
          js_util.callMethod<Object>(
            source,
            'start',
            <Object>[
              exportStart + clip.timelineStartMs / 1000.0,
              clip.sourceStartMs / 1000.0,
              clip.durationMs / 1000.0,
            ],
          );
        });
      } catch (_) {
        // A track the browser cannot decode is skipped rather
        // than failing the whole export; the caller labels the
        // web export as basic.
      }
    }
  }

  js_util.callMethod<Object>(recorder, 'start', <Object>[250]);
  if (audioContext != null) {
    try {
      final double now =
          js_util.getProperty<num>(audioContext, 'currentTime').toDouble();
      for (final void Function(double) schedule in scheduleAudio) {
        schedule(now + 0.05);
      }
    } catch (_) {}
  }

  int timelineBeforeMs = 0;
  try {
    for (final WebVideoSegment segment in segments) {
      final html.Blob blob =
          html.Blob(<Object>[segment.bytes], 'video/mp4');
      final String url = html.Url.createObjectUrlFromBlob(blob);
      try {
        video.src = url;
        await video.onLoadedMetadata.first
            .timeout(const Duration(seconds: 20));
        video.currentTime = segment.startMs / 1000.0;
        await video.onSeeked.first
            .timeout(const Duration(seconds: 10))
            .catchError((_) => video);
        video.playbackRate =
            segment.speed <= 0 ? 1.0 : segment.speed;
        if (clipGain != null && audioContext != null) {
          final Object param =
              js_util.getProperty<Object>(clipGain, 'gain');
          final double now = js_util
              .getProperty<num>(audioContext, 'currentTime')
              .toDouble();
          final double target =
              segment.muted ? 0.0 : segment.volume;
          final double durationSec =
              segment.timelineDurationMs / 1000.0;
          js_util.callMethod<Object>(
            param,
            'cancelScheduledValues',
            <Object>[now],
          );
          if (segment.fadeInMs > 0 && target > 0) {
            js_util.callMethod<Object>(
              param,
              'setValueAtTime',
              <Object>[0.0, now],
            );
            js_util.callMethod<Object>(
              param,
              'linearRampToValueAtTime',
              <Object>[target, now + segment.fadeInMs / 1000.0],
            );
          } else {
            js_util.callMethod<Object>(
              param,
              'setValueAtTime',
              <Object>[target, now],
            );
          }
          if (segment.fadeOutMs > 0 && target > 0) {
            final double fadeStart = now +
                durationSec -
                segment.fadeOutMs / 1000.0;
            if (fadeStart > now) {
              js_util.callMethod<Object>(
                param,
                'setValueAtTime',
                <Object>[target, fadeStart],
              );
              js_util.callMethod<Object>(
                param,
                'linearRampToValueAtTime',
                <Object>[0.0, now + durationSec],
              );
            }
          }
        } else {
          video.muted = segment.muted;
          video.volume = segment.volume.clamp(0.0, 1.0).toDouble();
        }
        await video.play();
        final double endSec = segment.endMs / 1000.0;
        while (!video.ended && video.currentTime < endSec) {
          ctx
            ..fillStyle = '#000000'
            ..fillRect(0, 0, width, height);
          final int vw = video.videoWidth;
          final int vh = video.videoHeight;
          if (vw > 0 && vh > 0) {
            final double scale =
                math.min(width / vw, height / vh);
            final double dw = vw * scale;
            final double dh = vh * scale;
            ctx.drawImageScaled(
              video,
              (width - dw) / 2,
              (height - dh) / 2,
              dw,
              dh,
            );
          }
          final int timelineMs = timelineBeforeMs +
              (((video.currentTime * 1000) - segment.startMs) /
                      (segment.speed <= 0 ? 1.0 : segment.speed))
                  .round();
          for (final WebTextOverlay text in texts) {
            if (timelineMs < text.startMs ||
                timelineMs > text.endMs ||
                text.text.trim().isEmpty) {
              continue;
            }
            final int fontSize = math.max(24, (height * 0.055).round());
            ctx
              ..font = '700 ${fontSize}px sans-serif'
              ..textAlign = 'center'
              ..shadowColor = 'rgba(0,0,0,0.85)'
              ..shadowBlur = 8
              ..fillStyle = '#ffffff'
              ..fillText(text.text, width / 2, height - fontSize);
          }
          try {
            final List<Object?> vTracks =
                js_util.callMethod<List<Object?>>(
              stream,
              'getVideoTracks',
              const <Object>[],
            );
            if (vTracks.isNotEmpty && vTracks.first != null) {
              js_util.callMethod<Object>(
                vTracks.first!,
                'requestFrame',
                const <Object>[],
              );
            }
          } catch (_) {}
          await html.window.animationFrame;
        }
        video.pause();
      } finally {
        html.Url.revokeObjectUrl(url);
      }
      timelineBeforeMs += segment.timelineDurationMs;
    }
  } finally {
    try {
      js_util.callMethod<Object>(
          recorder, 'requestData', const <Object>[]);
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 350));
    try {
      js_util.callMethod<Object>(recorder, 'stop', const <Object>[]);
    } catch (_) {}
    video.remove();
    canvas.remove();
  }
  await stopped.future.timeout(const Duration(seconds: 15));
  if (chunks.isEmpty) {
    throw StateError('no recorder chunks (mime=$mime)');
  }
  // Combine in JS: Dart html.Blob ignores raw JS chunk objects.
  final Object combined = js_util.callConstructor<Object>(
    js_util.getProperty<Object>(html.window, 'Blob'),
    <Object>[
      chunks,
      js_util.jsify(<String, Object>{'type': mime}),
    ],
  );
  final Object buffer = await js_util.promiseToFuture<Object>(
    js_util.callMethod<Object>(
        combined, 'arrayBuffer', const <Object>[]),
  );
  final Uint8List bytes = buffer is ByteBuffer
      ? buffer.asUint8List()
      : Uint8List(0);
  if (bytes.isEmpty) {
    throw StateError(
        'recorder chunks=${chunks.length} combined empty (mime=$mime)');
  }
  return WebExportResult(
    bytes: bytes,
    mimeType: mime.isEmpty ? 'video/webm' : mime,
    extension: mime.contains('mp4') ? 'mp4' : 'webm',
  );
}

Future<Uint8List?> captureWebVideoFrame({
  required Uint8List bytes,
  required int atMs,
}) async {
  final html.Blob blob = html.Blob(<Object>[bytes], 'video/mp4');
  final String url = html.Url.createObjectUrlFromBlob(blob);
  final html.VideoElement video = html.VideoElement()
    ..muted = true
    ..setAttribute('playsinline', '')
    ..preload = 'auto'
    ..style.display = 'none';
  html.document.body?.append(video);
  try {
    video.src = url;
    await video.onLoadedMetadata.first
        .timeout(const Duration(seconds: 20));
    video.currentTime = atMs / 1000.0;
    await video.onSeeked.first.timeout(const Duration(seconds: 10));
    final int w = video.videoWidth;
    final int h = video.videoHeight;
    if (w <= 0 || h <= 0) return null;
    final html.CanvasElement canvas =
        html.CanvasElement(width: w, height: h);
    canvas.context2D.drawImage(video, 0, 0);
    final String dataUrl = canvas.toDataUrl('image/png');
    final int comma = dataUrl.indexOf(',');
    if (comma < 0) return null;
    return base64Decode(dataUrl.substring(comma + 1));
  } catch (_) {
    return null;
  } finally {
    video.remove();
    html.Url.revokeObjectUrl(url);
  }
}
