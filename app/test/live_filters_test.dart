import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/live_filters.dart';

void main() {
  test('17 live filters, colour matrices are 20 values', () {
    expect(liveFilters.length, 17);
    for (final f in liveFilters) {
      if (f.kind == LiveEffectKind.colour) {
        expect(f.matrix, isNotNull, reason: f.name);
        expect(f.matrix!.length, 20, reason: f.name);
      }
    }
    expect(liveFilters.map((f) => f.name), contains('Black & White'));
    expect(liveFilters.map((f) => f.name), contains('Big Head'));
  });
}
