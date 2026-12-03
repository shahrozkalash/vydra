import 'dart:convert';
import 'dart:math' as math;

import 'timeline.dart';

/// Typed failure for AAF operations.
///
/// The stable [code] is the machine-readable part; [message] is for humans.
/// The code this package itself raises is `aaf_converter_not_registered`:
/// AAF is a complex binary format, so binary writing is delegated to a
/// registered, vetted [AafConverter] instead of being faked here.
class AafException implements Exception {
  const AafException(this.code, this.message);
  final String code;
  final String message;
  @override
  String toString() => 'AafException($code): $message';
}

/// Boundary for turning an [AafModel] into a real `.aaf` file.
///
/// Implementations are expected to wrap a vetted AAF library or an external
/// conversion service (for example a host-side pyaaf2/OpenTimelineIO service).
/// The implementation must write a valid AAF file to [outputPath] and return
/// the path actually written. It must throw (ideally an [AafException]) when
/// it cannot honour the model — never write a placeholder file.
abstract class AafConverter {
  Future<String> writeAaf(AafModel model, String outputPath);
}

/// An AAF rational number (edit rates, sample rates).
class AafRational {
  const AafRational(this.numerator, this.denominator);
  final int numerator;
  final int denominator;

  Map<String, Object?> toMap() => {
        'numerator': numerator,
        'denominator': denominator,
      };
}

/// A segment inside a mob slot. All times are integer edit units (frames)
/// at the owning timeline's edit rate.
abstract class AafComponent {
  const AafComponent();

  /// Length of this component in edit units.
  int get length;

  Map<String, Object?> toMap();
}

/// A reference to a range of another mob, identified by [sourceId].
class AafSourceClip extends AafComponent {
  const AafSourceClip({
    required this.sourceId,
    required this.start,
    required this.length,
    this.name = '',
  });

  /// MobID of the referenced mob (MasterMob from a timeline slot,
  /// SourceMob from a MasterMob, the file SourceMob itself in its own slot).
  final String sourceId;

  /// Start offset inside the referenced mob, in edit units.
  final int start;

  @override
  final int length;

  final String name;

  @override
  Map<String, Object?> toMap() => {
        'type': 'SourceClip',
        'sourceId': sourceId,
        'start': start,
        'length': length,
        if (name.isNotEmpty) 'name': name,
      };
}

/// A gap in a timeline slot with no media.
class AafFiller extends AafComponent {
  const AafFiller(this.length);

  @override
  final int length;

  @override
  Map<String, Object?> toMap() => {
        'type': 'Filler',
        'length': length,
      };
}

/// An ordered list of components laid end to end (the segment of a
/// TimelineMobSlot in this model).
class AafSequence extends AafComponent {
  const AafSequence(this.components);

  final List<AafComponent> components;

  @override
  int get length => components.fold(0, (sum, c) => sum + c.length);

  @override
  Map<String, Object?> toMap() => {
        'type': 'Sequence',
        'length': length,
        'components': components.map((c) => c.toMap()).toList(),
      };
}

/// A timecode component: [start] is the timecode value in frames at [fps],
/// [length] is how many edit units the timecode track covers.
class AafTimecode extends AafComponent {
  const AafTimecode({
    required this.start,
    required this.length,
    required this.fps,
    this.dropFrame = false,
  });

  final int start;

  @override
  final int length;

  final int fps;
  final bool dropFrame;

  @override
  Map<String, Object?> toMap() => {
        'type': 'Timecode',
        'start': start,
        'length': length,
        'fps': fps,
        'dropFrame': dropFrame,
      };
}

/// A slot of a mob holding one [segment].
class AafMobSlot {
  const AafMobSlot({required this.slotId, required this.name, required this.segment});

  final int slotId;
  final String name;
  final AafComponent segment;

  Map<String, Object?> toMap() => {
        'slotId': slotId,
        'name': name,
        'segment': segment.toMap(),
      };
}

/// A slot of the timeline (Composition) mob: it carries an [editRate] and an
/// [origin] (the slot's start offset in the mob, in edit units).
class AafTimelineMobSlot extends AafMobSlot {
  const AafTimelineMobSlot({
    required super.slotId,
    required super.name,
    required super.segment,
    required this.editRate,
    this.origin = 0,
  });

  final AafRational editRate;
  final int origin;

  @override
  Map<String, Object?> toMap() => {
        ...super.toMap(),
        'editRate': editRate.toMap(),
        'origin': origin,
      };
}

/// The essence descriptor of a file SourceMob.
class AafFileDescriptor {
  const AafFileDescriptor({
    required this.sampleRate,
    required this.length,
    required this.locator,
  });

