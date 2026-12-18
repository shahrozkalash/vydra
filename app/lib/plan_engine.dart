/// The AI door, in-app (M4, AI Studio): a port of the toolbox's
/// plan-first door (tools/editor_session.py) onto the app's own
/// edit model.
///
/// A PLAN is an ordered list of steps {"action", "args", "reason"}
/// (the flat form — keys beside "action" — is also accepted, like
/// the door). The user's own AI writes the plan outside the app;
/// the app CHECKS the whole plan first (every step validated in
/// order against a throwaway copy of the edit, exactly the door's
/// propose_plan simulation), shows the user a plain-words preview,
/// and only then APPLIES it — through the same model the manual
/// UI edits, as ONE history entry, so a single Undo reverses the
/// whole plan and Redo replays it.
///
/// The action set is the door's (editor_session.ACTION_KEYS).
/// What the app model cannot express is refused with a plain
/// reason at check time, never half-applied:
///   - set_fit / set_look: fit is a whole-export choice in Vydra
///     (Platform Presets) and looks are not a per-clip setting.
///   - set_dj_blend / clear_dj_blend: the app keeps no project
///     blend setting — a blend is a rendered mix made on the
///     Audio tab, so there is nothing for a plan to set or clear.
/// Grade dicts accept the color_grade scalar keys that have an
/// app counterpart (converted to the app's -100..100 space);
/// structured grade features the app grade does not have
/// (color_wheels, range_mask, point_color, calibration, ...)
/// refuse the step, naming the key.
///
/// Steps that need the device (beat analysis, the LockSteady
/// pre-render, copying a referenced file into the project's
/// media directory) are recorded by the checker as [PlanEffect]s;
/// the editor executes them around the pure step application at
/// apply time. A native failure mid-apply stops the plan there:
/// the steps that landed stay, as the one history entry — the
/// door's apply_plan safety-net semantics, stated in the panel.
library;

import 'caption_math.dart';
import 'project.dart';

/// Door actions that are Vydra Pass features (editor_session.
/// PREMIUM_ACTIONS): badged in the preview, and at apply time
/// a plan carrying them is refused whole when no Pass is live
/// and the trial has ended (the editor's _applyPlan gate) —
/// on top of the feature-level gate on the AI Edit Session /
/// Match This Edit panels themselves. (An earlier version of
/// this comment claimed "never blocked"; that stopped being
/// true in M5.)
const Set<String> kPremiumPlanActions = <String>{
  'set_volume_envelope',
  'set_beat_pump',
  'set_dj_blend',
};

/// The door's argument keys per action (editor_session.
/// ACTION_KEYS), plus the required subset (editor_session.
/// REQUIRED). Actions the app refuses on model grounds are
/// listed too — their keys are validated first, so a malformed
/// step reports its malformedness, not the refusal.
const Map<String, Set<String>> kPlanActionKeys = <String, Set<String>>{
  'add_clip': <String>{
    'source', 'start', 'end', 'speed', 'stabilize', 'fit', 'look',
    'grade', 'volume', 'fade_in_ms', 'fade_out_ms', 'volume_envelope',
    'beat_pump',
  },
  'insert_clip': <String>{
    'index', 'source', 'start', 'end', 'speed', 'stabilize', 'fit',
    'look', 'grade', 'volume', 'fade_in_ms', 'fade_out_ms',
    'volume_envelope', 'beat_pump',
  },
  'move_clip': <String>{'from_index', 'to_index'},
  'remove_clip': <String>{'index'},
  'trim_clip': <String>{'index', 'start', 'end'},
  'set_speed': <String>{'index', 'speed'},
  'set_stabilize': <String>{'index', 'stabilize'},
  'set_fit': <String>{'index', 'fit'},
  'set_look': <String>{'index', 'look'},
  'set_grade': <String>{'index', 'grade'},
  'set_volume': <String>{'index', 'volume'},
  'set_fades': <String>{'index', 'fade_in_ms', 'fade_out_ms'},
  'set_volume_envelope': <String>{'index', 'points'},
  'clear_volume_envelope': <String>{'index'},
  'set_beat_pump': <String>{
    'index', 'depth_db', 'rate', 'attack', 'release', 'shape', 'bpm',
    'offset_ms',
  },
  'clear_beat_pump': <String>{'index'},
  'set_beat_grid': <String>{'source'},
  'clear_beat_grid': <String>{},
  'set_dj_blend': <String>{
    'source_a', 'source_b', 'blend_at', 'beats', 'tempo_match',
    'a_volume', 'b_volume',
  },
  'clear_dj_blend': <String>{},
  'set_transition': <String>{'index', 'type', 'duration'},
  'add_text': <String>{
    'text', 'start', 'end', 'position', 'font_size', 'color',
  },
  'remove_text': <String>{'index'},
  'set_music': <String>{'source', 'volume', 'fade_out'},
  'remove_music': <String>{},
  'set_normalize': <String>{'enabled'},
  'add_overlay': <String>{
    'source', 'start', 'end', 'at', 'x', 'y', 'scale', 'opacity',
    'fade_in', 'fade_out', 'mirror', 'chroma', 'volume', 'mask',
  },
  'remove_overlay': <String>{'index'},
  'move_overlay': <String>{'index', 'to'},
  'update_overlay': <String>{'index', 'patch'},
};

const Map<String, Set<String>> kPlanRequiredKeys = <String, Set<String>>{
  'add_clip': <String>{'source'},
  'insert_clip': <String>{'index', 'source'},
  'move_clip': <String>{'from_index', 'to_index'},
  'remove_clip': <String>{'index'},
  'trim_clip': <String>{'index', 'start', 'end'},
  'set_speed': <String>{'index', 'speed'},
  'set_stabilize': <String>{'index', 'stabilize'},
  'set_fit': <String>{'index', 'fit'},
  'set_look': <String>{'index', 'look'},
  'set_grade': <String>{'index', 'grade'},
  'set_volume': <String>{'index', 'volume'},
  'set_fades': <String>{'index', 'fade_in_ms', 'fade_out_ms'},
  'set_volume_envelope': <String>{'index', 'points'},
  'clear_volume_envelope': <String>{'index'},
  'set_beat_pump': <String>{'index'},
  'clear_beat_pump': <String>{'index'},
  'set_beat_grid': <String>{'source'},
  'clear_beat_grid': <String>{},
  'set_dj_blend': <String>{'source_a', 'source_b'},
  'clear_dj_blend': <String>{},
  'set_transition': <String>{'index', 'type', 'duration'},
  'add_text': <String>{'text', 'start', 'end'},
  'remove_text': <String>{'index'},
  'set_music': <String>{'source'},
  'remove_music': <String>{},
  'set_normalize': <String>{'enabled'},
  'add_overlay': <String>{'source'},
  'remove_overlay': <String>{'index'},
  'move_overlay': <String>{'index', 'to'},
  'update_overlay': <String>{'index', 'patch'},
};

/// One normalized plan step.
class PlanStep {
  const PlanStep({
    required this.action,
    required this.args,
    this.reason,
  });

  final String action;
  final Map<String, dynamic> args;
  final String? reason;
}

/// The check result for one step: applied (in simulation) with a
/// plain-words [did] line, or refused with a plain-words [error].
class PlanStepOutcome {
  const PlanStepOutcome({
    required this.index,
    required this.action,
    required this.ok,
    this.did = '',
    this.error,
  });

