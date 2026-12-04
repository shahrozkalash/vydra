import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// One kept part of a project's source clip: the half-open range
/// [startMs, endMs) as millisecond offsets into the source. The
/// editor's cut model is a list of these, in order — what is NOT in
/// any segment is a deleted part.
class ClipSegment {
  const ClipSegment({required this.startMs, required this.endMs});

  factory ClipSegment.fromJson(Map<String, dynamic> json) {
    return ClipSegment(
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
    );
  }

  final int startMs;
  final int endMs;

  int get durationMs => endMs - startMs;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{'startMs': startMs, 'endMs': endMs};
  }
}

/// A single Vydra project (M2 slice 1).
///
/// Deliberately minimal: a name, a creation time, a kind, and the path
/// of the one imported source media file (null until the user imports).
/// The timeline model lands in later M2 slices; this is the persistence
/// spine they will hang off.
class Project {
  Project({
    required this.id,
    required this.name,
    required this.createdAt,
    this.kind = 'video',
    this.sourceVideoPath,
    this.trimStartMs,
    this.trimEndMs,
    this.segments,
    this.muted = false,
  });

  factory Project.fromJson(Map<String, dynamic> json) {
    final List<dynamic>? rawSegments = json['segments'] as List<dynamic>?;
    return Project(
      id: json['id'] as String,
      name: json['name'] as String,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      // Projects saved before kinds existed load as video projects.
      kind: json['kind'] as String? ?? 'video',
      sourceVideoPath: json['sourceVideoPath'] as String?,
      trimStartMs: (json['trimStartMs'] as num?)?.toInt(),
      trimEndMs: (json['trimEndMs'] as num?)?.toInt(),
      // Projects saved before parts existed have no 'segments' key:
      // null means "fall back to the trim range (or the whole clip)",
      // which the editor converts on load — old files keep working.
      segments: rawSegments
          ?.map(
            (dynamic e) => ClipSegment.fromJson(e as Map<String, dynamic>),
          )
          .toList(),
      // Projects saved before mute existed have no 'muted' key:
      // they load unmuted.
      muted: json['muted'] as bool? ?? false,
    );
  }

  final String id;
  String name;
  final DateTime createdAt;

  /// Project kind: 'video' or 'photo'. Photo projects hold one still
  /// image in [sourceVideoPath] and skip the video-only tools.
  final String kind;

  bool get isPhoto => kind == 'photo';

  /// Path of the imported source media on this device (a video clip,
  /// or a still image for photo projects), or null.
  String? sourceVideoPath;

  /// The persisted trim range (M2 slice 2), as millisecond offsets into
  /// the source video. Both null means "no trim" (the full clip); the
  /// editor only stores a range once the user actually narrows it.
  int? trimStartMs;
  int? trimEndMs;

  /// The kept parts of the source clip (split + delete editing), in
  /// order. Null means the project is not in "parts" form: a single
  /// kept range is stored as the trim range above instead, and the
  /// whole clip as both null. The editor only writes a list here
  /// when two or more parts are kept; the ranges between them are
  /// the deleted parts.
  List<ClipSegment>? segments;

  /// Whether the clip's audio is muted. The preview honours it
  /// (player volume 0) and exports pass it to the engine so the
  /// rendered file carries no audio either.
  bool muted;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'createdAt': createdAt.toIso8601String(),
      'kind': kind,
      'sourceVideoPath': sourceVideoPath,
      'trimStartMs': trimStartMs,
      'trimEndMs': trimEndMs,
      'segments': segments?.map((ClipSegment s) => s.toJson()).toList(),
      'muted': muted,
    };
  }
}

/// Loads and saves the project list as JSON in the app documents
/// directory (`projects.json`). Kept intentionally small: the whole list
/// is rewritten on every change, which is fine at this scale.
class ProjectStore {
  ProjectStore();

  List<Project> _projects = <Project>[];

  /// The in-memory list, newest first. Call [load] before trusting it.
  List<Project> get projects => List<Project>.unmodifiable(_projects);

  Future<File> _storeFile() async {
    final Directory dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/projects.json');
  }

  /// Reads projects.json into memory. A missing or unreadable file just
  /// means "no projects yet" — the home screen's empty state covers it.
  Future<List<Project>> load() async {
    try {
      final File file = await _storeFile();
      if (await file.exists()) {
        final String raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final List<dynamic> decoded = jsonDecode(raw) as List<dynamic>;
          _projects = decoded
              .map(
                (dynamic e) => Project.fromJson(e as Map<String, dynamic>),
              )
              .toList()
            ..sort(
              (Project a, Project b) => b.createdAt.compareTo(a.createdAt),
            );
          return projects;
        }
      }
    } catch (_) {
      // Corrupt store: start clean rather than crash the home screen.
      _projects = <Project>[];
    }
    return projects;
  }

  Future<void> _save() async {
    final File file = await _storeFile();
    final String raw = jsonEncode(
      _projects.map((Project p) => p.toJson()).toList(),
    );
    await file.writeAsString(raw, flush: true);
  }

  /// Creates, persists and returns a new project with [name] and
  /// [kind] ('video' unless the user chose a photo project).
  Future<Project> create(String name, {String kind = 'video'}) async {
    final DateTime now = DateTime.now();
    final Project project = Project(
      id: '${now.microsecondsSinceEpoch}',
      name: name,
      createdAt: now,
      kind: kind,
    );
    _projects.insert(0, project);
    await _save();
    return project;
  }

  /// Persists changes to an existing project (matched by id).
  Future<void> update(Project project) async {
    final int index = _projects.indexWhere(
      (Project p) => p.id == project.id,
    );
    if (index >= 0) {
      _projects[index] = project;
    } else {
      _projects.insert(0, project);
    }
    await _save();
  }

  /// Removes the project with [id] and persists the list. The source
  /// video file itself is never touched.
  Future<void> delete(String id) async {
    _projects.removeWhere((Project p) => p.id == id);
    await _save();
  }
}
