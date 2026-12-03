import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('Export profiles and validation', () {
    test('platform presets have expected dimensions', () {
      expect(ExportProfiles.tiktok.width, 1080);
      expect(ExportProfiles.tiktok.height, 1920);
      expect(ExportProfiles.square1080.width, 1080);
      expect(ExportProfiles.landscape1080.height, 1080);
    });

    test('valid baseline config has no errors', () {
      final c = ExportProfiles.youtubeShorts.configure(
        inputPath: '/tmp/in.mp4', outputPath: '/tmp/out.mp4');
      expect(c.validate().where((i) => i.severity == IssueSeverity.error), isEmpty);
    });

    test('HDR requires 10-bit', () {
      final c = ExportConfig(
        inputPath: 'in.mp4', outputPath: 'out.mp4',
        profile: ExportProfiles.youtube1080,
        dynamicRange: DynamicRange.hdr10,
      );
      expect(c.validate().any((i) => i.code == 'hdr_requires_10bit'), isTrue);
    });

    test('same input and output is rejected', () {
      final c = ExportProfiles.vertical1080.configure(
        inputPath: 'same.mp4', outputPath: 'same.mp4');
      expect(c.validate().any((i) => i.code == 'same_path'), isTrue);
    });
  });

  group('Safe zones', () {
    test('text-safe center is accepted', () {
      expect(SafeZone.isPointTextSafe(0.5, 0.5), isTrue);
    });
    test('outside text-safe area is rejected', () {
      expect(SafeZone.isPointTextSafe(0.02, 0.5), isFalse);
    });
  });

  group('Subtitle serialization', () {
    test('SRT uses comma milliseconds', () {
      final s = SubtitleExporter.toSrt([
        SubtitleCue(start: const Duration(milliseconds: 1250),
          end: const Duration(seconds: 3), text: 'Hello'),
      ]);
      expect(s, contains('00:00:01,250 --> 00:00:03,000'));
    });
    test('VTT has WEBVTT header and dot milliseconds', () {
      final s = SubtitleExporter.toVtt([
        SubtitleCue(start: Duration.zero,
          end: const Duration(seconds: 2), text: 'Hello'),
      ]);
      expect(s, startsWith('WEBVTT'));
      expect(s, contains('00:00:00.000 --> 00:00:02.000'));
    });
  });

  group('Timeline interchange', () {
    test('OTIO and XML serialize clip metadata', () {
      const t = SimpleTimeline(name: 'Demo', frameRate: 30, clips: [
        TimelineClip(source: 'file:///clip.mp4',
          timelineStart: Duration.zero, sourceStart: Duration.zero,
          duration: Duration(seconds: 2), name: 'Clip 1'),
      ]);
      expect(t.toOtio(), contains('Timeline.1'));
      expect(t.toXml(), contains('Clip 1'));
      expect(t.toEdl(), contains('TITLE: Demo'));
    });
  });

  test('Batch plan initializes jobs', () {
    final plan = BatchExportPlan([
      ExportProfiles.square1080.configure(inputPath: 'a', outputPath: 'b'),
      ExportProfiles.vertical1080.configure(inputPath: 'c', outputPath: 'd'),
    ]);
    expect(plan.jobs.length, 2);
    expect(plan.aggregateProgress, 0);
  });

  group('AAF model conversion', () {
    // At 30 fps: clip A occupies frames 0..59 (source frames 30..89),
    // a 30-frame gap follows, clip B occupies frames 90..119.
    const timeline = SimpleTimeline(name: 'AAF Demo', frameRate: 30, clips: [
      TimelineClip(source: 'file:///a.mp4',
        timelineStart: Duration.zero, sourceStart: Duration(seconds: 1),
        duration: Duration(seconds: 2), name: 'A'),
      TimelineClip(source: 'file:///b.mp4',
        timelineStart: Duration(seconds: 3), sourceStart: Duration.zero,
        duration: Duration(seconds: 1), name: 'B'),
    ]);

    test('frame math, sequence layout and filler insertion', () {
      final model = AafModel.fromTimeline(timeline);
      expect(model.editRate, 30);
      expect(model.durationFrames, 120);
      final comp = model.compositionMob;
      expect(comp, isNotNull);
      final slot = comp!.slots
          .whereType<AafTimelineMobSlot>()
          .firstWhere((s) => s.name == 'V1');
      expect(slot.editRate.numerator, 30);
      expect(slot.origin, 0);
      final sequence = slot.segment as AafSequence;
      expect(sequence.length, 120);
      expect(sequence.components.length, 3);
      final first = sequence.components[0] as AafSourceClip;
      expect(first.start, 30);
      expect(first.length, 60);
      expect(sequence.components[1], isA<AafFiller>());
      expect(sequence.components[1].length, 30);
      final second = sequence.components[2] as AafSourceClip;
      expect(second.start, 0);
      expect(second.length, 30);
    });

    test('source and master mobs form a reference chain to the files', () {
      final model = AafModel.fromTimeline(timeline);
      expect(model.sourceMobs.length, 2);
      expect(model.masterMobs.length, 2);
      final sourceA =
          model.sourceMobs.firstWhere((m) => m.name == 'file:///a.mp4');
      expect(sourceA.essenceDescriptor.locator, 'file:///a.mp4');
      expect(sourceA.essenceDescriptor.sampleRate.numerator, 30);
      // Referenced extent: sourceStart (1 s) + duration (2 s) at 30 fps.
      expect(sourceA.essenceDescriptor.length, 90);
      final masterA =
          model.masterMobs.firstWhere((m) => m.name == 'file:///a.mp4');
      final masterClip = masterA.slots.single.segment as AafSourceClip;
      expect(masterClip.sourceId, sourceA.mobId);
      final comp = model.compositionMob!;
      final sequence = comp.slots
          .whereType<AafTimelineMobSlot>()
          .firstWhere((s) => s.name == 'V1')
          .segment as AafSequence;
      final timelineClip = sequence.components[0] as AafSourceClip;
      expect(timelineClip.sourceId, masterA.mobId);
      expect(model.mobById(timelineClip.sourceId), same(masterA));
    });

    test('timecode slot covers the whole timeline', () {
      final model = AafModel.fromTimeline(timeline);
      expect(model.startTimecode, '00:00:00:00');
      expect(AafModel.timecode(const Duration(seconds: 1), 30), '00:00:01:00');
      expect(AafModel.frames(const Duration(milliseconds: 1500), 30), 45);
      final comp = model.compositionMob!;
      final tcSlot = comp.slots
          .whereType<AafTimelineMobSlot>()
          .firstWhere((s) => s.segment is AafTimecode);
      final tc = tcSlot.segment as AafTimecode;
      expect(tc.fps, 30);
      expect(tc.start, 0);
      expect(tc.length, 120);
      expect(tc.dropFrame, isFalse);
    });

    test('model serializes to JSON with the mob structure', () {
      final model = AafModel.fromTimeline(timeline);
      expect(model.toMap()['schema'], 'AafModel.1');
      final json = model.toJson();
      expect(json, contains('CompositionMob'));
      expect(json, contains('SourceMob'));
      expect(json, contains('MasterMob'));
      expect(json, contains('FileDescriptor'));
    });
  });

  group('AAF export boundary', () {
    tearDown(() => MobileVideoExporter.registerAafConverter(null));

    test('no registered converter throws the typed error', () async {
      MobileVideoExporter.registerAafConverter(null);
      await expectLater(
        MobileVideoExporter().exportAaf(
          const SimpleTimeline(name: 'X', clips: []),
          '/tmp/out.aaf',
        ),
        throwsA(isA<AafException>()
            .having((e) => e.code, 'code', 'aaf_converter_not_registered')),
      );
    });

    test('a passed converter receives the model and its path is returned',
        () async {
      final fake = _FakeAafConverter();
      final path = await MobileVideoExporter().exportAaf(
        const SimpleTimeline(name: 'Handed Off', frameRate: 24, clips: [
          TimelineClip(source: 'file:///c.mp4',
            timelineStart: Duration.zero, sourceStart: Duration.zero,
            duration: Duration(seconds: 1)),
        ]),
        '/tmp/out.aaf',
        converter: fake,
      );
      expect(path, '/tmp/out.aaf');
      expect(fake.lastOutputPath, '/tmp/out.aaf');
      expect(fake.lastModel, isNotNull);
      expect(fake.lastModel!.name, 'Handed Off');
      expect(fake.lastModel!.editRate, 24);
      expect(fake.lastModel!.durationFrames, 24);
    });

    test('a registered converter is used without a per-call argument',
        () async {
      final fake = _FakeAafConverter();
      MobileVideoExporter.registerAafConverter(fake);
      final path = await MobileVideoExporter().exportAaf(
        const SimpleTimeline(name: 'Registered', clips: []),
        '/tmp/registered.aaf',
      );
      expect(path, '/tmp/registered.aaf');
      expect(fake.lastModel!.name, 'Registered');
    });
  });

  group('Capabilities channel parsing', () {
    const channel = MethodChannel('mobile_video_pro/export');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      MobileVideoExporter.registerAafConverter(null);
    });

    test('new capability fields parse from the native map', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getCapabilities') {
          return <String, Object?>{
            'platform': 'android',
            'engineConfigured': true,
            'videoCodecs': ['h264', 'hevc'],
            'audioCodecs': ['aac'],
            'supportsHdr': true,
            'supportsAlpha': false,
            'aafAvailable': false,
            'alphaReason': 'no_alpha_capable_encoder',
          };
        }
        return null;
      });
      final caps = await MobileVideoExporter().getCapabilities();
      expect(caps.platform, 'android');
      expect(caps.engineConfigured, isTrue);
      expect(caps.supportsHdr, isTrue);
      expect(caps.supportsAlpha, isFalse);
      expect(caps.alphaReason, 'no_alpha_capable_encoder');
      expect(caps.aafAvailable, isFalse);
    });

    test('missing new fields default safely; a registered converter flips '
        'aafAvailable', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getCapabilities') {
          // An older native build: no aafAvailable / alphaReason keys.
          return <String, Object?>{
            'platform': 'ios',
            'engineConfigured': true,
            'videoCodecs': ['h264', 'hevc'],
            'audioCodecs': ['aac', 'pcm'],
            'supportsHdr': false,
            'supportsAlpha': false,
          };
        }
        return null;
      });
      var caps = await MobileVideoExporter().getCapabilities();
      expect(caps.aafAvailable, isFalse);
      expect(caps.alphaReason, isNull);
      MobileVideoExporter.registerAafConverter(_FakeAafConverter());
      caps = await MobileVideoExporter().getCapabilities();
      expect(caps.aafAvailable, isTrue);
    });
  });
}

class _FakeAafConverter implements AafConverter {
  AafModel? lastModel;
  String? lastOutputPath;

  @override
  Future<String> writeAaf(AafModel model, String outputPath) async {
    lastModel = model;
    lastOutputPath = outputPath;
    return outputPath;
  }
}
