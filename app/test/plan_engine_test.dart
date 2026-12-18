// Plan-door abuse bounds (red-team round 2026-12-18).
// Run: flutter test test/plan_engine_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/plan_engine.dart';
import 'package:vydra/project.dart';

PlanWorkspace emptyWorkspace() {
  return PlanWorkspace(
    clips: <EditClip>[],
    texts: <TextItem>[],
    aTracks: <List<OverlayClip>>[],
    aTrackMuted: <bool>[],
    imageOverlays: <ImageOverlay>[],
    beatGrid: null,
    snapToBeat: false,
    normalizeAudio: false,
  );
}

void main() {
  test('a plan with over 200 steps is refused whole', () {
    final Map<String, dynamic> plan = <String, dynamic>{
      'steps': <Map<String, dynamic>>[
        for (int i = 0; i < 201; i++)
          <String, dynamic>{
            'action': 'set_normalize',
            'args': <String, dynamic>{'enabled': true},
          },
      ],
    };
    final PlanCheck check =
        checkPlan(plan, emptyWorkspace(), PlanEnvironment());
    expect(check.allOk, isFalse);
    expect(check.parseError, contains('too many steps'));
  });

  test('unknown actions are refused, never applied', () {
    final PlanCheck check = checkPlan(
      <String, dynamic>{
        'steps': <Map<String, dynamic>>[
          <String, dynamic>{
            'action': 'delete_everything',
            'args': <String, dynamic>{},
          },
        ],
      },
      emptyWorkspace(),
      PlanEnvironment(),
    );
    expect(check.allOk, isFalse);
  });
}
