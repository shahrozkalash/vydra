import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/wired_tools.dart';

void main() {
  test('all 22 local + live/copy/eraser/enhancer registered', () {
    expect(kWiredTools.length, 33);
    final ids = kWiredTools.map((t) => t.id).toSet();
    expect(ids.length, 33);
    for (final id in [
      'blend_key','cylinder_text','dark_circles','face_fix','hair_masking',
      'halftone','highlight','light_strip','lip_color','mask_edge',
      'portrait_retouch','poster','studio_preset','vanishing_text','wb_fix',
      'white_edge','design_space','fill','flare','clean_cut','multicam',
      'nested','live_filters','copy_edit','eraser','enhancer',
      'slit_golden','aura_sunset','karaoke_glow','passport_straighten',
      'dual_lighting','faded_brighten','dehaze',
    ]) {
      expect(ids, contains(id), reason: id);
    }
  });
  test('grade recipes non-neutral and scale', () {
    for (final t in kWiredTools.where((t) => t.recipe != null)) {
      expect(scaleGrade(t.recipe!, 70).isNeutral, isFalse, reason: t.id);
      expect(scaleGrade(t.recipe!, 0).isNeutral, isTrue, reason: t.id);
    }
  });
  test('every tool in exactly one Lightroom group', () {
    for (final t in kWiredTools) {
      expect(kWiredGroups, contains(kWiredGroupOf[t.id]), reason: t.id);
    }
  });
  test('photo/video strictly separated', () {
    final photo = wiredToolsFor(photoMode: true).map((t) => t.id).toSet();
    final video = wiredToolsFor(photoMode: false).map((t) => t.id).toSet();
    for (final id in ['lip_color','dark_circles','face_fix','hair_masking',
        'portrait_retouch','passport_straighten','dual_lighting',
        'faded_brighten']) {
      expect(photo, contains(id), reason: id);
      expect(video, isNot(contains(id)), reason: '$id in video');
    }
    for (final id in ['karaoke_glow','clean_cut','multicam','nested']) {
      expect(video, contains(id), reason: id);
      expect(photo, isNot(contains(id)), reason: '$id in photo');
    }
    expect(wiredGroupsFor(photoMode: true), isNot(contains('Timeline')));
    expect(wiredGroupsFor(photoMode: false), isNot(contains('Portrait')));
    expect(wiredToolsInGroup('Color', photoMode: false)
        .map((t) => t.id), isNot(contains('lip_color')));
    expect(wiredToolsInGroup('Portrait', photoMode: true)
        .map((t) => t.id), contains('lip_color'));
  });
  test('dehaze first in Effects, search finds it', () {
    for (final photo in [true, false]) {
      expect(wiredToolsInGroup('Effects', photoMode: photo).first.id,
          'dehaze');
      expect(wiredSearch('dehaze', photoMode: photo).first.id, 'dehaze');
      expect(wiredSearch('dehaz', photoMode: photo).first.id, 'dehaze');
      expect(wiredSearch('fog', photoMode: photo).first.id, 'dehaze');
    }
    expect(wiredToolById('dehaze')!.recipe!.dehaze, 70);
    // families in clear order, photo/video sets differ
    expect(wiredGroupsFor(photoMode: true).take(3),
        ['Light', 'Color', 'Effects']);
    expect(wiredGroupsFor(photoMode: false), contains('Timeline'));
  });
  test('live colour filters map to grades, spatial defer', () {
    expect(liveFilterGrade('Black & White')!.saturation, -100);
    expect(liveFilterGrade('BG Blur'), isNull);
    expect(liveFilterGrade('Sunglasses'), isNull);
  });
}
// group coverage checked in registry test above via kWiredGroupOf