  /// Sample/edit rate of the essence as a rational (frames per second).
  final AafRational sampleRate;

  /// Length of the referenced essence in edit units. The pure-Dart timeline
  /// model does not probe media files, so this is the extent actually
  /// referenced by the timeline (max of sourceStart + duration per source),
  /// which is a lower bound on the real media length.
  final int length;

  /// Source file reference (path or URL, exactly as given in the timeline).
  final String locator;

  Map<String, Object?> toMap() => {
        'type': 'FileDescriptor',
        'sampleRate': sampleRate.toMap(),
        'length': length,
        'locator': locator,
      };
}

/// Base class for the mobs in an [AafModel].
abstract class AafMob {
  const AafMob({required this.mobId, required this.name, required this.slots});

  /// UMID-style identifier, unique within the model.
  final String mobId;
  final String name;
  final List<AafMobSlot> slots;

  /// One of `SourceMob`, `MasterMob`, `CompositionMob`.
  String get mobType;

  Map<String, Object?> toMap() => {
        'mobType': mobType,
        'mobId': mobId,
        'name': name,
        'slots': slots.map((s) => s.toMap()).toList(),
      };
}

/// A file (physical) source mob: describes one media file via its
/// [essenceDescriptor]; its own slot references itself, matching the layout
/// produced by AAF toolkits such as pyaaf2 for file essence.
class AafSourceMob extends AafMob {
  const AafSourceMob({
    required super.mobId,
    required super.name,
    required super.slots,
    required this.essenceDescriptor,
  });

  final AafFileDescriptor essenceDescriptor;

  @override
  String get mobType => 'SourceMob';

  @override
  Map<String, Object?> toMap() => {
        ...super.toMap(),
        'essenceDescriptor': essenceDescriptor.toMap(),
      };
}

/// A master mob: the timeline references master mobs; each master mob's slot
/// references the file SourceMob for the same media.
class AafMasterMob extends AafMob {
  const AafMasterMob({required super.mobId, required super.name, required super.slots});

  @override
  String get mobType => 'MasterMob';
}

/// The timeline mob: one [AafTimelineMobSlot] per timeline track (segments
/// are [AafSequence]s of [AafSourceClip]s and [AafFiller]s) plus one
/// timecode slot whose segment is an [AafTimecode].
class AafCompositionMob extends AafMob {
  const AafCompositionMob({required super.mobId, required super.name, required super.slots});

  @override
  String get mobType => 'CompositionMob';
}

/// A complete, serializable AAF object model: the Header-level data plus
/// every mob. This is plain data — a registered [AafConverter] turns it into
/// a binary `.aaf` file.
class AafModel {
  const AafModel({
    required this.name,
    required this.editRate,
    required this.mobs,
    required this.startTimecode,
    required this.durationFrames,
  });

  final String name;

  /// Edit rate of the timeline: one edit unit is 1/[editRate] seconds.
  final int editRate;

  final List<AafMob> mobs;

  /// Timeline start timecode, `HH:MM:SS:FF` at [editRate].
  final String startTimecode;

  /// Total timeline length in edit units.
  final int durationFrames;

  List<AafSourceMob> get sourceMobs => mobs.whereType<AafSourceMob>().toList();
  List<AafMasterMob> get masterMobs => mobs.whereType<AafMasterMob>().toList();

  AafCompositionMob? get compositionMob {
    for (final mob in mobs) {
      if (mob is AafCompositionMob) return mob;
    }
    return null;
  }

  AafMob? mobById(String mobId) {
    for (final mob in mobs) {
      if (mob.mobId == mobId) return mob;
    }
    return null;
  }

  Map<String, Object?> toMap() => {
        'schema': 'AafModel.1',
        'header': {
          'byteOrder': 'LittleEndian',
          'aafVersion': '1.1',
          'identification': 'mobile_video_pro',
        },
        'name': name,
        'editRate': AafRational(editRate, 1).toMap(),
        'startTimecode': startTimecode,
        'durationFrames': durationFrames,
        'mobs': mobs.map((m) => m.toMap()).toList(),
      };

  String toJson() => const JsonEncoder.withIndent('  ').convert(toMap());

  /// Converts a [Duration] to whole edit units at [rate], rounding to the
  /// nearest frame — the same rounding the EDL exporter uses for timecode.
  static int frames(Duration d, int rate) =>
      (d.inMicroseconds / Duration.microsecondsPerSecond * rate).round();