  final int index;
  final String action;
  final bool ok;
  final String did;
  final String? error;

  bool get premium => kPremiumPlanActions.contains(action);
}

/// A device-side effect a step needs at apply time, recorded by
/// the checker. [phase] 'before' runs before the step's pure
/// application (copying a referenced file into the media
/// directory — the step then stores the copy's path); 'after'
/// runs after it (the LockSteady render stamps its result onto
/// the clip; the beat analysis sets the project grid).
class PlanEffect {
  const PlanEffect({
    required this.stepIndex,
    required this.kind,
    required this.phase,
    this.source,
    this.clipIndex,
    this.effSourcePath,
    this.effStartMs,
    this.effEndMs,
  });

  /// 'copySource' | 'stabilize' | 'beatGrid'.
  final String kind;
  final int stepIndex;
  final String phase;

  /// The referenced file (copySource / beatGrid).
  final String? source;

  /// The target clip (stabilize): its index at that step and its
  /// effective span at that step.
  final int? clipIndex;
  final String? effSourcePath;
  final int? effStartMs;
  final int? effEndMs;
}

/// What the checker needs to know about the device: which files
/// exist, and the probed durations of the files a step may cut
/// from. The editor fills this in before checking (it probes any
/// source the plan names).
class PlanEnvironment {
  PlanEnvironment({
    Set<String>? existingFiles,
    Map<String, int>? sourceDurationsMs,
  })  : existingFiles = existingFiles ?? <String>{},
        sourceDurationsMs = sourceDurationsMs ?? <String, int>{};

  final Set<String> existingFiles;
  final Map<String, int> sourceDurationsMs;
}

/// The mutable working copy a plan runs against: the checker's
/// simulation copy, and — rebuilt from the live mirrors — the
/// apply run's target. Every value type inside is immutable, so
/// copying the lists is a true deep copy.
class PlanWorkspace {
  PlanWorkspace({
    required this.clips,
    required this.texts,
    required this.aTracks,
    required this.aTrackMuted,
    required this.imageOverlays,
    required this.beatGrid,
    required this.snapToBeat,
    required this.normalizeAudio,
  });

  List<EditClip> clips;
  List<TextItem> texts;
  List<List<OverlayClip>> aTracks;
  List<bool> aTrackMuted;
  List<ImageOverlay> imageOverlays;
  BeatGrid? beatGrid;
  bool snapToBeat;
  bool normalizeAudio;

  /// Original plan path -> stored media-dir path, filled by
  /// 'copySource' effects at apply time (empty in simulation:
  /// steps then store the original path, which only the discarded
  /// simulation ever sees).
  final Map<String, String> pathRewrites = <String, String>{};

  /// The A-track entry set_music placed during this run, so a
  /// later remove_music in the same plan removes exactly it.
  int? musicTrack;
  int? musicIndex;

  /// Total edit-clock duration of the current clip list.
  int get editDurationMs {
    int total = 0;
    for (final EditClip c in clips) {
      total += c.editDurationMs;
    }
    return total;
  }

  String storedPath(String source) => pathRewrites[source] ?? source;
}

/// The whole-plan check result (the door's propose_plan shape):
/// per-step outcomes, the effects an apply would run, and —
/// when the text is not a plan at all — a [parseError].
class PlanCheck {
  const PlanCheck({
    required this.steps,
    required this.outcomes,
    required this.effects,
    this.parseError,
  });

  final List<PlanStep> steps;
  final List<PlanStepOutcome> outcomes;
  final List<PlanEffect> effects;
  final String? parseError;

  bool get allOk =>
      parseError == null &&
      outcomes.isNotEmpty &&
      outcomes.every((PlanStepOutcome o) => o.ok);

  /// The door's summary shape: the first refusal, plainly.
  String? get firstError {
    for (final PlanStepOutcome o in outcomes) {
      if (!o.ok) {
        return o.action.isEmpty
            ? 'Step ${o.index + 1} refused: ${o.error}'
            : 'Step ${o.index + 1} (${o.action}) refused: ${o.error}';
      }
    }
    return parseError;
  }

  /// describe_plan's header line.
  String get summaryLine =>
      'Plan: ${steps.length} step${steps.length == 1 ? '' : 's'}.';
}

/// Parses and checks [decoded] (the JSON-decoded plan text)
/// against [ws], judging each step in order against the state
/// the steps before it leave — a refused step is skipped and
/// later steps are judged without it, like the door. [ws] IS
/// mutated (it is the simulation); callers pass a throwaway.
PlanCheck checkPlan(
  dynamic decoded,
  PlanWorkspace ws,
  PlanEnvironment env,
) {
  final List<dynamic> rawSteps;
  if (decoded is Map) {
    final dynamic inner = decoded['plan'] ?? decoded['steps'];
    if (inner is! List) {
      return const PlanCheck(
        steps: <PlanStep>[],
        outcomes: <PlanStepOutcome>[],
        effects: <PlanEffect>[],
        parseError: "Plan object must carry a 'steps' list.",
      );
    }
    rawSteps = inner;
  } else if (decoded is List) {
    rawSteps = decoded;
  } else {
    return const PlanCheck(
      steps: <PlanStep>[],
      outcomes: <PlanStepOutcome>[],
      effects: <PlanEffect>[],
      parseError: "Plan object must carry a 'steps' list.",
    );
  }
  if (rawSteps.isEmpty) {
    return const PlanCheck(
      steps: <PlanStep>[],
      outcomes: <PlanStepOutcome>[],
      effects: <PlanEffect>[],
      parseError: 'A plan needs at least one step.',
    );
  }
  // Bound the work a pasted / deep-linked plan can demand
  // (2026-12-18): an unbounded step list is a hang-the-editor
  // button, and no real edit plan needs hundreds of steps.
  if (rawSteps.length > 200) {
    return const PlanCheck(
      steps: <PlanStep>[],
      outcomes: <PlanStepOutcome>[],
      effects: <PlanEffect>[],
      parseError: 'That plan has too many steps (over 200) — '
          'ask your AI to split it into smaller plans.',
    );
  }
  final List<PlanStep> steps = <PlanStep>[];
  final List<PlanStepOutcome> outcomes = <PlanStepOutcome>[];
  final List<PlanEffect> effects = <PlanEffect>[];
  for (int i = 0; i < rawSteps.length; i++) {
    final (PlanStep?, String?) parsed = _normalizeStep(rawSteps[i]);
    if (parsed.$1 == null) {
      outcomes.add(PlanStepOutcome(
        index: i,
        action: _rawActionName(rawSteps[i]),
        ok: false,
        error: parsed.$2,
      ));
      steps.add(PlanStep(
        action: _rawActionName(rawSteps[i]),
        args: const <String, dynamic>{},
      ));
      continue;
    }
    final PlanStep step = parsed.$1!;
    steps.add(step);
    outcomes.add(runPlanStep(ws, step, i, env, effects));
  }
  return PlanCheck(steps: steps, outcomes: outcomes, effects: effects);
}

String _rawActionName(dynamic raw) {
  if (raw is Map && raw['action'] is String) return raw['action'] as String;
  return '';
}

