import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/photo_premium_tools.dart';
import 'package:vydra/project.dart';

void main() {
  test('batch style same grade, RAW skipped, names unique', () {
    final List<BatchStyleItem> items = planBatchStyle(
      <String>['/a/one.jpg', '/b/one.jpg', '/c/two.dng', '/d/x.gif'],
      const GradeSettings(temperature: 40, contrast: 20),
      strength: 0.5,
    );
    expect(items.length, 4);
    expect(items[0].grade.temperature, 20);
    expect(items[1].grade.temperature, 20);
    expect(items[0].outputName, isNot(items[1].outputName));
    expect(items[2].skippedReason, contains('RAW'));
    expect(items[3].skipped, isTrue);
  });

  test('guided upright convergence + lean straighten', () {
    // Verticals converging at top (looking up at building).
    final GradeSettings g = guidedUprightGrade(const <GuideLine>[
      GuideLine(0.30, 0.1, 0.24, 0.9),
      GuideLine(0.70, 0.1, 0.76, 0.9),
    ]);
    expect(g.perspectiveV, greaterThan(0));
    // Parallel lean: no trapezoid, rotation correction instead.
    const List<GuideLine> lean = <GuideLine>[
      GuideLine(0.30, 0.1, 0.24, 0.9),
      GuideLine(0.70, 0.1, 0.64, 0.9),
    ];
    expect(guidedUprightGrade(lean).perspectiveV, 0);
    expect(guidedStraightenDeg(lean), greaterThan(3));
    expect(
        guidedStraightenDeg(
            const <GuideLine>[GuideLine(0.3, 0.1, 0.3, 0.9)]),
        0);
  });

  test('content tags sky/greenery and search synonyms', () {
    const int w = 30, h = 30;
    final Uint8List rgba = Uint8List(w * h * 4);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final int o = (y * w + x) * 4;
        if (y < 10) {
          rgba[o] = 70; rgba[o + 1] = 140; rgba[o + 2] = 230;
        } else {
          rgba[o] = 40; rgba[o + 1] = 160; rgba[o + 2] = 50;
        }
        rgba[o + 3] = 255;
      }
    }
    final List<String> tags = photoContentTags(rgba, w, h);
    expect(tags, contains('sky'));
    expect(tags, contains('greenery'));
    expect(photoTagsMatchQuery(tags, 'nature'), isTrue);
    expect(photoTagsMatchQuery(tags, 'portrait'), isFalse);
  });

  test('raw detection', () {
    expect(isRawPhotoPath('/x/IMG.CR3'), isTrue);
    expect(isRawPhotoPath('/x/IMG.jpg'), isFalse);
  });
}
