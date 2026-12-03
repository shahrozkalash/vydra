class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
    this.id,
  }) : assert(end >= start);

  final Duration start;
  final Duration end;
  final String text;
  final String? id;
}

class SubtitleExporter {
  SubtitleExporter._();

  static String toSrt(List<SubtitleCue> cues) {
    final sorted = [...cues]..sort((a, b) => a.start.compareTo(b.start));
    return sorted.asMap().entries.map((e) {
      final c = e.value;
      return '${e.key + 1}\n${_timestamp(c.start, ',')} --> ${_timestamp(c.end, ',')}\n${c.text.replaceAll('\r\n', '\n')}';
    }).join('\n\n') + (sorted.isEmpty ? '' : '\n');
  }

  static String toVtt(List<SubtitleCue> cues) {
    final sorted = [...cues]..sort((a, b) => a.start.compareTo(b.start));
    final body = sorted.map((c) {
      final id = c.id == null ? '' : '${c.id}\n';
      return '$id${_timestamp(c.start, '.')} --> ${_timestamp(c.end, '.')}\n${c.text}';
    }).join('\n\n');
    return 'WEBVTT\n\n${body.isEmpty ? '' : '$body\n'}';
  }

  static String _timestamp(Duration d, String separator) {
    final ms = d.inMilliseconds < 0 ? 0 : d.inMilliseconds;
    final hours = ms ~/ 3600000;
    final minutes = (ms ~/ 60000) % 60;
    final seconds = (ms ~/ 1000) % 60;
    final millis = ms % 1000;
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}$separator${millis.toString().padLeft(3, '0')}';
  }
}
