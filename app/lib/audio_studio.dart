import 'dart:async';
import 'dart:convert';
import 'io_shim.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';
import 'path_shim.dart';
import 'package:video_player/video_player.dart';

import 'audio_model.dart';
import 'project.dart';
import 'theme.dart';
import 'web_media.dart';

/// Phase 7: the Audio Editor — a third studio beside Video
/// and Photo. Stacked audio tracks over one shared playhead;
/// playback is a rendered mix of the tracks (the same mixdown
/// the export uses), re-rendered after edits, so what you hear
/// is the mix: every track, clip, fade and effect in it.
///
/// The screen is deliberately separate from the video/photo
/// EditorScreen: an audio project has no stage, no video
/// timeline and none of their state.
class AudioStudioScreen extends StatefulWidget {
  const AudioStudioScreen({
    super.key,
    required this.store,
    required this.project,
  });

  final ProjectStore store;
  final Project project;

  @override
  State<AudioStudioScreen> createState() => _AudioStudioScreenState();
}

class _AudioStudioScreenState extends State<AudioStudioScreen> {
  late AudioDoc _doc;
  String? _selectedTrackId;
  String? _selectedClipId;

  /// DAW inspector tab (+91): 'clip' | 'mixer' | 'effects'
  /// | 'master'. Presentation state only.
  String _dawTab = 'clip';

  final ImagePicker _picker = ImagePicker();
  bool _importing = false;
  String? _note;

  // Undo/redo over the document JSON (the same snapshot
  // pattern as the other editors).
  final List<String> _undoStack = <String>[];
  final List<String> _redoStack = <String>[];
  static const int _historyCap = 50;

  // Preview mix + playback.
  VideoPlayerController? _controller;
  Timer? _mixTimer;
  bool _mixBusy = false;
  String? _mixError;
  String? _mixKey;
  int _positionMs = 0;
  bool _playing = false;
  int _mixSeq = 0;

  // Waveform peaks per clip (clip id + span key).
  final Map<String, List<double>> _peaks = <String, List<double>>{};
  final Set<String> _peaksInFlight = <String>{};
  final Map<String, int> _sourceDurations = <String, int>{};
  final Set<String> _fxBusyClips = <String>{};
  String? _mediaDirPath;
  String? _fxError;

  /// Variations (7d): the pitch steps picked for the next
  /// "create variations" action on the selected clip.
  final Set<double> _variationSteps = <double>{-7, -5, 5, 7};

  // Export (7e): mixdown format + state.
  String _exportFormat = 'm4a';
  bool _exporting = false;
  String? _exportedPath;
  String? _exportError;

  @override
  void initState() {
    super.initState();
    _doc = widget.project.audioDoc ??
        AudioDoc(tracks: <AudioTrackItem>[
          AudioTrackItem(
            id: _newId('t'),
            name: 'Track 1',
          ),
        ]);
    if (_doc.tracks.isNotEmpty) {
      _selectedTrackId = _doc.tracks.first.id;
    }
    _healAndPrepare();
  }

