import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'audio_model.dart';
import 'project.dart';
import 'theme.dart';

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
        VideoPlayerController.file(File(path));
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

  Future<void> _importAudio() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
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
        VideoPlayerController.file(File(path));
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
    const BoxDecoration pageGradient = BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: <Color>[Color(0xFF101013), VydraColors.background],
      ),
    );
    // LANDSCAPE (whole-app pro language, Sheroz 2026-12-07):
    // the Audio Editor panes like the video editor — a
    // CONTROLS column on the left (transport, import/export
    // rows, and the selected clip's panel, in one scrolling
    // column, no 330px cap) and the track LANES as the
    // workspace on the right at full height. The header and
    // name row span the top, as in portrait. Portrait keeps
    // its stacked column exactly as it was.
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      final double controlsWidth =
          (MediaQuery.sizeOf(context).width * 0.42)
              .clamp(320.0, 380.0);
      return Scaffold(
        body: Container(
          decoration: pageGradient,
          child: SafeArea(
            child: Column(
              children: <Widget>[
                _buildHeader(),
                _buildNameRow(),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SizedBox(
                        width: controlsWidth,
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment:
                                CrossAxisAlignment.stretch,
                            children: <Widget>[
                              _buildTransport(totalMs),
                              _buildImportRow(),
                              _buildExportRow(),
                              if (_selectedClip() != null)
                                _buildClipPanel(),
                              if (_note != null)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                      16, 4, 16, 8),
                                  child: Text(
                                    _note!,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: VydraColors.textTertiary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(child: _buildLanes()),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: Container(
        decoration: pageGradient,
        child: SafeArea(
          child: Column(
            children: <Widget>[
              _buildHeader(),
              _buildNameRow(),
              _buildTransport(totalMs),
              _buildImportRow(),
              _buildExportRow(),
              Expanded(child: _buildLanes()),
              if (_selectedClip() != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 330),
                  child: SingleChildScrollView(
                    child: _buildClipPanel(),
                  ),
                ),
              if (_note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    _note!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: VydraColors.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// The Studio header (Phase 2 restyle, mirroring the video
  /// editor's Phase 1 header): back chevron + the studio's
  /// name in small caps at the left, the serif VYDRA STUDIO
  /// wordmark centred, undo/redo at the right. The project
  /// name rides the centred caps row under the header,
  /// exactly as the video editor's stage name row carries
  /// it. Fixed-width chrome at both ends and an ellipsised
  /// Expanded wordmark keep the row overflow-proof.
  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 8, 6, 0),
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
          const SizedBox(
            width: 56,
            child: Text(
              'AUDIO\nEDITOR',
              style: TextStyle(
                fontSize: 8.5,
                height: 1.3,
                letterSpacing: 1.5,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
          ),
          const Expanded(
            child: Text(
              'VYDRA STUDIO',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Playfair Display',
                fontSize: 18,
                fontWeight: FontWeight.w700,
                letterSpacing: 2.2,
                color: VydraColors.textPrimary,
              ),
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
        ],
      ),
    );
  }

  /// The project name row under the header — the video
  /// editor's stage name row language: centred, uppercase,
  /// letter-spaced caps, ellipsised at any width.
  Widget _buildNameRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      child: Text(
        widget.project.name.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.8,
          color: VydraColors.textSecondary,
        ),
      ),
    );
  }

  Widget _buildTransport(int totalMs) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Row(
        children: <Widget>[
          GestureDetector(
            onTap: _togglePlay,
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                gradient: VydraColors.silverGradient,
                shape: BoxShape.circle,
              ),
              child: Icon(
                _playing ? Icons.pause : Icons.play_arrow,
                color: const Color(0xFF09090B),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            '${_fmtMs(_positionMs)} / ${_fmtMs(totalMs)}',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: VydraColors.textPrimary,
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _toggleLoopForSelection,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 9,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                color: _doc.loopStartMs != null
                    ? VydraColors.accentSoft
                    : VydraColors.surfaceFrosted,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _doc.loopStartMs != null
                      ? VydraColors.silver
                      : VydraColors.border,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.repeat,
                    size: 13,
                    color: _doc.loopStartMs != null
                        ? VydraColors.silver
                        : VydraColors.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _doc.loopStartMs != null ? 'Loop on' : 'Loop',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _doc.loopStartMs != null
                          ? VydraColors.silver
                          : VydraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (_mixBusy)
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 6),
                Text(
                  'Mixing preview…',
                  style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ],
            )
          else if (_mixError != null)
            Expanded(
              child: Text(
                _mixError!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: VydraColors.error,
                ),
              ),
            )
          else
            const Expanded(
              child: Text(
                'Preview is a live mix of your tracks — it '
                're-renders after edits.',
                maxLines: 2,
                style: TextStyle(
                  fontSize: 11,
                  color: VydraColors.textTertiary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildImportRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _StudioButton(
              icon: Icons.audiotrack,
              label: 'Import audio',
              onTap: _importing ? null : _importAudio,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _StudioButton(
              icon: Icons.movie_outlined,
              label: 'From video',
              onTap: _importing ? null : _importFromVideo,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _StudioButton(
              icon: Icons.add,
              label: 'Add track',
              onTap: _addTrack,
            ),
          ),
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
                ? VydraColors.accentSoft
                : VydraColors.surfaceFrosted,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? VydraColors.silver : VydraColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active
                  ? VydraColors.silver
                  : VydraColors.textSecondary,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              formatChip('wav', 'WAV'),
              const SizedBox(width: 6),
              formatChip('m4a', 'M4A'),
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
            'WAV is uncompressed PCM; M4A is AAC — both 48 kHz '
            'stereo. No MP3: there is no MP3 encoder in the app.',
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
        final double laneWidth = constraints.maxWidth - headerWidth;
        final double pxPerMs = laneWidth / totalMs;
        return Stack(
          children: <Widget>[
            SingleChildScrollView(
              child: Column(
                children: <Widget>[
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
              child: Container(width: 2, color: VydraColors.silver),
            ),
            if (_doc.loopStartMs != null && _doc.loopEndMs != null)
              Positioned(
                left: headerWidth + _doc.loopStartMs! * pxPerMs,
                width: (_doc.loopEndMs! - _doc.loopStartMs!) * pxPerMs,
                top: 0,
                bottom: 0,
                child: Container(
                  color: const Color(0x1FD9BB8E),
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
        gradient: VydraColors.glassSheen,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selectedTrack ? VydraColors.silver : VydraColors.border,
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
            accentColor: VydraColors.audioMint,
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
            accentColor: VydraColors.audioMint,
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
            // muted; the waveform inside stays mint.
            color: track.muted
                ? const Color(0xFF14231B)
                : const Color(0xFF1E3329),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? VydraColors.silver : VydraColors.border,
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
                  child: Container(color: const Color(0x66D9BB8E)),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 5,
                  child: Container(color: const Color(0x66D9BB8E)),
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
        gradient: VydraColors.glassSheen,
        borderRadius: BorderRadius.circular(VydraRadii.card),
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
          _buildFxSection(track, clip),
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
                ? VydraColors.accentSoft
                : VydraColors.surfaceFrosted,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? VydraColors.silver : VydraColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active
                  ? VydraColors.silver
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
                ? VydraColors.accentSoft
                : VydraColors.surfaceFrosted,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: value ? VydraColors.silver : VydraColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: value
                  ? VydraColors.silver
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
                fontFamily: 'Playfair Display',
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
                  color: VydraColors.silver,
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
        const SizedBox(height: 6),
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
        const SizedBox(height: 4),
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
            fontFamily: 'Playfair Display',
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
            fontFamily: 'Playfair Display',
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
                        ? VydraColors.accentSoft
                        : VydraColors.surfaceFrosted,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _variationSteps.contains(step)
                          ? VydraColors.silver
                          : VydraColors.border,
                    ),
                  ),
                  child: Text(
                    '${step > 0 ? '+' : ''}${step.round()} st',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _variationSteps.contains(step)
                          ? VydraColors.silver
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

/// A compact glass button for the studio: frosted-glass
/// sheen fill, hairline border, and a slim gold line icon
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
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          gradient: VydraColors.glassSheen,
          borderRadius: BorderRadius.circular(12),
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
                  ? VydraColors.accent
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
          color: active ? VydraColors.silver : VydraColors.glassSurface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: VydraColors.border),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: active
                  ? const Color(0xFF111111)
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
/// gold by default; the track header's Vol/Pan pass the
/// audio family's mint, the sound colour.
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

  /// Muted tracks draw the resting mint, per the rack
  /// decision (live mint #7FE7B2 / muted #46685A).
  final bool muted;

  @override
  void paint(Canvas canvas, Size size) {
    final Color mint =
        muted ? VydraColors.audioMintMuted : VydraColors.audioMint;
    if (peaks.isEmpty) {
      final Paint line = Paint()
        ..color = mint.withAlpha(0x55)
        ..strokeWidth = 1;
      canvas.drawLine(
        Offset(0, size.height / 2),
        Offset(size.width, size.height / 2),
        line,
      );
      return;
    }
    final Paint bar = Paint()..color = mint.withAlpha(0xD9);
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