/// Normalizes one raw step (the door's _normalize_step): the
/// {"action", "args", "reason"} form, or the flat form where the
/// keys beside "action"/"reason" are the args.
(PlanStep?, String?) _normalizeStep(dynamic raw) {
  if (raw is! Map) return (null, 'Plan step must be an object.');
  final dynamic actionRaw = raw['action'];
  if (actionRaw == null) {
    return (null, "Plan step is missing required key 'action'.");
  }
  if (actionRaw is! String || actionRaw.isEmpty) {
    return (null, 'Plan step action must be a non-empty string.');
  }
  final dynamic reasonRaw = raw['reason'];
  if (reasonRaw != null && reasonRaw is! String) {
    return (null, 'Plan step reason must be a string.');
  }
  final Map<String, dynamic> args;
  if (raw.containsKey('args')) {
    final dynamic a = raw['args'];
    if (a is! Map) return (null, 'Plan step args must be an object.');
    final List<String> extra = <String>[
      for (final dynamic k in raw.keys)
        if (k != 'action' && k != 'args' && k != 'reason') '$k',
    ];
    if (extra.isNotEmpty) {
      extra.sort();
      return (null, "Unknown plan step key '${extra.first}'.");
    }
    args = <String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e in a.entries) '${e.key}': e.value,
    };
  } else {
    args = <String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e in raw.entries)
        if (e.key != 'action' && e.key != 'reason') '${e.key}': e.value,
    };
  }
  if (args.containsKey('action')) {
    return (null, "Plan step args must not contain 'action'.");
  }
  return (
    PlanStep(
      action: actionRaw,
      args: args,
      reason: reasonRaw as String?,
    ),
    null,
  );
}

// ---------------------------------------------------------------------
// Step validation + application against a workspace. Each step
// validates EVERYTHING before it mutates, so a refused step
// leaves the workspace untouched (the door's per-action
// atomicity).
// ---------------------------------------------------------------------

class _Refused implements Exception {
  const _Refused(this.message);
  final String message;
}

Never _refuse(String message) => throw _Refused(message);

double? _num(Map<String, dynamic> args, String key) {
  final dynamic v = args[key];
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return null;
}

double _reqNum(Map<String, dynamic> args, String key) {
  final dynamic v = args[key];
  if (v is num) return v.toDouble();
  _refuse("'$key' must be a number.");
}

int _reqInt(Map<String, dynamic> args, String key) {
  final dynamic v = args[key];
  if (v is int) return v;
  _refuse("'$key' must be an integer.");
}

int _indexArg(
  Map<String, dynamic> args,
  String key,
  int length, {
  bool allowEnd = false,
}) {
  final int i = _reqInt(args, key);
  final int hi = allowEnd ? length : length - 1;
  if (i < 0 || i > hi) {
    _refuse(length == 0
        ? 'There is nothing at $key $i — the list is empty.'
        : '$key $i is out of range (0 to $hi).');
  }
  return i;
}

String _reqSource(
  Map<String, dynamic> args,
  PlanEnvironment env, {
  String key = 'source',
}) {
  final dynamic v = args[key];
  if (v is! String || v.trim().isEmpty) {
    _refuse('$key must be a non-empty path.');
  }
  final String source = v as String;
  if (!env.existingFiles.contains(source)) {
    _refuse('Source file does not exist: $source');
  }
  return source;
}

int _durationOf(String source, PlanEnvironment env) {
  final int? d = env.sourceDurationsMs[source];
  if (d == null || d <= 0) {
    _refuse('That file could not be read: $source');
  }
  return d!;
}