  @override
  void dispose() {
    _mixTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  String _newId(String prefix) =>
      '$prefix${DateTime.now().microsecondsSinceEpoch}';

  /// Copies any clip source that still lives outside the
  /// media directory into it (the same hardening the other
  /// editors apply on load), then kicks off peaks + the mix.
  Future<void> _healAndPrepare() async {
    bool changed = false;
    final List<AudioTrackItem> tracks = <AudioTrackItem>[];
    for (final AudioTrackItem track in _doc.tracks) {
      final List<AudioClipItem> clips = <AudioClipItem>[];
      for (final AudioClipItem clip in track.clips) {
        String src = clip.sourcePath;
        final String healed = await _copyIntoMediaDir(src);
        if (healed != src) {
          changed = true;
          src = healed;
        }
        String? fxr = clip.fxRenderPath;
        if (fxr != null) {
          final String healedFx = await _copyIntoMediaDir(fxr);
          if (healedFx != fxr) {
            changed = true;
            fxr = healedFx;
          }
        }
        clips.add(clip.copyWith(sourcePath: src, fxRenderPath: fxr));
      }
      tracks.add(track.copyWith(clips: clips));
    }
    if (!mounted) return;
    setState(() {
      _doc = _doc.copyWith(tracks: tracks);
    });
    if (changed) {
      widget.project.audioDoc = _doc;
      await widget.store.update(widget.project);
    }
    // Clips carrying effects but no render yet (loaded from
    // disk, or split/trimmed) get their render now.
    for (final AudioTrackItem t in _doc.tracks) {
      for (final AudioClipItem c in t.clips) {
        if (!c.fx.isNeutral && c.fxRenderPath == null) {
          unawaited(_renderFx(t, c));
        }
      }
    }
    _scheduleMix();
  }

  Future<Directory> _mediaDir() async {
    final Directory docs = await getApplicationDocumentsDirectory();
    final Directory dir = Directory('${docs.path}/media');
    await dir.create(recursive: true);
    _mediaDirPath = dir.path;
    return dir;
  }

  Future<String> _copyIntoMediaDir(String path) async {
    try {
      if (path.startsWith('blob:') ||
          path.startsWith('data:') ||
          path.startsWith('http://') ||
          path.startsWith('https://')) {
        return path;
      }
      final Directory dir = await _mediaDir();
      if (path.startsWith(dir.path)) return path;
      final File source = File(path);
      if (!await source.exists()) return path;
      final String ext = path.contains('.')
          ? path.substring(path.lastIndexOf('.'))
          : '';
      final String dest = '${dir.path}/${widget.project.id}_'
          '${DateTime.now().microsecondsSinceEpoch}$ext';
      await source.copy(dest);
      return dest;
    } catch (_) {
      return path;
    }
  }

  // ---------------------------------------------------------------
  // Document edits: history + persist + mix invalidation.
  // ---------------------------------------------------------------

  void _pushHistory() {
    final String snap = jsonEncode(_doc.toJson());
    if (_undoStack.isNotEmpty && _undoStack.last == snap) return;
    _undoStack.add(snap);
    if (_undoStack.length > _historyCap) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _persist() {
    widget.project.audioDoc = _doc;
    widget.store.update(widget.project);
    _scheduleMix();
    if (mounted) setState(() {});
  }

  /// One discrete edit: snapshot, swap, persist.
  void _applyDoc(AudioDoc next) {
    _pushHistory();
    _doc = next;
    _persist();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(jsonEncode(_doc.toJson()));
    final String snap = _undoStack.removeLast();
    setState(() {
      _doc = AudioDoc.fromJson(
        Map<String, Object?>.from(jsonDecode(snap) as Map),
      );
    });
    _persist();
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(jsonEncode(_doc.toJson()));
    final String snap = _redoStack.removeLast();
    setState(() {
      _doc = AudioDoc.fromJson(
        Map<String, Object?>.from(jsonDecode(snap) as Map),
      );
    });
    _persist();
  }

  AudioTrackItem? _trackById(String? id) {
    if (id == null) return null;
    for (final AudioTrackItem track in _doc.tracks) {
      if (track.id == id) return track;
    }
    return null;
  }

  ({AudioTrackItem track, AudioClipItem clip})? _selectedClip() {
    if (_selectedClipId == null) return null;
    for (final AudioTrackItem track in _doc.tracks) {
      for (final AudioClipItem clip in track.clips) {
        if (clip.id == _selectedClipId) {
          return (track: track, clip: clip);
        }
      }
    }
    return null;
  }

  void _updateTrack(AudioTrackItem next) {
    final List<AudioTrackItem> tracks = <AudioTrackItem>[
      for (final AudioTrackItem t in _doc.tracks)
        if (t.id == next.id) next else t,
    ];
    _doc = _doc.copyWith(tracks: tracks);
  }

  void _updateClip(String trackId, AudioClipItem next) {
    final AudioTrackItem? track = _trackById(trackId);
    if (track == null) return;
    final List<AudioClipItem> clips = <AudioClipItem>[
      for (final AudioClipItem c in track.clips)
        if (c.id == next.id) next else c,
    ];
    _updateTrack(track.copyWith(clips: clips));
  }

  // ---------------------------------------------------------------
  // Import.
  // ---------------------------------------------------------------

  Future<int?> _probeDurationMs(String path) async {
    if (_sourceDurations.containsKey(path)) {
      return _sourceDurations[path];
    }
    final VideoPlayerController probe =
        fileVideoController(File(path));
    try {
      await probe.initialize();
      final int ms = probe.value.duration.inMilliseconds;
      if (ms > 0) {
        _sourceDurations[path] = ms;
        return ms;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      await probe.dispose();
    }
  }


  Future<String> _storeWebPicked(WebPickedFile file) async {
    final Directory dir = await _mediaDir();
    String ext = '';
    final int dot = file.name.lastIndexOf('.');
    if (dot >= 0 && file.name.length - dot <= 6) {
      ext = file.name.substring(dot).toLowerCase();
    }
    if (ext.isEmpty) {
      ext = switch (file.mimeType) {
        'audio/wav' || 'audio/x-wav' => '.wav',
        'audio/mp4' => '.m4a',
        'audio/ogg' => '.ogg',
        'video/webm' => '.webm',
        'video/quicktime' => '.mov',
        _ => file.mimeType.startsWith('video/') ? '.mp4' : '.mp3',
      };
    }
    final String target = '${dir.path}/${widget.project.id}_'
        '${DateTime.now().microsecondsSinceEpoch}$ext';
    await File(target).writeAsBytes(file.bytes, flush: true);
    return target;
  }

  Future<List<WebAudioSegment>> _webMixSegments() async {
    final List<WebAudioSegment> segments = <WebAudioSegment>[];
    for (final AudioTrackItem track in _doc.audibleTracks) {
      for (final AudioClipItem clip in track.clips) {
        if (!clip.fx.isNeutral && clip.fxRenderPath == null) {
          throw StateError(
            'Audio effects are Android-only in the browser '
            'version yet. Clear the effect on "${clip.name}" '
            'or export in the Android app.',
          );
        }
        segments.add(
          WebAudioSegment(
            bytes: await File(clip.effectivePath).readAsBytes(),
            timelineStartMs: clip.startMs,
            sourceStartMs: clip.effectiveStartMs,
            durationMs:
                clip.effectiveEndMs - clip.effectiveStartMs,
            volume: track.volume * clip.volume,
            pan: track.pan,
            fadeInMs: clip.fadeInMs,
            fadeOutMs: clip.fadeOutMs,
          ),
        );
      }
    }
    return segments;
  }

  Future<void> _importAudio() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      if (kIsWeb) {
        final List<WebPickedFile> files = await pickWebFiles(
          accept: 'audio/*',
          multiple: true,
        );
        for (final WebPickedFile file in files) {
          final String path = await _storeWebPicked(file);
          await _addClipFromFile(path, file.name);
        }
        return;
      }
      final FilePickerResult? result = await FilePicker.platform
          .pickFiles(type: FileType.audio, allowMultiple: true);
      if (result == null) return;
      for (final PlatformFile file in result.files) {
        final String? path = file.path;
        if (path == null) continue;
        await _addClipFromFile(path, file.name);
      }
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  /// Extract-audio-from-video import: the existing processAudio
  /// route renders the video's audio track to an M4A, which is
  /// then copied into the media directory like any import.
  Future<void> _importFromVideo() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      if (kIsWeb) {
        final List<WebPickedFile> files =
            await pickWebFiles(accept: 'video/*');
        if (files.isEmpty) return;
        final WebPickedFile file = files.first;
        final String path = await _storeWebPicked(file);
        final String name = file.name.contains('.')
            ? '${file.name.substring(0, file.name.lastIndexOf('.'))} (audio)'
            : '${file.name} (audio)';
        await _addClipFromFile(path, name);
        return;
      }
      final XFile? picked = await _picker.pickVideo(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      final int? durationMs = await _probeDurationMs(picked.path);
      if (durationMs == null || durationMs <= 0) {
        _showNote('That video could not be read.');
        return;
      }
      final AudioRenderResult render = await processAudioClip(
        sourcePath: picked.path,
        startMs: 0,
        endMs: durationMs,
        spec: const AudioProcessSpec(),
        keepVideo: false,
        operationId: 'extract-${DateTime.now().microsecondsSinceEpoch}',
      );
      final String name = picked.name.contains('.')
          ? '${picked.name.substring(0, picked.name.lastIndexOf('.'))} (audio)'
          : '${picked.name} (audio)';
      await _addClipFromFile(render.path, name);
    } catch (e) {
      _showNote('Audio extraction failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  Future<void> _addClipFromFile(String path, String name) async {
    final String stored = await _copyIntoMediaDir(path);
    final int? durationMs = await _probeDurationMs(stored);
    if (durationMs == null || durationMs <= 0) {
      _showNote('“$name” has no readable audio.');
      return;
    }
    if (_doc.tracks.isEmpty) {
      _applyDoc(AudioDoc(tracks: <AudioTrackItem>[
        AudioTrackItem(id: _newId('t'), name: 'Track 1'),
      ]));
    }
    final AudioTrackItem target =
        _trackById(_selectedTrackId) ?? _doc.tracks.first;
    final AudioClipItem clip = AudioClipItem(
      id: _newId('c'),
      name: name,
      sourcePath: stored,
      startMs: target.endMs,
      sourceStartMs: 0,
      sourceEndMs: durationMs,
    );
    final List<AudioClipItem> clips = <AudioClipItem>[
      ...target.clips,
      clip,
    ]..sort((a, b) => a.startMs.compareTo(b.startMs));
    setState(() {
      _selectedClipId = clip.id;
      _selectedTrackId = target.id;
    });
    _applyDoc(_doc.copyWith(tracks: <AudioTrackItem>[
      for (final AudioTrackItem t in _doc.tracks)
        if (t.id == target.id) t.copyWith(clips: clips) else t,
    ]));
    _ensurePeaks(clip);
  }

  void _addTrack() {
    final AudioTrackItem track = AudioTrackItem(
      id: _newId('t'),
      name: 'Track ${_doc.tracks.length + 1}',
    );
    setState(() {
      _selectedTrackId = track.id;
    });
    _applyDoc(_doc.copyWith(
      tracks: <AudioTrackItem>[..._doc.tracks, track],
    ));
  }

  void _showNote(String message) {
    if (!mounted) return;
    setState(() {
      _note = message;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  // ---------------------------------------------------------------
  // Waveform peaks.
  // ---------------------------------------------------------------

  String _peaksKey(AudioClipItem clip) =>
      '${clip.id}|${clip.effectivePath}|${clip.effectiveStartMs}|'
      '${clip.effectiveEndMs}';

  void _ensurePeaks(AudioClipItem clip) {
    final String key = _peaksKey(clip);
    if (_peaks.containsKey(key) || _peaksInFlight.contains(key)) {
      return;
    }
    _peaksInFlight.add(key);
    if (kIsWeb) {
      () async {
        try {
          final Uint8List bytes =
              await File(clip.effectivePath).readAsBytes();
          final List<double>? peaks = await webAudioPeaks(
            bytes: bytes,
            buckets: 240,
            startMs: clip.effectiveStartMs,
            endMs: clip.effectiveEndMs,
          );
          if (peaks != null && mounted) {
            setState(() {
              _peaks[key] = peaks;
            });
          }
        } catch (_) {
          // Waveform stays blank; playback/export still work.
        } finally {
          _peaksInFlight.remove(key);
        }
      }();
      return;
    }
    computePeaksNative(
      sourcePath: clip.effectivePath,
      startMs: clip.effectiveStartMs,
      endMs: clip.effectiveEndMs,
      buckets: 240,
    ).then((List<double> peaks) {
      _peaksInFlight.remove(key);
      if (!mounted) return;
      setState(() {
        _peaks[key] = peaks;
      });
    }).catchError((Object _) {
      _peaksInFlight.remove(key);
    });
  }

  // ---------------------------------------------------------------
  // Preview mix + transport.
  // ---------------------------------------------------------------

  void _scheduleMix() {
    _mixTimer?.cancel();
    _mixTimer = Timer(const Duration(milliseconds: 500), () {
      _mixTimer = null;
      _renderMix();
    });
  }

  List<Map<String, Object?>> _mixSpec() {
    return <Map<String, Object?>>[
      for (final AudioTrackItem track in _doc.audibleTracks)
        mixTrackSpec(
          volume: track.volume,
          pan: track.pan,
          clips: <Map<String, Object?>>[
            for (final AudioClipItem clip in track.clips)
              mixClipSpec(
                path: clip.effectivePath,
                startMs: clip.startMs,
                sourceStartMs: clip.effectiveStartMs,
                sourceEndMs: clip.effectiveEndMs,
                volume: clip.volume,
                fadeInMs: clip.fadeInMs,
                fadeOutMs: clip.fadeOutMs,
              ),
          ],
        ),
    ];
  }

  Future<void> _renderMix() async {
    final int totalMs = _doc.totalMs;
    if (totalMs <= 0) {
      await _controller?.pause();
      return;
    }
    final String key = jsonEncode(_doc.toJson());
    if (key == _mixKey && _controller != null) return;
    final int seq = ++_mixSeq;
    setState(() {
      _mixBusy = true;
      _mixError = null;
    });
    try {
      final Directory tmp = await getTemporaryDirectory();
      if (kIsWeb) {
        final Uint8List? wav = await renderWebAudioMixWav(
          clips: await _webMixSegments(),
          totalMs: totalMs,
        );
        if (wav == null) {
          throw StateError(
            'This browser could not decode the audio clips.',
          );
        }
        final String out = '${tmp.path}/vydra_audiomix_'
            '${widget.project.id}.wav';
        await File(out).writeAsBytes(wav, flush: true);
        if (!mounted || seq != _mixSeq) return;
        _mixKey = key;
        await _loadMixController(out);
        return;
      }
      final String out = '${tmp.path}/vydra_audiomix_'
          '${widget.project.id}.m4a';
      await mixAudioNative(
        tracks: _mixSpec(),
        totalMs: totalMs,
        outputPath: out,
        format: 'm4a',
        operationId: 'mix-${widget.project.id}',
      );
      if (!mounted || seq != _mixSeq) return;
      _mixKey = key;
      await _loadMixController(out);
    } catch (e) {
      if (!mounted || seq != _mixSeq) return;
      setState(() {
        _mixError = 'Preview mix failed: $e';
      });
    } finally {
      if (mounted && seq == _mixSeq) {
        setState(() {
          _mixBusy = false;
        });
      }
    }
  }

  Future<void> _loadMixController(String path) async {
    final int keepPosition = _positionMs;
    final bool keepPlaying = _playing;
    final VideoPlayerController next =
        fileVideoController(File(path));
    await next.initialize();
    next.addListener(_onControllerTick);
    final VideoPlayerController? old = _controller;
    _controller = next;
    if (keepPosition > 0 &&
        keepPosition < next.value.duration.inMilliseconds) {
      await next.seekTo(Duration(milliseconds: keepPosition));
    }
    if (keepPlaying) await next.play();
    if (old != null) {
      old.removeListener(_onControllerTick);
      await old.dispose();
    }
    if (mounted) setState(() {});
  }

  void _onControllerTick() {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !mounted) return;
    final int ms = controller.value.position.inMilliseconds;
    final bool playing = controller.value.isPlaying;
    // Loop region: wrap inside the controller tick so the
    // playhead never leaves the loop while it is set.
    final int? loopStart = _doc.loopStartMs;
    final int? loopEnd = _doc.loopEndMs;
    if (playing &&
        loopStart != null &&
        loopEnd != null &&
        loopEnd > loopStart &&
        ms >= loopEnd) {
      controller.seekTo(Duration(milliseconds: loopStart));
      return;
    }
    if ((ms - _positionMs).abs() >= 30 || playing != _playing) {
      setState(() {
        _positionMs = ms;
        _playing = playing;
      });
    }
  }

  Future<void> _togglePlay() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) {
      _renderMix();
      return;
    }
    if (controller.value.isPlaying) {
      await controller.pause();
    } else {
      if (_positionMs >= _doc.totalMs - 40) {
        await controller.seekTo(Duration.zero);
      }
      await controller.play();
    }
    if (mounted) {
      setState(() {
        _playing = controller.value.isPlaying;
      });
    }
  }

  Future<void> _stopTransport() async {
    await _controller?.pause();
    _seekTo(0);
    if (mounted) setState(() => _playing = false);
  }

  void _seekTo(int ms) {
    final int total = _doc.totalMs;
    final int clamped = ms.clamp(0, math.max(0, total));
    setState(() {
      _positionMs = clamped;
    });
    _controller?.seekTo(Duration(milliseconds: clamped));
  }

  static String _fmtMs(int ms) {
    final int totalSeconds = math.max(0, ms) ~/ 1000;
    final int minutes = totalSeconds ~/ 60;
    final int seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  // ---------------------------------------------------------------
  // UI.
  // ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final int totalMs = _doc.totalMs;
    // DAW recomposition (+91, Sheroz's reference): transport
    // bar, tool strip, ruler + track lanes, and a bottom
    // inspector (Clip / Mixer / Effects / Master). Only real
    // engine functions are dressed: there is no BPM, time
    // signature, recording, master gain or meter in the
    // engine, so none is shown. Landscape panes the lanes
    // beside the inspector; portrait stacks them.
    final Widget note = _note == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              _note!,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          );
    if (false) { // portrait only: landscape DAW unreachable
      final double inspectorWidth =
          (MediaQuery.sizeOf(context).width * 0.36).clamp(280.0, 340.0); // +93: lanes dominate (800dp: inspector 336->288, lanes 464->512)
      return Scaffold(
        body: Container(
          color: Colors.transparent,
          child: SafeArea(
            child: Column(
              children: <Widget>[
                _buildHeader(),
                _buildTransport(totalMs),
                _buildDawToolbar(),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(child: _buildLanes()),
                      SizedBox(
                        width: inspectorWidth,
                        child: _buildDawInspector(),
                      ),
                    ],
                  ),
                ),
                note,
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: Container(
        color: Colors.transparent,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              _buildHeader(),
              _buildTransport(totalMs),
              _buildDawToolbar(),
              Expanded(child: _buildLanes()),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 330),
                child: _buildDawInspector(),
              ),
              note,
            ],
          ),
        ),
      ),
    );
  }

