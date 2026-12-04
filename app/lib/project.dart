import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// A single Vydra project (M2 slice 1).
///
/// Deliberately minimal: a name, a creation time, and the path of the one
/// imported source video (null until the user imports a clip). The timeline
/// model lands in later M2 slices; this is the persistence spine they will
/// hang off.
class Project {
  Project({
    required this.id,
    required this.name,
    required this.createdAt,
    this.sourceVideoPath,
    this.trimStartMs,
    this.trimEndMs,
  });

  factory Project.fromJson(Map<String, dynamic> json) {
    return Project(
      id: json['id'] as String,
      name: json['name'] as String,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      sourceVideoPath: json['sourceVideoPath'] as String?,
      trimStartMs: (json['trimStartMs'] as num?)?.toInt(),
      trimEndMs: (json['trimEndMs'] as num?)?.toInt(),
    );
  }

  final String id;
  String name;
  final DateTime createdAt;

  /// Path of the imported source video on this device, or null.
  String? sourceVideoPath;

  /// The persisted trim range (M2 slice 2), as millisecond offsets into
  /// the source video. Both null means "no trim" (the full clip); the
  /// editor only stores a range once the user actually narrows it.
  int? trimStartMs;
  int? trimEndMs;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'createdAt': createdAt.toIso8601String(),
      'sourceVideoPath': sourceVideoPath,
      'trimStartMs': trimStartMs,
      'trimEndMs': trimEndMs,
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

  /// Creates, persists and returns a new project with [name].
  Future<Project> create(String name) async {
    final DateTime now = DateTime.now();
    final Project project = Project(
      id: '${now.microsecondsSinceEpoch}',
      name: name,
      createdAt: now,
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