  /// Formats a [Duration] as a non-drop-frame `HH:MM:SS:FF` timecode at
  /// [rate] frames per second.
  static String timecode(Duration d, int rate) {
    final totalFrames = frames(d, rate);
    final f = totalFrames % rate;
    final totalSeconds = totalFrames ~/ rate;
    final s = totalSeconds % 60;
    final m = (totalSeconds ~/ 60) % 60;
    final h = totalSeconds ~/ 3600;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(h)}:${two(m)}:${two(s)}:${two(f)}';
  }

  /// Builds the AAF object model for [timeline].
  ///
  /// Layout: one file [AafSourceMob] and one [AafMasterMob] per distinct
  /// source file, then one [AafCompositionMob] whose slots are the timeline
  /// tracks (sorted by track index) followed by a timecode slot. Clips on a
  /// track are laid out in timeline order; gaps become [AafFiller]s. Clips
  /// that overlap on the same track cannot be represented in a sequence and
  /// keep their authored order and lengths (the overlap is preserved as-is
  /// in the data; a cuts-only timeline should not overlap).
  factory AafModel.fromTimeline(SimpleTimeline timeline) {
    final rate = timeline.frameRate;
    var idCounter = 0;
    String nextMobId() {
      idCounter += 1;
      final suffix = idCounter.toRadixString(16).padLeft(16, '0');
      return 'urn:smpte:umid:060a2b34.01010105.01010f00.13000000.$suffix';
    }

    // One SourceMob + MasterMob per distinct source, in first-use order.
    final clipsBySource = <String, List<TimelineClip>>{};
    for (final clip in timeline.clips) {
      clipsBySource.putIfAbsent(clip.source, () => []).add(clip);
    }
    final mobs = <AafMob>[];
    final masterBySource = <String, AafMasterMob>{};
    clipsBySource.forEach((source, clips) {
      var extent = 0;
      for (final clip in clips) {
        extent = math.max(extent, frames(clip.sourceStart + clip.duration, rate));
      }
      final sourceMobId = nextMobId();
      mobs.add(AafSourceMob(
        mobId: sourceMobId,
        name: source,
        essenceDescriptor: AafFileDescriptor(
          sampleRate: AafRational(rate, 1),
          length: extent,
          locator: source,
        ),
        slots: [
          AafMobSlot(
            slotId: 1,
            name: 'Picture',
            segment: AafSourceClip(sourceId: sourceMobId, start: 0, length: extent),
          ),
        ],
      ));
      final master = AafMasterMob(
        mobId: nextMobId(),
        name: source,
        slots: [
          AafMobSlot(
            slotId: 1,
            name: 'Picture',
            segment: AafSourceClip(sourceId: sourceMobId, start: 0, length: extent),
          ),
        ],
      );
      masterBySource[source] = master;
      mobs.add(master);
    });

    // Timeline slots: one per track, then the timecode slot.
    final clipsByTrack = <int, List<TimelineClip>>{};
    for (final clip in timeline.clips) {
      clipsByTrack.putIfAbsent(clip.track, () => []).add(clip);
    }
    final trackIds = clipsByTrack.keys.toList()..sort();
    final slots = <AafTimelineMobSlot>[];
    var durationFrames = 0;
    for (final trackId in trackIds) {
      final clips = [...clipsByTrack[trackId]!]
        ..sort((a, b) => a.timelineStart.compareTo(b.timelineStart));
      final components = <AafComponent>[];
      var cursor = 0;
      for (final clip in clips) {
        final startFrame = frames(clip.timelineStart, rate);
        final lengthFrames = frames(clip.duration, rate);
        if (startFrame > cursor) {
          components.add(AafFiller(startFrame - cursor));
        }
        components.add(AafSourceClip(
          sourceId: masterBySource[clip.source]!.mobId,
          start: frames(clip.sourceStart, rate),
          length: lengthFrames,
          name: clip.name,
        ));
        cursor = math.max(cursor, startFrame + lengthFrames);
        durationFrames = math.max(durationFrames, cursor);
      }
      slots.add(AafTimelineMobSlot(
        slotId: trackId + 1,
        name: 'V${trackId + 1}',
        editRate: AafRational(rate, 1),
        origin: 0,
        segment: AafSequence(components),
      ));
    }
    slots.add(AafTimelineMobSlot(
      slotId: slots.length + 1,
      name: 'TC1',
      editRate: AafRational(rate, 1),
      origin: 0,
      segment: AafTimecode(start: 0, length: durationFrames, fps: rate),
    ));
    mobs.add(AafCompositionMob(
      mobId: nextMobId(),
      name: timeline.name,
      slots: slots,
    ));

    return AafModel(
      name: timeline.name,
      editRate: rate,
      mobs: mobs,
      startTimecode: timecode(Duration.zero, rate),
      durationFrames: durationFrames,
    );
  }
}
