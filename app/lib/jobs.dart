/// Background job records (M4, AI Studio): the app-side half of
/// the toolbox's job_tools.py — a durable record per background
/// job, persisted as JSON in the app documents directory
/// (jobs.json), so the job list survives restarts and always
/// shows the truth.
///
/// A record is 'running' only while the editor that started the
/// job is alive: the export runs in the editor's process, kept
/// alive by the plugin's foreground service. When an editor
/// opens and finds a record still marked 'running', that job's
/// process is gone, so the record is marked 'interrupted' —
/// never left pretending to run.
library;

import 'dart:convert';
import 'io_shim.dart';

import 'path_shim.dart';

/// One background job's record.
class JobRecord {
  JobRecord({
    required this.id,
    required this.projectId,
    required this.kind,
    required this.title,
    required this.status,
    required this.progress,
    required this.createdAtMs,
    this.outputPath,
    this.error,
    this.finishedAtMs,
  });

  factory JobRecord.fromJson(Map<String, dynamic> json) {
    return JobRecord(
      id: json['id'] as String? ?? '',
      projectId: json['project_id'] as String? ?? '',
      kind: json['kind'] as String? ?? 'export',
      title: json['title'] as String? ?? 'Background job',
      status: json['status'] as String? ?? 'interrupted',
      progress: (json['progress'] as num?)?.toDouble() ?? 0.0,
      createdAtMs: (json['created_at_ms'] as num?)?.toInt() ?? 0,
      outputPath: json['output_path'] as String?,
      error: json['error'] as String?,
      finishedAtMs: (json['finished_at_ms'] as num?)?.toInt(),
    );
  }

  final String id;
  final String projectId;

  /// What the job does: 'export' (a plan applied, then exported,
  /// still records as its export — the plan is the edit, the
  /// export is the long-running work).
  final String kind;
  final String title;

  /// 'running' | 'done' | 'failed' | 'interrupted'.
  String status;

  /// 0..1 while running; 1 when done.
  double progress;
  final int createdAtMs;
  String? outputPath;
  String? error;
  int? finishedAtMs;

  bool get isFinished => status != 'running';

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'project_id': projectId,
      'kind': kind,
      'title': title,
      'status': status,
      'progress': progress,
      'created_at_ms': createdAtMs,
      if (outputPath != null) 'output_path': outputPath,
      if (error != null) 'error': error,
      if (finishedAtMs != null) 'finished_at_ms': finishedAtMs,
    };
  }
}

/// Loads and saves the whole job list (jobs.json). The list is
/// small — one record per background job the user started.
class JobsStore {
  Future<File> _file() async {
    final Directory docs = await getApplicationDocumentsDirectory();
    return File('${docs.path}/jobs.json');
  }

  Future<List<JobRecord>> loadAll() async {
    try {
      final File file = await _file();
      if (!await file.exists()) return <JobRecord>[];
      final dynamic decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return <JobRecord>[];
      return <JobRecord>[
        for (final dynamic entry in decoded)
          if (entry is Map<String, dynamic>) JobRecord.fromJson(entry),
      ];
    } catch (_) {
      return <JobRecord>[];
    }
  }

  Future<void> saveAll(List<JobRecord> jobs) async {
    final File file = await _file();
    // Atomic save (2026-12-18): temp file + rename, so a crash
    // mid-write cannot leave a truncated jobs.json that the
    // next load reads as "no jobs".
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode(<Map<String, dynamic>>[
        for (final JobRecord j in jobs) j.toJson(),
      ]),
      flush: true,
    );
    await tmp.rename(file.path);
  }
}
