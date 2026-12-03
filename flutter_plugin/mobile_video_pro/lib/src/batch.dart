import 'export_config.dart';

enum BatchJobState { queued, running, completed, failed, cancelled }

class BatchExportJob {
  BatchExportJob({required this.id, required this.config});
  final String id;
  final ExportConfig config;
  BatchJobState state = BatchJobState.queued;
  double progress = 0;
  String? error;
}

class BatchExportPlan {
  BatchExportPlan(Iterable<ExportConfig> configs)
      : jobs = configs.indexed.map((e) =>
          BatchExportJob(id: 'batch_${e.$1 + 1}', config: e.$2)).toList();

  final List<BatchExportJob> jobs;
  bool get isEmpty => jobs.isEmpty;
  int get completedCount => jobs.where((j) => j.state == BatchJobState.completed).length;
  int get failedCount => jobs.where((j) => j.state == BatchJobState.failed).length;
  double get aggregateProgress => jobs.isEmpty ? 0 :
      jobs.map((j) => j.progress.clamp(0, 1)).reduce((a, b) => a + b) / jobs.length;
}