  /// DAW title bar (+91): back, italic V, AUDIO STUDIO +
  /// project name, undo/redo, and a white Export pill that
  /// opens the Master inspector (the real mixdown controls).
  /// Width at 360dp: padding 12 + back 34 + V 20 + gaps 16
  /// + undo/redo 68 + Export ~76 = 226 fixed; the title
  /// column flexes in the remaining ~134dp and ellipsizes.
  Widget _buildHeader() {
    return Container(
      decoration: vydraBarDecoration(),
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Row(
        children: <Widget>[
          IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new,
              size: 17,
              color: VydraColors.textPrimary,
            ),
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).pop(),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints:
                const BoxConstraints(minWidth: 34, minHeight: 34),
          ),
          const Text(
            'V',
            style: TextStyle(
              fontSize: 20,
              fontStyle: FontStyle.italic,
              fontWeight: FontWeight.w800,
              color: VydraColors.inkWhite,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'AUDIO STUDIO',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                    color: VydraColors.textPrimary,
                  ),
                ),
                Text(
                  widget.project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.undo, size: 20),
            color: _undoStack.isEmpty
                ? VydraColors.textTertiary
                : VydraColors.textPrimary,
            onPressed: _undoStack.isEmpty ? null : _undo,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints:
                const BoxConstraints(minWidth: 34, minHeight: 34),
          ),
          IconButton(
            icon: const Icon(Icons.redo, size: 20),
            color: _redoStack.isEmpty
                ? VydraColors.textTertiary
                : VydraColors.textPrimary,
            onPressed: _redoStack.isEmpty ? null : _redo,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints:
                const BoxConstraints(minWidth: 34, minHeight: 34),
          ),
          const SizedBox(width: 4),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: VydraColors.inkWhite,
              foregroundColor: VydraColors.background,
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            onPressed: () => setState(() => _dawTab = 'master'),
            child: const Text(
              'Export',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTransport(int totalMs) {
    // DAW transport bar. Width at 360dp: padding 24 + stop
    // 36 + play 44 + loop chip ~76 + gaps 28 = 208 fixed;
    // the time/status column flexes in the remaining ~152dp
    // and ellipsizes. No BPM/time-signature readout: the
    // engine has no tempo grid to show.
    final bool loopOn = _doc.loopStartMs != null;
    return Container(
      decoration: vydraBarDecoration(),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: <Widget>[
          IconButton(
            icon: const Icon(Icons.stop, size: 20),
            color: VydraColors.textPrimary,
            tooltip: 'Stop and return to start',
            onPressed: _stopTransport,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints:
                const BoxConstraints(minWidth: 36, minHeight: 36),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            onTap: _togglePlay,
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                gradient: VydraColors.primaryGradient,
                shape: BoxShape.circle,
              ),
              child: Icon(
                _playing ? Icons.pause : Icons.play_arrow,
                color: VydraColors.onAccent,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${_fmtMs(_positionMs)} / ${_fmtMs(totalMs)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: VydraColors.textPrimary,
                  ),
                ),
                Text(
                  _mixBusy
                      ? 'Mixing preview…'
                      : (_mixError ??
                          'Preview re-renders after edits'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: _mixError != null
                        ? VydraColors.error
                        : VydraColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _toggleLoopForSelection,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                color: loopOn
                    ? VydraColors.selectionSoft
                    : VydraColors.surfaceRaised,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: loopOn
                      ? VydraColors.selection
                      : VydraColors.border,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.repeat,
                    size: 14,
                    color: loopOn
                        ? VydraColors.selection
                        : VydraColors.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    loopOn ? 'Loop on' : 'Loop',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: loopOn
                          ? VydraColors.selection
                          : VydraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// DAW tool strip: the real session actions, horizontally
  /// scrollable. Five 104dp buttons + gaps = 552dp of strip;
  /// at 360dp about three show and the rest scroll.
  Widget _buildDawToolbar() {
    final bool hasClip = _selectedClip() != null;
    Widget tool(IconData icon, String label, VoidCallback? onTap) {
      return Expanded(
        child: _StudioButton(icon: icon, label: label, onTap: onTap),
      );
    }

    return Container(
      color: Colors.transparent,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Row(
          children: <Widget>[
            tool(Icons.add, 'Track', _addTrack),
            const SizedBox(width: 8),
            tool(Icons.audiotrack, 'Import',
                _importing ? null : _importAudio),
            const SizedBox(width: 8),
            tool(Icons.movie_outlined, 'Video',
                _importing ? null : _importFromVideo),
            const SizedBox(width: 8),
            tool(Icons.call_split, 'Split',
                hasClip ? _splitSelectedAtPlayhead : null),
            const SizedBox(width: 8),
            tool(Icons.repeat, 'Loop', _toggleLoopForSelection),
          ],
      ),
    );
  }

  /// Bottom/right DAW inspector. Four equal tabs (90dp each
  /// at 360dp); the body scrolls so no control is clipped.
  Widget _buildDawInspector() {
    final ({AudioTrackItem track, AudioClipItem clip})? sel =
        _selectedClip();
    Widget tab(String id, String label, IconData icon) {
      final bool active = _dawTab == id;
      return Expanded(
        child: GestureDetector(
          onTap: () => setState(() => _dawTab = id),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: active
                  ? VydraColors.selectionSoft
                  : Colors.transparent,
              border: Border(
                bottom: BorderSide(
                  color: active
                      ? VydraColors.selection
                      : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  icon,
                  size: 17,
                  color: active
                      ? VydraColors.selection
                      : VydraColors.textSecondary,
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: active
                        ? VydraColors.textPrimary
                        : VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget empty(String text) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
      );
    }

    final Widget body = switch (_dawTab) {
      'mixer' => _buildMixer(),
      'effects' => sel == null
          ? empty('Select a clip to edit its effects.')
          : Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: _buildFxSection(sel.track, sel.clip),
            ),
      'master' => _buildMaster(),
      _ => sel == null
          ? empty('Select a clip to trim, fade, split or move it.')
          : _buildClipPanel(),
    };
    return Container(
      decoration: const BoxDecoration(
        color: VydraColors.surface,
        border: Border(top: BorderSide(color: VydraColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              tab('clip', 'Clip', Icons.content_cut),
              tab('mixer', 'Mixer', Icons.tune),
              tab('effects', 'Effects', Icons.auto_fix_high),
              tab('master', 'Master', Icons.ios_share),
            ],
          ),
          Flexible(child: SingleChildScrollView(child: body)),
        ],
      ),
    );
  }

  /// Mixer channel strips, one per real track. Each strip is
  /// 96dp wide and the row scrolls horizontally (three full
  /// strips + a peek at 360dp). The vertical fader is the
  /// same Slider and callback triple as the track header, so
  /// undo/persist behaviour is unchanged.
  Widget _buildMixer() {
    if (_doc.tracks.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'No tracks yet — add a track to mix.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (final AudioTrackItem track in _doc.tracks) ...<Widget>[
            Container(
              width: 96,
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
              decoration: BoxDecoration(
                color: VydraColors.surfaceRaised,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: track.id == _selectedTrackId
                      ? VydraColors.selection
                      : VydraColors.border,
                ),
              ),
              child: Column(
                children: <Widget>[
                  GestureDetector(
                    onTap: () =>
                        setState(() => _selectedTrackId = track.id),
                    child: Text(
                      track.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: VydraColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      _TrackToggleChip(
                        label: 'M',
                        active: track.muted,
                        onTap: () {
                          _pushHistory();
                          _updateTrack(
                              track.copyWith(muted: !track.muted));
                          _persist();
                        },
                      ),
                      const SizedBox(width: 6),
                      _TrackToggleChip(
                        label: 'S',
                        active: track.solo,
                        onTap: () {
                          _pushHistory();
                          _updateTrack(
                              track.copyWith(solo: !track.solo));
                          _persist();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 132,
                    child: RotatedBox(
                      quarterTurns: 3,
                      child: SizedBox(
                        width: 132,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: VydraColors.selection,
                            thumbColor: VydraColors.inkWhite,
                            inactiveTrackColor: VydraColors.border,
                          ),
                          child: Slider(
                            value: track.volume.clamp(0, 2).toDouble(),
                            min: 0,
                            max: 2,
                            onChangeStart: (_) => _pushHistory(),
                            onChanged: (double v) {
                              setState(() {
                                _updateTrack(
                                    track.copyWith(volume: v));
                              });
                            },
                            onChangeEnd: (_) => _persist(),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Text(
                    '${(track.volume * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: VydraColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'PAN',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: VydraColors.textTertiary,
                    ),
                  ),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: VydraColors.selection,
                      thumbColor: VydraColors.inkWhite,
                      inactiveTrackColor: VydraColors.border,
                    ),
                    child: Slider(
                      value: track.pan.clamp(-1, 1).toDouble(),
                      min: -1,
                      max: 1,
                      onChangeStart: (_) => _pushHistory(),
                      onChanged: (double v) {
                        setState(() {
                          _updateTrack(track.copyWith(pan: v));
                        });
                      },
                      onChangeEnd: (_) => _persist(),
                    ),
                  ),
                  Text(
                    track.pan == 0
                        ? 'C'
                        : track.pan < 0
                            ? 'L${(-track.pan * 100).round()}'
                            : 'R${(track.pan * 100).round()}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
          ],
        ],
      ),
    );
  }

  /// Master inspector: the real mixdown only. The engine has
  /// no master gain, limiter or meter, so none is drawn; the
  /// summary counts are read from the document.
  Widget _buildMaster() {
    final int clipCount = _doc.tracks.fold<int>(
      0,
      (int sum, AudioTrackItem t) => sum + t.clips.length,
    );
    Widget stat(String label, String value) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: VydraColors.surfaceRaised,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: VydraColors.border),
          ),
          child: Column(
            children: <Widget>[
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: VydraColors.textPrimary,
                ),
              ),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 10,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Width at 360dp: padding 24, three stats + two 8dp gaps
    // = about 107dp each.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              stat('Tracks', '${_doc.tracks.length}'),
              const SizedBox(width: 8),
              stat('Clips', '$clipCount'),
              const SizedBox(width: 8),
              stat('Length', _fmtMs(_doc.totalMs)),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '${_doc.audibleTracks.length} of ${_doc.tracks.length} '
            'tracks will sound in the mixdown (mute/solo applied).',
            style: const TextStyle(
              fontSize: 11,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          _buildExportRow(),
        ],
      ),
    );
  }

  /// Export (7e): mixdown to a durable file in the project
  /// media dir — WAV (PCM16) or M4A (AAC) at 48 kHz. No MP3:
  /// there is no MP3 encoder in the stack, so it is not
  /// offered. From the exported file: Save to gallery (the
  /// device Music library) or Share.
  Widget _buildExportRow() {
    final bool hasContent = _doc.totalMs > 0;
    Widget formatChip(String format, String label) {
      final bool active = _exportFormat == format;
      return GestureDetector(
        onTap: () => setState(() => _exportFormat = format),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? VydraColors.selectionSoft
                : VydraColors.surfaceOverlay,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? VydraColors.selection : VydraColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active
                  ? VydraColors.selection
                  : VydraColors.textSecondary,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              formatChip('wav', 'WAV'),
              if (!kIsWeb) ...<Widget>[
                const SizedBox(width: 6),
                formatChip('m4a', 'M4A'),
              ],
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.ios_share,
                  label: _exporting ? 'Exporting…' : 'Export mixdown',
                  onTap: (_exporting || !hasContent) ? null : _exportMix,
                ),
              ),
            ],
          ),
          if (_exportError != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              _exportError!,
              style: const TextStyle(
                fontSize: 11,
                color: VydraColors.error,
              ),
            ),
          ],
          if (_exportedPath != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              'Exported: ${_exportedPath!.split('/').last}',
              style: const TextStyle(
                fontSize: 11,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Expanded(
                  child: _StudioButton(
                    icon: Icons.library_music_outlined,
                    label: 'Save to gallery',
                    onTap: _saveExportToGallery,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _StudioButton(
                    icon: Icons.share_outlined,
                    label: 'Share',
                    onTap: _shareExport,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          const Text(
            kIsWeb
                ? 'Browser export is WAV (48 kHz stereo) and '
                    'downloads to this device. M4A needs the '
                    'Android app.'
                : 'WAV is uncompressed PCM; M4A is AAC — both '
                    '48 kHz stereo. No MP3: there is no MP3 '
                    'encoder in the app.',
            style: TextStyle(
              fontSize: 10,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  /// Renders the mixdown. Every audible clip with a
  /// non-neutral FX chain is rendered first; if one still
  /// has no render afterwards, the export stops honestly
  /// rather than mixing the unprocessed source in its place.
  Future<void> _exportMix() async {
    if (_exporting) return;
    final int totalMs = _doc.totalMs;
    if (totalMs <= 0) {
      _showNote('Add a clip before exporting.');
      return;
    }
    final String? mediaDir = _mediaDirPath;
    if (mediaDir == null) return;
    setState(() {
      _exporting = true;
      _exportError = null;
    });
    try {
      if (kIsWeb) {
        final Uint8List? wav = await renderWebAudioMixWav(
          clips: await _webMixSegments(),
          totalMs: totalMs,
        );
        if (wav == null) {
          throw StateError(
            'This browser could not decode the audio clips.',
          );
        }
        final String stamp =
            DateTime.now().microsecondsSinceEpoch.toString();
        final String out = '$mediaDir/mixdown_$stamp.wav';
        await File(out).writeAsBytes(wav, flush: true);
        await downloadWebBytes(
          wav,
          'vydra-mixdown-$stamp.wav',
          'audio/wav',
        );
        if (!mounted) return;
        setState(() {
          _exportedPath = out;
        });
        _showNote('Mixdown exported (WAV) — download started.');
        return;
      }
      final List<Future<void>> pending = <Future<void>>[];
      for (final AudioTrackItem t in _doc.audibleTracks) {
        for (final AudioClipItem c in t.clips) {
          if (!c.fx.isNeutral && c.fxRenderPath == null) {
            pending.add(_renderFx(t, c));
          }
        }
      }
      if (pending.isNotEmpty) await Future.wait(pending);
      if (!mounted) return;
      bool missing = false;
      for (final AudioTrackItem t in _doc.audibleTracks) {
        for (final AudioClipItem c in t.clips) {
          if (!c.fx.isNeutral && c.fxRenderPath == null) missing = true;
        }
      }
      if (missing) {
        setState(() {
          _exportError = 'An effect render is missing — the '
              'export stopped rather than mix the unprocessed '
              'clip.';
        });
        return;
      }
      final String stamp =
          DateTime.now().microsecondsSinceEpoch.toString();
      final String out = '$mediaDir/mixdown_$stamp.$_exportFormat';
      await mixAudioNative(
        tracks: _mixSpec(),
        totalMs: totalMs,
        outputPath: out,
        format: _exportFormat,
        operationId: 'export-${widget.project.id}',
      );
      if (!mounted) return;
      setState(() {
        _exportedPath = out;
      });
      _showNote('Mixdown exported (${_exportFormat.toUpperCase()}).');
    } catch (e) {
      if (mounted) {
        setState(() {
          _exportError = 'Export failed: $e';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
        });
      }
    }
  }

  Future<void> _saveExportToGallery() async {
    final String? path = _exportedPath;
    if (path == null) return;
    try {
      if (kIsWeb) {
        await downloadWebBytes(
          await File(path).readAsBytes(),
          path.split('/').last,
          'audio/wav',
        );
        _showNote('Download started');
        return;
      }
      await MobileVideoPublisher().publishToGallery(path);
      _showNote('Saved to your music library');
    } catch (e) {
      _showNote('Gallery save failed: $e');
    }
  }

  Future<void> _shareExport() async {
    final String? path = _exportedPath;
    if (path == null) return;
    try {
      if (kIsWeb) {
        await downloadWebBytes(
          await File(path).readAsBytes(),
          path.split('/').last,
          'audio/wav',
        );
        _showNote('Download started');
        return;
      }
      await MobileVideoPublisher().shareFile(path);
    } catch (e) {
      _showNote('Share failed: $e');
    }
  }

  Widget _buildLanes() {
    final int totalMs = math.max(_doc.totalMs, 1000);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        const double headerWidth = 150;
        final double laneWidth = constraints.maxWidth - headerWidth - 12;
        final double pxPerMs = laneWidth / totalMs;
        return Stack(
          children: <Widget>[
            SingleChildScrollView(
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(150, 6, 12, 0),
                    child: SizedBox(
                      height: 22,
                      child: CustomPaint(
                        painter: _DawRulerPainter(totalMs: totalMs),
                        size: Size.infinite,
                      ),
                    ),
                  ),
                  for (final AudioTrackItem track in _doc.tracks)
                    _buildTrackRow(track, headerWidth, pxPerMs),
                  const SizedBox(height: 12),
                ],
              ),
            ),
            // Playhead.
            Positioned(
              left: headerWidth + _positionMs * pxPerMs,
              top: 0,
              bottom: 0,
              child: Container(width: 2, color: VydraColors.selection),
            ),
            if (_doc.loopStartMs != null && _doc.loopEndMs != null)
              Positioned(
                left: headerWidth + _doc.loopStartMs! * pxPerMs,
                width: (_doc.loopEndMs! - _doc.loopStartMs!) * pxPerMs,
                top: 0,
                bottom: 0,
                child: Container(
                  color: VydraColors.selectionSoft,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTrackRow(
    AudioTrackItem track,
    double headerWidth,
    double pxPerMs,
  ) {
    final bool selectedTrack = track.id == _selectedTrackId;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      decoration: BoxDecoration(
        color: VydraColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selectedTrack
              ? VydraColors.selection
              : VydraColors.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: headerWidth - 12,
            child: _buildTrackHeader(track),
          ),
          Expanded(
            child: SizedBox(
              height: 64,
              child: Stack(
                children: <Widget>[
                  // Lane background: tap/drag seeks. Clips sit
                  // above it and win their own taps.
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTapUp: (TapUpDetails details) {
                        _seekTo(
                          (details.localPosition.dx / pxPerMs).round(),
                        );
                      },
                      onPanUpdate: (DragUpdateDetails details) {
                        _seekTo(
                          (details.localPosition.dx / pxPerMs).round(),
                        );
                      },
                    ),
                  ),
                  for (final AudioClipItem clip in track.clips)
                    _buildClipBlock(track, clip, pxPerMs),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackHeader(AudioTrackItem track) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          GestureDetector(
            onTap: () {
              setState(() {
                _selectedTrackId = track.id;
              });
            },
            child: Text(
              track.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: VydraColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              _TrackToggleChip(
                label: 'M',
                active: track.muted,
                onTap: () {
                  _pushHistory();
                  _updateTrack(track.copyWith(muted: !track.muted));
                  _persist();
                },
              ),
              const SizedBox(width: 4),
              _TrackToggleChip(
                label: 'S',
                active: track.solo,
                onTap: () {
                  _pushHistory();
                  _updateTrack(track.copyWith(solo: !track.solo));
                  _persist();
                },
              ),
              const Spacer(),
              GestureDetector(
                onTap: () {
                  _applyDoc(_doc.copyWith(tracks: <AudioTrackItem>[
                    for (final AudioTrackItem t in _doc.tracks)
                      if (t.id != track.id) t,
                  ]));
                },
                child: const Icon(
                  Icons.delete_outline,
                  size: 16,
                  color: VydraColors.textTertiary,
                ),
              ),
            ],
          ),
          _MiniSlider(
            labelWidth: 30,
            accentColor: VydraColors.selection,
            label: 'Vol',
            value: track.volume,
            min: 0,
            max: 2,
            text: '${(track.volume * 100).round()}%',
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              setState(() {
                _updateTrack(track.copyWith(volume: v));
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
          _MiniSlider(
            labelWidth: 30,
            accentColor: VydraColors.selection,
            label: 'Pan',
            value: track.pan,
            min: -1,
            max: 1,
            text: track.pan == 0
                ? 'C'
                : track.pan < 0
                    ? 'L${(-track.pan * 100).round()}'
                    : 'R${(track.pan * 100).round()}',
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              setState(() {
                _updateTrack(track.copyWith(pan: v));
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------
  // Clip gestures (7b): drag the body to move (across tracks
  // too), drag the edge handles to trim. The gesture session
  // captures the clip as it was; updates rewrite the live doc;
  // the release persists ONE history entry (pushed at start).
  // ---------------------------------------------------------------

  AudioClipItem? _dragBase;
  String? _dragTrackId;
  Offset _dragStartLocal = Offset.zero;
  String _dragMode = 'move';

  void _clipPanStart(
    AudioTrackItem track,
    AudioClipItem clip,
    DragStartDetails details,
    double blockWidth,
  ) {
    _dragBase = clip;
    _dragTrackId = track.id;
    _dragStartLocal = details.localPosition;
    _dragMode = details.localPosition.dx < 14
        ? 'trimL'
        : details.localPosition.dx > blockWidth - 14
            ? 'trimR'
            : 'move';
    _pushHistory();
    setState(() {
      _selectedClipId = clip.id;
      _selectedTrackId = track.id;
    });
  }

  void _clipPanUpdate(
    DragUpdateDetails details,
    double pxPerMs,
    double laneHeight,
  ) {
    final AudioClipItem? base = _dragBase;
    final String? fromTrackId = _dragTrackId;
    if (base == null || fromTrackId == null || pxPerMs <= 0) return;
    final int dMs = ((details.localPosition.dx - _dragStartLocal.dx) /
            pxPerMs)
        .round();
    setState(() {
      switch (_dragMode) {
        case 'trimL':
          final int maxShift = base.spanMs - 250;
          final int shift = dMs.clamp(-base.sourceStartMs, maxShift);
          _updateClip(
            fromTrackId,
            base.copyWith(
              sourceStartMs: base.sourceStartMs + shift,
              startMs: math.max(0, base.startMs + shift),
              // A span change invalidates the FX render, exactly
              // like the slider trims and split (audit F8): the
              // render was baked from the old span, and a mixdown
              // must never read it for the new one.
              clearFxRender: true,
            ),
          );
        case 'trimR':
          final int? srcDur = _sourceDurations[base.sourcePath];
          final int maxShift = srcDur == null
              ? 1 << 40
              : srcDur - base.sourceEndMs;
          final int shift =
              dMs.clamp(-(base.spanMs - 250), math.max(0, maxShift));
          _updateClip(
            fromTrackId,
            base.copyWith(
              sourceEndMs: base.sourceEndMs + shift,
              clearFxRender: true,
            ),
          );
        default: // move (same track; cross-track moves use
          // the panel's track buttons — a drag that re-parents
          // its own gesture widget mid-flight is not reliable)
          final int newStart = math.max(0, base.startMs + dMs);
          _updateClip(
            fromTrackId,
            base.copyWith(startMs: newStart),
          );
      }
    });
  }

  void _clipPanEnd(DragEndDetails details) {
    if (_dragBase == null) return;
    _dragBase = null;
    _dragTrackId = null;
    _persist();
  }

  void _clipPanCancel() {
    if (_dragBase == null) return;
    _dragBase = null;
    _dragTrackId = null;
    _persist();
  }

  /// Moves a clip to the track above/below (panel route,
  /// same timeline position).
  void _moveClipToTrack(int delta) {
    final ({AudioTrackItem track, AudioClipItem clip})? sel =
        _selectedClip();
    if (sel == null) return;
    final int fromIndex =
        _doc.tracks.indexWhere((AudioTrackItem t) => t.id == sel.track.id);
    final int toIndex = fromIndex + delta;
    if (fromIndex < 0 || toIndex < 0 || toIndex >= _doc.tracks.length) {
      return;
    }
    _pushHistory();
    final List<AudioTrackItem> tracks = List<AudioTrackItem>.of(_doc.tracks);
    tracks[fromIndex] = sel.track.copyWith(clips: <AudioClipItem>[
      for (final AudioClipItem c in sel.track.clips)
        if (c.id != sel.clip.id) c,
    ]);
    tracks[toIndex] = tracks[toIndex].copyWith(
      clips: <AudioClipItem>[...tracks[toIndex].clips, sel.clip],
    );
    _doc = _doc.copyWith(tracks: tracks);
    setState(() {
      _selectedTrackId = tracks[toIndex].id;
    });
    _persist();
  }

  /// Split the selected clip at the playhead: the source
  /// offset accounts for the FX duration scaling, fades stay
  /// on the outer edges only, and both halves keep the chain
  /// (their renders re-key to the new spans).
  void _splitSelectedAtPlayhead() {
    final ({AudioTrackItem track, AudioClipItem clip})? sel =
        _selectedClip();
    if (sel == null) return;
    final AudioClipItem clip = sel.clip;
    final int offset = _positionMs - clip.startMs;
    if (offset < 250 || offset > clip.durationMs - 250) {
      _showNote('Park the playhead inside the clip to split it.');
      return;
    }
    final int sourceSplit =
        clip.sourceStartMs + (offset * clip.fx.durationDivisor).round();
    final AudioClipItem left = clip.copyWith(
      sourceEndMs: sourceSplit,
      fadeOutMs: 0,
      clearFxRender: true,
    );
    final AudioClipItem right = AudioClipItem(
      id: _newId('c'),
      name: clip.name,
      sourcePath: clip.sourcePath,
      startMs: _positionMs,
      sourceStartMs: sourceSplit,
      sourceEndMs: clip.sourceEndMs,
      volume: clip.volume,
      fadeInMs: 0,
      fadeOutMs: clip.fadeOutMs,
      fx: clip.fx,
    );
    _pushHistory();
    _updateTrack(sel.track.copyWith(clips: <AudioClipItem>[
      for (final AudioClipItem c in sel.track.clips)
        if (c.id == clip.id) left else c,
      right,
    ]));
    setState(() {
      _selectedClipId = right.id;
    });
    _persist();
    _ensurePeaks(left);
    _ensurePeaks(right);
  }

  void _toggleLoopForSelection() {
    final ({AudioTrackItem track, AudioClipItem clip})? sel =
        _selectedClip();
    if (_doc.loopStartMs != null) {
      _applyDoc(_doc.copyWith(clearLoop: true));
      return;
    }
    if (sel != null) {
      _applyDoc(_doc.copyWith(
        loopStartMs: sel.clip.startMs,
        loopEndMs: sel.clip.endMs,
      ));
    } else if (_doc.totalMs > 0) {
      _applyDoc(_doc.copyWith(loopStartMs: 0, loopEndMs: _doc.totalMs));
    }
  }

  Future<void> _ensureSourceDuration(AudioClipItem clip) async {
    if (_sourceDurations.containsKey(clip.sourcePath)) return;
    final int? ms = await _probeDurationMs(clip.sourcePath);
    if (ms != null && mounted) setState(() {});
  }

  /// Renders a clip's effects to a media-dir M4A (Phase 7c).
  /// The render path embeds the effect signature, so a stale
  /// render is never reused: any fx or span change clears the
  /// path and lands here again. On failure the clip keeps
  /// playing its raw source and the error is shown.
  Future<void> _renderFx(AudioTrackItem track, AudioClipItem clip) async {
    if (clip.fx.isNeutral || clip.fxRenderPath != null) return;
    if (kIsWeb) {
      if (mounted) {
        setState(() {
          _fxError = 'Audio effects are Android-only in the '
              'browser version yet — this clip plays unprocessed.';
        });
      }
      return;
    }
    if (_fxBusyClips.contains(clip.id)) return;
    final String? mediaDir = _mediaDirPath;
    if (mediaDir == null) return;
    setState(() {
      _fxBusyClips.add(clip.id);
      _fxError = null;
    });
    final String out =
        '$mediaDir/fx_${clip.id}_${clip.fx.signature.hashCode}.m4a';
    try {
      await renderAudioFxNative(
        sourcePath: clip.sourcePath,
        startMs: clip.sourceStartMs,
        endMs: clip.sourceEndMs,
        fx: clip.fx.toNativeMap(),
        outputPath: out,
        operationId: 'fx-${clip.id}',
      );
      if (!mounted) return;
      // Only adopt the render if the clip's effects are still
      // the ones that were rendered.
      for (final AudioTrackItem t in _doc.tracks) {
        for (final AudioClipItem c in t.clips) {
          if (c.id == clip.id && c.fx.signature == clip.fx.signature) {
            _updateClip(t.id, c.copyWith(fxRenderPath: out));
            _persist();
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _fxError = 'Effects render failed — the clip plays '
              'unprocessed. ($e)';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _fxBusyClips.remove(clip.id);
        });
      } else {
        _fxBusyClips.remove(clip.id);
      }
    }
  }

  /// Applies a whole new effect set (preset or clear) as one
  /// history entry, then renders.
  void _applyFx(AudioTrackItem track, AudioClipItem clip, AudioFx next) {
    _pushHistory();
    final AudioClipItem updated =
        clip.copyWith(fx: next, clearFxRender: true);
    _updateClip(track.id, updated);
    _persist();
    unawaited(_renderFx(track, updated));
  }

  /// FX slider plumbing: mutate locally during the drag,
  /// persist + render when it ends (history is pushed by the
  /// slider's onChangeStart).
  void _fxChanged(AudioTrackItem track, AudioClipItem clip, AudioFx next) {
    setState(() {
      _updateClip(track.id, clip.copyWith(fx: next, clearFxRender: true));
    });
  }

  void _fxChangeEnd(AudioClipItem clip) {
    _persist();
    for (final AudioTrackItem t in _doc.tracks) {
      for (final AudioClipItem c in t.clips) {
        if (c.id == clip.id) {
          unawaited(_renderFx(t, c));
        }
      }
    }
  }

  Widget _buildClipBlock(
    AudioTrackItem track,
    AudioClipItem clip,
    double pxPerMs,
  ) {
    _ensurePeaks(clip);
    final bool selected = clip.id == _selectedClipId;
    final double left = clip.startMs * pxPerMs;
    final double width = math.max(8.0, clip.durationMs * pxPerMs);
    return Positioned(
      left: left,
      top: 6,
      child: GestureDetector(
        onTap: () {
          setState(() {
            _selectedClipId = clip.id;
            _selectedTrackId = track.id;
          });
        },
        onPanStart: (DragStartDetails details) =>
            _clipPanStart(track, clip, details, width),
        onPanUpdate: (DragUpdateDetails details) =>
            _clipPanUpdate(details, pxPerMs, 64),
        onPanEnd: _clipPanEnd,
        onPanCancel: _clipPanCancel,
        child: Container(
          width: width,
          height: 52,
          decoration: BoxDecoration(
            // The rack's audio family (layout rescue): deep
            // green block, darker still when the track is
            // muted; the waveform inside stays green.
            color: track.muted
                ? const Color(0xFF262626)
                : const Color(0xFF1A1A1A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? VydraColors.selection : VydraColors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: CustomPaint(
                    painter: _WaveformPainter(
                      muted: track.muted,
                      peaks: _peaks[_peaksKey(clip)] ?? const <double>[],
                      fadeInFrac: clip.durationMs == 0
                          ? 0
                          : clip.fadeInMs / clip.durationMs,
                      fadeOutFrac: clip.durationMs == 0
                          ? 0
                          : clip.fadeOutMs / clip.durationMs,
                    ),
                  ),
                ),
                Positioned(
                  left: 6,
                  top: 3,
                  right: 6,
                  child: Text(
                    clip.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Color(0xDDFFFFFF),
                    ),
                  ),
                ),
                // Trim handles.
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: 5,
                  child: Container(color: const Color(0x66FFFFFF)),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 5,
                  child: Container(color: const Color(0x66FFFFFF)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // Selected clip panel (7a: gain, fades, duplicate, delete;
  // split/trim/move and effects join in 7b/7c).
  // ---------------------------------------------------------------

  Widget _buildClipPanel() {
    final ({AudioTrackItem track, AudioClipItem clip})? sel =
        _selectedClip();
    if (sel == null) return const SizedBox.shrink();
    final AudioTrackItem track = sel.track;
    final AudioClipItem clip = sel.clip;
    _ensureSourceDuration(clip);
    final int srcDur =
        _sourceDurations[clip.sourcePath] ?? clip.sourceEndMs;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: VydraColors.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  clip.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: VydraColors.textPrimary,
                  ),
                ),
              ),
              Text(
                '${_fmtMs(clip.startMs)} · ${_fmtMs(clip.durationMs)}',
                style: const TextStyle(
                  fontSize: 11,
                  color: VydraColors.textTertiary,
                ),
              ),
            ],
          ),
          _MiniSlider(
            label: 'Volume',
            value: clip.volume,
            min: 0,
            max: 2,
            text: '${(clip.volume * 100).round()}%',
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              setState(() {
                _updateClip(track.id, clip.copyWith(volume: v));
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
          _MiniSlider(
            label: 'Fade in',
            value: clip.fadeInMs.toDouble(),
            min: 0,
            max: math.min(5000, clip.durationMs).toDouble(),
            text: _fmtMs(clip.fadeInMs),
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              setState(() {
                _updateClip(
                  track.id,
                  clip.copyWith(fadeInMs: v.round()),
                );
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
          _MiniSlider(
            label: 'Fade out',
            value: clip.fadeOutMs.toDouble(),
            min: 0,
            max: math.min(5000, clip.durationMs).toDouble(),
            text: _fmtMs(clip.fadeOutMs),
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              setState(() {
                _updateClip(
                  track.id,
                  clip.copyWith(fadeOutMs: v.round()),
                );
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
          _MiniSlider(
            label: 'Trim start',
            value: clip.sourceStartMs.toDouble(),
            min: 0,
            max: math.max(0, clip.sourceEndMs - 250).toDouble(),
            text: _fmtMs(clip.sourceStartMs),
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              final int next = v.round();
              final int delta = next - clip.sourceStartMs;
              setState(() {
                _updateClip(
                  track.id,
                  clip.copyWith(
                    sourceStartMs: next,
                    startMs: math.max(0, clip.startMs + delta),
                    clearFxRender: true,
                  ),
                );
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
          _MiniSlider(
            label: 'Trim end',
            value: clip.sourceEndMs.toDouble(),
            min: (clip.sourceStartMs + 250).toDouble(),
            max: math.max(clip.sourceStartMs + 250, srcDur).toDouble(),
            text: _fmtMs(clip.sourceEndMs),
            onChangeStart: (_) => _pushHistory(),
            onChanged: (double v) {
              setState(() {
                _updateClip(
                  track.id,
                  clip.copyWith(
                    sourceEndMs: v.round(),
                    clearFxRender: true,
                  ),
                );
              });
            },
            onChangeEnd: (_) => _persist(),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Expanded(
                child: _StudioButton(
                  icon: Icons.call_split,
                  label: 'Split at playhead',
                  onTap: _splitSelectedAtPlayhead,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.repeat,
                  label: _doc.loopStartMs != null
                      ? 'Clear loop'
                      : 'Loop this clip',
                  onTap: _toggleLoopForSelection,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: _StudioButton(
                  icon: Icons.keyboard_arrow_left,
                  label: '0.1s',
                  onTap: () {
                    _pushHistory();
                    _updateClip(
                      track.id,
                      clip.copyWith(
                        startMs: math.max(0, clip.startMs - 100),
                      ),
                    );
                    _persist();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.keyboard_arrow_right,
                  label: '0.1s',
                  onTap: () {
                    _pushHistory();
                    _updateClip(
                      track.id,
                      clip.copyWith(startMs: clip.startMs + 100),
                    );
                    _persist();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.arrow_upward,
                  label: 'Track',
                  onTap: () => _moveClipToTrack(-1),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.arrow_downward,
                  label: 'Track',
                  onTap: () => _moveClipToTrack(1),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Expanded(
                child: _StudioButton(
                  icon: Icons.copy_outlined,
                  label: 'Duplicate',
                  onTap: () {
                    final AudioClipItem copy = AudioClipItem(
                      id: _newId('c'),
                      name: '${clip.name} copy',
                      sourcePath: clip.sourcePath,
                      startMs: clip.endMs,
                      sourceStartMs: clip.sourceStartMs,
                      sourceEndMs: clip.sourceEndMs,
                      volume: clip.volume,
                      fadeInMs: clip.fadeInMs,
                      fadeOutMs: clip.fadeOutMs,
                      fx: clip.fx,
                      fxRenderPath: clip.fxRenderPath,
                    );
                    _pushHistory();
                    _updateTrack(track.copyWith(
                      clips: <AudioClipItem>[...track.clips, copy],
                    ));
                    setState(() {
                      _selectedClipId = copy.id;
                    });
                    _persist();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.delete_outline,
                  label: 'Delete',
                  onTap: () {
                    _pushHistory();
                    _updateTrack(track.copyWith(
                      clips: <AudioClipItem>[
                        for (final AudioClipItem c in track.clips)
                          if (c.id != clip.id) c,
                      ],
                    ));
                    setState(() {
                      _selectedClipId = null;
                    });
                    _persist();
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The Phase 7c effects section of the clip panel: preset
  /// voices (real parameter sets), the full effect chain, and
  /// Noise Reduce with its honest limits stated.
  Widget _buildFxSection(AudioTrackItem track, AudioClipItem clip) {
    final AudioFx fx = clip.fx;
    final bool busy = _fxBusyClips.contains(clip.id);
    Widget fxSlider({
      required String label,
      required double value,
      required double min,
      required double max,
      required String text,
      required AudioFx Function(double v) apply,
      double? step,
    }) {
      return _MiniSlider(
        label: label,
        value: value,
        min: min,
        max: max,
        text: text,
        onChangeStart: (_) => _pushHistory(),
        onChanged: (double v) {
          final double snapped =
              step == null ? v : (v / step).round() * step;
          _fxChanged(track, clip, apply(snapped));
        },
        onChangeEnd: (_) => _fxChangeEnd(clip),
      );
    }

    Widget presetChip(String label, AudioFx preset) {
      final bool active = fx.signature == preset.signature;
      return GestureDetector(
        onTap: () => _applyFx(track, clip, preset),
        child: Container(
          padding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active
                ? VydraColors.selectionSoft
                : VydraColors.surfaceOverlay,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? VydraColors.selection : VydraColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active
                  ? VydraColors.selection
                  : VydraColors.textSecondary,
            ),
          ),
        ),
      );
    }

    Widget fxToggle(String label, bool value, AudioFx Function(bool) apply) {
      return GestureDetector(
        onTap: () => _applyFx(track, clip, apply(!value)),
        child: Container(
          padding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: value
                ? VydraColors.selectionSoft
                : VydraColors.surfaceOverlay,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: value ? VydraColors.selection : VydraColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: value
                  ? VydraColors.selection
                  : VydraColors.textSecondary,
            ),
          ),
        ),
      );
    }

    String dbText(double v) =>
        '${v > 0 ? '+' : ''}${v.toStringAsFixed(0)} dB';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const SizedBox(height: 12),
        const Divider(color: VydraColors.border, height: 1),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            const Text(
              'Effects',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: VydraColors.textPrimary,
              ),
            ),
            if (busy) ...<Widget>[
              const SizedBox(width: 10),
              const SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: VydraColors.inkWhite,
                ),
              ),
              const SizedBox(width: 6),
              const Text(
                'Rendering…',
                style: TextStyle(
                  fontSize: 11,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
        if (_fxError != null) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            _fxError!,
            style: const TextStyle(
              fontSize: 11,
              color: VydraColors.error,
            ),
          ),
        ],
        const SizedBox(height: 8),
        const Text(
          'PRESETS',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: VydraColors.textTertiary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            presetChip('Chipmunk', const AudioFx(pitch: 10)),
            presetChip(
              'Deep Voice',
              const AudioFx(pitch: -8, eqLow: 4),
            ),
            presetChip(
              'Robot',
              const AudioFx(
                echoDelayMs: 30,
                echoMix: 0.5,
                compOn: true,
              ),
            ),
            presetChip(
              'Telephone',
              const AudioFx(
                eqLow: -15,
                eqMid: 6,
                eqHigh: -15,
                compOn: true,
                compRatio: 4,
              ),
            ),
            presetChip(
              'Echo Room',
              const AudioFx(
                reverbMix: 0.55,
                echoDelayMs: 280,
                echoMix: 0.3,
              ),
            ),
            presetChip(
              'Voice Enhance',
              const AudioFx(voiceEnhance: true),
            ),
            // Batch-2 Phase E: the voice-preset shelf, with the
            // same values the video editor's Audio tab writes —
            // every field is one this chain renders (EQ,
            // compressor, reverb, spectral noise reduce, gate,
            // normalize).
            presetChip(
              'Podcast',
              const AudioFx(
                eqLow: -3,
                eqMid: 2,
                eqHigh: 2,
                compOn: true,
                compThresholdDb: -18,
                compRatio: 3,
                noiseStrength: 0.35,
                noiseGateDb: -45,
                normalize: true,
              ),
            ),
            presetChip(
              'Crystal Clear',
              const AudioFx(
                eqLow: -4,
                eqMid: 3,
                eqHigh: 5,
                compOn: true,
                compThresholdDb: -20,
                compRatio: 2.5,
                noiseStrength: 0.5,
                noiseGateDb: -50,
              ),
            ),
            presetChip(
              'Church',
              const AudioFx(
                eqLow: 2,
                eqHigh: 1,
                reverbMix: 0.45,
              ),
            ),
            presetChip(
              'Super Bass',
              const AudioFx(
                eqLow: 9,
                eqMid: -2,
                eqHigh: -3,
                compOn: true,
                compThresholdDb: -16,
                compRatio: 4,
              ),
            ),
            if (!fx.isNeutral)
              presetChip('Clear FX', const AudioFx()),
          ],
        ),
        const SizedBox(height: 12),
        const Text(
          'PITCH & TEMPO',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: VydraColors.textTertiary,
          ),
        ),
        fxSlider(
          label: 'Pitch',
          value: fx.pitch,
          min: -12,
          max: 12,
          step: 1,
          text: '${fx.pitch > 0 ? '+' : ''}${fx.pitch.toStringAsFixed(0)} st',
          apply: (double v) => fx.copyWith(pitch: v),
        ),
        const Text(
          'Pitch is resample-style: the pitch and the voice\'s '
          'formant move together, and the clip gets shorter or '
          'longer. Use Tempo to change speed without pitch.',
          style: TextStyle(
            fontSize: 10,
            color: VydraColors.textTertiary,
          ),
        ),
        fxSlider(
          label: 'Tempo',
          value: fx.tempo,
          min: 0.5,
          max: 2.0,
          text: '${fx.tempo.toStringAsFixed(2)}×',
          apply: (double v) => fx.copyWith(tempo: v),
        ),
        const SizedBox(height: 12),
        const Text(
          'EQ — FIXED 3 BANDS',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: VydraColors.textTertiary,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          height: 74,
          decoration: BoxDecoration(
            color: VydraColors.surfaceRaised,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: VydraColors.border),
          ),
          child: CustomPaint(
            painter: _EqCurvePainter(
              low: fx.eqLow,
              mid: fx.eqMid,
              high: fx.eqHigh,
            ),
            size: Size.infinite,
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          'Curve shows the Low / Mid / High gains only — the '
          'bands are fixed, with no frequency or Q controls.',
          style: TextStyle(
            fontSize: 10,
            color: VydraColors.textTertiary,
          ),
        ),
        fxSlider(
          label: 'EQ Low',
          value: fx.eqLow,
          min: -15,
          max: 15,
          text: dbText(fx.eqLow),
          apply: (double v) => fx.copyWith(eqLow: v),
        ),
        fxSlider(
          label: 'EQ Mid',
          value: fx.eqMid,
          min: -15,
          max: 15,
          text: dbText(fx.eqMid),
          apply: (double v) => fx.copyWith(eqMid: v),
        ),
        fxSlider(
          label: 'EQ High',
          value: fx.eqHigh,
          min: -15,
          max: 15,
          text: dbText(fx.eqHigh),
          apply: (double v) => fx.copyWith(eqHigh: v),
        ),
        const SizedBox(height: 12),
        const Text(
          'DYNAMICS & SPACE',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.9,
            color: VydraColors.textTertiary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            fxToggle(
              'Compressor',
              fx.compOn,
              (bool on) => fx.copyWith(compOn: on),
            ),
            fxToggle(
              'Reverse',
              fx.reverse,
              (bool on) => fx.copyWith(reverse: on),
            ),
            fxToggle(
              'Normalize',
              fx.normalize,
              (bool on) => fx.copyWith(normalize: on),
            ),
            fxToggle(
              'Voice Enhance',
              fx.voiceEnhance,
              (bool on) => fx.copyWith(voiceEnhance: on),
            ),
          ],
        ),
        if (fx.compOn) ...<Widget>[
          fxSlider(
            label: 'Comp thr',
            value: fx.compThresholdDb,
            min: -40,
            max: 0,
            text: dbText(fx.compThresholdDb),
            apply: (double v) => fx.copyWith(compThresholdDb: v),
          ),
          fxSlider(
            label: 'Comp ratio',
            value: fx.compRatio,
            min: 1,
            max: 10,
            text: '${fx.compRatio.toStringAsFixed(1)}:1',
            apply: (double v) => fx.copyWith(compRatio: v),
          ),
        ],
        fxSlider(
          label: 'Reverb',
          value: fx.reverbMix,
          min: 0,
          max: 1,
          text: '${(fx.reverbMix * 100).round()}%',
          apply: (double v) => fx.copyWith(reverbMix: v),
        ),
        fxSlider(
          label: 'Echo time',
          value: fx.echoDelayMs.toDouble(),
          min: 0,
          max: 600,
          step: 10,
          text: '${fx.echoDelayMs} ms',
          apply: (double v) =>
              fx.copyWith(echoDelayMs: v.round()),
        ),
        if (fx.echoDelayMs > 0)
          fxSlider(
            label: 'Echo mix',
            value: fx.echoMix,
            min: 0,
            max: 0.8,
            text: '${(fx.echoMix * 100).round()}%',
            apply: (double v) => fx.copyWith(echoMix: v),
          ),
        const SizedBox(height: 10),
        const Text(
          'Noise Reduce',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: VydraColors.textPrimary,
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          'Classical spectral reduction: it profiles the '
          'background and turns those frequencies down. Best on '
          'steady noise — fans, hiss, room hum. Strong settings '
          'can leave a faint watery sound behind the voice. '
          'This is not an AI noise remover.',
          style: TextStyle(
            fontSize: 10,
            color: VydraColors.textTertiary,
          ),
        ),
        fxSlider(
          label: 'Strength',
          value: fx.noiseStrength,
          min: 0,
          max: 1,
          text: fx.noiseStrength == 0
              ? 'Off'
              : '${(fx.noiseStrength * 100).round()}%',
          apply: (double v) => fx.copyWith(noiseStrength: v),
        ),
        if (fx.noiseStrength > 0) ...<Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _StudioButton(
                  icon: Icons.school_outlined,
                  label: fx.noiseLearnStartMs != null
                      ? 'Learned — tap to redo'
                      : 'Learn noise',
                  onTap: () => _learnNoise(track, clip),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _StudioButton(
                  icon: Icons.auto_fix_high,
                  label: 'Auto profile',
                  onTap: fx.noiseLearnStartMs != null
                      ? () => _applyFx(
                            track,
                            clip,
                            fx.copyWith(clearNoiseLearn: true),
                          )
                      : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            fx.noiseLearnStartMs != null
                ? 'Noise profile learned from the loop region.'
                : 'Auto profile: the quietest half-second of '
                    'the clip is treated as the noise. To learn '
                    'from a noise-only moment instead, set a loop '
                    'over it and tap Learn noise.',
            style: const TextStyle(
              fontSize: 10,
              color: VydraColors.textTertiary,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              fxToggle(
                'Noise gate',
                fx.noiseGateDb != null,
                (bool on) => on
                    ? fx.copyWith(noiseGateDb: -42)
                    : fx.copyWith(clearNoiseGate: true),
              ),
            ],
          ),
          if (fx.noiseGateDb != null)
            fxSlider(
              label: 'Gate thr',
              value: fx.noiseGateDb!,
              min: -60,
              max: -20,
              text: dbText(fx.noiseGateDb!),
              apply: (double v) => fx.copyWith(noiseGateDb: v),
            ),
        ],
        const SizedBox(height: 12),
        const Divider(color: VydraColors.border, height: 1),
        const SizedBox(height: 10),
        const Text(
          'Variations — many sounds from one sound',
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: VydraColors.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'One action lays a pitched copy of this clip on its '
          'own new track for each picked step. The copies keep '
          'this clip\u2019s other effects; the step adds to any '
          'pitch already set (clamped to \u00b112 semitones).',
          style: TextStyle(
            fontSize: 10,
            color: VydraColors.textTertiary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final double step in <double>[-12, -7, -5, 5, 7, 12])
              GestureDetector(
                onTap: () => setState(() {
                  if (_variationSteps.contains(step)) {
                    _variationSteps.remove(step);
                  } else {
                    _variationSteps.add(step);
                  }
                }),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: _variationSteps.contains(step)
                        ? VydraColors.selectionSoft
                        : VydraColors.surfaceOverlay,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _variationSteps.contains(step)
                          ? VydraColors.inkWhite
                          : VydraColors.border,
                    ),
                  ),
                  child: Text(
                    '${step > 0 ? '+' : ''}${step.round()} st',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _variationSteps.contains(step)
                          ? VydraColors.inkWhite
                          : VydraColors.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        _StudioButton(
          icon: Icons.library_add,
          label: 'Create variations',
          onTap: () => _createVariations(track, clip),
        ),
      ],
    );
  }

  /// Variations (7d): one action → for each picked pitch
  /// step, a copy of [clip] on its OWN new track, same source
  /// span and timeline position, with the step added to the
  /// clip's pitch (clamped to the chain's ±12 range). The
  /// whole fan-out is ONE history entry; each copy renders
  /// through the normal FX render path.
  void _createVariations(AudioTrackItem track, AudioClipItem clip) {
    final List<double> steps = _variationSteps.toList()..sort();
    if (steps.isEmpty) {
      _showNote('Pick at least one pitch step first.');
      return;
    }
    String stepLabel(double step) =>
        '${step > 0 ? '+' : ''}${step.round()}st';
    final List<AudioTrackItem> tracks =
        List<AudioTrackItem>.of(_doc.tracks);
    final List<AudioClipItem> made = <AudioClipItem>[];
    for (final double step in steps) {
      final double pitch =
          (clip.fx.pitch + step).clamp(-12.0, 12.0).toDouble();
      final AudioClipItem copy = AudioClipItem(
        id: _newId('c'),
        name: '${clip.name} ${stepLabel(step)}',
        sourcePath: clip.sourcePath,
        startMs: clip.startMs,
        sourceStartMs: clip.sourceStartMs,
        sourceEndMs: clip.sourceEndMs,
        volume: clip.volume,
        fadeInMs: clip.fadeInMs,
        fadeOutMs: clip.fadeOutMs,
        fx: clip.fx.copyWith(pitch: pitch),
      );
      made.add(copy);
      tracks.add(AudioTrackItem(
        id: _newId('t'),
        name: '${clip.name} ${stepLabel(step)}',
        clips: <AudioClipItem>[copy],
      ));
    }
    _applyDoc(_doc.copyWith(tracks: tracks));
    for (final AudioTrackItem t in _doc.tracks) {
      for (final AudioClipItem c in t.clips) {
        if (made.any((AudioClipItem m) => m.id == c.id)) {
          unawaited(_renderFx(t, c));
        }
      }
    }
    _showNote(
      '${made.length} variation${made.length == 1 ? '' : 's'} '
      'created on new tracks.',
    );
  }

  /// "Learn noise": takes the current loop region (timeline
  /// ms) and stores it as the clip's noise profile region in
  /// SOURCE ms. Without a loop region, explains instead.
  void _learnNoise(AudioTrackItem track, AudioClipItem clip) {
    final int? loopStart = _doc.loopStartMs;
    final int? loopEnd = _doc.loopEndMs;
    if (loopStart == null || loopEnd == null) {
      _showNote('Set a loop over a noise-only moment first '
          '(tap Loop, drag the playhead, or loop a clip).');
      return;
    }
    final int relStart = loopStart - clip.startMs;
    final int relEnd = loopEnd - clip.startMs;
    if (relEnd <= 0 || relStart >= clip.durationMs) {
      _showNote('The loop region is outside this clip.');
      return;
    }
    final double div = clip.fx.durationDivisor;
    final int srcStart = clip.sourceStartMs +
        (math.max(0, relStart) * div).round();
    final int srcEnd = clip.sourceStartMs +
        (math.min(clip.durationMs, relEnd) * div).round();
    if (srcEnd - srcStart < 100) {
      _showNote('The loop region is too short to learn from.');
      return;
    }
    _applyFx(
      track,
      clip,
      clip.fx.copyWith(
        noiseLearnStartMs: srcStart,
        noiseLearnEndMs: srcEnd,
      ),
    );
  }
}

/// A compact panel button for the studio: flat-panel
/// flat fill, hairline border, and a slim blue line icon
/// (the Phase 1 Studio language) with a white label.
class _StudioButton extends StatelessWidget {
  const _StudioButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: VydraColors.surfaceRaised,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: VydraColors.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              icon,
              size: 16,
              color: enabled
                  ? VydraColors.inkWhite
                  : VydraColors.textTertiary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: enabled
                      ? VydraColors.textPrimary
                      : VydraColors.textTertiary,
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

class _TrackToggleChip extends StatelessWidget {
  const _TrackToggleChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 24,
        height: 22,
        decoration: BoxDecoration(
          color: active
              ? VydraColors.selectionSoft
              : VydraColors.surfaceRaised,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: active
                ? VydraColors.selection
                : VydraColors.border,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: active
                  ? VydraColors.selection
                  : VydraColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// A labelled mini slider row used across the studio panels.
/// The slider wears a colour by MEANING (the glow-up rule):
/// blue by default; the track header's Vol/Pan pass the
/// audio family's green, the sound colour.
class _MiniSlider extends StatelessWidget {
  const _MiniSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.text,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.labelWidth = 52,
    this.accentColor,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final String text;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final double labelWidth;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final Color accent = accentColor ?? VydraColors.accent;
    return Row(
      children: <Widget>[
        SizedBox(
          width: labelWidth,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: accent,
              thumbColor: accent,
              inactiveTrackColor: VydraColors.surfaceRaised,
              overlayColor: accent.withAlpha(0x1F),
            ),
            child: Slider(
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              onChangeStart: onChangeStart,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            text,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 11,
              color: VydraColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

/// A clip's waveform: mirrored peak bars, with the fade ramps
/// shaded at the edges.
class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({
    required this.peaks,
    required this.fadeInFrac,
    required this.fadeOutFrac,
    this.muted = false,
  });

  final List<double> peaks;
  final double fadeInFrac;
  final double fadeOutFrac;

  /// Muted tracks draw the resting green, per the rack
  /// decision (live green #7FE7B2 / muted #46685A).
  final bool muted;

  @override
  void paint(Canvas canvas, Size size) {
    final Color waveGreen =
        muted ? VydraColors.audioGreenMuted : VydraColors.audioGreen;
    if (peaks.isEmpty) {
      final Paint line = Paint()
        ..color = waveGreen.withAlpha(0x55)
        ..strokeWidth = 1;
      canvas.drawLine(
        Offset(0, size.height / 2),
        Offset(size.width, size.height / 2),
        line,
      );
      return;
    }
    final Paint bar = Paint()..color = waveGreen.withAlpha(0xD9);
    final double mid = size.height / 2;
    final double barWidth = size.width / peaks.length;
    for (int i = 0; i < peaks.length; i++) {
      final double h = math.max(1.0, peaks[i] * (size.height / 2 - 2));
      canvas.drawRect(
        Rect.fromLTWH(i * barWidth, mid - h, math.max(1.0, barWidth - 0.5), h * 2),
        bar,
      );
    }
    final Paint shade = Paint()..color = const Color(0x38000000);
    if (fadeInFrac > 0) {
      final Path p = Path()
        ..moveTo(0, 0)
        ..lineTo(fadeInFrac * size.width, 0)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(p, shade);
    }
    if (fadeOutFrac > 0) {
      final Path p = Path()
        ..moveTo(size.width, 0)
        ..lineTo(size.width - fadeOutFrac * size.width, 0)
        ..lineTo(size.width, size.height)
        ..close();
      canvas.drawPath(p, shade);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      oldDelegate.peaks != peaks ||
      oldDelegate.fadeInFrac != fadeInFrac ||
      oldDelegate.fadeOutFrac != fadeOutFrac ||
      oldDelegate.muted != muted;
}


/// DAW time ruler: real elapsed-time ticks across the lane
/// width (the lanes are fit-to-width, so the ruler is too).
/// Tick step is chosen so labels stay readable at any length.
class _DawRulerPainter extends CustomPainter {
  const _DawRulerPainter({required this.totalMs});

  final int totalMs;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || totalMs <= 0) return;
    const List<int> steps = <int>[
      1000,
      2000,
      5000,
      10000,
      15000,
      30000,
      60000,
      120000,
      300000,
    ];
    int step = steps.last;
    for (final int candidate in steps) {
      if (totalMs / candidate <= 8) {
        step = candidate;
        break;
      }
    }
    final Paint tick = Paint()
      ..color = VydraColors.textTertiary
      ..strokeWidth = 1;
    final Paint base = Paint()
      ..color = VydraColors.border
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(0, size.height - 1),
      Offset(size.width, size.height - 1),
      base,
    );
    for (int ms = 0; ms <= totalMs; ms += step) {
      final double x = size.width * ms / totalMs;
      canvas.drawLine(
        Offset(x, size.height - 7),
        Offset(x, size.height - 1),
        tick,
      );
      final int seconds = ms ~/ 1000;
      final String label =
          '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            fontSize: 9,
            color: VydraColors.textTertiary,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final double labelX =
          (x - painter.width / 2).clamp(0, size.width - painter.width);
      painter.paint(canvas, Offset(labelX.toDouble(), 0));
    }
  }

  @override
  bool shouldRepaint(_DawRulerPainter oldDelegate) =>
      oldDelegate.totalMs != totalMs;
}

/// Display-only EQ curve derived from the three fixed-band
/// gains (±15 dB). It is not a parametric editor: there are
/// no draggable nodes, frequencies or Q values behind it.
class _EqCurvePainter extends CustomPainter {
  const _EqCurvePainter({
    required this.low,
    required this.mid,
    required this.high,
  });

  final double low;
  final double mid;
  final double high;

  @override
  void paint(Canvas canvas, Size size) {
    final double midY = size.height / 2;
    final Paint grid = Paint()
      ..color = VydraColors.border
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, midY), Offset(size.width, midY), grid);
    double yFor(double db) =>
        midY - (db.clamp(-15, 15) / 15) * (size.height / 2 - 8);
    final List<Offset> points = <Offset>[
      Offset(size.width * 0.08, yFor(low)),
      Offset(size.width * 0.5, yFor(mid)),
      Offset(size.width * 0.92, yFor(high)),
    ];
    final Path path = Path()..moveTo(0, points.first.dy);
    path.quadraticBezierTo(
      points[0].dx,
      points[0].dy,
      (points[0].dx + points[1].dx) / 2,
      (points[0].dy + points[1].dy) / 2,
    );
    path.quadraticBezierTo(
      points[1].dx,
      points[1].dy,
      (points[1].dx + points[2].dx) / 2,
      (points[1].dy + points[2].dy) / 2,
    );
    path.quadraticBezierTo(
      points[2].dx,
      points[2].dy,
      size.width,
      points[2].dy,
    );
    final Paint curve = Paint()
      ..color = VydraColors.selection
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    canvas.drawPath(path, curve);
    final Paint dot = Paint()..color = VydraColors.inkWhite;
    for (final Offset point in points) {
      canvas.drawCircle(point, 3.5, dot);
    }
  }

  @override
  bool shouldRepaint(_EqCurvePainter oldDelegate) =>
      oldDelegate.low != low ||
      oldDelegate.mid != mid ||
      oldDelegate.high != high;
}
