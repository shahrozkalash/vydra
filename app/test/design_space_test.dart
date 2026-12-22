import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/design_space.dart';

bool overlaps(DesignLayer a, DesignLayer b) {
  final bool x = (a.x - b.x).abs() < (a.w + b.w) / 2;
  final bool y = (a.y - b.y).abs() < (a.h + b.h) / 2;
  return x && y;
}

void main() {
  test('car poster template is portrait, text boxes never overlap', () {
    final DesignDoc doc = designTemplate('Car Poster (reel)');
    expect(doc.canvas, 'Post 4:5');
    final List<DesignLayer> texts = <DesignLayer>[
      for (final DesignLayer l in doc.layers)
        if (l.type == 'text') l,
    ];
    expect(texts.length, 4);
    for (int i = 0; i < texts.length; i++) {
      final DesignLayer t = texts[i];
      // Fully inside canvas.
      expect(t.x - t.w / 2, greaterThanOrEqualTo(0));
      expect(t.x + t.w / 2, lessThanOrEqualTo(1));
      expect(t.y - t.h / 2, greaterThanOrEqualTo(0));
      expect(t.y + t.h / 2, lessThanOrEqualTo(1));
      for (int j = i + 1; j < texts.length; j++) {
        expect(overlaps(t, texts[j]), isFalse,
            reason: '${t.text} overlaps ${texts[j].text}');
      }
    }
  });

  test('repair fixes landscape doc, shape behind text', () {
    final DesignDoc doc = designTemplate('Car Poster (reel)');
    doc.canvas = 'Landscape 16:9';
    final DesignLayer blue = DesignLayer(
        id: 'blue', type: 'shape', x: 0.5, y: 0.5, w: 0.5, h: 0.25);
    doc.layers.add(blue); // on top, covering text (screenshot)
    expect(repairDesignTemplateLayout(doc), isTrue);
    expect(doc.canvas, 'Post 4:5');
    final int shapeAt = doc.layers.indexOf(blue);
    final int firstText =
        doc.layers.indexWhere((DesignLayer l) => l.type == 'text');
    expect(shapeAt, lessThan(firstText));
  });

  test('repair leaves free-form docs alone', () {
    final DesignDoc doc = DesignDoc(canvas: 'Landscape 16:9', layers: <
        DesignLayer>[
      DesignLayer(id: 't', type: 'text', text: 'Hello'),
    ]);
    expect(repairDesignTemplateLayout(doc), isFalse);
    expect(doc.canvas, 'Landscape 16:9');
  });
}