String _fmtNum(double v) {
  if (v == v.roundToDouble()) return '${v.toInt()}';
  String s = v.toStringAsFixed(2);
  while (s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  return s;
}

String _baseName(String path) {
  final int slash = path.lastIndexOf('/');
  return slash >= 0 ? path.substring(slash + 1) : path;
}

/// Runs one step against [ws]: validates, mutates on success,
/// records any device effects into [effects]. Never throws —
/// refusals come back as the outcome.
PlanStepOutcome runPlanStep(
  PlanWorkspace ws,
  PlanStep step,
  int index,
  PlanEnvironment env,
  List<PlanEffect> effects,
) {
  PlanStepOutcome fail(String message) => PlanStepOutcome(
        index: index,
        action: step.action,
        ok: false,
        error: message,
      );
  try {
    final String name = step.action;
    final Set<String>? knownKeys = kPlanActionKeys[name];
    if (knownKeys == null) return fail("Unknown action '$name'.");
    for (final String key in step.args.keys) {
      if (!knownKeys.contains(key)) {
        return fail("Unknown key '$key' in action '$name'.");
      }
    }
    for (final String key in kPlanRequiredKeys[name]!) {
      if (!step.args.containsKey(key)) {
        return fail("Missing required key '$key'.");
      }
    }
    final String did = _applyStep(ws, step, env, effects, index);
    return PlanStepOutcome(index: index, action: name, ok: true, did: did);
  } on _Refused catch (e) {
    return fail(e.message);
  }
}

String _applyStep(
  PlanWorkspace ws,
  PlanStep step,
  PlanEnvironment env,
  List<PlanEffect> effects,
  int stepIndex,
) {
  final String name = step.action;
  final Map<String, dynamic> a = step.args;
  switch (name) {
    case 'add_clip':
    case 'insert_clip':
      return _stepAddClip(ws, a, env, effects, stepIndex,
          insert: name == 'insert_clip');
    case 'move_clip':
      final int from = _indexArg(a, 'from_index', ws.clips.length);
      final int to = _indexArg(a, 'to_index', ws.clips.length);
      final EditClip clip = ws.clips.removeAt(from);
      ws.clips.insert(to, clip);
      return 'Move clip ${from + 1} to position ${to + 1}';
    case 'remove_clip':
      final int i = _indexArg(a, 'index', ws.clips.length);
      if (ws.clips.length <= 1) {
        _refuse('A project needs at least one clip.');
      }
      ws.clips.removeAt(i);
      return 'Remove clip ${i + 1}';
    case 'trim_clip':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final EditClip clip = ws.clips[i];
      final int startMs = _secondsToMs(_reqNum(a, 'start'), 'start');
      final int endMs = _secondsToMs(_reqNum(a, 'end'), 'end');
      final int? dur = env.sourceDurationsMs[clip.sourcePath];
      _checkRange(startMs, endMs, dur, 'clip ${i + 1}');
      ws.clips[i] = clip.copyWith(
        startMs: startMs,
        endMs: endMs,
        clearChain: true,
        clearAudioRender: true,
      );
      return 'Trim clip ${i + 1} to seconds ${_fmtNum(startMs / 1000)} '
          'to ${_fmtNum(endMs / 1000)}';
    case 'set_speed':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final double speed = _reqNum(a, 'speed');
      if (speed < 0.25 || speed > 4.0) {
        _refuse('speed must be between 0.25 and 4.');
      }
      ws.clips[i] = ws.clips[i].copyWith(speed: speed);
      return 'Set clip ${i + 1} speed to ${_fmtNum(speed)}x';
    case 'set_stabilize':
      return _stepSetStabilize(ws, a, effects, stepIndex);
    case 'set_fit':
      _indexArg(a, 'index', ws.clips.length);
      return _refuse(
          'Fit is a whole-export choice in Vydra (Platform Presets '
          'on the Export tab), not a per-clip setting.');
    case 'set_look':
      _indexArg(a, 'index', ws.clips.length);
      return _refuse(
          'Looks are not a per-clip setting in Vydra — use '
          'set_grade for colour.');
    case 'set_grade':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final (GradeSettings?, String?) converted = _convertDoorGrade(a['grade']);
      if (converted.$2 != null) _refuse(converted.$2!);
      final GradeSettings g = converted.$1!;
      // Door compatibility (R3 fix round): the door's grade
      // dict addresses the clip's FIRST grade layer — it
      // replaces layer 1's settings (keeping its strength and
      // enabled flag), creates layer 1 when the clip has none,
      // and a neutral grade clears the clip's layers, exactly
      // as the single-grade door always behaved.
      if (g.isNeutral) {
        ws.clips[i] = ws.clips[i].copyWith(clearGrade: true);
      } else if (ws.clips[i].gradeLayers.isEmpty) {
        ws.clips[i] = ws.clips[i].copyWith(
          gradeLayers: <GradeLayer>[GradeLayer(settings: g)],
        );
      } else {
        ws.clips[i] = ws.clips[i].copyWith(
          gradeLayers: <GradeLayer>[
            ws.clips[i].gradeLayers.first.copyWith(settings: g),
            ...ws.clips[i].gradeLayers.skip(1),
          ],
        );
      }
      return 'Set the color grade on clip ${i + 1}';
    case 'set_volume':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final double volume = _reqNum(a, 'volume');
      if (volume < 0 || volume > 2) {
        _refuse('volume must be between 0 and 2.');
      }
      final EditClip clip = ws.clips[i];
      ws.clips[i] = clip.copyWith(
        audio: clip.audio.copyWith(volume: volume),
      );
      return 'Set clip ${i + 1} volume to ${(volume * 100).round()}%';
    case 'set_fades':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final int fadeIn = _reqInt(a, 'fade_in_ms');
      final int fadeOut = _reqInt(a, 'fade_out_ms');
      if (fadeIn < 0 || fadeOut < 0) {
        _refuse('Fades must be 0 ms or more.');
      }
      final EditClip clip = ws.clips[i];
      if (fadeIn + fadeOut > clip.durationMs + 250) {
        _refuse('The fades are longer than clip ${i + 1} itself.');
      }
      ws.clips[i] = clip.copyWith(
        audio: clip.audio.copyWith(fadeInMs: fadeIn, fadeOutMs: fadeOut),
      );
      return 'Set clip ${i + 1} audio fades to $fadeIn ms in, '
          '$fadeOut ms out';
    case 'set_volume_envelope':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final List<EnvelopePoint> points = _parseEnvelopePoints(a['points']);
      final EditClip clip = ws.clips[i];
      ws.clips[i] = clip.copyWith(
        audio: clip.audio.copyWith(envelope: points),
      );
      return 'Set a ${points.length}-point volume envelope on '
          'clip ${i + 1}';
    case 'clear_volume_envelope':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final EditClip clip = ws.clips[i];
      ws.clips[i] = clip.copyWith(
        audio: clip.audio.copyWith(envelope: const <EnvelopePoint>[]),
      );
      return 'Clear the volume envelope on clip ${i + 1}';
    case 'set_beat_pump':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final BeatPump pump = _parseBeatPump(a);
      final EditClip clip = ws.clips[i];
      ws.clips[i] = clip.copyWith(audio: clip.audio.copyWith(beatPump: pump));
      return 'Set the beat pump on clip ${i + 1} '
          '(${_fmtNum(pump.depthDb)} dB ${pump.shape})';
    case 'clear_beat_pump':
      final int i = _indexArg(a, 'index', ws.clips.length);
      final EditClip clip = ws.clips[i];
      ws.clips[i] =
          clip.copyWith(audio: clip.audio.copyWith(clearBeatPump: true));
      return 'Clear the beat pump on clip ${i + 1}';
    case 'set_beat_grid':
      final String source = _reqSource(a, env);
      effects.add(PlanEffect(
        stepIndex: stepIndex,
        kind: 'beatGrid',
        phase: 'after',
        source: source,
      ));
      return 'Set the project beat grid from ${_baseName(source)}';
    case 'clear_beat_grid':
      ws.beatGrid = null;
      ws.snapToBeat = false;
      return 'Clear the project beat grid';
    case 'set_dj_blend':
      _reqSource(a, env, key: 'source_a');
      _reqSource(a, env, key: 'source_b');
      return _refuse(
          'DJ Blend is a rendered mix in Vydra, not a setting a '
          'plan can store — blend two audio-track entries from '
          'the Audio tab instead.');
    case 'clear_dj_blend':
      return _refuse(
          'Vydra keeps no DJ blend setting to clear — blends are '
          'rendered mixes on the Audio tab.');
    case 'set_transition':
      final int ti = _indexArg(a, 'index', ws.clips.length);
      final dynamic typeRaw = a['type'];
      if (typeRaw is! String) _refuse("'type' must be a string.");
      final String kind = switch ((typeRaw as String).toLowerCase()) {
        'crossfade' || 'dissolve' => 'crossfade',
        'dip_to_black' || 'dip_black' || 'dipblack' || 'fade_to_black' =>
          'dipBlack',
        'dip_to_white' || 'dip_white' || 'dipwhite' || 'fade_to_white' =>
          'dipWhite',
        'wipe' => 'wipe',
        'slide' => 'slide',
        'tremble' || 'shake' || 'camera_shake' || 'shake_transition' =>
          'tremble',
        'spin' || 'rotate' || 'rotation' => 'spin',
        'zoom_blur' || 'zoomblur' || 'zoom' => 'zoomBlur',
        'swoosh' || 'stretch' || 'whip' || 'whip_pan' => 'swoosh',
        'none' || 'cut' => 'none',
        _ => _refuse("Unknown transition type '$typeRaw' — Vydra "
            'has crossfade, dip_to_black, dip_to_white, wipe, '
            'slide, tremble, spin, zoom_blur, swoosh and none.'),
      };
      final int durationMs =
          _secondsToMs(_reqNum(a, 'duration'), 'duration');
      if (kind != 'none') {
        if (durationMs <= 0) {
          _refuse("'duration' must be more than 0 for a transition.");
        }
        if (durationMs > 5000) {
          _refuse("'duration' is too long — a transition is at "
              'most 5 seconds.');
        }
        if (ti >= ws.clips.length - 1) {
          _refuse('Clip ${ti + 1} is the last clip — a transition '
              'sits on the join AFTER a clip, and there is no '
              'join after the last one.');
        }
      }
      ws.clips[ti] = ws.clips[ti].copyWith(
        transitionAfter: kind,
        transitionMs: durationMs > 0 ? durationMs : 500,
      );
      return kind == 'none'
          ? 'Clear the transition after clip ${ti + 1}'
          : 'Set a $kind transition after clip ${ti + 1} '
              '(${_fmtNum(durationMs / 1000)}s, rendered in the '
              'export)';
    case 'add_text':
      return _stepAddText(ws, a);
    case 'remove_text':
      final int i = _indexArg(a, 'index', ws.texts.length);
      ws.texts.removeAt(i);
      return 'Remove caption ${i + 1}';
    case 'set_music':
      return _stepSetMusic(ws, a, env, effects, stepIndex);
    case 'remove_music':
      return _stepRemoveMusic(ws);
    case 'set_normalize':
      final dynamic v = a['enabled'];
      if (v is! bool) _refuse("'enabled' must be true or false.");
      ws.normalizeAudio = v as bool;
      return 'Turn audio normalization ${v ? 'on' : 'off'}';
    case 'add_overlay':
      return _stepAddOverlay(ws, a, env, effects, stepIndex);
    case 'remove_overlay':
      final int i = _indexArg(a, 'index', ws.imageOverlays.length);
      ws.imageOverlays.removeAt(i);
      return 'Remove overlay ${i + 1}';
    case 'move_overlay':
      final int from = _indexArg(a, 'index', ws.imageOverlays.length);
      final int to = _indexArg(a, 'to', ws.imageOverlays.length);
      final ImageOverlay o = ws.imageOverlays.removeAt(from);
      ws.imageOverlays.insert(to, o);
      return 'Move overlay ${from + 1} to position ${to + 1}';
    case 'update_overlay':
      final int i = _indexArg(a, 'index', ws.imageOverlays.length);
      final dynamic patchRaw = a['patch'];
      if (patchRaw is! Map) _refuse('patch must be an object.');
      final Map<String, dynamic> patch = <String, dynamic>{
        for (final MapEntry<dynamic, dynamic> e
            in (patchRaw as Map<dynamic, dynamic>).entries)
          '${e.key}': e.value,
      };
      ws.imageOverlays[i] = _patchedOverlay(ws, ws.imageOverlays[i], patch);
      return 'Update overlay ${i + 1}';
    default:
      return _refuse("Unknown action '$name'.");
  }
}

int _secondsToMs(double seconds, String key) {
  if (seconds < 0) _refuse("'$key' must be 0 or more.");
  return (seconds * 1000).round();
}

void _checkRange(int startMs, int endMs, int? durationMs, String what) {
  if (endMs <= startMs) {
    _refuse('start must be less than end.');
  }
  if (endMs - startMs < 100) {
    _refuse('That range is too short — $what must stay at least '
        '0.1 seconds long.');
  }
  if (durationMs != null && endMs > durationMs) {
    _refuse('That range runs past the end of $what.');
  }
}

String _stepAddClip(
  PlanWorkspace ws,
  Map<String, dynamic> a,
  PlanEnvironment env,
  List<PlanEffect> effects,
  int stepIndex, {
  required bool insert,
}) {
  final String source = _reqSource(a, env);
  final int durationMs = _durationOf(source, env);
  final int startMs =
      a.containsKey('start') ? _secondsToMs(_reqNum(a, 'start'), 'start') : 0;
  final int endMs = (a.containsKey('end') && a['end'] != null)
      ? _secondsToMs(_reqNum(a, 'end'), 'end')
      : durationMs;
  _checkRange(startMs, endMs, durationMs, 'the clip');
  final double speed =
      a.containsKey('speed') ? _reqNum(a, 'speed') : 1.0;
  if (speed < 0.25 || speed > 4.0) {
    _refuse('speed must be between 0.25 and 4.');
  }
  if (a.containsKey('fit')) {
    _refuse('Fit is a whole-export choice in Vydra (Platform '
        'Presets on the Export tab), not a per-clip setting.');
  }
  if (a.containsKey('look')) {
    _refuse('Looks are not a per-clip setting in Vydra — use '
        'set_grade for colour.');
  }
  GradeSettings? grade;
  if (a.containsKey('grade') && a['grade'] != null) {
    final (GradeSettings?, String?) converted = _convertDoorGrade(a['grade']);
    if (converted.$2 != null) _refuse(converted.$2!);
    grade = converted.$1;
    if (grade != null && grade.isNeutral) grade = null;
  }
  final double volume =
      a.containsKey('volume') ? _reqNum(a, 'volume') : 1.0;
  if (volume < 0 || volume > 2) _refuse('volume must be between 0 and 2.');
  final int fadeIn = a.containsKey('fade_in_ms') ? _reqInt(a, 'fade_in_ms') : 0;
  final int fadeOut =
      a.containsKey('fade_out_ms') ? _reqInt(a, 'fade_out_ms') : 0;
  if (fadeIn < 0 || fadeOut < 0) _refuse('Fades must be 0 ms or more.');
  if (fadeIn + fadeOut > (endMs - startMs) + 250) {
    _refuse('The fades are longer than the clip itself.');
  }
  List<EnvelopePoint> envelope = const <EnvelopePoint>[];
  if (a.containsKey('volume_envelope')) {
    envelope = _parseEnvelopePoints(a['volume_envelope']);
  }
  BeatPump? pump;
  if (a.containsKey('beat_pump')) {
    final dynamic raw = a['beat_pump'];
    if (raw is! Map) _refuse('beat_pump must be an object.');
    pump = _parseBeatPump(<String, dynamic>{
      for (final MapEntry<dynamic, dynamic> e
          in (raw as Map<dynamic, dynamic>).entries)
        '${e.key}': e.value,
    });
  }
  final bool stabilize = a['stabilize'] == true;
  if (a.containsKey('stabilize') && a['stabilize'] is! bool) {
    _refuse("'stabilize' must be true or false.");
  }
  final int at = insert
      ? _indexArg(a, 'index', ws.clips.length, allowEnd: true)
      : ws.clips.length;
  effects.add(PlanEffect(
    stepIndex: stepIndex,
    kind: 'copySource',
    phase: 'before',
    source: source,
  ));
  final EditClip clip = EditClip(
    sourcePath: ws.storedPath(source),
    startMs: startMs,
    endMs: endMs,
    speed: speed,
    gradeLayers: grade == null
        ? const <GradeLayer>[]
        : <GradeLayer>[GradeLayer(settings: grade)],
    audio: AudioSettings(
      volume: volume,
      fadeInMs: fadeIn,
      fadeOutMs: fadeOut,
      envelope: envelope,
      beatPump: pump,
    ),
    // A stabilize requested by the plan is stamped as a marker
    // STEP in the clip's render chain during simulation; the
    // apply run's effect renders the chain for real (or the
    // step fails there, honestly).
    preChain: stabilize
        ? const <PreRenderStep>[
            PreRenderStep(
              kind: 'stabilize',
              path: 'plan://stabilize',
            ),
          ]
        : const <PreRenderStep>[],
  );
  ws.clips.insert(at, clip);
  if (stabilize) {
    effects.add(PlanEffect(
      stepIndex: stepIndex,
      kind: 'stabilize',
      phase: 'after',
      clipIndex: at,
      effSourcePath: clip.effectiveSourcePath,
      effStartMs: clip.effectiveStartMs,
      effEndMs: clip.effectiveEndMs,
    ));
  }
  final String range = (a.containsKey('start') || a.containsKey('end'))
      ? ' (seconds ${_fmtNum(startMs / 1000)} to ${_fmtNum(endMs / 1000)})'
      : '';
  return insert
      ? 'Insert clip ${_baseName(source)} at position ${at + 1}$range'
      : 'Add clip ${_baseName(source)}$range';
}

String _stepSetStabilize(
  PlanWorkspace ws,
  Map<String, dynamic> a,
  List<PlanEffect> effects,
  int stepIndex,
) {
  final int i = _indexArg(a, 'index', ws.clips.length);
  final dynamic v = a['stabilize'];
  if (v is! bool) _refuse("'stabilize' must be true or false.");
  final bool on = v as bool;
  final EditClip clip = ws.clips[i];
  final bool hasStabilize = clip.hasChainStep('stabilize');
  if (on) {
    if (hasStabilize) {
      return 'Clip ${i + 1} is already stabilized';
    }
    // Stabilize JOINS the clip's render chain (R7 fix round):
    // it no longer refuses when other steps are present — the
    // chain builder renders every step in order at apply time.
    // The marker step is appended directly rather than via
    // withChainStep, which would clear the step's path — here
    // the path IS the marker, not a render cache.
    ws.clips[i] = clip.copyWith(
      preChain: <PreRenderStep>[
        ...clip.preChain,
        const PreRenderStep(
          kind: 'stabilize',
          path: 'plan://stabilize',
        ),
      ],
    );
    effects.add(PlanEffect(
      stepIndex: stepIndex,
      kind: 'stabilize',
      phase: 'after',
      clipIndex: i,
      effSourcePath: clip.effectiveSourcePath,
      effStartMs: clip.effectiveStartMs,
      effEndMs: clip.effectiveEndMs,
    ));
    return 'Stabilize clip ${i + 1} (LockSteady, translation '
        'only) — joins the clip\'s render chain';
  }
  if (hasStabilize) {
    ws.clips[i] = clip.withoutChainStep('stabilize');
  }
  return 'Turn stabilization off for clip ${i + 1}';
}

/// The envelope point rules (audio_envelope.py): a list of
/// {"t": ms int, "db": -60..+12} objects, times strictly
/// increasing, at most [kEnvelopeMaxPoints] points.
List<EnvelopePoint> _parseEnvelopePoints(dynamic raw) {
  if (raw is! List) _refuse('points must be a list.');
  final List<dynamic> list = raw as List<dynamic>;
  if (list.length > kEnvelopeMaxPoints) {
    _refuse('An envelope holds at most $kEnvelopeMaxPoints points.');
  }
  final List<EnvelopePoint> out = <EnvelopePoint>[];
  int prev = -1;
  for (int i = 0; i < list.length; i++) {
    final dynamic p = list[i];
    if (p is! Map) _refuse('Envelope point ${i + 1} must be an object.');
    final Map<dynamic, dynamic> m = p as Map<dynamic, dynamic>;
    final dynamic t = m['t'];
    final dynamic db = m['db'];
    if (t is! int) {
      _refuse("Envelope point ${i + 1} 't' must be an integer "
          'number of milliseconds.');
    }
    if (db is! num) {
      _refuse("Envelope point ${i + 1} 'db' must be a number.");
    }
    final double dbv = (db as num).toDouble();
    if (dbv < -60 || dbv > 12) {
      _refuse("Envelope point ${i + 1} 'db' must be between "
          '-60 and +12.');
    }
    if ((t as int) < 0) {
      _refuse("Envelope point ${i + 1} 't' must be 0 or more.");
    }
    if (t <= prev) {
      _refuse('Envelope point times must be strictly increasing.');
    }
    prev = t;
    out.add(EnvelopePoint(tMs: t, db: dbv));
  }
  return out;
}

/// Beat pump args with the engine's ranges (editor_core's
/// _validate_beat_pump): depth 0..24 dB, rate one of the grid
/// rates, attack + release at most one beat, shape duck/swell.
BeatPump _parseBeatPump(Map<String, dynamic> a) {
  const Set<String> keys = <String>{
    'depth_db', 'rate', 'attack', 'release', 'shape', 'bpm', 'offset_ms',
  };
  for (final String k in a.keys) {
    if (k == 'index') continue;
    if (!keys.contains(k)) _refuse("Unknown beat pump key '$k'.");
  }
  final double depth =
      a.containsKey('depth_db') ? _reqNum(a, 'depth_db') : 6.0;
  if (depth < 0 || depth > 24) {
    _refuse('Beat pump depth_db must be between 0 and 24.');
  }
  final double rate = a.containsKey('rate') ? _reqNum(a, 'rate') : 1.0;
  if (!<double>[0.25, 0.5, 1.0, 2.0, 4.0].contains(rate)) {
    _refuse('Beat pump rate must be one of 0.25, 0.5, 1, 2 or 4.');
  }
  final double attack =
      a.containsKey('attack') ? _reqNum(a, 'attack') : 0.15;
  final double release =
      a.containsKey('release') ? _reqNum(a, 'release') : 0.6;
  if (attack < 0 || attack > 1 || release < 0 || release > 1) {
    _refuse('Beat pump attack and release must be between 0 and 1.');
  }
  if (attack + release > 1.0) {
    _refuse('Beat pump attack + release must add up to at most 1.');
  }
  final dynamic shapeRaw = a['shape'];
  if (shapeRaw != null && shapeRaw is! String) {
    _refuse("Beat pump 'shape' must be a string.");
  }
  final String shape = (shapeRaw as String?) ?? 'duck';
  if (shape != 'duck' && shape != 'swell') {
    _refuse("Beat pump shape must be 'duck' or 'swell'.");
  }
  double? bpm;
  if (a.containsKey('bpm') && a['bpm'] != null) {
    bpm = _reqNum(a, 'bpm');
    if (bpm <= 0) _refuse('Beat pump bpm must be above 0.');
  }
  final int offsetMs =
      a.containsKey('offset_ms') ? _reqInt(a, 'offset_ms') : 0;
  return BeatPump(
    depthDb: depth,
    rate: rate,
    attack: attack,
    release: release,
    shape: shape,
    bpm: bpm,
    offsetMs: offsetMs,
  );
}

/// Converts a door grade dict (color_grade.py scalar space) to
/// the app's [GradeSettings]: the keys with an app counterpart,
/// unit-converted; anything else refuses, naming the key. A null
/// grade clears (the door stores null the same way).
(GradeSettings?, String?) _convertDoorGrade(dynamic raw) {
  if (raw == null) return (const GradeSettings(), null);
  if (raw is! Map) return (null, 'grade must be an object.');
  final Map<dynamic, dynamic> m = raw as Map<dynamic, dynamic>;
  int exposure = 0, contrast = 0, highlights = 0, shadows = 0;
  int whites = 0, blacks = 0, brilliance = 0, fade = 0;
  int saturation = 0, vibrance = 0, temperature = 0, tint = 0;
  int vignette = 0, grain = 0;
  double ranged(String key, double lo, double hi) {
    final dynamic v = m[key];
    if (v is! num) {
      throw _Refused("grade '$key' must be a number.");
    }
    final double d = (v as num).toDouble();
    if (d < lo || d > hi) {
      throw _Refused("grade '$key' must be between "
          '${_fmtNum(lo)} and ${_fmtNum(hi)}.');
    }
    return d;
  }

  try {
    for (final dynamic k in m.keys) {
      final String key = '$k';
      switch (key) {
        case 'exposure':
          // Door stops (-3..3) -> app -100..100 (= -2..+2 stops):
          // out-of-app-range stops clamp at the app's ends.
          exposure = (ranged(key, -3, 3) * 50).round().clamp(-100, 100);
        case 'contrast':
          contrast = ((ranged(key, 0, 2) - 1) * 100).round().clamp(-100, 100);
        case 'saturation':
          saturation =
              ((ranged(key, 0, 3) - 1) * 100).round().clamp(-100, 100);
        case 'temperature':
          temperature = (ranged(key, -1, 1) * 100).round();
        case 'tint':
          tint = (ranged(key, -1, 1) * 100).round();
        case 'highlights':
          highlights = (ranged(key, -1, 1) * 100).round();
        case 'shadows':
          shadows = (ranged(key, -1, 1) * 100).round();
        case 'whites':
          whites = (ranged(key, -1, 1) * 100).round();
        case 'blacks':
          blacks = (ranged(key, -1, 1) * 100).round();
        case 'vibrance':
          vibrance = (ranged(key, -1, 1) * 100).round();
        case 'brilliance':
          brilliance = (ranged(key, -1, 1) * 100).round();
        case 'fade':
          fade = (ranged(key, 0, 1) * 100).round();
        case 'vignette':
          vignette = (ranged(key, 0, 1) * 100).round();
        case 'grain':
          grain = (ranged(key, 0, 1) * 100).round();
        default:
          return (
            null,
            "Vydra's grade has no '$key' — remove it from the "
                'plan (supported: exposure, contrast, saturation, '
                'temperature, tint, highlights, shadows, whites, '
                'blacks, vibrance, brilliance, fade, vignette, '
                'grain).',
          );
      }
    }
  } on _Refused catch (e) {
    return (null, e.message);
  }
  return (
    GradeSettings(
      exposure: exposure,
      contrast: contrast,
      highlights: highlights,
      shadows: shadows,
      whites: whites,
      blacks: blacks,
      brilliance: brilliance,
      fade: fade,
      saturation: saturation,
      vibrance: vibrance,
      temperature: temperature,
      tint: tint,
      vignette: vignette,
      grain: grain,
    ),
    null,
  );
}

const Map<String, int> _kTextColors = <String, int>{
  'white': 0xFFFFFFFF,
  'black': 0xFF000000,
  'red': 0xFFFF0000,
  'green': 0xFF008000,
  'blue': 0xFF0000FF,
  'yellow': 0xFFFFFF00,
  'cyan': 0xFF00FFFF,
  'magenta': 0xFFFF00FF,
  'orange': 0xFFFFA500,
  'purple': 0xFF800080,
  'pink': 0xFFFFC0CB,
  'gray': 0xFF808080,
  'grey': 0xFF808080,
};

int? _parseTextColor(dynamic raw) {
  if (raw is! String) return null;
  final String s = raw.trim().toLowerCase();
  final int? named = _kTextColors[s];
  if (named != null) return named;
  if (s.startsWith('#')) {
    final String hex = s.substring(1);
    final int? v = int.tryParse(hex, radix: 16);
    if (v == null) return null;
    if (hex.length == 6) return 0xFF000000 | v;
    if (hex.length == 8) return v;
  }
  return null;
}

String _stepAddText(PlanWorkspace ws, Map<String, dynamic> a) {
  final dynamic textRaw = a['text'];
  if (textRaw is! String || (textRaw as String).trim().isEmpty) {
    _refuse('text must be a non-empty string.');
  }
  final int startMs = _secondsToMs(_reqNum(a, 'start'), 'start');
  final int endMs = _secondsToMs(_reqNum(a, 'end'), 'end');
  if (endMs <= startMs) _refuse('start must be less than end.');
  final int editMs = ws.editDurationMs;
  if (editMs <= 0) {
    _refuse('Add a clip before adding captions.');
  }
  if (endMs > editMs) {
    _refuse('That caption ends after the edit does '
        '(${_fmtNum(editMs / 1000)}s).');
  }
  final dynamic posRaw = a['position'];
  final String position = posRaw == null ? 'bottom' : '$posRaw';
  final (double, double) xy = switch (position) {
    // The caption safe-area centres (caption_math), so a plan
    // cue and a hand-made cue sit in the same place.
    'top' => (0.5, captionYForPosition('top')),
    'center' => (0.5, 0.5),
    'bottom' => (0.5, captionYForPosition('bottom')),
    _ => _refuse("position must be 'top', 'center' or 'bottom' "
        'in Vydra.'),
  };
  int fontSize = 48;
  if (a.containsKey('font_size')) {
    fontSize = _reqInt(a, 'font_size');
    if (fontSize < 8 || fontSize > 300) {
      _refuse('font_size must be between 8 and 300.');
    }
  }
  final double size = (fontSize / 48).clamp(0.5, 2.5).toDouble();
  int colorArgb = 0xFFFFFFFF;
  if (a.containsKey('color')) {
    final int? parsed = _parseTextColor(a['color']);
    if (parsed == null) {
      _refuse("color '${a['color']}' is not a colour name or "
          '#RRGGBB value Vydra knows.');
    }
    colorArgb = parsed!;
  }
  // Manual Captions: a bottom/top plan text IS a caption cue
  // (it joins the Captions panel and the .srt export, wrapped
  // to cards with the Classic pill; the plan's own colour and
  // font size still win). A centre text is a title, not a
  // caption, and stays a plain text exactly as before.
  final bool asCaption = position != 'center';
  final CaptionStyleSpec classic = captionStyleById('classic');
  final List<CaptionCue> cards = asCaption
      ? splitCaptionWindow((textRaw as String).trim(), startMs, endMs)
      : <CaptionCue>[
          (
            startMs: startMs,
            endMs: endMs,
            text: (textRaw as String).trim(),
          ),
        ];
  for (final CaptionCue card in cards) {
    ws.texts.add(TextItem(
      id: 'plan-${DateTime.now().microsecondsSinceEpoch}-${ws.texts.length}',
      text: card.text,
      startMs: card.startMs,
      endMs: card.endMs,
      x: xy.$1,
      y: xy.$2,
      size: size,
      colorArgb: colorArgb,
      bold: false,
      isCaption: asCaption,
      captionStyle: asCaption ? classic.id : null,
      captionPosition: asCaption ? position : null,
      captionBgArgb: asCaption ? classic.bgArgb : null,
    ));
  }
  return 'Add caption "${(textRaw as String).trim()}" '
      '(seconds ${_fmtNum(startMs / 1000)} to ${_fmtNum(endMs / 1000)})';
}

String _stepSetMusic(
  PlanWorkspace ws,
  Map<String, dynamic> a,
  PlanEnvironment env,
  List<PlanEffect> effects,
  int stepIndex,
) {
  final String source = _reqSource(a, env);
  final double volume =
      a.containsKey('volume') ? _reqNum(a, 'volume') : 0.3;
  if (volume < 0 || volume > 1) {
    _refuse('Music volume must be between 0 and 1.');
  }
  final double fadeOut =
      a.containsKey('fade_out') ? _reqNum(a, 'fade_out') : 2.0;
  if (fadeOut < 0 || fadeOut > 60) {
    _refuse('Music fade_out must be between 0 and 60 seconds.');
  }
  final int editMs = ws.editDurationMs;
  if (editMs <= 0) {
    _refuse('Add a clip before setting background music.');
  }
  effects.add(PlanEffect(
    stepIndex: stepIndex,
    kind: 'copySource',
    phase: 'before',
    source: source,
  ));
  if (ws.aTracks.isEmpty) {
    ws.aTracks.add(<OverlayClip>[]);
    ws.aTrackMuted.add(false);
  }
  final List<OverlayClip> track = ws.aTracks[0];
  final AudioSettings audio = AudioSettings(
    volume: volume,
    fadeOutMs: (fadeOut * 1000).round(),
  );
  final int existing =
      track.indexWhere((OverlayClip e) => e.sourcePath == ws.storedPath(source));
  if (existing >= 0) {
    track[existing] = track[existing].copyWith(audio: audio);
    ws.musicTrack = 0;
    ws.musicIndex = existing;
  } else {
    track.add(OverlayClip(
      sourcePath: ws.storedPath(source),
      startOffsetMs: 0,
      durationMs: editMs,
      sourceInMs: 0,
      audio: audio,
    ));
    ws.musicTrack = 0;
    ws.musicIndex = track.length - 1;
  }
  return 'Set the background music to ${_baseName(source)}';
}

String _stepRemoveMusic(PlanWorkspace ws) {
  if (ws.musicTrack != null &&
      ws.musicIndex != null &&
      ws.musicTrack! < ws.aTracks.length &&
      ws.musicIndex! < ws.aTracks[ws.musicTrack!].length) {
    ws.aTracks[ws.musicTrack!].removeAt(ws.musicIndex!);
    ws.musicTrack = null;
    ws.musicIndex = null;
    return 'Remove the background music';
  }
  // No music placed by this plan: the music bed is the first
  // audio track's full-length opening entry, when exactly one
  // entry starts the track.
  if (ws.aTracks.isNotEmpty) {
    final List<OverlayClip> track = ws.aTracks[0];
    final int editMs = ws.editDurationMs;
    final List<int> beds = <int>[
      for (int i = 0; i < track.length; i++)
        if (track[i].startOffsetMs == 0 &&
            editMs > 0 &&
            track[i].durationMs >= (editMs * 0.9).round())
          i,
    ];
    if (beds.length == 1) {
      track.removeAt(beds.first);
      return 'Remove the background music';
    }
  }
  return _refuse('This plan has not set any music, and no single '
      'music track was found to remove.');
}

const Set<String> _kOverlayUnsupportedKeys = <String>{
  'at', 'fade_in', 'fade_out', 'mirror', 'chroma', 'volume', 'mask',
};

String _stepAddOverlay(
  PlanWorkspace ws,
  Map<String, dynamic> a,
  PlanEnvironment env,
  List<PlanEffect> effects,
  int stepIndex,
) {
  for (final String k in a.keys) {
    if (_kOverlayUnsupportedKeys.contains(k)) {
      _refuse("Plan overlays do not support '$k' yet — position, "
          'size, opacity and timing only.');
    }
  }
  final String source = _reqSource(a, env);
  final String lower = source.toLowerCase();
  if (!lower.endsWith('.jpg') &&
      !lower.endsWith('.jpeg') &&
      !lower.endsWith('.png') &&
      !lower.endsWith('.webp')) {
    _refuse('Plan overlays must be images (jpg, png or webp) — '
        'video overlays are added from the Edit tab.');
  }
  final int editMs = ws.editDurationMs;
  if (editMs <= 0) {
    _refuse('Add a clip before adding overlays.');
  }
  final int startMs =
      a.containsKey('start') ? _secondsToMs(_reqNum(a, 'start'), 'start') : 0;
  final int endMs = a.containsKey('end')
      ? _secondsToMs(_reqNum(a, 'end'), 'end')
      : startMs + 3000;
  if (endMs <= startMs) _refuse('start must be less than end.');
  if (endMs > editMs) {
    _refuse('That overlay ends after the edit does '
        '(${_fmtNum(editMs / 1000)}s).');
  }
  final double x = a.containsKey('x') ? _reqNum(a, 'x') : 0.5;
  final double y = a.containsKey('y') ? _reqNum(a, 'y') : 0.5;
  if (x < 0 || x > 1 || y < 0 || y > 1) {
    _refuse('Overlay x and y must be between 0 and 1.');
  }
  final double scale = a.containsKey('scale') ? _reqNum(a, 'scale') : 0.35;
  if (scale < 0.05 || scale > 1) {
    _refuse('Overlay scale must be between 0.05 and 1.');
  }
  final double opacity =
      a.containsKey('opacity') ? _reqNum(a, 'opacity') : 1.0;
  if (opacity < 0 || opacity > 1) {
    _refuse('Overlay opacity must be between 0 and 1.');
  }
  effects.add(PlanEffect(
    stepIndex: stepIndex,
    kind: 'copySource',
    phase: 'before',
    source: source,
  ));
  ws.imageOverlays.add(ImageOverlay(
    id: 'plan-${DateTime.now().microsecondsSinceEpoch}-'
        '${ws.imageOverlays.length}',
    sourcePath: ws.storedPath(source),
    startMs: startMs,
    endMs: endMs,
    x: x,
    y: y,
    scale: scale,
    opacity: opacity,
  ));
  return 'Add image overlay ${_baseName(source)} '
      '(seconds ${_fmtNum(startMs / 1000)} to ${_fmtNum(endMs / 1000)})';
}

ImageOverlay _patchedOverlay(
  PlanWorkspace ws,
  ImageOverlay o,
  Map<String, dynamic> patch,
) {
  const Set<String> allowed = <String>{
    'x', 'y', 'scale', 'opacity', 'start', 'end',
  };
  for (final String k in patch.keys) {
    if (!allowed.contains(k)) {
      _refuse("Plan overlay updates do not support '$k' — x, y, "
          'scale, opacity, start and end only.');
    }
  }
  double x = o.x, y = o.y, scale = o.scale, opacity = o.opacity;
  int startMs = o.startMs, endMs = o.endMs;
  if (patch.containsKey('x')) x = _reqNum(patch, 'x');
  if (patch.containsKey('y')) y = _reqNum(patch, 'y');
  if (patch.containsKey('scale')) scale = _reqNum(patch, 'scale');
  if (patch.containsKey('opacity')) opacity = _reqNum(patch, 'opacity');
  if (patch.containsKey('start')) {
    startMs = _secondsToMs(_reqNum(patch, 'start'), 'start');
  }
  if (patch.containsKey('end')) {
    endMs = _secondsToMs(_reqNum(patch, 'end'), 'end');
  }
  if (x < 0 || x > 1 || y < 0 || y > 1) {
    _refuse('Overlay x and y must be between 0 and 1.');
  }
  if (scale < 0.05 || scale > 1) {
    _refuse('Overlay scale must be between 0.05 and 1.');
  }
  if (opacity < 0 || opacity > 1) {
    _refuse('Overlay opacity must be between 0 and 1.');
  }
  if (endMs <= startMs) _refuse('start must be less than end.');
  final int editMs = ws.editDurationMs;
  if (editMs > 0 && endMs > editMs) {
    _refuse('That overlay ends after the edit does '
        '(${_fmtNum(editMs / 1000)}s).');
  }
  return o.copyWith(
    x: x,
    y: y,
    scale: scale,
    opacity: opacity,
    startMs: startMs,
    endMs: endMs,
  );
}
