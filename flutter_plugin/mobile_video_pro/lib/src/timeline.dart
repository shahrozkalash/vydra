import 'dart:convert';

class TimelineClip {
  const TimelineClip({
    required this.source,
    required this.timelineStart,
    required this.sourceStart,
    required this.duration,
    this.track = 0,
    this.name = '',
  });
  final String source;
  final Duration timelineStart, sourceStart, duration;
  final int track;
  final String name;
  Duration get timelineEnd => timelineStart + duration;
}

class SimpleTimeline {
  const SimpleTimeline({required this.name, required this.clips, this.frameRate = 30});
  final String name;
  final List<TimelineClip> clips;
  final int frameRate;

  Map<String, Object?> toOtioJson() => {
    'OTIO_SCHEMA': 'Timeline.1',
    'name': name,
    'global_start_time': null,
    'tracks': {
      'OTIO_SCHEMA': 'Stack.1',
      'name': 'Tracks',
      'children': [
        {
          'OTIO_SCHEMA': 'Track.1',
          'name': 'Video',
          'kind': 'Video',
          'children': clips.map((c) => {
            'OTIO_SCHEMA': 'Clip.1',
            'name': c.name.isEmpty ? c.source : c.name,
            'media_reference': {
              'OTIO_SCHEMA': 'ExternalReference.1',
              'target_url': c.source,
            },
            'source_range': {
              'OTIO_SCHEMA': 'TimeRange.1',
              'start_time': _rational(c.sourceStart),
              'duration': _rational(c.duration),
            },
            'metadata': {
              'mobile_video_pro': {
                'timeline_start_seconds': c.timelineStart.inMicroseconds / 1000000,
                'track': c.track,
              }
            }
          }).toList(),
        }
      ],
    },
    'metadata': {'mobile_video_pro': {'frame_rate': frameRate}},
  };

  String toOtio() => const JsonEncoder.withIndent('  ').convert(toOtioJson());

  /// A basic CMX 3600-style cuts-only EDL. Effects, audio, transitions,
  /// speed changes and complex track layouts are intentionally not represented.
  String toEdl() {
    final b = StringBuffer('TITLE: $name\nFCM: NON-DROP FRAME\n\n');
    final sorted = [...clips]..sort((a, b) => a.timelineStart.compareTo(b.timelineStart));
    for (var i = 0; i < sorted.length; i++) {
      final c = sorted[i];
      final sourceOut = c.sourceStart + c.duration;
      b.writeln('${(i + 1).toString().padLeft(3, '0')}  AX       V     C        ${_tc(c.sourceStart)} ${_tc(sourceOut)} ${_tc(c.timelineStart)} ${_tc(c.timelineEnd)}');
      b.writeln('* FROM CLIP NAME: ${c.name.isEmpty ? c.source : c.name}');
      b.writeln();
    }
    return b.toString();
  }

  String toXml() {
    final b = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n<mobileVideoTimeline name="${_xml(name)}" frameRate="$frameRate">\n');
    for (final c in clips) {
      b.writeln('  <clip source="${_xml(c.source)}" name="${_xml(c.name)}" track="${c.track}" timelineStartUs="${c.timelineStart.inMicroseconds}" sourceStartUs="${c.sourceStart.inMicroseconds}" durationUs="${c.duration.inMicroseconds}"/>');
    }
    b.writeln('</mobileVideoTimeline>');
    return b.toString();
  }

  Map<String, Object> _rational(Duration d) => {
    'OTIO_SCHEMA': 'RationalTime.1',
    'value': d.inMicroseconds / 1000000 * frameRate,
    'rate': frameRate,
  };

  String _tc(Duration d) {
    final frames = (d.inMicroseconds / 1000000 * frameRate).round();
    final fps = frameRate;
    final f = frames % fps;
    final totalSeconds = frames ~/ fps;
    final s = totalSeconds % 60;
    final m = (totalSeconds ~/ 60) % 60;
    final h = totalSeconds ~/ 3600;
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}:${f.toString().padLeft(2, '0')}';
  }

  String _xml(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&apos;');
}
