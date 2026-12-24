import 'dart:convert';
import 'io_shim.dart';

import 'path_shim.dart';

import 'audio_model.dart';
import 'photo_layers.dart';
import 'stage_core.dart';

/// One kept part of a project's source clip: the half-open range
/// [startMs, endMs) as millisecond offsets into the source. The
/// editor's cut model is a list of these, in order — what is NOT in
/// any segment is a deleted part.
class ClipSegment {
  const ClipSegment({required this.startMs, required this.endMs});

  factory ClipSegment.fromJson(Map<String, dynamic> json) {
    return ClipSegment(
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
    );
  }

  final int startMs;
  final int endMs;

  int get durationMs => endMs - startMs;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{'startMs': startMs, 'endMs': endMs};
  }
}


/// One volume-envelope point (DJ engine round, audio_envelope.py):
/// a gain in decibels at a clip-local time. Times are integer
/// clip-local EDIT-clock milliseconds, strictly increasing;
/// [db] is -60..+12. The gain between points is piecewise-linear
/// in the dB domain and the end values are held outside the
/// point range — see [envelopeGainDb]. At most
/// [kEnvelopeMaxPoints] points per clip/entry.
class EnvelopePoint {
  const EnvelopePoint({required this.tMs, required this.db});
  factory EnvelopePoint.fromJson(Map<String, dynamic> json) {
    return EnvelopePoint(
      tMs: (json['t'] as num?)?.toInt() ?? 0,
      db: ((json['db'] as num?)?.toDouble() ?? 0.0).clamp(-60.0, 12.0),
    );
  }
  final int tMs;
  final double db;
  Map<String, dynamic> toJson() => <String, dynamic>{'t': tMs, 'db': db};
}

/// The engine's envelope point cap (audio_envelope.MAX_POINTS).
const int kEnvelopeMaxPoints = 200;

/// The gain in dB of [points] at clip-local [tMs]: piecewise-linear
/// in dB, end values held outside — a direct port of
/// audio_envelope.envelope_gain_db.
double envelopeGainDb(List<EnvelopePoint> points, int tMs) {
  if (points.isEmpty) return 0.0;
  if (tMs <= points.first.tMs) return points.first.db;
  if (tMs >= points.last.tMs) return points.last.db;
  for (int i = 0; i + 1 < points.length; i++) {
    final EnvelopePoint a = points[i];
    final EnvelopePoint b = points[i + 1];
    if (tMs >= a.tMs && tMs <= b.tMs) {
      if (b.tMs == a.tMs) return b.db;
      return a.db + (b.db - a.db) * (tMs - a.tMs) / (b.tMs - a.tMs);
    }
  }
  return points.last.db;
}

/// Converts decibels to a linear gain; -60 dB and below is silence,
/// matching audio_envelope.gain_curve.
double dbToLinear(double db) =>
    db <= -60.0 ? 0.0 : _pow10(db / 20.0);

double _pow10(double x) {
  // 10^x via exp, avoiding a dart:math import change in callers.
  return _exp(x * 2.302585092994046);
}

double _exp(double x) {
  // Series is too slow for large x; db/20 stays within +-3.1, so
  // x stays within +-7.2 and a range-reduced series is accurate.
  final int k = (x / 0.6931471805599453).round();
  final double r = x - k * 0.6931471805599453;
  double sum = 1.0;
  double term = 1.0;
  for (int i = 1; i <= 18; i++) {
    term *= r / i;
    sum += term;
  }
  double pow2 = 1.0;
  final int n = k.abs();
  for (int i = 0; i < n; i++) {
    pow2 *= 2.0;
  }
  return k >= 0 ? sum * pow2 : sum / pow2;
}

/// A beat pump stored on a clip/entry (editor_core
/// _validate_beat_pump): a periodic duck (or swell) locked to a
/// beat grid. [rate] is one of 0.25/0.5/1.0/2.0/4.0 in the engine;
/// the app offers 0.5/1.0/2.0. [attack] + [release] are fractions
/// of one beat and must sum to at most 1. [bpm] / [offsetMs] are
/// the grid the pump follows — the pump's own grid when set, else
/// the project's.
class BeatPump {
  const BeatPump({
    this.depthDb = 6.0,
    this.rate = 1.0,
    this.attack = 0.15,
    this.release = 0.6,
    this.shape = 'duck',
    this.bpm,
    this.offsetMs = 0,
  });
  factory BeatPump.fromJson(Map<String, dynamic> json) {
    return BeatPump(
      depthDb: ((json['depth_db'] as num?)?.toDouble() ?? 6.0)
          .clamp(0.0, 24.0),
      rate: (json['rate'] as num?)?.toDouble() ?? 1.0,
      attack: ((json['attack'] as num?)?.toDouble() ?? 0.15)
          .clamp(0.0, 1.0),
      release: ((json['release'] as num?)?.toDouble() ?? 0.6)
          .clamp(0.0, 1.0),
      shape: (json['shape'] as String?) == 'swell' ? 'swell' : 'duck',
      bpm: (json['bpm'] as num?)?.toDouble(),
      offsetMs: (json['offset_ms'] as num?)?.toInt() ?? 0,
    );
  }
  final double depthDb;
  final double rate;
  final double attack;
  final double release;
  final String shape;
  final double? bpm;
  final int offsetMs;

  BeatPump copyWith({
    double? depthDb,
    double? rate,
    double? attack,
    double? release,
    String? shape,
    double? bpm,
    int? offsetMs,
  }) {
    return BeatPump(
      depthDb: depthDb ?? this.depthDb,
      rate: rate ?? this.rate,
      attack: attack ?? this.attack,
      release: release ?? this.release,
      shape: shape ?? this.shape,
      bpm: bpm ?? this.bpm,
      offsetMs: offsetMs ?? this.offsetMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'depth_db': depthDb,
      'rate': rate,
      'attack': attack,
      'release': release,
      'shape': shape,
      if (bpm != null) 'bpm': bpm,
      'offset_ms': offsetMs,
    };
  }

  /// The pump's gain in dB at clip-local [tMs], following
  /// audio_envelope.pump_points semantics: on each beat the gain
  /// moves to the peak (-depth for duck, +depth clamped to +12
  /// for swell) over [attack] of the period and recovers to 0
  /// over [release]. Returns 0 when no usable [bpm] is given.
  double gainDbAt(int tMs, double? gridBpm, int gridOffsetMs) {
    final double? useBpm = bpm ?? gridBpm;
    if (useBpm == null || useBpm <= 0) return 0.0;
    final int useOffset = bpm != null ? offsetMs : gridOffsetMs;
    final double period = 60000.0 / (useBpm * rate);
    if (period <= 0) return 0.0;
    final double peak =
        shape == 'swell' ? (depthDb > 12.0 ? 12.0 : depthDb) : -depthDb;
    final double aMs = attack > 0 ? attack * period : 1.0;
    final double rMs = release > 0 ? release * period : 1.0;
    // Phase within the current beat cycle, measured from the
    // most recent beat at or before tMs.
    final double rel = (tMs - useOffset) % period;
    final double sinceBeat = rel < 0 ? rel + period : rel;
    // The dip leading INTO the next beat spans [period-aMs, period).
    if (sinceBeat >= period - aMs) {
      final double f = (sinceBeat - (period - aMs)) / aMs;
      return peak * f;
    }
    if (sinceBeat < rMs) {
      final double f = sinceBeat / rMs;
      return peak * (1.0 - f);
    }
    return 0.0;
  }
}

/// The project's beat grid (editor_core _validate_beat_grid):
/// a uniform grid fitted by native beat analysis.
class BeatGrid {
  const BeatGrid({required this.bpm, this.offsetMs = 0});
  factory BeatGrid.fromJson(Map<String, dynamic> json) {
    return BeatGrid(
      bpm: (json['bpm'] as num?)?.toDouble() ?? 0.0,
      offsetMs: (json['offset_ms'] as num?)?.toInt() ?? 0,
    );
  }
  final double bpm;
  final int offsetMs;
  Map<String, dynamic> toJson() =>
      <String, dynamic>{'bpm': bpm, 'offset_ms': offsetMs};

  /// audio_tools.snap_to_beat: snap [timeMs] to the nearest grid
  /// line when within [thresholdMs] (the engine's 90 ms default).
  int snap(int timeMs, {int thresholdMs = 90}) {
    if (bpm <= 0) return timeMs;
    final double period = 60000.0 / bpm;
    final double nearest =
        offsetMs + ((timeMs - offsetMs) / period).round() * period;
    if ((nearest - timeMs).abs() <= thresholdMs) return nearest.round();
    return timeMs;
  }
}

/// Parses an envelope point list from JSON (engine key form
/// {t, db}); an absent/empty list reads as no envelope.
List<EnvelopePoint> parseEnvelope(dynamic raw) {
  if (raw is! List<dynamic>) return const <EnvelopePoint>[];
  final List<EnvelopePoint> out = <EnvelopePoint>[];
  for (final dynamic e in raw) {
    if (e is Map<String, dynamic>) out.add(EnvelopePoint.fromJson(e));
    if (out.length >= kEnvelopeMaxPoints) break;
  }
  out.sort((EnvelopePoint a, EnvelopePoint b) => a.tMs.compareTo(b.tMs));
  return out;
}

/// The shared per-clip/per-entry audio settings (the DJ engine's
/// segment keys): static volume, edge fades, the volume envelope
/// and the beat pump, plus the derived audio render that bakes
/// them. Mixed into [EditClip] and [OverlayClip] as plain fields
/// (both classes stay immutable value types).
class AudioSettings {
  const AudioSettings({
    this.volume = 1.0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
    this.envelope = const <EnvelopePoint>[],
    this.beatPump,
    this.noiseStrength = 0.0,
    this.noiseGateDb,
    this.eqLowDb = 0.0,
    this.eqMidDb = 0.0,
    this.eqHighDb = 0.0,
    this.compThresholdDb,
    this.compRatio = 3.0,
    this.reverbMix = 0.0,
  });
  factory AudioSettings.fromJson(Map<String, dynamic> json) {
    return AudioSettings(
      volume: ((json['volume'] as num?)?.toDouble() ?? 1.0)
          .clamp(0.0, 2.0),
      fadeInMs: (json['fade_in_ms'] as num?)?.toInt() ?? 0,
      fadeOutMs: (json['fade_out_ms'] as num?)?.toInt() ?? 0,
      envelope: parseEnvelope(json['volume_envelope']),
      beatPump: json['beat_pump'] == null
          ? null
          : BeatPump.fromJson(json['beat_pump'] as Map<String, dynamic>),
      // Projects saved before Noise Reduce (7c-2) existed have
      // neither key: no reduction, gate off.
      noiseStrength: ((json['noise_strength'] as num?)?.toDouble() ?? 0.0)
          .clamp(0.0, 1.0),
      noiseGateDb: (json['noise_gate_db'] as num?)?.toDouble(),
      // Projects saved before the voice-preset shelf (Batch-2
      // Phase E) have none of these keys: flat EQ, compressor
      // off, no reverb — the old render exactly.
      eqLowDb: ((json['eq_low_db'] as num?)?.toDouble() ?? 0.0)
          .clamp(-15.0, 15.0)
          .toDouble(),
      eqMidDb: ((json['eq_mid_db'] as num?)?.toDouble() ?? 0.0)
          .clamp(-15.0, 15.0)
          .toDouble(),
      eqHighDb: ((json['eq_high_db'] as num?)?.toDouble() ?? 0.0)
          .clamp(-15.0, 15.0)
          .toDouble(),
      compThresholdDb: (json['comp_threshold_db'] as num?)?.toDouble(),
      compRatio: ((json['comp_ratio'] as num?)?.toDouble() ?? 3.0)
          .clamp(1.0, 10.0)
          .toDouble(),
      reverbMix: ((json['reverb_mix'] as num?)?.toDouble() ?? 0.0)
          .clamp(0.0, 0.7)
          .toDouble(),
    );
  }
  final double volume;
  final int fadeInMs;
  final int fadeOutMs;
  final List<EnvelopePoint> envelope;
  final BeatPump? beatPump;

  /// Noise Reduce strength 0..1 (0 = off): classical spectral
  /// gating in the native render, auto-profiling the clip's
  /// quietest 0.5 s. NOT an AI noise remover.
  final double noiseStrength;

  /// Noise-gate threshold in dB; null = gate off.
  final double? noiseGateDb;

  /// 3-band EQ gains in dB, −15..+15 (Batch-2 Phase E): low
  /// shelf ~200 Hz, peaking ~1 kHz, high shelf ~4 kHz — the
  /// same biquad sections the Audio Editor's FX chain renders
  /// (native applyEq, called by processAudio too since this
  /// round). 0 = the band is flat.
  final double eqLowDb;
  final double eqMidDb;
  final double eqHighDb;

  /// Compressor threshold in dBFS; null = compressor off. The
  /// render's linked-stereo compressor (native applyCompressor)
  /// squeezes what pokes above it at [compRatio]:1.
  final double? compThresholdDb;
  final double compRatio;

  /// Room reverb wet mix 0..0.7 (0 = off): the Schroeder
  /// comb + allpass reverb the Audio Editor renders (native
  /// applyReverb), now honoured by processAudio too.
  final double reverbMix;

  bool get isDefault =>
      volume == 1.0 &&
      fadeInMs == 0 &&
      fadeOutMs == 0 &&
      envelope.isEmpty &&
      beatPump == null &&
      noiseStrength == 0.0 &&
      noiseGateDb == null &&
      eqLowDb == 0.0 &&
      eqMidDb == 0.0 &&
      eqHighDb == 0.0 &&
      compThresholdDb == null &&
      reverbMix == 0.0;

  /// A stable signature of the settings, used as the audio
  /// render's cache key component and its dirty check.
  String get signature {
    final StringBuffer b = StringBuffer()
      ..write('v=${volume.toStringAsFixed(3)};fi=$fadeInMs;fo=$fadeOutMs;env=');
    for (final EnvelopePoint pt in envelope) {
      b.write('${pt.tMs}:${pt.db.toStringAsFixed(2)},');
    }
    final BeatPump? pump = beatPump;
    b.write(';pump=');
    if (pump == null) {
      b.write('none');
    } else {
      b.write('${pump.depthDb},${pump.rate},${pump.attack},'
          '${pump.release},${pump.shape},${pump.bpm},${pump.offsetMs}');
    }
    b.write(';nr=${noiseStrength.toStringAsFixed(2)};gate=$noiseGateDb');
    b.write(';eq=${eqLowDb.toStringAsFixed(1)},${eqMidDb.toStringAsFixed(1)},'
        '${eqHighDb.toStringAsFixed(1)};comp=$compThresholdDb,'
        '${compRatio.toStringAsFixed(1)};rev=${reverbMix.toStringAsFixed(2)}');
    return b.toString();
  }

  /// The combined gain (linear, unclamped) at clip-local [tMs]
  /// of a clip [durationMs] long: static volume x fades x
  /// envelope x pump — the preview approximation and the native
  /// render share this math (the render evaluates it per sample).
  double gainAt(int tMs, int durationMs, BeatGrid? grid) {
    double g = volume;
    if (fadeInMs > 0) {
      g *= tMs <= 0 ? 0.0 : (tMs >= fadeInMs ? 1.0 : tMs / fadeInMs);
    }
    if (fadeOutMs > 0 && durationMs > 0) {
      final int remain = durationMs - tMs;
      g *= remain <= 0 ? 0.0 : (remain >= fadeOutMs ? 1.0 : remain / fadeOutMs);
    }
    if (envelope.isNotEmpty) g *= dbToLinear(envelopeGainDb(envelope, tMs));
    final BeatPump? pump = beatPump;
    if (pump != null) {
      g *= dbToLinear(pump.gainDbAt(tMs, grid?.bpm, grid?.offsetMs ?? 0));
    }
    return g;
  }

  AudioSettings copyWith({
    double? volume,
    int? fadeInMs,
    int? fadeOutMs,
    List<EnvelopePoint>? envelope,
    BeatPump? beatPump,
    bool clearBeatPump = false,
    double? noiseStrength,
    double? noiseGateDb,
    bool clearNoiseGate = false,
    double? eqLowDb,
    double? eqMidDb,
    double? eqHighDb,
    double? compThresholdDb,
    bool clearComp = false,
    double? compRatio,
    double? reverbMix,
  }) {
    return AudioSettings(
      volume: volume ?? this.volume,
      fadeInMs: fadeInMs ?? this.fadeInMs,
      fadeOutMs: fadeOutMs ?? this.fadeOutMs,
      envelope: envelope ?? this.envelope,
      beatPump: clearBeatPump ? null : (beatPump ?? this.beatPump),
      noiseStrength: noiseStrength ?? this.noiseStrength,
      noiseGateDb: clearNoiseGate ? null : (noiseGateDb ?? this.noiseGateDb),
      eqLowDb: eqLowDb ?? this.eqLowDb,
      eqMidDb: eqMidDb ?? this.eqMidDb,
      eqHighDb: eqHighDb ?? this.eqHighDb,
      compThresholdDb:
          clearComp ? null : (compThresholdDb ?? this.compThresholdDb),
      compRatio: compRatio ?? this.compRatio,
      reverbMix: reverbMix ?? this.reverbMix,
    );
  }

  /// Writes the engine key names, only for non-default values —
  /// the same "write only when non-default" rule the rest of
  /// this file follows, so untouched clips keep their old shape.
  void writeTo(Map<String, dynamic> json) {
    if (volume != 1.0) json['volume'] = volume;
    if (fadeInMs != 0) json['fade_in_ms'] = fadeInMs;
    if (fadeOutMs != 0) json['fade_out_ms'] = fadeOutMs;
    if (envelope.isNotEmpty) {
      json['volume_envelope'] =
          envelope.map((EnvelopePoint e) => e.toJson()).toList();
    }
    if (beatPump != null) json['beat_pump'] = beatPump!.toJson();
    if (noiseStrength != 0.0) json['noise_strength'] = noiseStrength;
    if (noiseGateDb != null) json['noise_gate_db'] = noiseGateDb;
    if (eqLowDb != 0.0) json['eq_low_db'] = eqLowDb;
    if (eqMidDb != 0.0) json['eq_mid_db'] = eqMidDb;
    if (eqHighDb != 0.0) json['eq_high_db'] = eqHighDb;
    if (compThresholdDb != null) {
      json['comp_threshold_db'] = compThresholdDb;
      if (compRatio != 3.0) json['comp_ratio'] = compRatio;
    }
    if (reverbMix != 0.0) json['reverb_mix'] = reverbMix;
  }
}

/// One boundary in a V1 clip's A1 audio segmentation: the
/// segment ENDING at [endMs] (milliseconds into the clip's
/// source span, 0-based) carries the [muted] flag. Segments are
/// the clip's [EditClip.audioSegs] list in order; the last
/// segment runs to the end of the span. A1 is a first-class
/// audio lane: it can be split, muted and separated WITHOUT
/// cutting the picture — the segmentation lives on the clip's
/// audio only, is baked into the clip's audio render for
/// export (the native pass zeroes the muted ranges), and is
/// approximated live in the preview by gating the main
/// player's volume inside a muted segment.
class AudioSeg {
  const AudioSeg({required this.endMs, this.muted = false});

  /// Span-local end of this segment (exclusive).
  final int endMs;

  /// True silences this segment's sound (the picture plays on).
  final bool muted;
}

/// One speed-curve control point (Curves & Time, Phase B): at
/// span-local [atMs] — milliseconds into the clip's effective
/// span — the playback speed is [speed]× (0.1..10). Between
/// points the speed interpolates smoothly (smoothstep); the
/// end values hold outside the point range.
class SpeedPoint {
  const SpeedPoint({required this.atMs, required this.speed});

  final int atMs;
  final double speed;

  factory SpeedPoint.fromJson(Map<String, dynamic> json) {
    return SpeedPoint(
      atMs: (json['a'] as num?)?.toInt() ?? 0,
      speed: (json['s'] as num?)?.toDouble() ?? 1.0,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'a': atMs,
        's': speed,
      };
}

/// The curve's speed at span-local [uMs]: piecewise between
/// [points] (sorted by atMs) with smoothstep interpolation;
/// the end values hold outside the point range. Mirrored in
/// NativeMedia.kt (speedCurveSpeedAt) — keep the two in step.
double speedCurveSpeedAt(List<SpeedPoint> points, int uMs) {
  if (points.isEmpty) return 1.0;
  if (uMs <= points.first.atMs) return points.first.speed;
  if (uMs >= points.last.atMs) return points.last.speed;
  for (int i = 0; i + 1 < points.length; i++) {
    final SpeedPoint a = points[i];
    final SpeedPoint b = points[i + 1];
    if (uMs >= a.atMs && uMs <= b.atMs) {
      final double p = (uMs - a.atMs) / (b.atMs - a.atMs);
      final double e = p * p * (3 - 2 * p);
      return a.speed + (b.speed - a.speed) * e;
    }
  }
  return points.last.speed;
}

/// The output duration of a span of [spanMs] played through
/// the curve: the integral of 1/speed over the span, summed
/// at 1 ms steps (the left rule — the native pass sums
/// identically, so the panel's readout and the render agree).
int speedCurveOutMs(List<SpeedPoint> points, int spanMs) {
  if (points.isEmpty || spanMs <= 0) return spanMs;
  double acc = 0;
  for (int u = 0; u < spanMs; u++) {
    acc += 1.0 / speedCurveSpeedAt(points, u);
  }
  return acc.round();
}

/// A stable key for a point list (the applied render's
/// staleness check: editing the points after applying makes
/// the render stale, and the Speed panel offers a re-apply).
String speedCurvePointsKey(List<SpeedPoint> points) => points
    .map((SpeedPoint p) => '${p.atMs}:${p.speed.toStringAsFixed(3)}')
    .join(',');

/// One step in a clip's pre-render CHAIN (Curves & Time fix
/// round, R7): a single native pass — 'reverse', 'speedCurve',
/// 'motionBlur', 'stabilize', 'follow', 'cutout' or
/// 'cutoutAlpha' — rendered from the previous step's output.
/// The chain is ORDERED and
/// the order is the composition: steps render in list order,
/// each from the file the step before it produced, rooted at
/// the clip's own source span. Reverse and the speed curve
/// therefore compose in the order the user applied them —
/// ramp-then-reverse and reverse-then-ramp are different
/// results, and the chain keeps both honest.
///
/// [param] is the kind's knob, in the legacy slot's encoding:
/// the motion-blur shutter 0..100 for 'motionBlur', the follow
/// aspect code (916 = 9:16, 11 = 1:1, 169 = 16:9) for 'follow',
/// the background colour ARGB for a subject-mode 'cutout'
/// (0 = background mode); unused (0) for the rest. The speed
/// curve's points are NOT stored here — they live on the clip
/// ([EditClip.speedCurve]) as the authored data the step
/// renders from.
///
/// [path] / [outMs] / [key] are the step's RENDER CACHE: the
/// file this step produced, its duration, and the input key
/// it was rendered from (kind + param + input file + input
/// span + the curve points key for 'speedCurve'). A rebuild
/// reuses a step whose key still matches its input and
/// re-renders from the first step whose key does not — so
/// appending a step never re-renders the steps below it.
/// [noAudio] is the rendered outcome: true when this step's
/// output carries no audio (the speed-curve render always;
/// the others as their pass reported).
///
/// [maskPath] is set ONLY by the 'cutoutAlpha' step (Batch-2
/// transparent cutout): its render is a PAIR of files — the
/// colour file at [path] (the subject's own colours, audio
/// carried through like the other cutout modes) and a
/// grayscale MASK VIDEO at [maskPath] (white = subject),
/// encoded from the same decoded frames on the same frame
/// clock, so the export's composite pass can sample the two
/// frame-synced and keep only the subject. The mask is
/// meaningful only while this step is the chain's LAST step:
/// a step above it consumes the colour file alone.
class PreRenderStep {
  const PreRenderStep({
    required this.kind,
    this.param = 0,
    this.noAudio = false,
    this.path,
    this.outMs = 0,
    this.key,
    this.maskPath,
  });

  factory PreRenderStep.fromJson(Map<String, dynamic> json) {
    return PreRenderStep(
      kind: json['k'] as String? ?? 'stabilize',
      param: (json['p'] as num?)?.toInt() ?? 0,
      noAudio: json['na'] as bool? ?? false,
      path: json['path'] as String?,
      outMs: (json['out'] as num?)?.toInt() ?? 0,
      key: json['key'] as String?,
      maskPath: json['mask'] as String?,
    );
  }

  /// 'reverse', 'speedCurve', 'motionBlur', 'stabilize',
  /// 'follow', 'cutout' or 'cutoutAlpha'.
  final String kind;
  final int param;
  final bool noAudio;
  final String? path;
  final int outMs;
  final String? key;

  /// The mask-video sidecar of a rendered 'cutoutAlpha' step
  /// (see the class note); null for every other kind.
  final String? maskPath;

  PreRenderStep copyWith({
    int? param,
    bool? noAudio,
    String? path,
    int? outMs,
    String? key,
    String? maskPath,
    bool clearRender = false,
  }) {
    return PreRenderStep(
      kind: kind,
      param: param ?? this.param,
      noAudio: clearRender ? false : (noAudio ?? this.noAudio),
      path: clearRender ? null : (path ?? this.path),
      outMs: clearRender ? 0 : (outMs ?? this.outMs),
      key: clearRender ? null : (key ?? this.key),
      maskPath: clearRender ? null : (maskPath ?? this.maskPath),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'k': kind,
      if (param != 0) 'p': param,
      if (noAudio) 'na': true,
      if (path != null) 'path': path,
      if (path != null) 'out': outMs,
      if (key != null) 'key': key,
      if (maskPath != null) 'mask': maskPath,
    };
  }
}

/// The pre-render chain's cache key (see [EditClip.preChainKey]):
/// the source span plus every step's kind and param in order,
/// plus the curve points key when a speed-curve step is
/// present. Two chains with the same key render to the same
/// picture; a stored render is current exactly while its
/// signature equals this key.
String _chainKeyFor(
  String sourcePath,
  int startMs,
  int endMs,
  List<PreRenderStep> steps,
  List<SpeedPoint> curvePoints,
) {
  final StringBuffer b = StringBuffer('src:$sourcePath|$startMs|$endMs');
  for (final PreRenderStep s in steps) {
    b.write('>${s.kind}:${s.param}');
    if (s.kind == 'speedCurve') {
      b.write(':${speedCurvePointsKey(curvePoints)}');
    }
  }
  return b.toString();
}

/// One clip on the V1 timeline (multi-clip round): the half-open
/// range [startMs, endMs) of its OWN source file. A project's V1
/// track is a list of these, played back to back in order — the
/// exported file is their concatenation. Clips may come from
/// different source files; each carries its own in/out points.
class EditClip {
  const EditClip({
    required this.sourcePath,
    required this.startMs,
    required this.endMs,
    this.speed = 1.0,
    this.muted = false,
    this.preChain = const <PreRenderStep>[],
    this.preChainSignature,
    this.gradeLayers = const <GradeLayer>[],
    this.audio = const AudioSettings(),
    this.audioRenderPath,
    this.audioRenderKind,
    this.audioRenderSignature,
    this.audioSegs = const <AudioSeg>[],
    this.speedCurve = const <SpeedPoint>[],
    this.transitionAfter = 'none',
    this.transitionMs = 500,
    this.transitionFlavour = 'both',
    this.fxKind = 'none',
    this.fxIntensity = 50,
    this.fxFlavour = 'both',
    this.kf = const KfTrack(),
    this.fxKf = const KfTrack(),
    this.depth = 1.0,
  });

  factory EditClip.fromJson(Map<String, dynamic> json) {
    final int startMs = (json['startMs'] as num?)?.toInt() ?? 0;
    final int endMs = (json['endMs'] as num?)?.toInt() ?? 0;
    final List<SpeedPoint> curvePoints = <SpeedPoint>[
      for (final dynamic raw
          in (json['speedCurve'] as List?) ?? const <dynamic>[])
        if (raw is Map<String, dynamic>) SpeedPoint.fromJson(raw),
    ];
    // The pre-render CHAIN (R7 fix round): projects saved by
    // this build carry 'preChain'. Older projects carry the
    // legacy single-slot keys — a reversed file, a speed-curve
    // render, one pre-render — which the old stack composed in
    // the fixed order reverse → speed curve → pre-render, each
    // embodying the stages below it. Migration rebuilds that
    // exact stack as a chain in the same order: only the TOP
    // stage's file survives (the lower stages' files were
    // never stored separately — their content lives inside
    // it), so the top step carries the stored file and the
    // steps below it carry none; the first rebuild after a
    // definition change re-renders them, while preview and
    // export keep reading the migrated file untouched.
    List<PreRenderStep> chain;
    String? chainSignature;
    if (json['preChain'] is List) {
      chain = <PreRenderStep>[
        for (final dynamic raw in json['preChain'] as List)
          if (raw is Map<String, dynamic>) PreRenderStep.fromJson(raw),
      ];
      chainSignature = json['preChainSignature'] as String?;
    } else {
      final String? legacyReversed = json['reversedPath'] as String?;
      final String? legacyCurve = json['speedCurvePath'] as String?;
      final String? legacyPre = json['preRenderPath'] as String?;
      final String? topPath = legacyPre ?? legacyCurve ?? legacyReversed;
      final int spanMs = endMs - startMs;
      chain = <PreRenderStep>[
        if (legacyReversed != null)
          PreRenderStep(
            kind: 'reverse',
            noAudio: json['reversedNoAudio'] as bool? ?? false,
            path: legacyCurve == null && legacyPre == null
                ? legacyReversed
                : null,
            outMs: legacyCurve == null && legacyPre == null ? spanMs : 0,
          ),
        if (legacyCurve != null)
          PreRenderStep(
            kind: 'speedCurve',
            noAudio: true,
            path: legacyPre == null ? legacyCurve : null,
            outMs: legacyPre == null
                ? ((json['speedCurveOutMs'] as num?)?.toInt() ?? spanMs)
                : 0,
          ),
        if (legacyPre != null)
          PreRenderStep(
            kind: json['preRenderKind'] as String? ?? 'stabilize',
            param: (json['preRenderParam'] as num?)?.toInt() ?? 0,
            noAudio: json['preRenderNoAudio'] as bool? ?? false,
            path: legacyPre,
            outMs: legacyCurve != null
                ? ((json['speedCurveOutMs'] as num?)?.toInt() ?? spanMs)
                : spanMs,
          ),
      ];
      if (topPath != null) {
        // The migrated definition's own key, so the chain
        // does not read as stale: the stored file IS the
        // render of this exact stack.
        chainSignature = _chainKeyFor(
          json['sourcePath'] as String? ?? '',
          startMs,
          endMs,
          chain,
          curvePoints,
        );
      }
    }
    return EditClip(
      sourcePath: json['sourcePath'] as String? ?? '',
      startMs: startMs,
      endMs: endMs,
      // Projects saved before per-clip speed existed have no
      // 'speed' key: they load at normal speed.
      speed: (json['speed'] as num?)?.toDouble() ?? 1.0,
      // Projects saved before per-part mute existed have no
      // 'muted' key: the clip plays with sound.
      muted: json['muted'] as bool? ?? false,
      preChain: chain,
      preChainSignature: chainSignature,
      // The per-clip grade STACK (R3 fix round): the
      // 'gradeLayers' list when present; a legacy single
      // 'grade' (a Smart Continuity correction) migrates to
      // one layer at full strength; no key at all means no
      // correction for this clip.
      gradeLayers: parseGradeLayers(json['gradeLayers'], json['grade']),
      // Projects saved before the Audio tab existed have none of
      // these keys: neutral audio settings, no audio render.
      audio: AudioSettings.fromJson(json),
      audioRenderPath: json['audioRenderPath'] as String?,
      audioRenderKind: json['audioRenderKind'] as String?,
      audioRenderSignature: json['audioRenderSignature'] as String?,
      // Projects saved before A1 audio segments existed have
      // no 'audioSegs' key: one segment, the whole clip, with
      // sound — exactly the old behaviour.
      audioSegs: <AudioSeg>[
        for (final dynamic raw in (json['audioSegs'] as List?) ?? const <dynamic>[])
          if (raw is Map)
            AudioSeg(
              endMs: (raw['e'] as num?)?.toInt() ?? 0,
              muted: raw['m'] as bool? ?? false,
            ),
      ],
      speedCurve: curvePoints,
      // Projects saved before transitions existed have no
      // 'transitionAfter' key: a straight cut follows the clip.
      transitionAfter: json['transitionAfter'] as String? ?? 'none',
      transitionMs: (json['transitionMs'] as num?)?.toInt() ?? 500,
      transitionFlavour:
          json['transitionFlavour'] as String? ?? 'both',
      fxKind: json['fxKind'] as String? ?? 'none',
      fxIntensity: (json['fxIntensity'] as num?)?.toInt() ?? 50,
      // Projects saved before the Batch-2 keyframe round have
      // none of these keys: no shake flavour (the original
      // two-axis shake), no transform keyframes, no animated
      // FX strength — exactly the old behaviour.
      fxFlavour: json['fxFlavour'] as String? ?? 'both',
      kf: KfTrack.fromJson(json['kf']),
      fxKf: KfTrack.fromJson(json['fxKf']),
      // Projects saved before the Camera round have no key:
      // depth 1.0 — the camera moves the clip like the frame.
      depth: ((json['depth'] as num?)?.toDouble() ?? 1.0)
          .clamp(0.2, 2.0)
          .toDouble(),
    );
  }

  final String sourcePath;
  final int startMs;
  final int endMs;

  /// Playback rate of this clip (1.0 = normal). The clip's source
  /// range still spans [startMs, endMs); on the EDIT timeline it
  /// occupies [editDurationMs] — the source span divided by the
  /// rate. Every edit-clock computation (total duration, playhead
  /// mapping, splits, export) must use [editDurationMs], never
  /// [durationMs].
  final double speed;

  /// Per-part mute: true silences THIS clip only — the preview
  /// drops the main player's volume while the playhead is inside
  /// it, and the export builds its item with the audio removed.
  /// A1's track mute (the project's own flag) still overrides
  /// the whole track; the two compose — either one silences.
  final bool muted;

  /// The clip's pre-render CHAIN (R7 fix round): an ORDERED
  /// list of native passes (see [PreRenderStep]) rendered one
  /// from the next, rooted at this clip's own source span
  /// ([sourcePath], [startMs], [endMs]). Applying a transform
  /// appends its step — or replaces the existing step OF THE
  /// SAME KIND in place — and removing a step rebuilds the
  /// chain from the original source; nothing silently
  /// overwrites anything else, so a reverse and a speed curve
  /// (and a motion blur, and a cutout…) stack in the order the
  /// user applied them. The chain's rendered output — the last
  /// step's file — is the clip's effective source while the
  /// chain is rendered (see [effectiveSourcePath]).
  /// [preChainSignature] is the [preChainKey] the stored
  /// render was built from: when the live key differs (a step
  /// added, removed or re-parameterised, the curve points
  /// edited), the render is stale and the panels offer a
  /// re-render. Trimming or splitting the clip clears the
  /// whole chain: the derived files no longer match the range.
  final List<PreRenderStep> preChain;
  final String? preChainSignature;

  /// This clip's grade STACK (R3 fix round): per-clip grade
  /// layers, empty when the clip carries no correction. Smart
  /// Continuity writes a single layer here (its computed
  /// correction); the door's set_grade replaces layer 1. In
  /// export the clip's LUT is the COMPOSED cube (the project
  /// stack first, then this clip's layers — see
  /// grade_lut.dart); the graded-still preview uses the same
  /// composed cube for a playhead inside this clip.
  final List<GradeLayer> gradeLayers;

  /// True when this clip's stack can change its picture.
  bool get hasGradeCorrection => gradeLayersHaveEffect(gradeLayers);

  /// This clip's audio settings (Audio tab): static volume,
  /// fades, volume envelope and beat pump — see [AudioSettings].
  final AudioSettings audio;

  /// The derived file baking [audio] (native `processAudio`
  /// pass), when rendered: a full clip whose video is carried
  /// through from the stage below and whose audio is the
  /// processed span. It TOPS the effective-source chain
  /// (audioRender ?? pre-render chain ?? source) because it
  /// was rendered from that chain — any change to the chain
  /// below clears it, and export re-renders it. [audioRenderKind] is 'custom'
  /// or 'voice' (Voice Enhance). [audioRenderSignature] is the
  /// settings signature the render was baked from — when it no
  /// longer matches [audio]'s signature (plus the project
  /// normalize flag), the render is stale ("dirty") and export
  /// re-renders it. Trimming or splitting clears the render,
  /// exactly like the other derived stages.
  final String? audioRenderPath;
  final String? audioRenderKind;
  final String? audioRenderSignature;

  bool get hasAudioRender => audioRenderPath != null;

  /// True when the stored audio render no longer matches the
  /// current settings: preview then approximates the gain live
  /// and export re-renders before writing anything.
  bool audioRenderDirty(bool normalizeAudio) =>
      hasAudioRender &&
      audioRenderSignature != audioRenderKey(normalizeAudio);

  /// True when audio settings exist but no render bakes them.
  bool get audioUnrendered => !audio.isDefault && !hasAudioRender;

  /// The full cache/dirty key for this clip's audio render: the
  /// settings signature plus the project normalize flag.
  String audioRenderKey(bool normalizeAudio) =>
      '${audio.signature}|norm=$normalizeAudio|segs=$audioSegsSignature';

  /// The A1 audio segmentation of this clip (see [AudioSeg]):
  /// boundaries inside the clip's source span, each with its
  /// own mute. Empty = one segment (the whole clip) — the
  /// pre-segments behaviour. The VIDEO is never segmented:
  /// splitting A1 cuts the sound only, the picture plays
  /// through.
  final List<AudioSeg> audioSegs;

  bool get hasAudioSegs => audioSegs.isNotEmpty;

  /// True when any segment is muted — the state that forces an
  /// audio render before export (the mutes bake into it) and
  /// the live mute in the preview.
  bool get hasAudioSegMutes => audioSegs.any((AudioSeg s) => s.muted);

  /// The segments resolved over the clip's source span
  /// [0, durationMs): contiguous, in order, each with its
  /// span-local start/end and mute. A stored end at or past
  /// the span end simply closes the last segment.
  List<({int startMs, int endMs, bool muted})> resolvedAudioSegs() {
    final List<({int startMs, int endMs, bool muted})> out =
        <({int startMs, int endMs, bool muted})>[];
    int cursor = 0;
    for (final AudioSeg s in audioSegs) {
      final int end = s.endMs.clamp(cursor, durationMs).toInt();
      if (end > cursor) {
        out.add((startMs: cursor, endMs: end, muted: s.muted));
        cursor = end;
      }
      if (cursor >= durationMs) break;
    }
    if (cursor < durationMs) {
      out.add((startMs: cursor, endMs: durationMs, muted: false));
    }
    if (out.isEmpty) {
      out.add((startMs: 0, endMs: durationMs, muted: false));
    }
    return out;
  }

  /// Whether the segment covering span-local [spanMs] is muted.
  bool audioSegMutedAt(int spanMs) {
    for (final ({int startMs, int endMs, bool muted}) s
        in resolvedAudioSegs()) {
      if (spanMs >= s.startMs && spanMs < s.endMs) return s.muted;
    }
    return false;
  }

  /// A stable signature of the segmentation, part of the
  /// audio render key: any boundary or mute change dirties
  /// the render, so exports re-bake the segment mutes.
  String get audioSegsSignature {
    if (audioSegs.isEmpty) return '-';
    return audioSegs
        .map((AudioSeg s) => '${s.endMs}${s.muted ? 'm' : ''}')
        .join(',');
  }

  /// The clip's speed curve (Phase B): control points over
  /// the clip's source span. The points are the authored
  /// data; they take effect only through the chain's
  /// 'speedCurve' step render (a VIDEO-ONLY derived file — a
  /// varying curve cannot retime the sound honestly, WSOLA
  /// being constant-tempo — so that step's render drops the
  /// clip's audio; the Speed panel states this BEFORE
  /// applying). The step sits in [preChain] wherever the user
  /// applied it relative to the other steps. A draft curve
  /// (points, no applied step) is followed approximately by
  /// the preview by riding the player's rate (the Speed panel
  /// says so).
  final List<SpeedPoint> speedCurve;

  /// The transition INTO the next clip (Curves & Time, Phase C):
  /// the join AFTER this clip. 'none' is a straight cut; the
  /// rendered kinds are 'crossfade', 'dipBlack', 'dipWhite',
  /// 'wipe' and 'slide', plus the Batch-2 Phase D shelf:
  /// 'tremble', 'spin', 'zoomBlur' and 'swoosh'. The transition
  /// is duration-preserving: it renders inside the composite
  /// pass centred on the clip boundary, [transitionMs] long in
  /// total, and never changes the edit clock — the preview
  /// keeps the straight cut and the panel says the transition
  /// renders in the export.
  final String transitionAfter;
  final int transitionMs;

  /// The Tremble transition's flavour (Batch-2 Phase D): the
  /// same vocabulary as the Shake FX flavour — 'both' (two-axis
  /// jitter), 'vertical', 'horizontal' or 'zoom' (a scale
  /// tremble). Only read while [transitionAfter] is 'tremble';
  /// honoured by the composite pass's transition math.
  final String transitionFlavour;

  bool get hasTransition => transitionAfter != 'none' && transitionMs > 0;

  /// The per-clip video effect (Curves & Time, Phase D):
  /// 'none', 'shake', 'rgb' (RGB split) or 'ripple', at
  /// [fxIntensity] 0..100, applied over the clip's whole
  /// edit span by the composite pass's base phase (GL).
  /// The Batch-2 Phase D shelf adds 'rays' (God Rays),
  /// 'leak' (Light leak), 'glitch', 'halftone', 'fisheye'
  /// and 'flash' — those run in the finished-base blit, like
  /// shake, so they cover transitions as one picture. For
  /// 'flash', [fxFlavour] picks the variant: 'black' is the
  /// black flash, anything else the white flash.
  /// The preview shows the plain clip; the panel says the
  /// effect renders in the export.
  final String fxKind;
  final int fxIntensity;

  bool get hasFx => fxKind != 'none' && fxIntensity > 0;

  /// The Shake flavour (Batch-2 Phase C): 'both' (the original
  /// two-axis jitter), 'vertical' (up-down rock only),
  /// 'horizontal' (side-to-side only) or 'zoom' (a scale
  /// tremble with no translation). Read while [fxKind] is
  /// 'shake'; honoured by the composite pass's blit math.
  /// Batch-2 Phase D reuses the field for the Flash variant:
  /// while [fxKind] is 'flash', 'black' selects the black
  /// flash and anything else the white flash.
  final String fxFlavour;

  /// True when this clip needs an FX spec in the export: an
  /// effect kind with either a positive base intensity or
  /// strength keyframes (a keyframed strength can rise from
  /// 0 even while the base sits at 0).
  bool get hasFxSpec =>
      fxKind != 'none' && (fxIntensity > 0 || fxKf.isNotEmpty);

  /// Transform keyframes on this V1 clip (Batch-2 Phase C):
  /// the SAME [KfTrack] model the overlays use, driving the
  /// 'x' / 'y' centre fractions, the 'scale' zoom multiplier
  /// (1.0 = the plain full-frame picture) and 'rot' degrees
  /// clockwise. Point times are local to the clip's EDIT span
  /// (0 at the clip's first timeline frame), so the composite
  /// pass evaluates them per frame in its base phase and the
  /// stage preview evaluates the same track per frame. An
  /// empty track is the identity transform — the export takes
  /// the old code path untouched. Trimming clears the track
  /// (the span it was authored over changed — the speed
  /// curve's rule); a flat-speed change retimes it (see
  /// [copyWith]).
  final KfTrack kf;

  bool get hasTransformKf => kf.isNotEmpty;

  /// FX strength keyframes (Batch-2 Phase C): a [KfTrack]
  /// driving the single channel 'fx' (0..100, the same scale
  /// as [fxIntensity]) over the clip's EDIT span. Evaluated
  /// per frame by the composite pass's base phase; where a
  /// point drives the channel it replaces [fxIntensity].
  /// (The channel is deliberately not in [kKfChannels] —
  /// that list is the overlay/text channel set; [KfTrack.value]
  /// reads any channel a point carries.)
  final KfTrack fxKf;

  /// The camera depth (the Camera round): how strongly the
  /// project camera's move applies to this clip — 1.0 moves
  /// with the frame, higher drifts further (foreground),
  /// lower stays nearer the screen (background). Range
  /// 0.2–2.0, clamped on load.
  final double depth;

  bool get hasSpeedCurve => speedCurve.isNotEmpty;

  /// The chain step of [kind], when the chain carries one.
  PreRenderStep? chainStep(String kind) {
    for (final PreRenderStep s in preChain) {
      if (s.kind == kind) return s;
    }
    return null;
  }

  bool hasChainStep(String kind) => chainStep(kind) != null;

  /// The chain's rendered output file: the LAST step's file.
  /// Null while the chain is empty or its last step has not
  /// been rendered (a definition that still needs a render).
  String? get preChainPath =>
      preChain.isEmpty ? null : preChain.last.path;

  /// The chain output's duration: the last step's output
  /// length (the source span's length, unless a speed-curve
  /// step inside the chain retimed it — later steps preserve
  /// their input's duration, so the last step's length is the
  /// chain's).
  int get preChainOutMs => preChain.isEmpty ? 0 : preChain.last.outMs;

  /// The chain's cache key: the source span plus every step's
  /// kind and param, plus the curve points key when a
  /// speed-curve step is present. Composes ALL steps and
  /// their parameters — the stored render is current exactly
  /// when [preChainSignature] equals this.
  String get preChainKey => _chainKeyFor(
        sourcePath,
        startMs,
        endMs,
        preChain,
        speedCurve,
      );

  /// True when the chain carries steps whose stored render no
  /// longer matches the definition (or was never rendered).
  bool get chainStale =>
      preChain.isNotEmpty &&
      (preChainPath == null || preChainSignature != preChainKey);

  /// True when a speed-curve step's render is in effect: the
  /// step exists and the chain is rendered. (The audio stage
  /// reads this to stay off a curve-rendered clip — the curve
  /// render dropped its sound by design.)
  bool get hasSpeedCurveRender =>
      hasChainStep('speedCurve') && preChainPath != null;

  /// True when the chain is rendered but the definition has
  /// moved on since — for a clip carrying a curve step this
  /// is the Speed panel's "edited since it was rendered".
  bool get speedCurveStale =>
      hasChainStep('speedCurve') &&
      preChainPath != null &&
      preChainSignature != preChainKey;

  /// The speed-curve step's rendered output duration (the
  /// integral of the curve over its input span), or 0 while
  /// no curve step is rendered.
  int get speedCurveOutMs => chainStep('speedCurve')?.outMs ?? 0;

  bool get isReversed => hasChainStep('reverse');

  /// True when the reverse step's render carries NO audio:
  /// the source span had no audio track, or its audio could
  /// not be reversed and the pass fell back to a video-only
  /// file (reported by the pass, never hidden). The Speed &
  /// Reverse panel says so while the clip is reversed.
  bool get reversedNoAudio => chainStep('reverse')?.noAudio ?? false;

  /// True while the clip carries a rendered pre-render chain.
  bool get hasPreRender => preChainPath != null;

  /// True when the chain's rendered output carries NO audio:
  /// the source had no audio track, or a step's pass could
  /// not carry the audio through (the speed-curve step never
  /// can). The panels say so while the chain is applied.
  bool get preChainNoAudio =>
      preChainPath != null &&
      preChain.isNotEmpty &&
      preChain.last.noAudio;

  /// The transparent cutout's mask video (Batch-2): the
  /// rendered 'cutoutAlpha' step's mask sidecar, present only
  /// while that step is the chain's LAST rendered step (a step
  /// above it consumed the colour file alone, so its mask no
  /// longer describes the chain's output). The Cutout panel's
  /// "add as overlay copy" flow reads the colour file from
  /// [preChainPath] and the mask from here.
  String? get alphaMaskPath => preChain.isNotEmpty &&
          preChain.last.kind == 'cutoutAlpha' &&
          preChain.last.path != null
      ? preChain.last.maskPath
      : null;

  /// True while the clip's rendered chain ends in a
  /// transparent (alpha) cutout whose mask is available.
  bool get hasAlphaCutout => alphaMaskPath != null;

  /// This clip with [step] in its chain: appended when the
  /// chain has no step of that kind, REPLACING the existing
  /// step of the same kind at its position when it does (the
  /// replaced step's render cache is dropped — its parameters
  /// may have changed; the steps around it keep theirs, and
  /// the rebuild's key check re-renders whatever no longer
  /// matches). The single chain API every apply path — panels
  /// and the plan door alike — goes through.
  EditClip withChainStep(PreRenderStep step) {
    final List<PreRenderStep> next = <PreRenderStep>[];
    bool placed = false;
    for (final PreRenderStep s in preChain) {
      if (s.kind == step.kind) {
        next.add(step.copyWith(clearRender: true));
        placed = true;
      } else {
        next.add(s);
      }
    }
    if (!placed) next.add(step.copyWith(clearRender: true));
    return copyWith(preChain: next);
  }

  /// This clip with every step of [kind] removed from its
  /// chain. The surviving steps keep their render caches; the
  /// rebuild re-renders from the first step whose input
  /// changed (a removed step changes the input of every step
  /// after it).
  EditClip withoutChainStep(String kind) {
    if (!hasChainStep(kind)) return this;
    return copyWith(
      preChain: <PreRenderStep>[
        for (final PreRenderStep s in preChain)
          if (s.kind != kind) s,
      ],
    );
  }

  /// True when any derived file stands in for the source: the
  /// effective clock is then the derived file's own 0-based one.
  bool get hasDerived => audioRenderPath != null || preChainPath != null;

  /// The file the preview and the export must actually read:
  /// the audio render when one is set (it tops the chain),
  /// else the pre-render chain's output (rendered step by
  /// step from the source span, so it embodies every step),
  /// else the source.
  String get effectiveSourcePath =>
      audioRenderPath ?? preChainPath ?? sourcePath;

  /// The clip's in-point on its EFFECTIVE source's clock: 0 for
  /// a clip with a derived file (the derived file starts at the
  /// span), else [startMs].
  int get effectiveStartMs => hasDerived ? 0 : startMs;

  /// The clip's out-point on its EFFECTIVE source's clock: the
  /// chain output's length when a chain is rendered (a
  /// speed-curve step inside it may have retimed the span;
  /// the audio render above the chain preserves its length),
  /// else the span length for a clip with only an audio
  /// render, else [endMs].
  int get effectiveEndMs => hasDerived
      ? (preChainPath != null ? preChainOutMs : durationMs)
      : endMs;

  /// The chain output as the AUDIO stage's input: the file,
  /// in-point and out-point the audio render / separate-audio
  /// flows read. Identical to the effective source while no
  /// speed-curve step is rendered; when one is, the walk stops
  /// BELOW the first curve step (its render is video-only —
  /// there is no sound in it to process), which is the stage
  /// the legacy fixed stack read as preRender ?? reversed ??
  /// source.
  ({String path, int startMs, int endMs}) get audioBase {
    String path = sourcePath;
    int start = startMs;
    int end = endMs;
    for (final PreRenderStep s in preChain) {
      if (s.kind == 'speedCurve') break;
      if (s.path != null) {
        path = s.path!;
        start = 0;
        end = s.outMs;
      }
    }
    return (path: path, startMs: start, endMs: end);
  }

  /// Maps a position on the clip's ORIGINAL source clock to the
  /// effective source's clock (identity unless a derived file
  /// stands in for the source).
  int toEffectiveMs(int originalMs) => hasDerived
      ? (originalMs - startMs).clamp(0, durationMs).toInt()
      : originalMs;

  /// The clip's span on its own source clock.
  int get durationMs => endMs - startMs;

  /// The clip's span on the EDIT clock: the EFFECTIVE span
  /// played at [speed] (the effective span, so a speed-curve
  /// render's changed duration counts). A non-positive stored
  /// speed (corrupt data) is read as normal speed rather than
  /// dividing by zero.
  int get editDurationMs {
    final double rate = speed > 0 ? speed : 1.0;
    return ((effectiveEndMs - effectiveStartMs) / rate).round();
  }

  EditClip copyWith({
    String? sourcePath,
    int? startMs,
    int? endMs,
    double? speed,
    bool? muted,
    List<PreRenderStep>? preChain,
    String? preChainSignature,
    List<GradeLayer>? gradeLayers,
    AudioSettings? audio,
    String? audioRenderPath,
    String? audioRenderKind,
    String? audioRenderSignature,
    List<AudioSeg>? audioSegs,
    List<SpeedPoint>? speedCurve,
    String? transitionAfter,
    int? transitionMs,
    String? transitionFlavour,
    String? fxKind,
    int? fxIntensity,
    String? fxFlavour,
    KfTrack? kf,
    KfTrack? fxKf,
    double? depth,
    bool clearChain = false,
    bool clearGrade = false,
    bool clearAudioRender = false,
    bool clearSpeedCurve = false,
    bool clearKf = false,
  }) {
    // A flat-speed change rescales the clip's EDIT span (the
    // span divided by the rate), and the keyframe tracks live
    // on that clock: retime them by the span's scale factor so
    // the keyframes stay on the same picture moments — unless
    // the caller passes a track (or clears them) in the same
    // call, which wins as-is.
    final double kfFactor = (speed != null &&
            speed != this.speed &&
            speed > 0 &&
            this.speed > 0)
        ? this.speed / speed
        : 1.0;
    return EditClip(
      sourcePath: sourcePath ?? this.sourcePath,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      speed: speed ?? this.speed,
      muted: muted ?? this.muted,
      // Clearing the speed curve also removes its chain step:
      // the step renders from points that no longer exist.
      preChain: clearChain
          ? const <PreRenderStep>[]
          : clearSpeedCurve
              ? <PreRenderStep>[
                  for (final PreRenderStep s
                      in preChain ?? this.preChain)
                    if (s.kind != 'speedCurve') s,
                ]
              : (preChain ?? this.preChain),
      preChainSignature: clearChain
          ? null
          : (preChainSignature ?? this.preChainSignature),
      gradeLayers:
          clearGrade ? const <GradeLayer>[] : (gradeLayers ?? this.gradeLayers),
      audio: audio ?? this.audio,
      audioRenderPath: clearAudioRender
          ? null
          : (audioRenderPath ?? this.audioRenderPath),
      audioRenderKind: clearAudioRender
          ? null
          : (audioRenderKind ?? this.audioRenderKind),
      audioRenderSignature: clearAudioRender
          ? null
          : (audioRenderSignature ?? this.audioRenderSignature),
      audioSegs: audioSegs ?? this.audioSegs,
      speedCurve: clearSpeedCurve
          ? const <SpeedPoint>[]
          : (speedCurve ?? this.speedCurve),
      transitionAfter: transitionAfter ?? this.transitionAfter,
      transitionMs: transitionMs ?? this.transitionMs,
      transitionFlavour: transitionFlavour ?? this.transitionFlavour,
      fxKind: fxKind ?? this.fxKind,
      fxIntensity: fxIntensity ?? this.fxIntensity,
      fxFlavour: fxFlavour ?? this.fxFlavour,
      kf: clearKf
          ? const KfTrack()
          : (kf ?? this.kf.retime(kfFactor)),
      fxKf: clearKf
          ? const KfTrack()
          : (fxKf ?? this.fxKf.retime(kfFactor)),
      depth: depth ?? this.depth,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'sourcePath': sourcePath,
      'startMs': startMs,
      'endMs': endMs,
      // Written only when it differs from normal speed, so older
      // files stay byte-stable and the key's absence keeps its
      // "pre-speed project" meaning.
      if (speed != 1.0) 'speed': speed,
      // Per-part mute follows the same rule: written only while
      // the clip is muted.
      if (muted) 'muted': true,
      // The pre-render chain (R7 fix round): written only while
      // the clip carries steps. The legacy single-slot keys
      // (reversedPath / speedCurvePath / preRenderPath) are no
      // longer written — fromJson still READS them and migrates
      // them into a chain, so old files load forward.
      if (preChain.isNotEmpty)
        'preChain': <Map<String, dynamic>>[
          for (final PreRenderStep s in preChain) s.toJson(),
        ],
      if (preChain.isNotEmpty && preChainSignature != null)
        'preChainSignature': preChainSignature,
      // The per-clip grade stack: written only while it
      // carries a correction (the legacy 'grade' key is no
      // longer written; fromJson still reads it).
      if (gradeLayers.isNotEmpty && !gradeLayersAreDefault(gradeLayers))
        'gradeLayers': <Map<String, dynamic>>[
          for (final GradeLayer l in gradeLayers) l.toJson(),
        ],
      // The speed curve points: written only while the clip
      // carries a curve (the render lives in the chain above).
      if (speedCurve.isNotEmpty)
        'speedCurve': <Map<String, dynamic>>[
          for (final SpeedPoint p in speedCurve) p.toJson(),
        ],
      // The transition after this clip: written only while a
      // real transition is set (duration only when non-default).
      if (transitionAfter != 'none') 'transitionAfter': transitionAfter,
      if (transitionAfter != 'none' && transitionMs != 500)
        'transitionMs': transitionMs,
      if (transitionAfter != 'none' && transitionFlavour != 'both')
        'transitionFlavour': transitionFlavour,
      if (fxKind != 'none') 'fxKind': fxKind,
      if (fxKind != 'none' && fxIntensity != 50)
        'fxIntensity': fxIntensity,
      if (fxKind != 'none' && fxFlavour != 'both')
        'fxFlavour': fxFlavour,
      // The Batch-2 keyframe tracks: written only while they
      // carry points, so untouched clips keep their old shape.
      if (kf.isNotEmpty) 'kf': kf.toJson(),
      if (fxKf.isNotEmpty) 'fxKf': fxKf.toJson(),
      // The camera depth: written only while non-default.
      if (depth != 1.0) 'depth': depth,
    }..addAll(audioJsonExtras());
  }

  /// The audio keys, written only while non-default (the
  /// settings via [AudioSettings.writeTo], the render keys only
  /// while a render is stored).
  Map<String, dynamic> audioJsonExtras() {
    final Map<String, dynamic> m = <String, dynamic>{};
    audio.writeTo(m);
    // The A1 segmentation: written only while the clip carries
    // boundaries, so untouched clips keep their old shape.
    if (audioSegs.isNotEmpty) {
      m['audioSegs'] = <Map<String, dynamic>>[
        for (final AudioSeg s in audioSegs)
          <String, dynamic>{
            'e': s.endMs,
            if (s.muted) 'm': true,
          },
      ];
    }
    if (audioRenderPath != null) {
      m['audioRenderPath'] = audioRenderPath;
      if (audioRenderKind != null) m['audioRenderKind'] = audioRenderKind;
      if (audioRenderSignature != null) {
        m['audioRenderSignature'] = audioRenderSignature;
      }
    }
    return m;
  }
}

/// One clip on an extra track (V2 overlay video, A2 extra audio):
/// a window of a source file placed at an absolute position on the
/// EDIT timeline. [startOffsetMs] is where the clip begins on the
/// edit's clock; it plays the source range starting at [sourceInMs]
/// for [durationMs]. Unlike V1 clips these tracks may have gaps
/// (and overlaps are the user's business — later clips win the
/// preview). Both kinds export: audio tracks mix in through the
/// Media3 composition, overlay videos through the native
/// composite pass after the main export (see the editor).
class OverlayClip {
  const OverlayClip({
    required this.sourcePath,
    required this.startOffsetMs,
    required this.durationMs,
    required this.sourceInMs,
    this.muted = false,
    this.audio = const AudioSettings(),
    this.audioRenderPath,
    this.audioRenderKind,
    this.audioRenderSignature,
    this.keyColorArgb,
    this.keyTolerance = 50,
    this.kf = const KfTrack(),
    this.gx,
    this.gy,
    this.gw,
    this.rotationDeg = 0,
    this.opacity = 1.0,
    this.blendMode = 'normal',
    this.blur = 0,
    this.maskKind,
    this.maskAngleDeg = 0,
    this.maskFeather = 0.15,
    this.maskPos = 0.5,
    this.maskInvert = false,
    this.paintMaskPath,
    this.brushStrokes,
    this.alphaMaskPath,
    this.outlineColorArgb,
    this.outlineWidth = 0.35,
    this.outlineOpacity = 1.0,
    this.outlineGlow = false,
    this.nullId,
    this.depth = 1.0,
  });

  factory OverlayClip.fromJson(Map<String, dynamic> json) {
    return OverlayClip(
      sourcePath: json['sourcePath'] as String? ?? '',
      startOffsetMs: (json['startOffsetMs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      sourceInMs: (json['sourceInMs'] as num?)?.toInt() ?? 0,
      // Projects saved before per-part mute existed have no
      // 'muted' key: the entry plays with sound.
      muted: json['muted'] as bool? ?? false,
      audio: AudioSettings.fromJson(json),
      audioRenderPath: json['audioRenderPath'] as String?,
      audioRenderKind: json['audioRenderKind'] as String?,
      audioRenderSignature: json['audioRenderSignature'] as String?,
      // Projects saved before Chroma Key existed have no key:
      // the entry is not keyed.
      keyColorArgb: (json['keyColorArgb'] as num?)?.toInt(),
      keyTolerance: (json['keyTolerance'] as num?)?.toInt() ?? 50,
      kf: KfTrack.fromJson(json['kf']),
      // Projects saved before Phase C geometry have none of
      // these keys: the entry keeps the legacy 35% PiP inset.
      gx: (json['gx'] as num?)?.toDouble(),
      gy: (json['gy'] as num?)?.toDouble(),
      gw: (json['gw'] as num?)?.toDouble(),
      rotationDeg: (json['rotationDeg'] as num?)?.toDouble() ?? 0,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
      blendMode: json['blendMode'] as String? ?? 'normal',
      blur: (json['blur'] as num?)?.toInt() ?? 0,
      maskKind: json['maskKind'] as String?,
      maskAngleDeg: (json['maskAngleDeg'] as num?)?.toDouble() ?? 0,
      maskFeather: (json['maskFeather'] as num?)?.toDouble() ?? 0.15,
      maskPos: (json['maskPos'] as num?)?.toDouble() ?? 0.5,
      maskInvert: json['maskInvert'] as bool? ?? false,
      paintMaskPath: json['paintMaskPath'] as String?,
      brushStrokes: json['brushStrokes'] as String?,
      // Projects saved before the transparent cutout existed
      // have no key: the entry is not alpha-masked.
      alphaMaskPath: json['alphaMaskPath'] as String?,
      // Projects saved before the outline existed have no
      // colour key: no outline.
      outlineColorArgb: (json['outlineColorArgb'] as num?)?.toInt(),
      outlineWidth: (json['outlineWidth'] as num?)?.toDouble() ?? 0.35,
      outlineOpacity: (json['outlineOpacity'] as num?)?.toDouble() ?? 1.0,
      outlineGlow: json['outlineGlow'] as bool? ?? false,
      // Projects saved before Nulls existed have no key: the
      // entry is not linked to a null.
      nullId: json['nullId'] as String?,
      // Projects saved before the Camera round have no key:
      // depth 1.0 — the camera moves the entry like the frame.
      depth: ((json['depth'] as num?)?.toDouble() ?? 1.0)
          .clamp(0.2, 2.0)
          .toDouble(),
    );
  }

  final String sourcePath;

  /// Where the clip starts on the edit timeline (edit clock).
  final int startOffsetMs;

  /// How long the clip plays on the edit timeline.
  final int durationMs;

  /// Where playback starts inside the source file.
  final int sourceInMs;

  /// Per-part mute: true silences THIS entry only — an extra
  /// AUDIO track's entry is silent in the preview during its
  /// window and skipped in the export (the surrounding gaps
  /// keep its timing). The track's own mute still overrides the
  /// whole track; the two compose — either one silences. On a
  /// VIDEO track the flag is carried but ignored: overlay video
  /// carries no audio in the preview or in exports.
  final bool muted;

  /// This entry's audio settings (Audio tab) — same model as
  /// [EditClip.audio]. On a VIDEO track they are carried but
  /// ignored, like [muted]: overlay video carries no audio.
  final AudioSettings audio;

  /// The audio-only derived file baking [audio] (native
  /// `processAudio` pass), when rendered. The export's audio
  /// sequence builder reads this entry's audio from it, and the
  /// preview swaps the entry player's source to it.
  /// [audioRenderKind] is 'custom' or 'voice'.
  final String? audioRenderPath;
  final String? audioRenderKind;
  final String? audioRenderSignature;

  bool get hasAudioRender => audioRenderPath != null;

  bool audioRenderDirty(bool normalizeAudio) =>
      hasAudioRender &&
      audioRenderSignature != audioRenderKey(normalizeAudio);

  bool get audioUnrendered => !audio.isDefault && !hasAudioRender;

  String audioRenderKey(bool normalizeAudio) =>
      '${audio.signature}|norm=$normalizeAudio';

  /// The chroma key colour (ARGB) keyed out of this entry's
  /// frames in the export's composite pass, or null when keying
  /// is off. [keyTolerance] 0..100 widens the colour-distance
  /// band that fades to transparent (a soft edge, mirroring
  /// video_tools_4.py's chromakey similarity/blend pair).
  final int? keyColorArgb;
  final int keyTolerance;

  /// Keyframes (Phase A): driven channels replace the base
  /// values at evaluation time — 'x'/'y'/'scale'/'rot' the
  /// geometry (Phase C fields), 'opacity' the opacity,
  /// 'blend' the blend-strength ramp (Phase C), 'mask' the
  /// mask-edge position (Phase C).
  final KfTrack kf;

  /// Authored geometry (Curves & Time, Phase C): the overlay's
  /// centre as fractions of the frame ([gx], [gy]) and its
  /// width as a fraction of the frame width ([gw]); the height
  /// follows the source's aspect. All three are null together
  /// for legacy entries, which keep the fixed 35% PiP inset —
  /// the moment the user drags/scales the overlay (or a panel
  /// sets them) the entry carries free geometry, up to the
  /// full frame. [rotationDeg] rotates the quad, [opacity] is
  /// its base opacity 0..1.
  final double? gx;
  final double? gy;
  final double? gw;
  final double rotationDeg;
  final double opacity;

  bool get hasGeometry => gx != null && gy != null && gw != null;

  /// The blend mode the composite pass mixes this overlay into
  /// the base with: 'normal', 'overlay', 'darken', 'lighten',
  /// 'screen' or 'multiply'. The keyframe 'blend' channel is
  /// the mode's strength 0..1 (the R5 splice ramp).
  final String blendMode;

  /// Per-overlay blur 0..100 (Phase C): the composite pass
  /// blurs THIS overlay's texture before drawing it — the
  /// face-cover blur of R8 scopes to the overlay only.
  final int blur;

  /// The per-overlay mask (Phase C): [maskKind] is null (no
  /// mask), 'linear', 'mirror', 'rect' or 'oval'. [maskAngleDeg]
  /// rotates the linear/mirror edge, [maskFeather] 0..1 softens
  /// it, [maskPos] 0..1 is the edge position the 'mask'
  /// keyframe channel drives, [maskInvert] flips the kept side.
  final String? maskKind;
  final double maskAngleDeg;
  final double maskFeather;
  final double maskPos;
  final bool maskInvert;

  /// The brush cutout (Phase D): [brushStrokes] is the painted
  /// strokes as a JSON string (kept so the painting can be
  /// re-edited), and [paintMaskPath] is the rasterized
  /// white-on-black PNG the composite pass samples as this
  /// overlay's alpha mask (white = keep). The mask is STATIC
  /// per clip — it does not track motion (tracked brush waits
  /// for the Round 4 models; the panel says so).
  final String? paintMaskPath;
  final String? brushStrokes;

  /// The transparent cutout (Batch-2): a grayscale MASK VIDEO
  /// (white = subject) rendered frame-synced with this entry's
  /// colour source by the Finder cutout's alpha pass — the
  /// pair the Cutout panel's "add as overlay copy" flow
  /// creates. The export's composite pass samples the mask
  /// alongside the colour frames and keeps only the subject,
  /// so the entry composites with real transparency over
  /// whatever sits under it. Null = no per-frame mask. (The
  /// stage preview cannot sample a second video per frame, so
  /// it shows the entry unmasked; the panel says so.)
  final String? alphaMaskPath;

  /// The cutout outline (Batch-2 Phase B): a coloured band
  /// drawn in the export's composite pass just OUTSIDE this
  /// entry's cut-out subject, derived per frame from the SAME
  /// alpha source that cuts the subject out — the per-frame
  /// mask video ([alphaMaskPath]) or the painted mask
  /// ([paintMaskPath]). [outlineColorArgb] is the band colour
  /// (ARGB); null = no outline. [outlineWidth] 0..1 scales the
  /// band's thickness, [outlineOpacity] 0..1 its strength, and
  /// [outlineGlow] softens the band into a blurred glow
  /// instead of a hard edge. Export-only: the stage preview
  /// shows the overlay without the outline, like the cutout
  /// itself (the panel says so).
  final int? outlineColorArgb;
  final double outlineWidth;
  final double outlineOpacity;
  final bool outlineGlow;

  /// The id of the [NullLayer] this entry is linked to (the
  /// Nulls round), or null when unlinked. A link is by stable
  /// id only — deleting the null unlinks the entry, and a
  /// stale id (the null is gone) simply means "no parent".
  final String? nullId;

  /// The camera depth (the Camera round): how strongly the
  /// project camera's move applies to this entry — 1.0 moves
  /// with the frame, higher drifts further (foreground),
  /// lower stays nearer the screen (background). Range
  /// 0.2–2.0, clamped on load.
  final double depth;

  bool get hasOutline =>
      outlineColorArgb != null &&
      (alphaMaskPath != null || paintMaskPath != null);

  /// The file the preview/export read this entry's audio from.
  String get effectiveAudioPath => audioRenderPath ?? sourcePath;

  /// Where the clip ends on the edit timeline (exclusive).
  int get endOffsetMs => startOffsetMs + durationMs;

  OverlayClip copyWith({
    String? sourcePath,
    int? startOffsetMs,
    int? durationMs,
    int? sourceInMs,
    bool? muted,
    AudioSettings? audio,
    String? audioRenderPath,
    String? audioRenderKind,
    String? audioRenderSignature,
    bool clearAudioRender = false,
    int? keyColorArgb,
    int? keyTolerance,
    bool clearKey = false,
    KfTrack? kf,
    double? gx,
    double? gy,
    double? gw,
    double? rotationDeg,
    double? opacity,
    String? blendMode,
    int? blur,
    String? maskKind,
    double? maskAngleDeg,
    double? maskFeather,
    double? maskPos,
    bool? maskInvert,
    bool clearGeometry = false,
    bool clearMask = false,
    String? paintMaskPath,
    String? brushStrokes,
    bool clearPaint = false,
    String? alphaMaskPath,
    bool clearAlphaMask = false,
    int? outlineColorArgb,
    double? outlineWidth,
    double? outlineOpacity,
    bool? outlineGlow,
    bool clearOutline = false,
    String? nullId,
    bool clearNull = false,
    double? depth,
  }) {
    return OverlayClip(
      sourcePath: sourcePath ?? this.sourcePath,
      startOffsetMs: startOffsetMs ?? this.startOffsetMs,
      durationMs: durationMs ?? this.durationMs,
      sourceInMs: sourceInMs ?? this.sourceInMs,
      muted: muted ?? this.muted,
      audio: audio ?? this.audio,
      audioRenderPath: clearAudioRender
          ? null
          : (audioRenderPath ?? this.audioRenderPath),
      audioRenderKind: clearAudioRender
          ? null
          : (audioRenderKind ?? this.audioRenderKind),
      audioRenderSignature: clearAudioRender
          ? null
          : (audioRenderSignature ?? this.audioRenderSignature),
      keyColorArgb: clearKey ? null : (keyColorArgb ?? this.keyColorArgb),
      keyTolerance: keyTolerance ?? this.keyTolerance,
      kf: kf ?? this.kf,
      gx: clearGeometry ? null : (gx ?? this.gx),
      gy: clearGeometry ? null : (gy ?? this.gy),
      gw: clearGeometry ? null : (gw ?? this.gw),
      rotationDeg: rotationDeg ?? this.rotationDeg,
      opacity: opacity ?? this.opacity,
      blendMode: blendMode ?? this.blendMode,
      blur: blur ?? this.blur,
      maskKind: clearMask ? null : (maskKind ?? this.maskKind),
      maskAngleDeg: maskAngleDeg ?? this.maskAngleDeg,
      maskFeather: maskFeather ?? this.maskFeather,
      maskPos: maskPos ?? this.maskPos,
      maskInvert: maskInvert ?? this.maskInvert,
      paintMaskPath: clearPaint ? null : (paintMaskPath ?? this.paintMaskPath),
      brushStrokes: clearPaint ? null : (brushStrokes ?? this.brushStrokes),
      alphaMaskPath:
          clearAlphaMask ? null : (alphaMaskPath ?? this.alphaMaskPath),
      outlineColorArgb: clearOutline
          ? null
          : (outlineColorArgb ?? this.outlineColorArgb),
      outlineWidth: outlineWidth ?? this.outlineWidth,
      outlineOpacity: outlineOpacity ?? this.outlineOpacity,
      outlineGlow: outlineGlow ?? this.outlineGlow,
      nullId: clearNull ? null : (nullId ?? this.nullId),
      depth: depth ?? this.depth,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'sourcePath': sourcePath,
      'startOffsetMs': startOffsetMs,
      'durationMs': durationMs,
      'sourceInMs': sourceInMs,
      // Written only while the entry is muted, like EditClip's.
      if (muted) 'muted': true,
      // The chroma key is written only while keying is on.
      if (keyColorArgb != null) 'keyColorArgb': keyColorArgb,
      if (keyColorArgb != null && keyTolerance != 50)
        'keyTolerance': keyTolerance,
      if (kf.isNotEmpty) 'kf': kf.toJson(),
      // Phase C geometry/blend/mask: written only while
      // non-default, so legacy entries keep their old shape.
      if (gx != null) 'gx': gx,
      if (gy != null) 'gy': gy,
      if (gw != null) 'gw': gw,
      if (rotationDeg != 0) 'rotationDeg': rotationDeg,
      if (opacity != 1.0) 'opacity': opacity,
      if (blendMode != 'normal') 'blendMode': blendMode,
      if (blur != 0) 'blur': blur,
      if (maskKind != null) 'maskKind': maskKind,
      if (maskKind != null && maskAngleDeg != 0)
        'maskAngleDeg': maskAngleDeg,
      if (maskKind != null && maskFeather != 0.15)
        'maskFeather': maskFeather,
      if (maskKind != null && maskPos != 0.5) 'maskPos': maskPos,
      if (maskKind != null && maskInvert) 'maskInvert': true,
      if (paintMaskPath != null) 'paintMaskPath': paintMaskPath,
      if (brushStrokes != null) 'brushStrokes': brushStrokes,
      if (alphaMaskPath != null) 'alphaMaskPath': alphaMaskPath,
      // The outline is written only while one is set, and
      // its tuning only while non-default.
      if (outlineColorArgb != null) 'outlineColorArgb': outlineColorArgb,
      if (outlineColorArgb != null && outlineWidth != 0.35)
        'outlineWidth': outlineWidth,
      if (outlineColorArgb != null && outlineOpacity != 1.0)
        'outlineOpacity': outlineOpacity,
      if (outlineColorArgb != null && outlineGlow) 'outlineGlow': true,
      // The null link is written only while linked.
      if (nullId != null) 'nullId': nullId,
      // The camera depth: written only while non-default.
      if (depth != 1.0) 'depth': depth,
    }..addAll(_audioJsonExtras());
  }

  Map<String, dynamic> _audioJsonExtras() {
    final Map<String, dynamic> m = <String, dynamic>{};
    audio.writeTo(m);
    if (audioRenderPath != null) {
      m['audioRenderPath'] = audioRenderPath;
      if (audioRenderKind != null) m['audioRenderKind'] = audioRenderKind;
      if (audioRenderSignature != null) {
        m['audioRenderSignature'] = audioRenderSignature;
      }
    }
    return m;
  }
}

/// The entrance/exit animation presets the Animation tool
/// offers, ported from animation_tools.py's entrance styles
/// (fade / slide_up and family) onto the bounded preset list
/// the app ships. 'none' is the absence of animation.
const List<String> kAnimPresets = <String>[
  'none', 'fadeIn', 'slideUp', 'slideDown', 'slideLeft',
  'slideRight', 'scaleIn', 'spinIn', 'bounce', 'fadeOut',
];

/// One overlay's animation: a [preset] from [kAnimPresets]
/// played over [durationMs] at the START of the overlay's
/// window (at the END for fadeOut). The duration is bounded to
/// the window when evaluated. The default (preset 'none') is
/// written to JSON only while a real preset is set.
class AnimSpec {
  const AnimSpec({this.preset = 'none', this.durationMs = 600});

  factory AnimSpec.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AnimSpec();
    final String preset = json['preset'] as String? ?? 'none';
    return AnimSpec(
      preset: kAnimPresets.contains(preset) ? preset : 'none',
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 600,
    );
  }

  final String preset;
  final int durationMs;

  bool get isNone => preset == 'none';

  AnimSpec copyWith({String? preset, int? durationMs}) {
    return AnimSpec(
      preset: preset ?? this.preset,
      durationMs: durationMs ?? this.durationMs,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{'preset': preset, 'durationMs': durationMs};
  }
}

/// The evaluated effect of an [AnimSpec] at one instant: an
/// opacity multiplier, a centre offset in FRAME fractions, a
/// scale multiplier and a rotation offset in degrees. The
/// preview, the GL composite pass and the Media3 text stepper
/// all evaluate the SAME spec (this function is the Dart copy;
/// NativeMedia.kt and MobileVideoProPlugin.kt carry mirrors —
/// keep the three in step).
class AnimFrame {
  const AnimFrame({
    this.opacityMul = 1,
    this.dx = 0,
    this.dy = 0,
    this.scaleMul = 1,
    this.rotationDegAdd = 0,
  });

  final double opacityMul;
  final double dx;
  final double dy;
  final double scaleMul;
  final double rotationDegAdd;
}

/// animation_tools.py's ease_out: 1 − (1−t)³, t clamped.
double _animEaseOut(double t) {
  final double c = t.clamp(0.0, 1.0).toDouble();
  return 1 - (1 - c) * (1 - c) * (1 - c);
}

/// The standard easeOutBounce curve (four parabolic segments).
double _animEaseOutBounce(double t) {
  final double x = t.clamp(0.0, 1.0).toDouble();
  const double n1 = 7.5625;
  const double d1 = 2.75;
  if (x < 1 / d1) return n1 * x * x;
  if (x < 2 / d1) {
    final double u = x - 1.5 / d1;
    return n1 * u * u + 0.75;
  }
  if (x < 2.5 / d1) {
    final double u = x - 2.25 / d1;
    return n1 * u * u + 0.9375;
  }
  final double u = x - 2.625 / d1;
  return n1 * u * u + 0.984375;
}

/// Evaluates [anim] at EDIT time [tMs] for an overlay whose
/// window is [startMs, endMs). Entrances ramp over the first
/// durationMs of the window; fadeOut ramps over the LAST
/// durationMs. Outside the ramp the identity frame holds.
AnimFrame evaluateAnim(AnimSpec anim, int tMs, int startMs, int endMs) {
  if (anim.isNone || anim.durationMs <= 0 || endMs <= startMs) {
    return const AnimFrame();
  }
  final int window = endMs - startMs;
  final int dur = anim.durationMs < window ? anim.durationMs : window;
  if (anim.preset == 'fadeOut') {
    final double raw = (endMs - tMs) / dur;
    return AnimFrame(opacityMul: _animEaseOut(raw));
  }
  final double raw = (tMs - startMs) / dur;
  final double e = _animEaseOut(raw);
  switch (anim.preset) {
    case 'fadeIn':
      return AnimFrame(opacityMul: e);
    case 'slideUp':
      return AnimFrame(dy: (1 - e) * 0.25);
    case 'slideDown':
      return AnimFrame(dy: -(1 - e) * 0.25);
    case 'slideLeft':
      return AnimFrame(dx: (1 - e) * 0.25);
    case 'slideRight':
      return AnimFrame(dx: -(1 - e) * 0.25);
    case 'scaleIn':
      return AnimFrame(scaleMul: 0.5 + 0.5 * e);
    case 'spinIn':
      return AnimFrame(
        rotationDegAdd: (1 - e) * 180,
        scaleMul: 0.6 + 0.4 * e,
      );
    case 'bounce':
      return AnimFrame(scaleMul: 0.3 + 0.7 * _animEaseOutBounce(raw));
    default:
      return const AnimFrame();
  }
}

/// The keyframe easings (Curves & Time round, Phase A). The
/// name is stored on the keyframe the segment ENDS at: the
/// segment from the previous keyframe into this one is eased
/// by this point's easing. Mirrored in NativeMedia.kt
/// (kfEase) — keep the two in step.
const List<String> kKfEasings = <String>[
  'linear',
  'easeIn',
  'easeOut',
  'easeInOut',
  'cubicIn',
  'cubicOut',
];

/// Keyframe channel names. 'x' / 'y' are centre fractions of
/// the frame; 'scale' is a width fraction of the frame for
/// overlays and a multiplier on the font size for texts;
/// 'rot' is degrees clockwise; 'opacity' is 0..1; 'blend' is
/// the blend-strength ramp 0..1 (Phase C); 'mask' is the
/// mask-edge position -1..1 (Phase C). A keyframe stores
/// ABSOLUTE channel values (the CapCut model): where a
/// channel is driven, its keyframed value replaces the
/// item's base field.
const List<String> kKfChannels = <String>[
  'x',
  'y',
  'scale',
  'rot',
  'opacity',
  'blend',
  'mask',
];

/// Applies a keyframe easing to segment progress [t] (0..1).
double kfEase(String easing, double t) =>
    BezierEasing.parse(easing).transform(t);

/// One keyframe: the channel values an item takes at [tMs]
/// (milliseconds into the item's own window). [easing] eases
/// the segment from the previous keyframe INTO this one.
/// Channels absent from [v] are not driven by this point.
class KfPoint {
  const KfPoint({
    required this.tMs,
    this.easing = 'linear',
    this.v = const <String, double>{},
  });

  final int tMs;
  final String easing;
  final Map<String, double> v;

  factory KfPoint.fromJson(Map<String, dynamic> json) {
    final Map<String, double> values = <String, double>{};
    final dynamic rawV = json['v'];
    if (rawV is Map) {
      for (final MapEntry<dynamic, dynamic> e in rawV.entries) {
        if (e.value is num) values['${e.key}'] = (e.value as num).toDouble();
      }
    }
    return KfPoint(
      tMs: (json['t'] as num?)?.toInt() ?? 0,
      easing: json['e'] as String? ?? 'linear',
      v: values,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      't': tMs,
      if (easing != 'linear') 'e': easing,
      'v': <String, dynamic>{
        for (final MapEntry<String, double> e in v.entries) e.key: e.value,
      },
    };
  }

  KfPoint copyWith({int? tMs, String? easing, Map<String, double>? v}) {
    return KfPoint(
      tMs: tMs ?? this.tMs,
      easing: easing ?? this.easing,
      v: v ?? this.v,
    );
  }
}

/// All of an item's keyframes: points sorted by tMs, at most
/// one point per tMs. Evaluation holds the first/last driven
/// value outside the driven range and interpolates between
/// neighbouring points with the later point's easing.
class KfTrack {
  const KfTrack([this.points = const <KfPoint>[]]);

  final List<KfPoint> points;

  bool get isEmpty => points.isEmpty;
  bool get isNotEmpty => points.isNotEmpty;

  factory KfTrack.fromJson(dynamic raw) {
    if (raw is! List) return const KfTrack();
    final List<KfPoint> parsed = <KfPoint>[
      for (final dynamic e in raw)
        if (e is Map<String, dynamic>) KfPoint.fromJson(e),
    ];
    parsed.sort((KfPoint a, KfPoint b) => a.tMs.compareTo(b.tMs));
    return KfTrack(parsed);
  }

  List<Map<String, dynamic>> toJson() {
    return <Map<String, dynamic>>[
      for (final KfPoint p in points) p.toJson(),
    ];
  }

  /// The point exactly at [localMs], if one exists.
  KfPoint? pointAt(int localMs) {
    for (final KfPoint p in points) {
      if (p.tMs == localMs) return p;
    }
    return null;
  }

  /// The interpolated value of [channel] at [localMs], or
  /// null when no keyframe drives that channel.
  double? value(String channel, int localMs) {
    KfPoint? prev;
    KfPoint? next;
    for (final KfPoint p in points) {
      if (!p.v.containsKey(channel)) continue;
      if (p.tMs <= localMs) prev = p;
      if (p.tMs >= localMs && next == null) next = p;
    }
    if (prev == null && next == null) return null;
    if (prev == null) return next!.v[channel];
    if (next == null || next.tMs == prev.tMs) return prev.v[channel];
    final double span = (next.tMs - prev.tMs).toDouble();
    final double progress = span <= 0 ? 1 : (localMs - prev.tMs) / span;
    final double eased = kfEase(next.easing, progress);
    final double a = prev.v[channel]!;
    final double b = next.v[channel]!;
    return a + (b - a) * eased;
  }

  /// True when at least one point carries [channel] — the
  /// channel is driven by this track, so [value] can return
  /// a number for it (a channel no point carries is exactly
  /// the one [value] reports as null).
  bool drives(String channel) {
    for (final KfPoint p in points) {
      if (p.v.containsKey(channel)) return true;
    }
    return false;
  }

  /// Every driven channel's value at [localMs].
  Map<String, double> frameAt(int localMs) {
    final Map<String, double> out = <String, double>{};
    for (final String channel in kKfChannels) {
      final double? v = value(channel, localMs);
      if (v != null) out[channel] = v;
    }
    return out;
  }

  /// Inserts or replaces the point at [point]'s tMs, keeping
  /// the list sorted.
  KfTrack upsert(KfPoint point) {
    final List<KfPoint> next = <KfPoint>[
      for (final KfPoint p in points)
        if (p.tMs != point.tMs) p,
      point,
    ];
    next.sort((KfPoint a, KfPoint b) => a.tMs.compareTo(b.tMs));
    return KfTrack(next);
  }

  /// Nearest point within [tolMs] of [localMs] — seeks land
  /// ~100ms off, so diamond/slider/graph editing snaps to
  /// the existing keyframe instead of spawning a duplicate.
  KfPoint? nearestWithin(int localMs, [int tolMs = 150]) {
    KfPoint? best;
    for (final KfPoint p in points) {
      if ((p.tMs - localMs).abs() <= tolMs &&
          (best == null ||
              (p.tMs - localMs).abs() < (best.tMs - localMs).abs())) {
        best = p;
      }
    }
    return best;
  }

  KfTrack removeAt(int tMs) {
    return KfTrack(<KfPoint>[
      for (final KfPoint p in points)
        if (p.tMs != tMs) p,
    ]);
  }

  KfTrack withEasing(int tMs, String easing) {
    return KfTrack(<KfPoint>[
      for (final KfPoint p in points)
        p.tMs == tMs ? p.copyWith(easing: easing) : p,
    ]);
  }

  /// Every point's tMs multiplied by [factor] (rounded): the
  /// retime a track on a clip's EDIT clock needs when the
  /// clip's flat speed changes — the edit span scales by the
  /// inverse of the rate, so the points scale with it and the
  /// keyframes stay locked to the same picture moments.
  KfTrack retime(double factor) {
    if (points.isEmpty || factor == 1.0) return this;
    return KfTrack(<KfPoint>[
      for (final KfPoint p in points)
        p.copyWith(tMs: (p.tMs * factor).round()),
    ]);
  }
}

/// A null object (the Nulls round): a layer-stack entry with
/// NO media of its own — an invisible controller whose
/// keyframed transform (the same [KfTrack] channels, on the
/// EDIT clock — a null spans the whole edit) linked children
/// inherit. Children (video overlay entries, image overlays,
/// texts) store the null's [id] in their own nullId field —
/// a reference by stable id, never positional. The
/// composition (the parent's transform applied over the
/// child's own) is evaluated identically by the stage preview
/// and by the export — the export bakes it into the child's
/// keyframe track, so the native pass needs no new concept.
/// A null's BASE frame is the identity — centre (0.5, 0.5),
/// scale 1.0 (a multiplier), no rotation — and children
/// inherit the DELTA from that rest frame, pivoting on the
/// null's rest centre (see _nullParentXform in main.dart).
/// Deleting a null unlinks its children; it never deletes
/// them. Nulls cannot nest: a null is never itself a child.
class NullLayer {
  const NullLayer({
    required this.id,
    required this.name,
    this.kf = const KfTrack(),
  });

  factory NullLayer.fromJson(Map<String, dynamic> json) {
    return NullLayer(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Null',
      kf: KfTrack.fromJson(json['kf']),
    );
  }

  final String id;
  final String name;

  /// The null's transform keyframes, on the EDIT clock (point
  /// times are edit milliseconds, not window-local).
  final KfTrack kf;

  NullLayer copyWith({String? name, KfTrack? kf}) {
    return NullLayer(
      id: id,
      name: name ?? this.name,
      kf: kf ?? this.kf,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      if (kf.isNotEmpty) 'kf': kf.toJson(),
    };
  }
}

/// The project camera (the Camera round): a 2D camera over
/// the whole edit — pan (x/y), zoom (scale) and rotation,
/// keyframed on the EDIT clock with the same [KfTrack]
/// channels, from the same rest frame as a null
/// (kParentRestFrame in main.dart). It is a FLAT camera: no
/// perspective, no true 3D. Each layer's own depth factor
/// weights how strongly the camera's move applies to it,
/// which is what makes foreground layers drift further than
/// background ones (parallax). [enabled] is the panel's
/// switch; a camera with no keyframes moves nothing.
class CameraSpec {
  const CameraSpec({this.enabled = false, this.kf = const KfTrack()});

  factory CameraSpec.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const CameraSpec();
    return CameraSpec(
      enabled: json['enabled'] as bool? ?? false,
      kf: KfTrack.fromJson(json['kf']),
    );
  }

  final bool enabled;

  /// The camera's keyframes, on the EDIT clock.
  final KfTrack kf;

  bool get isDefault => !enabled && kf.isEmpty;

  CameraSpec copyWith({bool? enabled, KfTrack? kf}) {
    return CameraSpec(
      enabled: enabled ?? this.enabled,
      kf: kf ?? this.kf,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (enabled) 'enabled': true,
      if (kf.isNotEmpty) 'kf': kf.toJson(),
    };
  }
}

/// A vector layer in the VIDEO editor (Phase 3 of the
/// Nulls/Camera round): a shape (rect / rounded rect /
/// ellipse / line / triangle / star / polygon) or a pen path,
/// drawn ONCE into a PNG at the project resolution and then
/// composited through the image-overlay path — its render
/// twin is the [ImageOverlay] whose id is [overlayId] (the
/// twin's own shapeId points back here). Everything after the
/// draw — placement, keyframes, null links, camera depth,
/// opacity, animation — is the twin's, exactly like any image
/// overlay. This entry carries only the DRAWING: geometry,
/// fill, stroke. The drawing is fixed once drawn; it does
/// not bend or redraw per keyframe (the panel says so).
///
/// Coordinates: shape geometry lives in a box of
/// [sizeFracW] x [sizeFracH] (frame fractions) centred on the
/// frame centre; pen points are absolute frame fractions,
/// with per-point curve handles as flat
/// [inX, inY, outX, outY] offsets in frame fractions (the
/// Photo Editor pen's model). [pngVersion] bumps on every
/// redraw so the twin's PNG filename changes with the
/// drawing (the preview's path-keyed image cache can never
/// serve a stale drawing).
class ShapeLayer {
  const ShapeLayer({
    required this.id,
    required this.kind,
    required this.overlayId,
    this.shapeKind = 'rect',
    this.fillArgb,
    this.strokeArgb,
    this.strokeWidthFrac = 0.012,
    this.cornerRadiusFrac = 0.0,
    this.shapeSides = 5,
    this.sizeFracW = 0.45,
    this.sizeFracH = 0.3,
    this.pathPoints = const <double>[],
    this.pathHandles = const <double>[],
    this.pathClosed = false,
    this.pngVersion = 1,
  });

  factory ShapeLayer.fromJson(Map<String, dynamic> json) {
    List<double> doubles(dynamic raw) {
      if (raw is! List) return const <double>[];
      return <double>[
        for (final dynamic e in raw) (e as num).toDouble(),
      ];
    }

    return ShapeLayer(
      id: json['id'] as String? ?? '',
      kind: json['kind'] as String? ?? 'shape',
      overlayId: json['overlayId'] as String? ?? '',
      shapeKind: json['shape'] as String? ?? 'rect',
      fillArgb: (json['fill'] as num?)?.toInt(),
      strokeArgb: (json['stroke'] as num?)?.toInt(),
      strokeWidthFrac:
          ((json['strokeW'] as num?)?.toDouble() ?? 0.012)
              .clamp(0.0, 0.2)
              .toDouble(),
      cornerRadiusFrac:
          ((json['cornerR'] as num?)?.toDouble() ?? 0.0)
              .clamp(0.0, 0.5)
              .toDouble(),
      shapeSides: ((json['sides'] as num?)?.toInt() ?? 5)
          .clamp(3, 12)
          .toInt(),
      sizeFracW: ((json['w'] as num?)?.toDouble() ?? 0.45)
          .clamp(0.02, 1.0)
          .toDouble(),
      sizeFracH: ((json['h'] as num?)?.toDouble() ?? 0.3)
          .clamp(0.02, 1.0)
          .toDouble(),
      pathPoints: doubles(json['path']),
      pathHandles: doubles(json['pathH']),
      pathClosed: json['closed'] as bool? ?? false,
      pngVersion: (json['pngV'] as num?)?.toInt() ?? 1,
    );
  }

  final String id;

  /// 'shape' or 'pen'.
  final String kind;

  /// The render twin's [ImageOverlay.id].
  final String overlayId;

  /// For kind 'shape': rect / rrect / ellipse / line /
  /// triangle / star / polygon.
  final String shapeKind;

  /// Fill colour (ARGB); null = no fill.
  final int? fillArgb;

  /// Stroke colour (ARGB); null = no stroke.
  final int? strokeArgb;

  /// Stroke width as a fraction of the frame width.
  final double strokeWidthFrac;

  /// Rounded-rect corner radius, fraction of the frame width.
  final double cornerRadiusFrac;

  /// Star points / polygon sides.
  final int shapeSides;

  /// The shape box size, frame fractions.
  final double sizeFracW;
  final double sizeFracH;

  /// Pen anchors: flat [x, y] frame fractions.
  final List<double> pathPoints;

  /// Pen handles: flat [inX, inY, outX, outY] per anchor,
  /// offsets in frame fractions; all-zero = straight segment.
  final List<double> pathHandles;

  /// Pen: true joins the last anchor back to the first (and
  /// lets the fill apply).
  final bool pathClosed;

  /// Bumped on every redraw; part of the twin's PNG filename.
  final int pngVersion;

  bool get isPen => kind == 'pen';

  ShapeLayer copyWith({
    String? shapeKind,
    int? fillArgb,
    bool clearFill = false,
    int? strokeArgb,
    bool clearStroke = false,
    double? strokeWidthFrac,
    double? cornerRadiusFrac,
    int? shapeSides,
    double? sizeFracW,
    double? sizeFracH,
    List<double>? pathPoints,
    List<double>? pathHandles,
    bool? pathClosed,
    int? pngVersion,
  }) {
    return ShapeLayer(
      id: id,
      kind: kind,
      overlayId: overlayId,
      shapeKind: shapeKind ?? this.shapeKind,
      fillArgb: clearFill ? null : (fillArgb ?? this.fillArgb),
      strokeArgb:
          clearStroke ? null : (strokeArgb ?? this.strokeArgb),
      strokeWidthFrac: strokeWidthFrac ?? this.strokeWidthFrac,
      cornerRadiusFrac: cornerRadiusFrac ?? this.cornerRadiusFrac,
      shapeSides: shapeSides ?? this.shapeSides,
      sizeFracW: sizeFracW ?? this.sizeFracW,
      sizeFracH: sizeFracH ?? this.sizeFracH,
      pathPoints: pathPoints ?? this.pathPoints,
      pathHandles: pathHandles ?? this.pathHandles,
      pathClosed: pathClosed ?? this.pathClosed,
      pngVersion: pngVersion ?? this.pngVersion,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'kind': kind,
      'overlayId': overlayId,
      if (kind == 'shape') 'shape': shapeKind,
      if (fillArgb != null) 'fill': fillArgb,
      if (strokeArgb != null) 'stroke': strokeArgb,
      if (strokeWidthFrac != 0.012) 'strokeW': strokeWidthFrac,
      if (cornerRadiusFrac != 0.0) 'cornerR': cornerRadiusFrac,
      if (shapeSides != 5) 'sides': shapeSides,
      if (kind == 'shape' && sizeFracW != 0.45) 'w': sizeFracW,
      if (kind == 'shape' && sizeFracH != 0.3) 'h': sizeFracH,
      if (pathPoints.isNotEmpty) 'path': pathPoints,
      if (pathHandles.isNotEmpty) 'pathH': pathHandles,
      if (pathClosed) 'closed': true,
      if (pngVersion != 1) 'pngV': pngVersion,
    };
  }
}

/// One still-image overlay on the edit (the Overlays tool,
/// overlay_tools.py's image overlays): the image at
/// [sourcePath] shown while the EDIT clock is inside
/// [startMs, endMs), centred at ([x], [y]) frame fractions,
/// [scale] wide as a fraction of the frame WIDTH (its height
/// follows the image's own aspect), rotated [rotationDeg]
/// degrees clockwise, at [opacity] 0..1. [anim] is its
/// entrance/exit animation; [keyColorArgb] / [keyTolerance] its
/// chroma key (null = off); [trackId] the id of the
/// [TrackedPoint] it follows, when attached.
class ImageOverlay {
  const ImageOverlay({
    required this.id,
    required this.sourcePath,
    required this.startMs,
    required this.endMs,
    this.x = 0.5,
    this.y = 0.5,
    this.scale = 0.35,
    this.rotationDeg = 0,
    this.opacity = 1,
    this.anim = const AnimSpec(),
    this.keyColorArgb,
    this.keyTolerance = 50,
    this.trackId,
    this.kf = const KfTrack(),
    this.borderColorArgb,
    this.borderWidth = 0.3,
    this.nullId,
    this.depth = 1.0,
    this.shapeId,
  });

  factory ImageOverlay.fromJson(Map<String, dynamic> json) {
    return ImageOverlay(
      id: json['id'] as String? ?? '',
      sourcePath: json['sourcePath'] as String? ?? '',
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      x: (json['x'] as num?)?.toDouble() ?? 0.5,
      y: (json['y'] as num?)?.toDouble() ?? 0.5,
      scale: (json['scale'] as num?)?.toDouble() ?? 0.35,
      rotationDeg: (json['rotationDeg'] as num?)?.toDouble() ?? 0,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 1,
      anim: AnimSpec.fromJson(json['anim'] as Map<String, dynamic>?),
      keyColorArgb: (json['keyColorArgb'] as num?)?.toInt(),
      keyTolerance: (json['keyTolerance'] as num?)?.toInt() ?? 50,
      trackId: json['trackId'] as String?,
      kf: KfTrack.fromJson(json['kf']),
      // Projects saved before image borders existed have no
      // colour key: no border.
      borderColorArgb: (json['borderColorArgb'] as num?)?.toInt(),
      borderWidth: (json['borderWidth'] as num?)?.toDouble() ?? 0.3,
      // Projects saved before Nulls existed have no key: the
      // overlay is not linked to a null.
      nullId: json['nullId'] as String?,
      // Projects saved before the Camera round have no key:
      // depth 1.0 — the camera moves the overlay like the
      // frame.
      depth: ((json['depth'] as num?)?.toDouble() ?? 1.0)
          .clamp(0.2, 2.0)
          .toDouble(),
      // Projects saved before Phase 3 have no key: a plain
      // image, not a vector layer's render twin.
      shapeId: json['shapeId'] as String?,
    );
  }

  final String id;
  final String sourcePath;
  final int startMs;
  final int endMs;
  final double x;
  final double y;
  final double scale;
  final double rotationDeg;
  final double opacity;
  final AnimSpec anim;
  final int? keyColorArgb;
  final int keyTolerance;
  final String? trackId;

  /// Keyframes (Phase A): driven channels ('x', 'y',
  /// 'scale', 'rot', 'opacity') replace the base fields at
  /// evaluation time, in the preview and in the export.
  final KfTrack kf;

  /// The border (Batch-2 Phase B): a coloured band drawn at
  /// this overlay's quad edges in the export's composite pass
  /// (it follows the quad's rotation/geometry, being the same
  /// draw). [borderColorArgb] is the band colour (ARGB);
  /// null = no border. [borderWidth] 0..1 scales the band's
  /// thickness. The stage preview draws the same band with a
  /// bordered container, so what the stage shows is what the
  /// export draws.
  final int? borderColorArgb;
  final double borderWidth;

  /// The id of the [NullLayer] this overlay is linked to
  /// (the Nulls round), or null when unlinked. By stable id
  /// only; a stale id simply means "no parent".
  final String? nullId;

  /// The camera depth (the Camera round): how strongly the
  /// project camera's move applies to this overlay — 1.0
  /// moves with the frame, higher drifts further
  /// (foreground), lower stays nearer the screen
  /// (background). Range 0.2–2.0, clamped on load.
  final double depth;

  /// The [ShapeLayer] this overlay renders (Phase 3), when
  /// this overlay is a vector layer's render twin; null for
  /// a plain image. The twin's sourcePath is the layer's
  /// rasterized PNG.
  final String? shapeId;

  bool get hasBorder => borderColorArgb != null;

  ImageOverlay copyWith({
    String? sourcePath,
    int? startMs,
    int? endMs,
    double? x,
    double? y,
    double? scale,
    double? rotationDeg,
    double? opacity,
    AnimSpec? anim,
    int? keyColorArgb,
    int? keyTolerance,
    bool clearKey = false,
    String? trackId,
    bool clearTrack = false,
    KfTrack? kf,
    int? borderColorArgb,
    double? borderWidth,
    bool clearBorder = false,
    String? nullId,
    bool clearNull = false,
    double? depth,
    String? shapeId,
  }) {
    return ImageOverlay(
      id: id,
      sourcePath: sourcePath ?? this.sourcePath,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      x: x ?? this.x,
      y: y ?? this.y,
      scale: scale ?? this.scale,
      rotationDeg: rotationDeg ?? this.rotationDeg,
      opacity: opacity ?? this.opacity,
      anim: anim ?? this.anim,
      keyColorArgb: clearKey ? null : (keyColorArgb ?? this.keyColorArgb),
      keyTolerance: keyTolerance ?? this.keyTolerance,
      trackId: clearTrack ? null : (trackId ?? this.trackId),
      kf: kf ?? this.kf,
      borderColorArgb:
          clearBorder ? null : (borderColorArgb ?? this.borderColorArgb),
      borderWidth: borderWidth ?? this.borderWidth,
      nullId: clearNull ? null : (nullId ?? this.nullId),
      depth: depth ?? this.depth,
      shapeId: shapeId ?? this.shapeId,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'sourcePath': sourcePath,
      'startMs': startMs,
      'endMs': endMs,
      'x': x,
      'y': y,
      'scale': scale,
      if (rotationDeg != 0) 'rotationDeg': rotationDeg,
      if (opacity != 1) 'opacity': opacity,
      if (!anim.isNone) 'anim': anim.toJson(),
      if (keyColorArgb != null) 'keyColorArgb': keyColorArgb,
      if (keyColorArgb != null && keyTolerance != 50)
        'keyTolerance': keyTolerance,
      if (trackId != null) 'trackId': trackId,
      if (kf.isNotEmpty) 'kf': kf.toJson(),
      if (borderColorArgb != null) 'borderColorArgb': borderColorArgb,
      if (borderColorArgb != null && borderWidth != 0.3)
        'borderWidth': borderWidth,
      // The null link is written only while linked.
      if (nullId != null) 'nullId': nullId,
      // The camera depth: written only while non-default.
      if (depth != 1.0) 'depth': depth,
      // The vector twin link: written only for twins.
      if (shapeId != null) 'shapeId': shapeId,
    };
  }
}

/// One procedural particle layer (the Particles tool,
/// particle_effects.py's deterministic seeded systems): a
/// [preset] ('dust', 'sparkles' or 'snow') over the EDIT-clock
/// window [startMs, endMs) at [intensity] 0..100 (the layer's
/// particle count and opacity scale with it). The export
/// renders the particles in the composite pass with a fixed
/// seed; the stage preview is a lighter approximation of the
/// same family.
class ParticleLayer {
  const ParticleLayer({
    required this.id,
    required this.preset,
    required this.startMs,
    required this.endMs,
    this.intensity = 60,
  });

  factory ParticleLayer.fromJson(Map<String, dynamic> json) {
    return ParticleLayer(
      id: json['id'] as String? ?? '',
      preset: json['preset'] as String? ?? 'dust',
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      intensity: (json['intensity'] as num?)?.toInt() ?? 60,
    );
  }

  final String id;
  final String preset;
  final int startMs;
  final int endMs;
  final int intensity;

  ParticleLayer copyWith({
    String? preset,
    int? startMs,
    int? endMs,
    int? intensity,
  }) {
    return ParticleLayer(
      id: id,
      preset: preset ?? this.preset,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      intensity: intensity ?? this.intensity,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'preset': preset,
      'startMs': startMs,
      'endMs': endMs,
      'intensity': intensity,
    };
  }
}

/// The Split Screen setting: while the partner overlay entry's
/// window runs, the composite pass draws the base and the
/// partner centre-cropped into the two halves of the frame —
/// [layout] 'side' (base left, partner right) or 'top' (base
/// top, partner bottom). The partner is identified by its
/// track index plus its start offset and source path (overlay
/// entries carry no id of their own).
class SplitScreenSpec {
  const SplitScreenSpec({
    required this.layout,
    required this.trackIndex,
    required this.entryStartMs,
    required this.entrySourcePath,
  });

  factory SplitScreenSpec.fromJson(Map<String, dynamic> json) {
    return SplitScreenSpec(
      layout: json['layout'] as String? ?? 'side',
      trackIndex: (json['trackIndex'] as num?)?.toInt() ?? 0,
      entryStartMs: (json['entryStartMs'] as num?)?.toInt() ?? 0,
      entrySourcePath: json['entrySourcePath'] as String? ?? '',
    );
  }

  final String layout;
  final int trackIndex;
  final int entryStartMs;
  final String entrySourcePath;

  bool matches(int track, OverlayClip entry) {
    return track == trackIndex &&
        entry.startOffsetMs == entryStartMs &&
        entry.sourcePath == entrySourcePath;
  }

  SplitScreenSpec copyWith({String? layout}) {
    return SplitScreenSpec(
      layout: layout ?? this.layout,
      trackIndex: trackIndex,
      entryStartMs: entryStartMs,
      entrySourcePath: entrySourcePath,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'layout': layout,
      'trackIndex': trackIndex,
      'entryStartMs': entryStartMs,
      'entrySourcePath': entrySourcePath,
    };
  }
}

/// One sample of a [TrackedPoint]'s path: at [tMs] on the
/// tracked clip's EFFECTIVE clock (0 = the clip's span start)
/// the tracked point sits ([dx], [dy]) frame fractions away
/// from where it started.
class TrackPoint {
  const TrackPoint({required this.tMs, required this.dx, required this.dy});

  factory TrackPoint.fromJson(Map<String, dynamic> json) {
    return TrackPoint(
      tMs: (json['tMs'] as num?)?.toInt() ?? 0,
      dx: (json['dx'] as num?)?.toDouble() ?? 0,
      dy: (json['dy'] as num?)?.toDouble() ?? 0,
    );
  }

  final int tMs;
  final double dx;
  final double dy;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{'tMs': tMs, 'dx': dx, 'dy': dy};
  }
}

/// A 2D point track (the "3D Track" tool's honest core,
/// camera_track_3d.py's 2D planar fallback): a template around
/// the tapped point ([pointX], [pointY] frame fractions on the
/// clip's first frame) followed across one V1 clip's effective
/// span by the native track pass. [clipSourcePath] +
/// [clipStartMs] identify the clip it was tracked on (its
/// source and its range start when tracked). [path] holds the
/// per-frame offsets; an attached overlay's effective centre is
/// its authored centre plus the path offset at that time. The
/// offset at an arbitrary time is the LAST sample at or before
/// it (the first sample before the path starts).
class TrackedPoint {
  const TrackedPoint({
    required this.id,
    required this.clipSourcePath,
    required this.clipStartMs,
    required this.pointX,
    required this.pointY,
    required this.path,
  });

  factory TrackedPoint.fromJson(Map<String, dynamic> json) {
    return TrackedPoint(
      id: json['id'] as String? ?? '',
      clipSourcePath: json['clipSourcePath'] as String? ?? '',
      clipStartMs: (json['clipStartMs'] as num?)?.toInt() ?? 0,
      pointX: (json['pointX'] as num?)?.toDouble() ?? 0.5,
      pointY: (json['pointY'] as num?)?.toDouble() ?? 0.5,
      path: (json['path'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    TrackPoint.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <TrackPoint>[],
    );
  }

  final String id;
  final String clipSourcePath;
  final int clipStartMs;
  final double pointX;
  final double pointY;
  final List<TrackPoint> path;

  /// The path offset at clip-effective time [tMs].
  TrackPoint offsetAt(int tMs) {
    TrackPoint best = const TrackPoint(tMs: 0, dx: 0, dy: 0);
    for (final TrackPoint p in path) {
      if (p.tMs <= tMs) {
        best = p;
      } else {
        break;
      }
    }
    return best;
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'clipSourcePath': clipSourcePath,
      'clipStartMs': clipStartMs,
      'pointX': pointX,
      'pointY': pointY,
      'path': path.map((TrackPoint p) => p.toJson()).toList(),
    };
  }
}

/// One text overlay on the edit: a string shown over the video
/// while the EDIT clock is inside [startMs, endMs). [x] / [y] are
/// the position of the text's CENTRE as fractions of the frame
/// (0..1, y measured downward — the export maps them onto the
/// overlay anchor space). [size] is a scale where 1.0 renders the
/// text about 7% of the frame height tall; [colorArgb] is a
/// Flutter-style ARGB int; [bold] toggles the bold face.
class TextItem {
  const TextItem({
    required this.id,
    required this.text,
    required this.startMs,
    required this.endMs,
    required this.x,
    required this.y,
    required this.size,
    required this.colorArgb,
    required this.bold,
    this.anim = const AnimSpec(),
    this.trackId,
    this.kf = const KfTrack(),
    this.behindOverlays = false,
    this.glowColorArgb,
    this.glowStrength = 0.6,
    this.nullId,
    this.depth = 1.0,
    this.isCaption = false,
    this.captionStyle,
    this.captionPosition,
    this.captionBgArgb,
  });

  factory TextItem.fromJson(Map<String, dynamic> json) {
    return TextItem(
      id: json['id'] as String? ?? '',
      text: json['text'] as String? ?? '',
      startMs: (json['startMs'] as num?)?.toInt() ?? 0,
      endMs: (json['endMs'] as num?)?.toInt() ?? 0,
      x: (json['x'] as num?)?.toDouble() ?? 0.5,
      y: (json['y'] as num?)?.toDouble() ?? 0.5,
      size: (json['size'] as num?)?.toDouble() ?? 1.0,
      colorArgb: (json['colorArgb'] as num?)?.toInt() ?? 0xFFFFFFFF,
      bold: json['bold'] as bool? ?? false,
      // Projects saved before the Animation tool existed have
      // no 'anim' key: no animation.
      anim: AnimSpec.fromJson(json['anim'] as Map<String, dynamic>?),
      trackId: json['trackId'] as String?,
      kf: KfTrack.fromJson(json['kf']),
      // Projects saved before the layer option existed have no
      // 'behindOverlays' key: the text sits on top, as it did.
      behindOverlays: json['behindOverlays'] as bool? ?? false,
      // Projects saved before Text Glow existed have no glow
      // keys: no glow, as before.
      glowColorArgb: (json['glowColorArgb'] as num?)?.toInt(),
      glowStrength:
          ((json['glowStrength'] as num?)?.toDouble() ?? 0.6)
              .clamp(0.0, 1.0)
              .toDouble(),
      // Projects saved before Nulls existed have no key: the
      // text is not linked to a null.
      nullId: json['nullId'] as String?,
      // Projects saved before the Camera round have no key:
      // depth 1.0 — the camera moves the text like the frame.
      depth: ((json['depth'] as num?)?.toDouble() ?? 1.0)
          .clamp(0.2, 2.0)
          .toDouble(),
      // Projects saved before Manual Captions existed have no
      // caption keys: a plain text, as before.
      isCaption: json['isCaption'] as bool? ?? false,
      captionStyle: json['captionStyle'] as String?,
      captionPosition: json['captionPosition'] as String?,
      captionBgArgb: (json['captionBgArgb'] as num?)?.toInt(),
    );
  }

  final String id;
  final String text;
  final int startMs;
  final int endMs;
  final double x;
  final double y;
  final double size;
  final int colorArgb;
  final bool bold;

  /// This text's entrance/exit animation (the Animation tool).
  /// On Android the composite pass renders texts as bitmaps
  /// and evaluates the animation smoothly, per frame; on iOS
  /// the Media3 pass renders it STEPPED (the text is
  /// re-emitted at bounded steps across the ramp); the stage
  /// preview evaluates it smoothly.
  final AnimSpec anim;

  /// The id of the [TrackedPoint] this text follows, when
  /// attached from the 3D Track panel; null = static position.
  final String? trackId;

  /// Keyframes (Phase A): driven channels replace the base
  /// fields at evaluation time — 'x'/'y' the position, 'scale'
  /// a multiplier on [size], 'rot' degrees clockwise,
  /// 'opacity' 0..1 (texts have no base opacity field).
  final KfTrack kf;

  /// Layer choice (Phase A fix): false (the default, and the
  /// only behaviour before this field existed) paints the text
  /// on top of everything; true paints it over the base picture
  /// but UNDER the video overlays — in the stage preview and in
  /// the export's composite list at the same relative position
  /// — so a transparent-cutout copy of the subject on an
  /// overlay track passes in front of the words.
  final bool behindOverlays;

  /// Text Glow (Batch-2 Phase E): a soft blurred copy of the
  /// text in this colour, drawn UNDER the sharp text — the
  /// duplicate-and-blur trick as one control. Null = no glow.
  /// [glowStrength] 0..1 scales the glow's spread and alpha.
  /// The export's composite pass bakes the glow into the text
  /// bitmap (a zero-offset shadow layer in the glow colour);
  /// the stage preview approximates it with a matching text
  /// shadow.
  final int? glowColorArgb;
  final double glowStrength;

  /// The id of the [NullLayer] this text is linked to (the
  /// Nulls round), or null when unlinked. By stable id only;
  /// a stale id simply means "no parent".
  final String? nullId;

  /// The camera depth (the Camera round): how strongly the
  /// project camera's move applies to this text — 1.0 moves
  /// with the frame, higher drifts further (foreground),
  /// lower stays nearer the screen (background). Range
  /// 0.2–2.0, clamped on load.
  final double depth;

  /// Manual Captions (+96): true when this text is a caption
  /// cue — it then lives in the Captions panel's cue list,
  /// exports to .srt, and renders with a background pill
  /// ([captionBgArgb]) behind the words in the stage preview
  /// and in the export's text bitmap. [captionStyle] is the
  /// preset id last applied (classic / bold_center / minimal /
  /// karaoke, caption_math.dart) and [captionPosition] the
  /// position chip last chosen (bottom / top / centre); both
  /// are labels for the panel — the render reads only the
  /// ordinary fields (x/y/size/colour/bold) plus the pill, so
  /// a cue dragged or recoloured by hand still renders as
  /// placed. False (every pre-captions text) changes nothing.
  final bool isCaption;
  final String? captionStyle;
  final String? captionPosition;

  /// The caption pill's colour (ARGB, translucent black in
  /// every preset); null = no pill.
  final int? captionBgArgb;

  bool get hasGlow => glowColorArgb != null;

  TextItem copyWith({
    String? text,
    int? startMs,
    int? endMs,
    double? x,
    double? y,
    double? size,
    int? colorArgb,
    bool? bold,
    AnimSpec? anim,
    String? trackId,
    bool clearTrack = false,
    KfTrack? kf,
    bool? behindOverlays,
    int? glowColorArgb,
    bool clearGlow = false,
    double? glowStrength,
    String? nullId,
    bool clearNull = false,
    double? depth,
    bool? isCaption,
    String? captionStyle,
    String? captionPosition,
    int? captionBgArgb,
    bool clearCaptionBg = false,
  }) {
    return TextItem(
      id: id,
      text: text ?? this.text,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      x: x ?? this.x,
      y: y ?? this.y,
      size: size ?? this.size,
      colorArgb: colorArgb ?? this.colorArgb,
      bold: bold ?? this.bold,
      anim: anim ?? this.anim,
      trackId: clearTrack ? null : (trackId ?? this.trackId),
      kf: kf ?? this.kf,
      behindOverlays: behindOverlays ?? this.behindOverlays,
      glowColorArgb:
          clearGlow ? null : (glowColorArgb ?? this.glowColorArgb),
      glowStrength: glowStrength ?? this.glowStrength,
      nullId: clearNull ? null : (nullId ?? this.nullId),
      depth: depth ?? this.depth,
      isCaption: isCaption ?? this.isCaption,
      captionStyle: captionStyle ?? this.captionStyle,
      captionPosition: captionPosition ?? this.captionPosition,
      captionBgArgb:
          clearCaptionBg ? null : (captionBgArgb ?? this.captionBgArgb),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'text': text,
      'startMs': startMs,
      'endMs': endMs,
      'x': x,
      'y': y,
      'size': size,
      'colorArgb': colorArgb,
      'bold': bold,
      if (!anim.isNone) 'anim': anim.toJson(),
      if (trackId != null) 'trackId': trackId,
      if (kf.isNotEmpty) 'kf': kf.toJson(),
      // Written only while on, so untouched texts keep their
      // old JSON shape.
      if (behindOverlays) 'behindOverlays': true,
      if (glowColorArgb != null) 'glowColorArgb': glowColorArgb,
      if (glowColorArgb != null && glowStrength != 0.6)
        'glowStrength': glowStrength,
      // The null link is written only while linked.
      if (nullId != null) 'nullId': nullId,
      // The camera depth: written only while non-default.
      if (depth != 1.0) 'depth': depth,
      // Caption keys: written only for a caption cue, so a
      // plain text keeps its old JSON shape byte for byte.
      if (isCaption) 'isCaption': true,
      if (isCaption && captionStyle != null)
        'captionStyle': captionStyle,
      if (isCaption && captionPosition != null)
        'captionPosition': captionPosition,
      if (isCaption && captionBgArgb != null)
        'captionBgArgb': captionBgArgb,
    };
  }
}

/// The eight HSL mixer bands, in the toolbox's order
/// (color_grade.py HSL_BANDS): red, orange, yellow, green, aqua,
/// blue, purple, magenta — centre hues 0/30/60/120/180/240/275/315.
const List<String> kHslBandNames = <String>[
  'Red', 'Orange', 'Yellow', 'Green', 'Aqua', 'Blue', 'Purple', 'Magenta',
];

/// The tone-curve channels the Color Tools panel edits, in the
/// order their triples sit in [GradeSettings.curves]: the master
/// (RGB) curve first, then one curve per channel.
const List<String> kCurveChannelNames = <String>[
  'Master', 'Red', 'Green', 'Blue',
];

/// The project's colour grade (M3, the Color & Image tab).
///
/// The original twelve point-operation parameters, each
/// −100..+100 with 0 neutral, are expressible as a 3D LUT, which
/// is how they render — generated from these values in Dart (see
/// grade_lut.dart), applied in export by the Media3 pass and in
/// preview by the same LUT over a still frame.
///
/// The Color Tools extension (grade round 2) adds two more
/// LUT-expressible families, following color_grade.py:
///  - [hsl]: the 8-band HSL mixer — 24 ints (hue/saturation/
///    luminance per band, each −100..+100), in [kHslBandNames]
///    order. An empty list reads as all-zero.
///  - [curves]: four 3-point tone curves (master + R/G/B) — 12
///    ints (shadows/midtones/highlights per channel, each
///    −100..+100), in [kCurveChannelNames] order. An empty list
///    reads as all-zero.
///
/// The spatial extension (grade round 2) adds operations a LUT
/// CANNOT express, each 0..100 with 0 off: [vignette], [grain],
/// [clarity], [noiseReduction], [sharpen] — plus the geometry
/// pair [perspectiveH] / [perspectiveV] (−100..+100). These
/// render in the native GL grade pass at export and in the CPU
/// spatial still pipeline in preview; the two implementations
/// share one math spec (see NativeMedia.kt's grade shader and
/// MobileVideoProPlugin.kt's spatial still pass).
///
/// The Color Studio fix rounds (2026-12-09) split noise
/// reduction into the toolbox's three parameters —
/// [nrLuminance], [nrColor], [nrDetail] — mirroring
/// color_grade.py's noise_reduction dict (bilateral on Y in
/// YCrCb, a chroma floor of max(color, 0.75·luminance), and
/// Detail mapped to the bilateral's sigmaColor). The legacy
/// single [noiseReduction] stays as the pre-split field:
/// projects saved before the split carry only it, and the
/// effective getters below fold it in (legacy amount →
/// luminance, color 0 — the native chroma floor then supplies
/// 0.75·luminance of chroma smoothing — detail at the
/// toolbox's 0.5 default), so old grades keep denoising.
/// [noiseReduction] is also kept as a mirror of the effective
/// luminance whenever the split sliders are touched, so older
/// app builds reading a new project still see an NR amount.
/// One layer in a grade STACK (R3 fix round): a full
/// [GradeSettings] plus a strength 0..100 and an enabled
/// flag. A stack applies its layers IN ORDER — layer 1
/// grades the raw picture, layer 2 grades layer 1's result,
/// and so on — each blended toward its input by its
/// strength, composing into ONE transform (see
/// buildLayeredGradeLut in grade_lut.dart). [name] is a
/// display label (a Look added as a layer keeps the look's
/// name); null shows as "Layer n" in the panel.
class GradeLayer {
  const GradeLayer({
    this.settings = const GradeSettings(),
    this.strength = 100,
    this.enabled = true,
    this.name,
  });

  factory GradeLayer.fromJson(Map<String, dynamic> json) {
    return GradeLayer(
      settings: GradeSettings.fromJson(
        json['g'] as Map<String, dynamic>?,
      ),
      strength: ((json['s'] as num?)?.toInt() ?? 100).clamp(0, 100),
      enabled: json['off'] != true,
      name: json['n'] as String?,
    );
  }

  final GradeSettings settings;
  final int strength;
  final bool enabled;
  final String? name;

  /// True when this layer can change the picture at all.
  bool get hasEffect =>
      enabled && strength > 0 && !settings.isNeutral;

  /// The untouched default: neutral settings, full strength, on.
  bool get isDefault =>
      settings.isNeutral && strength == 100 && enabled;

  GradeLayer copyWith({
    GradeSettings? settings,
    int? strength,
    bool? enabled,
    String? name,
    bool clearName = false,
  }) {
    return GradeLayer(
      settings: settings ?? this.settings,
      strength: strength ?? this.strength,
      enabled: enabled ?? this.enabled,
      name: clearName ? null : (name ?? this.name),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'g': settings.toJson(),
      if (strength != 100) 's': strength,
      if (!enabled) 'off': true,
      if (name != null) 'n': name,
    };
  }

  /// This layer's cache identity (see [gradeLayersSignature]).
  String get signature =>
      '${settings.signature}@$strength:${enabled ? 1 : 0}';
}

/// Parses a saved grade stack: the 'gradeLayers' list when
/// present, else a legacy single 'grade' object becomes one
/// layer at full strength (the R3 migration), else no layers.
List<GradeLayer> parseGradeLayers(
  dynamic layersJson,
  dynamic legacyGradeJson,
) {
  if (layersJson is List) {
    return <GradeLayer>[
      for (final dynamic raw in layersJson)
        if (raw is Map<String, dynamic>) GradeLayer.fromJson(raw),
    ];
  }
  if (legacyGradeJson is Map<String, dynamic>) {
    return <GradeLayer>[
      GradeLayer(settings: GradeSettings.fromJson(legacyGradeJson)),
    ];
  }
  return const <GradeLayer>[];
}

/// True when [layers] is exactly the untouched default stack
/// (one default layer) — the shape that is not written to JSON.
bool gradeLayersAreDefault(List<GradeLayer> layers) =>
    layers.length == 1 && layers.first.isDefault;

/// True when any layer in the stack can change the picture.
bool gradeLayersHaveEffect(List<GradeLayer> layers) =>
    layers.any((GradeLayer l) => l.hasEffect);

/// The stack's cache identity, for graded preview stills and
/// filmstrip thumbnails.
String gradeLayersSignature(List<GradeLayer> layers) =>
    layers.map((GradeLayer l) => l.signature).join('>');

/// The merged SPATIAL/geometry settings for a stack. The LUT
/// composes every layer, but the native spatial pass takes a
/// single parameter set, so per field the LAST enabled layer
/// that sets the field wins. Strength does not scale spatial
/// fields — the pass has no strength knob; the Adjust panel
/// says so next to the layers list.
GradeSettings spatialMergeOf(List<GradeLayer> layers) {
  int pick(int Function(GradeSettings) read) {
    int v = 0;
    for (final GradeLayer l in layers) {
      if (!l.enabled) continue;
      final int x = read(l.settings);
      if (x != 0) v = x;
    }
    return v;
  }

  return GradeSettings(
    vignette: pick((GradeSettings g) => g.vignette),
    grain: pick((GradeSettings g) => g.grain),
    clarity: pick((GradeSettings g) => g.clarity),
    texture: pick((GradeSettings g) => g.texture),
    dehaze: pick((GradeSettings g) => g.dehaze),
    glow: pick((GradeSettings g) => g.glow),
    defringe: pick((GradeSettings g) => g.defringe),
    vignetteMidpoint: pickDetail(layers,(GradeSettings g)=>g.vignette!=0,(GradeSettings g)=>g.vignetteMidpoint,50),
    vignetteFeather: pickDetail(layers,(GradeSettings g)=>g.vignette!=0,(GradeSettings g)=>g.vignetteFeather,50),
    vignetteRoundness: pickDetail(layers,(GradeSettings g)=>g.vignette!=0,(GradeSettings g)=>g.vignetteRoundness,0),
    grainSize: pickDetail(layers,(GradeSettings g)=>g.grain!=0,(GradeSettings g)=>g.grainSize,25),
    grainRoughness: pickDetail(layers,(GradeSettings g)=>g.grain!=0,(GradeSettings g)=>g.grainRoughness,50),
    polish: pick((GradeSettings g) => g.polish),
    noiseReduction: pick((GradeSettings g) => g.effNrLuminance),
    nrLuminance: pick((GradeSettings g) => g.effNrLuminance),
    nrColor: pick((GradeSettings g) => g.effNrColor),
    nrDetail: pickNrDetail(layers),
    nrAuto: pick((GradeSettings g) => g.nrAuto),
    sharpen: pick((GradeSettings g) => g.sharpen),
    sharpenRadius: pickDetail(layers,(GradeSettings g)=>g.sharpen!=0,(GradeSettings g)=>g.sharpenRadius,10),
    sharpenDetail: pickDetail(layers,(GradeSettings g)=>g.sharpen!=0,(GradeSettings g)=>g.sharpenDetail,25),
    sharpenMasking: pickDetail(layers,(GradeSettings g)=>g.sharpen!=0,(GradeSettings g)=>g.sharpenMasking,0),
    caRed: pick((GradeSettings g) => g.caRed),
    caBlue: pick((GradeSettings g) => g.caBlue),
    perspectiveH: pick((GradeSettings g) => g.perspectiveH),
    perspectiveV: pick((GradeSettings g) => g.perspectiveV),
  );
}

/// The merged NR detail for a stack: the LAST enabled layer
/// whose NR is active (split or legacy) contributes its
/// effective detail; the toolbox default 50 when none is.
int pickDetail(List<GradeLayer> layers, bool Function(GradeSettings) active, int Function(GradeSettings) read, int fallback) {
  int v = fallback;
  for (final GradeLayer l in layers) { if (l.enabled && active(l.settings)) v = read(l.settings); }
  return v;
}
int pickNrDetail(List<GradeLayer> layers) {
  int v = 50;
  for (final GradeLayer l in layers) {
    if (!l.enabled) continue;
    if (l.settings.effNrLuminance != 0 ||
        l.settings.effNrColor != 0) {
      v = l.settings.effNrDetail;
    }
  }
  return v;
}

/// The Qualifier (range mask, +85): a DaVinci-style colour
/// selection plus the mini-grade that applies inside it. The
/// selection half mirrors color_grade.py's `range_mask`
/// exactly (RANGE_MASK_RANGES / RANGE_MASK_DEFAULTS, audited
/// 2026-12-10): [hueCenter] null = hue unconstrained (circular,
/// reds wrap), [hueWidth] is the FULL width in degrees of the
/// weight-1 plateau, [satMin]/[satMax] and [lumaMin]/[lumaMax]
/// are weight-1 bands, [feather] is the shared softness
/// extending every band OUTSIDE its plateau, and [blur] is the
/// spatial matte blur. The mask is computed from the colour
/// ENTERING the grade layer; the mini-grade ([exposure],
/// [saturation], [hueShift]) is applied to the base-graded
/// colour and blended by the mask:
/// out = mask*mini(base) + (1-mask)*base. A null qualifier on
/// [GradeSettings] is OFF (the panel never sends an empty
/// selection, which would select everything).
class QualifierSettings {
  const QualifierSettings({
    this.hueCenter,
    this.hueWidth = 60.0,
    this.satMin = 0.0,
    this.satMax = 1.0,
    this.lumaMin = 0.0,
    this.lumaMax = 1.0,
    this.feather = 0.2,
    this.blur = 0.0,
    this.exposure = 0,
    this.saturation = 0,
    this.hueShift = 0,
  });

  factory QualifierSettings.fromJson(Map<String, dynamic> json) {
    double readD(String key, double fallback, double lo, double hi) =>
        (((json[key] as num?)?.toDouble() ?? fallback).clamp(lo, hi))
            .toDouble();
    final double satMin = readD('satMin', 0.0, 0.0, 1.0);
    final double satMax = readD('satMax', 1.0, 0.0, 1.0);
    final double lumaMin = readD('lumaMin', 0.0, 0.0, 1.0);
    final double lumaMax = readD('lumaMax', 1.0, 0.0, 1.0);
    return QualifierSettings(
      hueCenter: json['hueCenter'] == null
          ? null
          : readD('hueCenter', 0.0, 0.0, 360.0),
      hueWidth: readD('hueWidth', 60.0, 0.0, 360.0),
      // An inverted band in a hand-edited file collapses to
      // its midpoint rather than selecting nothing silently.
      satMin: satMin <= satMax ? satMin : (satMin + satMax) / 2,
      satMax: satMin <= satMax ? satMax : (satMin + satMax) / 2,
      lumaMin: lumaMin <= lumaMax ? lumaMin : (lumaMin + lumaMax) / 2,
      lumaMax: lumaMin <= lumaMax ? lumaMax : (lumaMin + lumaMax) / 2,
      feather: readD('feather', 0.2, 0.0, 1.0),
      blur: readD('blur', 0.0, 0.0, 1.0),
      exposure: ((json['exposure'] as num?)?.toInt() ?? 0)
          .clamp(-100, 100),
      saturation: ((json['saturation'] as num?)?.toInt() ?? 0)
          .clamp(-100, 100),
      hueShift: ((json['hueShift'] as num?)?.toInt() ?? 0)
          .clamp(-180, 180),
    );
  }

  /// Selection centre in degrees 0..360, or null when the hue
  /// dimension is unconstrained (the way to select neutrals,
  /// via a low [satMax]).
  final double? hueCenter;

  /// Full width in degrees of the weight-1 hue plateau.
  final double hueWidth;

  /// HSL-saturation weight-1 band.
  final double satMin;
  final double satMax;

  /// Rec.709 luma weight-1 band.
  final double lumaMin;
  final double lumaMax;

  /// Shared softness 0..1 (hue ramp feather*60°/side, sat/luma
  /// ramp feather*0.25/side, smoothstep, clamped at domain ends).
  final double feather;

  /// Matte Gaussian blur 0..1 (sigma = blur*0.01*short side).
  /// Spatial: honoured by the native photo compositor; the
  /// LUT bake (video stills/export) cannot express it and
  /// renders the unblurred matte.
  final double blur;

  /// The scoped mini-grade, in the grade sliders' own units:
  /// exposure -100..100 (stops = v/50, as the base grade),
  /// saturation -100..100 (multiplier 1+v/100), hue shift in
  /// degrees -180..180.
  final int exposure;
  final int saturation;
  final int hueShift;

  /// True when the mini-grade can change the picture. A
  /// qualifier with a zero mini-grade is a bit-exact no-op
  /// (the matte view still shows its selection).
  bool get hasMiniEffect =>
      exposure != 0 || saturation != 0 || hueShift != 0;

  QualifierSettings copyWith({
    double? hueCenter,
    bool clearHueCenter = false,
    double? hueWidth,
    double? satMin,
    double? satMax,
    double? lumaMin,
    double? lumaMax,
    double? feather,
    double? blur,
    int? exposure,
    int? saturation,
    int? hueShift,
  }) {
    return QualifierSettings(
      hueCenter: clearHueCenter ? null : (hueCenter ?? this.hueCenter),
      hueWidth: hueWidth ?? this.hueWidth,
      satMin: satMin ?? this.satMin,
      satMax: satMax ?? this.satMax,
      lumaMin: lumaMin ?? this.lumaMin,
      lumaMax: lumaMax ?? this.lumaMax,
      feather: feather ?? this.feather,
      blur: blur ?? this.blur,
      exposure: exposure ?? this.exposure,
      saturation: saturation ?? this.saturation,
      hueShift: hueShift ?? this.hueShift,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      if (hueCenter != null) 'hueCenter': hueCenter,
      'hueWidth': hueWidth,
      'satMin': satMin,
      'satMax': satMax,
      'lumaMin': lumaMin,
      'lumaMax': lumaMax,
      'feather': feather,
      'blur': blur,
      'exposure': exposure,
      'saturation': saturation,
      'hueShift': hueShift,
    };
  }

  /// The flat map the native photo compositor consumes
  /// (hueCenter -1 = unconstrained, so the native side needs
  /// no null handling).
  Map<String, Object?> toNativeMap() {
    return <String, Object?>{
      'hueCenter': hueCenter ?? -1.0,
      'hueWidth': hueWidth,
      'satMin': satMin,
      'satMax': satMax,
      'lumaMin': lumaMin,
      'lumaMax': lumaMax,
      'feather': feather,
      'blur': blur,
      'exposure': exposure.toDouble(),
      'saturation': saturation.toDouble(),
      'hueShift': hueShift.toDouble(),
    };
  }

  String get signature =>
      'q:${hueCenter ?? -1},$hueWidth,$satMin,$satMax,'
      '$lumaMin,$lumaMax,$feather,$blur,'
      '$exposure,$saturation,$hueShift';
}

class GradeSettings {
  const GradeSettings({
    this.exposure = 0,
    this.contrast = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.whites = 0,
    this.blacks = 0,
    this.brilliance = 0,
    this.fade = 0,
    this.saturation = 0,
    this.vibrance = 0,
    this.temperature = 0,
    this.tint = 0,
    this.vignette = 0,
    this.grain = 0,
    this.clarity = 0,
    this.texture = 0,
    this.dehaze = 0,
    this.glow = 0,
    this.defringe = 0,
    this.vignetteMidpoint = 50,
    this.vignetteFeather = 50,
    this.vignetteRoundness = 0,
    this.grainSize = 25,
    this.grainRoughness = 50,
    this.polish = 0,
    this.noiseReduction = 0,
    this.nrLuminance = 0,
    this.nrColor = 0,
    this.nrDetail = 50,
    this.nrAuto = 0,
    this.sharpen = 0,
    this.sharpenRadius = 10,
    this.sharpenDetail = 25,
    this.sharpenMasking = 0,
    this.caRed = 0,
    this.caBlue = 0,
    this.perspectiveH = 0,
    this.perspectiveV = 0,
    this.hsl = const <int>[],
    this.curves = const <int>[],
    this.wheels = const <double>[],
    this.qualifier,
  });

  factory GradeSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const GradeSettings();
    int read(String key) =>
        ((json[key] as num?)?.toInt() ?? 0).clamp(-100, 100);
    int readAmount(String key) =>
        ((json[key] as num?)?.toInt() ?? 0).clamp(0, 100);
    List<int> readList(String key, int length) {
      final List<dynamic>? raw = json[key] as List<dynamic>?;
      if (raw == null) return const <int>[];
      return <int>[
        for (int i = 0; i < length; i++)
          i < raw.length
              ? ((raw[i] as num?)?.toInt() ?? 0).clamp(-100, 100)
              : 0,
      ];
    }

    List<double> readWheels() {
      final List<dynamic>? raw = json['wheels'] as List<dynamic>?;
      if (raw == null) return const <double>[];
      return <double>[
        for (int i = 0; i < 9; i++)
          i < raw.length
              ? (((raw[i] as num?)?.toDouble() ?? 0.0).clamp(-1.0, 1.0))
                  .toDouble()
              : 0.0,
      ];
    }

    return GradeSettings(
      exposure: read('exposure'),
      contrast: read('contrast'),
      highlights: read('highlights'),
      shadows: read('shadows'),
      whites: read('whites'),
      blacks: read('blacks'),
      brilliance: read('brilliance'),
      fade: read('fade'),
      saturation: read('saturation'),
      vibrance: read('vibrance'),
      temperature: read('temperature'),
      tint: read('tint'),
      vignette: read('vignette'),
      grain: readAmount('grain'),
      clarity: read('clarity'),
      texture: read('texture'),
      dehaze: read('dehaze'),
      glow: readAmount('glow'),
      defringe: readAmount('defringe'),
      vignetteMidpoint: ((json['vignetteMidpoint'] as num?)?.toInt() ?? 50).clamp(0,100),
      vignetteFeather: ((json['vignetteFeather'] as num?)?.toInt() ?? 50).clamp(0,100),
      vignetteRoundness: read('vignetteRoundness'),
      grainSize: ((json['grainSize'] as num?)?.toInt() ?? 25).clamp(0,100),
      grainRoughness: ((json['grainRoughness'] as num?)?.toInt() ?? 50).clamp(0,100),
      polish: readAmount('polish'),
      noiseReduction: readAmount('noiseReduction'),
      nrLuminance: readAmount('nrLuminance'),
      nrColor: readAmount('nrColor'),
      nrDetail: ((json['nrDetail'] as num?)?.toInt() ?? 50)
          .clamp(0, 100),
      nrAuto: readAmount('nrAuto'),
      sharpen: readAmount('sharpen'),
      sharpenRadius: ((json['sharpenRadius'] as num?)?.toInt() ?? 10).clamp(5, 30),
      sharpenDetail: readAmount('sharpenDetail') == 0 && json['sharpenDetail'] == null ? 25 : readAmount('sharpenDetail'),
      sharpenMasking: readAmount('sharpenMasking'),
      caRed: read('caRed'),
      caBlue: read('caBlue'),
      perspectiveH: read('perspectiveH'),
      perspectiveV: read('perspectiveV'),
      hsl: readList('hsl', 24),
      curves: readList('curves', 12),
      wheels: readWheels(),
      qualifier: json['qualifier'] is Map<String, dynamic>
          ? QualifierSettings.fromJson(
              json['qualifier'] as Map<String, dynamic>)
          : null,
    );
  }

  // Light group.
  final int exposure;
  final int contrast;
  final int highlights;
  final int shadows;
  final int whites;
  final int blacks;
  final int brilliance;
  final int fade;

  // Color group.
  final int saturation;
  final int vibrance;
  final int temperature;
  final int tint;

  // Effects group (spatial, GL/CPU grade pass only). Texture/
  // Clarity/Dehaze and Vignette amount are signed -100..100
  // like the reference panel (negative clarity softens,
  // negative dehaze adds haze, negative vignette lightens
  // corners); grain/glow are amounts 0..100. Detail fields
  // shape vignette/grain and are neutral on their own.
  final int vignette;
  final int grain;
  final int clarity;
  final int texture;
  final int dehaze;
  final int glow;
  /// Optics defringe/CA amount 0..100 (2026-12-24).
  final int defringe;
  final int vignetteMidpoint;
  final int vignetteFeather;
  final int vignetteRoundness;
  final int grainSize;
  final int grainRoughness;

  /// Frequency-separation polish 0..100 (Sheroz 2026-12-11:
  /// upgrade everything). Spatial stage — tone evening +
  /// shadow lift + noise-gated soft-limited detail (v7 gentle
  /// recipe in tools/color_grade.py _apply_polish /
  /// clarity_tools polish). Cannot bake into the LUT; rides
  /// spatialParams to the native grade pass, which must
  /// implement it (queued native work — until then the value
  /// is stored/merged but has no visual effect in-app).
  final int polish;

  /// The legacy single noise-reduction amount (pre-split
  /// projects carry only this). Kept as a mirror of
  /// [effNrLuminance] once the split sliders are touched.
  final int noiseReduction;

  /// The split NR parameters (Color Studio fix rounds):
  /// luminance and color strengths 0..100, and detail
  /// 0..100 with the toolbox's neutral at 50 (it shapes the
  /// bilateral's sigmaColor; on its own it changes nothing,
  /// exactly as color_grade.py's neutrality check ignores
  /// detail). All three default to the legacy fold-in — see
  /// the effective getters.
  final int nrLuminance;
  final int nrColor;
  final int nrDetail;

  /// Noise-aware auto NR 0..100 (2026-12-24): measures the
  /// picture's noise and maps it to the proven luminance/
  /// color/detail settings; clean pictures stay exact.
  final int nrAuto;

  final int sharpen;

  /// Sharpen detail controls (2026-12-25, Lightroom Detail
  /// panel): radius in tenths of a pixel at a 1080 long edge
  /// (5..30, neutral 10 = 1.0px), detail 0..100 (neutral 25:
  /// noise threshold + halo allowance), masking 0..100
  /// (edges only). Shape the sharpen stage; neutral alone.
  final int sharpenRadius;
  final int sharpenDetail;
  final int sharpenMasking;

  /// Radial chromatic-aberration correction -100..100
  /// (2026-12-25): red/blue channel radial scale
  /// 1 + v * 0.00006 about the frame centre. Auto CA in
  /// Optics measures them from the frame.
  final int caRed;
  final int caBlue;

  /// True when the split NR fields carry the grade's NR
  /// (either split strength set).
  bool get _nrSplitActive => nrLuminance != 0 || nrColor != 0;

  /// Effective NR luminance: the split value when the split
  /// is active, else the legacy single amount.
  int get effNrLuminance =>
      _nrSplitActive ? nrLuminance : noiseReduction;

  /// Effective NR color: the split value when active, else
  /// 0 — the native side's chroma floor (max(color,
  /// 0.75·luminance)) still smooths chroma for legacy grades.
  int get effNrColor => _nrSplitActive ? nrColor : 0;

  /// Effective NR detail: the split value when active, else
  /// the toolbox default 50.
  int get effNrDetail => _nrSplitActive ? nrDetail : 50;

  // Geometry group (−100..+100, GL/CPU grade pass only).
  final int perspectiveH;
  final int perspectiveV;

  /// HSL mixer: 24 ints — for each band in [kHslBandNames]
  /// order, (hue, saturation, luminance), each −100..+100.
  /// Empty (the default) reads as all-zero via [hslAt].
  final List<int> hsl;

  /// Tone curves: 12 ints — for each channel in
  /// [kCurveChannelNames] order, (shadows, midtones, highlights),
  /// each −100..+100. Empty reads as all-zero via [curveAt].
  final List<int> curves;

  /// Colour wheels (glow-up round, 2026-12-05): three
  /// luma-band tints — shadows, midtones, highlights — each
  /// an [r, g, b] triple in −1..1, stored flat as 9 doubles.
  /// A port of color_grade.py's color_wheels in its v3 form
  /// (balance 0, blending 1, no global wheel — the app
  /// exposes exactly the three band wheels). Empty reads as
  /// all-zero via [wheelAt].
  final List<double> wheels;

  /// The Qualifier (range mask + scoped mini-grade, +85), or
  /// null when off. See [QualifierSettings]. Applied after the
  /// base grade in the LUT bake, and per-pixel (with matte
  /// blur) by the native photo compositor.
  final QualifierSettings? qualifier;

  /// One HSL mixer value: [band] 0..7, [component] 0 = hue,
  /// 1 = saturation, 2 = luminance.
  int hslAt(int band, int component) {
    final int i = band * 3 + component;
    return (i >= 0 && i < hsl.length) ? hsl[i] : 0;
  }

  /// One tone-curve value: [channel] 0..3 (master, R, G, B),
  /// [point] 0 = shadows, 1 = midtones, 2 = highlights.
  int curveAt(int channel, int point) {
    final int i = channel * 3 + point;
    return (i >= 0 && i < curves.length) ? curves[i] : 0;
  }

  GradeSettings withHsl(int band, int component, int value) {
    final List<int> next = <int>[
      for (int b = 0; b < 8; b++)
        for (int c = 0; c < 3; c++) hslAt(b, c),
    ];
    next[band * 3 + component] = value.clamp(-100, 100);
    return copyWith(hsl: next);
  }

  GradeSettings withCurve(int channel, int point, int value) {
    final List<int> next = <int>[
      for (int ch = 0; ch < 4; ch++)
        for (int pt = 0; pt < 3; pt++) curveAt(ch, pt),
    ];
    next[channel * 3 + point] = value.clamp(-100, 100);
    return copyWith(curves: next);
  }

  /// One colour-wheel tint component: [band] 0 = shadows,
  /// 1 = midtones, 2 = highlights; [channel] 0 = r, 1 = g,
  /// 2 = b. Out-of-range reads as 0 (the neutral tint).
  double wheelAt(int band, int channel) {
    final int i = band * 3 + channel;
    return (i >= 0 && i < wheels.length) ? wheels[i] : 0.0;
  }

  /// This grade with one wheel's tint replaced (components
  /// clamped to the toolbox's −1..1).
  GradeSettings withWheelTint(int band, double r, double g, double b) {
    final List<double> next = <double>[
      for (int bb = 0; bb < 3; bb++)
        for (int c = 0; c < 3; c++) wheelAt(bb, c),
    ];
    next[band * 3] = r.clamp(-1.0, 1.0).toDouble();
    next[band * 3 + 1] = g.clamp(-1.0, 1.0).toDouble();
    next[band * 3 + 2] = b.clamp(-1.0, 1.0).toDouble();
    return copyWith(wheels: next);
  }

  bool get _wheelsNeutral {
    for (int b = 0; b < 3; b++) {
      for (int c = 0; c < 3; c++) {
        if (wheelAt(b, c) != 0) return false;
      }
    }
    return true;
  }

  bool get _hslNeutral {
    for (int b = 0; b < 8; b++) {
      for (int c = 0; c < 3; c++) {
        if (hslAt(b, c) != 0) return false;
      }
    }
    return true;
  }

  bool get _curvesNeutral {
    for (int ch = 0; ch < 4; ch++) {
      for (int pt = 0; pt < 3; pt++) {
        if (curveAt(ch, pt) != 0) return false;
      }
    }
    return true;
  }

  /// True when every parameter sits at neutral — no grade.
  bool get isNeutral =>
      exposure == 0 &&
      contrast == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      whites == 0 &&
      blacks == 0 &&
      brilliance == 0 &&
      fade == 0 &&
      saturation == 0 &&
      vibrance == 0 &&
      temperature == 0 &&
      tint == 0 &&
      vignette == 0 &&
      grain == 0 &&
      clarity == 0 &&
      texture == 0 &&
      dehaze == 0 &&
      glow == 0 &&
      defringe == 0 &&
      polish == 0 &&
      noiseReduction == 0 &&
      nrLuminance == 0 &&
      nrColor == 0 &&
      nrAuto == 0 &&
      sharpen == 0 &&
      caRed == 0 &&
      caBlue == 0 &&
      perspectiveH == 0 &&
      perspectiveV == 0 &&
      _hslNeutral &&
      _curvesNeutral &&
      _wheelsNeutral &&
      !(qualifier?.hasMiniEffect ?? false);

  /// True when a LUT-expressible parameter is set (the point
  /// ops, the HSL mixer, or the tone curves).
  bool get hasLutEffect =>
      exposure != 0 ||
      contrast != 0 ||
      highlights != 0 ||
      shadows != 0 ||
      whites != 0 ||
      blacks != 0 ||
      brilliance != 0 ||
      fade != 0 ||
      saturation != 0 ||
      vibrance != 0 ||
      temperature != 0 ||
      tint != 0 ||
      !_hslNeutral ||
      !_curvesNeutral ||
      !_wheelsNeutral ||
      (qualifier?.hasMiniEffect ?? false);

  /// True when a spatial Effect is set (vignette / grain /
  /// clarity / noise reduction / sharpen) — these need the
  /// native grade pass, never the LUT.
  bool get hasSpatial =>
      vignette != 0 ||
      grain > 0 ||
      clarity != 0 ||
      texture != 0 ||
      dehaze != 0 ||
      glow > 0 ||
      defringe > 0 ||
      polish > 0 ||
      effNrLuminance > 0 ||
      effNrColor > 0 ||
      nrAuto > 0 ||
      sharpen > 0 ||
      caRed != 0 ||
      caBlue != 0;

  /// True when a perspective tilt is set.
  bool get hasGeometry => perspectiveH != 0 || perspectiveV != 0;

  /// A compact identity of every value, used as the cache key
  /// for graded preview stills and filmstrip thumbnails.
  String get signature {
    final StringBuffer b = StringBuffer()
      ..write('$exposure,$contrast,$highlights,$shadows,'
          '$whites,$blacks,$brilliance,$fade,$saturation,$vibrance,'
          '$temperature,$tint|$vignette,$grain,$clarity,$texture,$dehaze,$glow,'
          '$vignetteMidpoint,$vignetteFeather,$vignetteRoundness,$grainSize,$grainRoughness,$polish,$defringe,'
          '$effNrLuminance,$effNrColor,$effNrDetail,$nrAuto,$sharpen,$sharpenRadius,$sharpenDetail,$sharpenMasking,$caRed,$caBlue|'
          '$perspectiveH,$perspectiveV|');
    for (int i = 0; i < 8; i++) {
      for (int c = 0; c < 3; c++) {
        b.write('${hslAt(i, c)},');
      }
    }
    b.write('|');
    for (int i = 0; i < 4; i++) {
      for (int c = 0; c < 3; c++) {
        b.write('${curveAt(i, c)},');
      }
    }
    b.write('|');
    for (int i = 0; i < 3; i++) {
      for (int c = 0; c < 3; c++) {
        b.write('${wheelAt(i, c)},');
      }
    }
    b.write('|${qualifier?.signature ?? 'q:off'}');
    return b.toString();
  }

  /// The spatial/geometry parameters as the flat map the native
  /// grade passes (GL video pass + CPU still pass) consume, in
  /// unit space: amounts 0..1, perspective −1..1. [mask] is the
  /// project's mask-blur region, when one is set. Returns null
  /// when nothing spatial, geometric, or masked is active — the
  /// caller then skips the native grade pass entirely.
  ///
  /// Noise reduction rides as the split triple (the legacy
  /// 'noiseReduction' key carries the effective luminance, so
  /// an older native build still denoises), and 'shadowGuard'
  /// carries the toolbox's always-on shadow chroma guard
  /// strength (color_grade.py's shadow_guard default 1.0). The
  /// guard only rides when this map exists at all — a
  /// LUT-only grade renders through the LUT alone, without the
  /// guard; see the ship report for that scoping.
  Map<String, Object?>? spatialParams(MaskBlurRegion? mask) {
    if (!hasSpatial && !hasGeometry && mask == null) return null;
    return <String, Object?>{
      'vignette': vignette / 100.0,
      'grain': grain / 100.0,
      'clarity': clarity / 100.0,
      'texture': texture / 100.0,
      'dehaze': dehaze / 100.0,
      'glow': glow / 100.0,
      'defringe': defringe / 100.0,
      'vignetteMidpoint': vignetteMidpoint / 100.0,
      'vignetteFeather': vignetteFeather / 100.0,
      'vignetteRoundness': vignetteRoundness / 100.0,
      'grainSize': grainSize / 100.0,
      'grainRoughness': grainRoughness / 100.0,
      'polish': polish / 100.0,
      'noiseReduction': effNrLuminance / 100.0,
      'nrLuminance': effNrLuminance / 100.0,
      'nrColor': effNrColor / 100.0,
      'nrDetail': effNrDetail / 100.0,
      'nrAuto': nrAuto / 100.0,
      'shadowGuard': 1.0,
      'sharpen': sharpen / 100.0,
      'sharpenRadius': sharpenRadius / 10.0,
      'sharpenDetail': sharpenDetail / 100.0,
      'sharpenMasking': sharpenMasking / 100.0,
      'caRed': caRed / 100.0,
      'caBlue': caBlue / 100.0,
      'perspectiveH': perspectiveH / 100.0,
      'perspectiveV': perspectiveV / 100.0,
      if (mask != null) 'mask': mask.toSpatialMap(),
    };
  }

  GradeSettings copyWith({
    int? exposure,
    int? contrast,
    int? highlights,
    int? shadows,
    int? whites,
    int? blacks,
    int? brilliance,
    int? fade,
    int? saturation,
    int? vibrance,
    int? temperature,
    int? tint,
    int? vignette,
    int? grain,
    int? clarity,
    int? texture,
    int? dehaze,
    int? glow,
    int? defringe,
    int? vignetteMidpoint,
    int? vignetteFeather,
    int? vignetteRoundness,
    int? grainSize,
    int? grainRoughness,
    int? polish,
    int? noiseReduction,
    int? nrLuminance,
    int? nrColor,
    int? nrDetail,
    int? nrAuto,
    int? sharpen,
    int? sharpenRadius,
    int? sharpenDetail,
    int? sharpenMasking,
    int? caRed,
    int? caBlue,
    int? perspectiveH,
    int? perspectiveV,
    List<int>? hsl,
    List<int>? curves,
    List<double>? wheels,
    QualifierSettings? qualifier,
    bool clearQualifier = false,
  }) {
    return GradeSettings(
      exposure: exposure ?? this.exposure,
      contrast: contrast ?? this.contrast,
      highlights: highlights ?? this.highlights,
      shadows: shadows ?? this.shadows,
      whites: whites ?? this.whites,
      blacks: blacks ?? this.blacks,
      brilliance: brilliance ?? this.brilliance,
      fade: fade ?? this.fade,
      saturation: saturation ?? this.saturation,
      vibrance: vibrance ?? this.vibrance,
      temperature: temperature ?? this.temperature,
      tint: tint ?? this.tint,
      vignette: vignette ?? this.vignette,
      grain: grain ?? this.grain,
      clarity: clarity ?? this.clarity,
      texture: texture ?? this.texture,
      dehaze: dehaze ?? this.dehaze,
      glow: glow ?? this.glow,
      defringe: defringe ?? this.defringe,
      vignetteMidpoint: vignetteMidpoint ?? this.vignetteMidpoint,
      vignetteFeather: vignetteFeather ?? this.vignetteFeather,
      vignetteRoundness: vignetteRoundness ?? this.vignetteRoundness,
      grainSize: grainSize ?? this.grainSize,
      grainRoughness: grainRoughness ?? this.grainRoughness,
      polish: polish ?? this.polish,
      noiseReduction: noiseReduction ?? this.noiseReduction,
      nrLuminance: nrLuminance ?? this.nrLuminance,
      nrColor: nrColor ?? this.nrColor,
      nrDetail: nrDetail ?? this.nrDetail,
      nrAuto: nrAuto ?? this.nrAuto,
      sharpen: sharpen ?? this.sharpen,
      sharpenRadius: sharpenRadius ?? this.sharpenRadius,
      sharpenDetail: sharpenDetail ?? this.sharpenDetail,
      sharpenMasking: sharpenMasking ?? this.sharpenMasking,
      caRed: caRed ?? this.caRed,
      caBlue: caBlue ?? this.caBlue,
      perspectiveH: perspectiveH ?? this.perspectiveH,
      perspectiveV: perspectiveV ?? this.perspectiveV,
      hsl: hsl ?? this.hsl,
      curves: curves ?? this.curves,
      wheels: wheels ?? this.wheels,
      qualifier: clearQualifier ? null : (qualifier ?? this.qualifier),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'exposure': exposure,
      'contrast': contrast,
      'highlights': highlights,
      'shadows': shadows,
      'whites': whites,
      'blacks': blacks,
      'brilliance': brilliance,
      'fade': fade,
      'saturation': saturation,
      'vibrance': vibrance,
      'temperature': temperature,
      'tint': tint,
      // The spatial/geometry keys are written only while set, so
      // a purely-LUT grade keeps its pre-round-2 shape.
      if (vignette != 0) 'vignette': vignette,
      if (grain != 0) 'grain': grain,
      if (clarity != 0) 'clarity': clarity,
      if (texture != 0) 'texture': texture,
      if (dehaze != 0) 'dehaze': dehaze,
      if (glow != 0) 'glow': glow,
      if (defringe != 0) 'defringe': defringe,
      if (vignetteMidpoint != 50) 'vignetteMidpoint': vignetteMidpoint,
      if (vignetteFeather != 50) 'vignetteFeather': vignetteFeather,
      if (vignetteRoundness != 0) 'vignetteRoundness': vignetteRoundness,
      if (grainSize != 25) 'grainSize': grainSize,
      if (grainRoughness != 50) 'grainRoughness': grainRoughness,
      if (polish != 0) 'polish': polish,
      if (noiseReduction != 0) 'noiseReduction': noiseReduction,
      if (nrLuminance != 0) 'nrLuminance': nrLuminance,
      if (nrColor != 0) 'nrColor': nrColor,
      if (nrDetail != 50) 'nrDetail': nrDetail,
      if (nrAuto != 0) 'nrAuto': nrAuto,
      if (sharpen != 0) 'sharpen': sharpen,
      if (sharpenRadius != 10) 'sharpenRadius': sharpenRadius,
      if (sharpenDetail != 25) 'sharpenDetail': sharpenDetail,
      if (sharpenMasking != 0) 'sharpenMasking': sharpenMasking,
      if (caRed != 0) 'caRed': caRed,
      if (caBlue != 0) 'caBlue': caBlue,
      if (perspectiveH != 0) 'perspectiveH': perspectiveH,
      if (perspectiveV != 0) 'perspectiveV': perspectiveV,
      if (!_hslNeutral)
        'hsl': <int>[
          for (int b = 0; b < 8; b++)
            for (int c = 0; c < 3; c++) hslAt(b, c),
        ],
      if (!_curvesNeutral)
        'curves': <int>[
          for (int ch = 0; ch < 4; ch++)
            for (int pt = 0; pt < 3; pt++) curveAt(ch, pt),
        ],
      if (!_wheelsNeutral)
        'wheels': <double>[
          for (int b = 0; b < 3; b++)
            for (int c = 0; c < 3; c++) wheelAt(b, c),
        ],
      if (qualifier != null) 'qualifier': qualifier!.toJson(),
    };
  }
}

/// The project's mask-blur region (M3, Color & Image tab): one
/// rectangle or oval of the frame that the native grade pass
/// blurs, with a feathered edge. [x] / [y] / [w] / [h] are frame
/// fractions (the region's top-left corner and size, y down —
/// the stage's drag coordinates). [strength] 0..100 maps to the
/// pass's bounded blur radius; [feather] 0..100 is the edge
/// softness as a fraction of the region's smaller side. Set by
/// dragging on the stage in the Mask Blur panel's draw mode.
/// Project-level (one region per project), like the grade.
class MaskBlurRegion {
  const MaskBlurRegion({
    required this.shape,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.feather = 30,
    this.strength = 60,
    this.mode = 'mask',
  });

  factory MaskBlurRegion.fromJson(Map<String, dynamic>? json) {
    if (json == null) {
      return const MaskBlurRegion(
          shape: 'rect', x: 0.25, y: 0.25, w: 0.5, h: 0.5);
    }
    double readD(String key, double fallback) =>
        ((json[key] as num?)?.toDouble() ?? fallback).clamp(0.0, 1.0);
    return MaskBlurRegion(
      shape: (json['shape'] as String?) == 'oval' ? 'oval' : 'rect',
      x: readD('x', 0.25),
      y: readD('y', 0.25),
      w: readD('w', 0.5),
      h: readD('h', 0.5),
      feather: ((json['feather'] as num?)?.toInt() ?? 30).clamp(0, 100),
      strength: ((json['strength'] as num?)?.toInt() ?? 60).clamp(0, 100),
      mode: (json['mode'] as String?) == 'lens' ? 'lens' : 'mask',
    );
  }

  /// 'rect' or 'oval'.
  final String shape;
  final double x;
  final double y;
  final double w;
  final double h;
  final int feather;
  final int strength;

  /// 'mask' blurs INSIDE the region; 'lens' (2026-12-25) keeps
  /// the region sharp as the subject and disc-blurs OUTSIDE it
  /// with highlight bloom — bokeh, not gaussian smear.
  final String mode;

  String get signature =>
      '$shape,${x.toStringAsFixed(3)},${y.toStringAsFixed(3)},'
      '${w.toStringAsFixed(3)},${h.toStringAsFixed(3)},$feather,$strength,$mode';

  MaskBlurRegion copyWith({
    String? shape,
    double? x,
    double? y,
    double? w,
    double? h,
    int? feather,
    int? strength,
    String? mode,
  }) {
    return MaskBlurRegion(
      shape: shape ?? this.shape,
      x: x ?? this.x,
      y: y ?? this.y,
      w: w ?? this.w,
      h: h ?? this.h,
      feather: feather ?? this.feather,
      strength: strength ?? this.strength,
      mode: mode ?? this.mode,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'shape': shape,
      'x': x,
      'y': y,
      'w': w,
      'h': h,
      'feather': feather,
      'strength': strength,
      if (mode != 'mask') 'mode': mode,
    };
  }

  /// The region as the native grade passes consume it: fractions
  /// as-is, feather/strength in unit space.
  Map<String, Object?> toSpatialMap() {
    return <String, Object?>{
      'shape': shape,
      'x': x,
      'y': y,
      'w': w,
      'h': h,
      'feather': feather / 100.0,
      'strength': strength / 100.0,
      'mode': mode,
    };
  }
}

/// A single Vydra project (M2 slice 1).
///
/// Deliberately minimal at the spine: a name, a creation time, a
/// kind, and the imported media. The cut model hangs off it: first
/// a persisted trim range, then kept segments of one source, and
/// since the multi-clip round a list of [EditClip]s (each a
/// range of its own source) plus extra tracks — first a single
/// V2/A2 pair, since the repeatable-tracks round a list of video
/// tracks and a list of audio tracks ([vTracks] / [aTracks]).
/// The legacy fields stay readable forever — see [clips].
class Project {
  Project({
    required this.id,
    required this.name,
    required this.createdAt,
    this.kind = 'video',
    this.sourceVideoPath,
    this.thumbnailPath,
    this.timelineZoom,
    this.photoDoc,
    this.audioDoc,
    this.designDoc,
    this.trimStartMs,
    this.trimEndMs,
    this.segments,
    this.muted = false,
    this.clips,
    this.hasV2 = false,
    this.hasA2 = false,
    this.v2Clips,
    this.a2Clips,
    this.vTracks,
    this.aTracks,
    this.aTrackMuted = const <bool>[],
    this.filmstripColor = true,
    this.texts = const <TextItem>[],
    this.exportPreset = 'source',
    this.gradeLayers = const <GradeLayer>[GradeLayer()],
    this.maskBlur,
    this.normalizeAudio = false,
    this.beatGrid,
    this.snapToBeat = false,
    this.imageOverlays = const <ImageOverlay>[],
    this.particles = const <ParticleLayer>[],
    this.splitScreen,
    this.trackedPoints = const <TrackedPoint>[],
    this.nulls = const <NullLayer>[],
    this.camera = const CameraSpec(),
    this.shapeLayers = const <ShapeLayer>[],
  });

  /// Parses one saved track list (a list of clip lists) for the
  /// repeatable-tracks model; null when the key is absent.
  static List<List<OverlayClip>>? _parseTracks(dynamic raw) {
    if (raw is! List<dynamic>) return null;
    return raw
        .map(
          (dynamic track) => (track as List<dynamic>)
              .map(
                (dynamic e) =>
                    OverlayClip.fromJson(e as Map<String, dynamic>),
              )
              .toList(),
        )
        .toList();
  }

  /// The repeatable-tracks form of one legacy single track: the
  /// track exists when its flag was set, holding its saved clips
  /// (possibly none). No flag, no track.
  static List<List<OverlayClip>> _migrateLegacyTrack(
    bool existed,
    List<dynamic>? rawClips,
  ) {
    if (!existed) return <List<OverlayClip>>[];
    return <List<OverlayClip>>[
      (rawClips ?? const <dynamic>[])
          .map(
            (dynamic e) => OverlayClip.fromJson(e as Map<String, dynamic>),
          )
          .toList(),
    ];
  }

  factory Project.fromJson(Map<String, dynamic> json) {
    final List<dynamic>? rawSegments = json['segments'] as List<dynamic>?;
    final List<dynamic>? rawClips = json['clips'] as List<dynamic>?;
    final List<dynamic>? rawV2 = json['v2Clips'] as List<dynamic>?;
    final List<dynamic>? rawA2 = json['a2Clips'] as List<dynamic>?;
    return Project(
      id: json['id'] as String,
      name: json['name'] as String,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      // Projects saved before kinds existed load as video projects.
      kind: json['kind'] as String? ?? 'video',
      sourceVideoPath: json['sourceVideoPath'] as String?,
      thumbnailPath: json['thumbnailPath'] as String?,
      timelineZoom: (json['timelineZoom'] as num?)?.toDouble(),
      photoDoc: json['photoDoc'] is Map
          ? PhotoDoc.fromJson(Map<String, Object?>.from(
              (json['photoDoc'] as Map).map(
                  (k, v) => MapEntry(k.toString(), v))))
          : null,
      audioDoc: json['audioDoc'] is Map
          ? AudioDoc.fromJson(Map<String, Object?>.from(
              (json['audioDoc'] as Map).map(
                  (k, v) => MapEntry(k.toString(), v))))
          : null,
      designDoc: json['designDoc'] is Map
          ? Map<String, dynamic>.from(
              (json['designDoc'] as Map).map(
                  (k, v) => MapEntry(k.toString(), v)))
          : null,
      trimStartMs: (json['trimStartMs'] as num?)?.toInt(),
      trimEndMs: (json['trimEndMs'] as num?)?.toInt(),
      // Projects saved before parts existed have no 'segments' key:
      // null means "fall back to the trim range (or the whole clip)",
      // which the editor converts on load — old files keep working.
      segments: rawSegments
          ?.map(
            (dynamic e) => ClipSegment.fromJson(e as Map<String, dynamic>),
          )
          .toList(),
      // Projects saved before mute existed have no 'muted' key:
      // they load unmuted.
      muted: json['muted'] as bool? ?? false,
      // The multi-clip V1 model. Null means the project predates
      // it: the editor migrates the legacy trim/segments form into
      // clips on load (losslessly — every kept segment becomes one
      // clip of the same source) and persists the new form. The
      // legacy keys keep being READ forever; they are only written
      // while a project has not been migrated yet.
      clips: rawClips
          ?.map(
            (dynamic e) => EditClip.fromJson(e as Map<String, dynamic>),
          )
          .toList(),
      // Extra tracks (V2 overlay / A2 extra audio). Projects saved
      // before tracks existed have neither key: no extra tracks.
      hasV2: json['hasV2'] as bool? ?? false,
      hasA2: json['hasA2'] as bool? ?? false,
      v2Clips: rawV2
          ?.map(
            (dynamic e) => OverlayClip.fromJson(e as Map<String, dynamic>),
          )
          .toList(),
      a2Clips: rawA2
          ?.map(
            (dynamic e) => OverlayClip.fromJson(e as Map<String, dynamic>),
          )
          .toList(),
      // The repeatable-tracks model (V2, V3, … / A2, A3, …).
      // When the saved form already carries it, it wins. Otherwise
      // it is MIGRATED here, losslessly, from the legacy
      // single-track form: hasV2 + v2Clips become the first video
      // track's clip list, hasA2 + a2Clips the first audio
      // track's. A project saved before tracks existed migrates
      // to no tracks at all.
      vTracks:
          _parseTracks(json['vTracks']) ??
          _migrateLegacyTrack(json['hasV2'] as bool? ?? false, rawV2),
      aTracks:
          _parseTracks(json['aTracks']) ??
          _migrateLegacyTrack(json['hasA2'] as bool? ?? false, rawA2),
      // Per-track mute for the extra audio tracks, parallel to
      // aTracks (index 0 is A2's mute, …). Projects saved before
      // per-track mute existed have no key: every track is live.
      // The list is stored as saved; the editor fits it to the
      // track count on load (missing entries are live).
      aTrackMuted: (json['aTrackMuted'] as List<dynamic>?)
              ?.map((dynamic e) => e as bool)
              .toList() ??
          const <bool>[],
      // Filmstrip thumbnails are always colour (Sheroz
      // 2026-12-21: B/W dot removed); legacy key ignored.
      filmstripColor: true,
      // Projects saved before text overlays existed have no
      // 'texts' key: no overlays.
      texts: (json['texts'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    TextItem.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <TextItem>[],
      // Projects saved before export presets existed have no
      // key: they export at the source's own frame ('source').
      // Unknown ids also fall back to 'source' in the editor.
      exportPreset: json['exportPreset'] as String? ?? 'source',
      // The grade stack: the 'gradeLayers' list when present;
      // a legacy single 'grade' becomes one layer at full
      // strength; no key at all (pre-grading projects) means
      // the default untouched layer.
      gradeLayers: () {
        final List<GradeLayer> parsed =
            parseGradeLayers(json['gradeLayers'], json['grade']);
        return parsed.isEmpty
            ? const <GradeLayer>[GradeLayer()]
            : parsed;
      }(),
      // Projects saved before mask blur existed have no
      // 'maskBlur' key: no region.
      maskBlur: json['maskBlur'] == null
          ? null
          : MaskBlurRegion.fromJson(
              json['maskBlur'] as Map<String, dynamic>?),
      // Projects saved before the Audio tab existed have none of
      // these keys: no normalize, no beat grid, no snapping.
      normalizeAudio: json['normalizeAudio'] as bool? ?? false,
      beatGrid: json['beat_grid'] == null
          ? null
          : BeatGrid.fromJson(json['beat_grid'] as Map<String, dynamic>),
      snapToBeat: json['snapToBeat'] as bool? ?? false,
      // Projects saved before the Effects & Tracking tab
      // existed have none of these keys: no image overlays, no
      // particles, no split screen, no tracked points.
      imageOverlays: (json['imageOverlays'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    ImageOverlay.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <ImageOverlay>[],
      particles: (json['particles'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    ParticleLayer.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <ParticleLayer>[],
      splitScreen: json['splitScreen'] == null
          ? null
          : SplitScreenSpec.fromJson(
              json['splitScreen'] as Map<String, dynamic>),
      trackedPoints: (json['trackedPoints'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    TrackedPoint.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <TrackedPoint>[],
      // Projects saved before Nulls existed have no key: no
      // nulls, and every layer reads as unlinked.
      nulls: (json['nulls'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    NullLayer.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <NullLayer>[],
      // Projects saved before the Camera round have no key:
      // the camera is off and still.
      camera: CameraSpec.fromJson(
        json['camera'] as Map<String, dynamic>?,
      ),
      // Projects saved before Phase 3 have no key: no vector
      // layers.
      shapeLayers: (json['shapeLayers'] as List<dynamic>?)
              ?.map(
                (dynamic e) =>
                    ShapeLayer.fromJson(e as Map<String, dynamic>),
              )
              .toList() ??
          const <ShapeLayer>[],
    );
  }

  final String id;
  String name;
  final DateTime createdAt;

  /// Project kind: 'video' or 'photo'. Photo projects hold one still
  /// image in [sourceVideoPath] and skip the video-only tools.
  final String kind;

  bool get isPhoto => kind == 'photo';
  bool get isAudio => kind == 'audio';
  bool get isDesign => kind == 'design';

  /// Path of the imported source media on this device (a video clip,
  /// or a still image for photo projects), or null.
  String? sourceVideoPath;

  /// The project's chosen thumbnail image (M4 Best Thumbnail),
  /// a file in the project's media directory. Null means the
  /// project list shows the plain icon. Written only while set,
  /// so older projects load unchanged.
  String? thumbnailPath;

  /// The timeline zoom for this project (Phase 5), in pixels
  /// per second of edit. Null means "fit the whole edit in the
  /// lane width" — the historical behaviour, and what older
  /// projects load as. A view setting, not an edit: it persists
  /// with the project but is not part of undo history.
  double? timelineZoom;

  /// The photo document (Phase 6, Photo Editor): canvas +
  /// layer stack for photo projects. Null for video projects
  /// and for photo projects saved before the layer editor —
  /// those migrate to a one-layer stack on first open. Written
  /// only while set, so older projects load unchanged.
  PhotoDoc? photoDoc;

  /// The audio document (Phase 7, Audio Editor): the track
  /// stack for audio projects. Null for other kinds and for
  /// audio projects saved before the studio — those open with
  /// a fresh empty document. Written only while set.
  AudioDoc? audioDoc;

  /// The design document (Design Space, 2026-12-15): free
  /// canvas layers as plain JSON (design_space.dart owns the
  /// schema). Null for other kinds. Written only while set.
  Map<String, dynamic>? designDoc;

  /// The persisted trim range (M2 slice 2), as millisecond offsets into
  /// the source video. Both null means "no trim" (the full clip); the
  /// editor only stores a range once the user actually narrows it.
  int? trimStartMs;
  int? trimEndMs;

  /// The kept parts of the source clip (split + delete editing), in
  /// order. Null means the project is not in "parts" form: a single
  /// kept range is stored as the trim range above instead, and the
  /// whole clip as both null. The editor only writes a list here
  /// when two or more parts are kept; the ranges between them are
  /// the deleted parts.
  List<ClipSegment>? segments;

  /// Whether the clip's audio is muted. The preview honours it
  /// (player volume 0) and exports pass it to the engine so the
  /// rendered file carries no audio either.
  bool muted;

  /// The V1 timeline: an ordered list of clips, each a range of
  /// its own source file, played back to back. This is THE cut
  /// model since the multi-clip round. Null only on projects that
  /// have not been opened since (the editor migrates the legacy
  /// trim/segments form into this on load, then keeps it non-null).
  /// For video projects, [sourceVideoPath] mirrors the first
  /// clip's source (the header/status line and the export profile
  /// read it); it is kept in sync by the editor on every persist.
  List<EditClip>? clips;

  /// Whether the project carries the extra tracks: V2 (overlay
  /// video, stacked above V1) and A2 (extra audio, under A1).
  /// Added from the timeline's + Track menu; an empty track can be
  /// removed again by long-pressing its lane header.
  bool hasV2;
  bool hasA2;

  /// The overlay clips on V2 / the extra-audio clips on A2, in
  /// the order they were added. Null and empty both mean "no
  /// clips on that track".
  List<OverlayClip>? v2Clips;
  List<OverlayClip>? a2Clips;

  /// The extra tracks, repeatable: [vTracks] holds one clip list
  /// per extra VIDEO track (index 0 is V2, index 1 is V3, …) and
  /// [aTracks] one per extra AUDIO track (index 0 is A2, …).
  /// This is THE tracks model since the repeatable-tracks round;
  /// the legacy single-track fields above are kept as mirrors of
  /// the first track (written by the editor on every persist) and
  /// are still READ as the migration source for projects saved
  /// before this model existed — see [Project.fromJson]. Null
  /// only in memory for a project constructed by hand; fromJson
  /// always produces a (possibly empty) list.
  List<List<OverlayClip>>? vTracks;
  List<List<OverlayClip>>? aTracks;

  /// Per-extra-audio-track mute flags, parallel to [aTracks]
  /// (index 0 mutes A2, index 1 A3, …): a muted track is silent
  /// in the preview and left out of exports entirely. A1's mute
  /// is the separate project-wide [muted] flag above — A1 IS
  /// V1's audio, while these tracks are independent layers. The
  /// video tracks have no mute: overlay clips carry no audio in
  /// the preview or in exports. The editor keeps this list the
  /// same length as [aTracks]; a shorter saved list reads as
  /// "live" for the missing entries.
  List<bool> aTrackMuted;

  /// Legacy filmstrip colour flag, kept for JSON compat.
  /// Thumbnails are always colour now; value forced true.
  bool filmstripColor;

  /// The text overlays on the edit, in the order they were
  /// added (later ones paint over earlier ones where they
  /// overlap). Windows are on the EDIT clock — see [TextItem].
  List<TextItem> texts;

  /// The chosen export frame preset: 'source' (the first clip's
  /// own frame), 'reels' (1080×1920), 'youtube' (1920×1080) or
  /// 'square' (1080×1080). Non-source presets render into that
  /// frame with crop-to-fill. Chosen on the Export tab; persists
  /// per project.
  String exportPreset;

  /// The colour grade STACK (M3, layered by the R3 fix
  /// round): an ordered list of [GradeLayer]s composing into
  /// one 3D LUT in export and in the graded-still preview;
  /// the spatial/geometry fields merge (last enabled layer
  /// that sets a field wins — see [spatialMergeOf]) into the
  /// native grade pass. Never empty in the editor (the
  /// default is one untouched layer). Written to JSON only
  /// while the stack differs from that default, so ungraded
  /// projects keep their old shape.
  List<GradeLayer> gradeLayers;

  /// The mask-blur region (M3), or null when none is set.
  /// Rendered by the native grade pass at export and by the
  /// spatial still pipeline in preview. Written to JSON only
  /// while set.
  MaskBlurRegion? maskBlur;

  /// Project-level loudness normalize (the engine's
  /// set_normalize): when on, every audio render measures the
  /// clip's RMS and applies gain toward -14 LUFS (an RMS-based
  /// estimate, labelled as such in the UI — not a true LUFS
  /// meter). Changing it makes existing audio renders dirty.
  bool normalizeAudio;

  /// The project's beat grid (the engine's beat_grid), fitted by
  /// native analysis; null when none has been set. Drawn as
  /// markers on the A1 lane and used by snapping and by beat
  /// pumps without their own bpm.
  BeatGrid? beatGrid;

  /// When true, split points and trim edges snap to [beatGrid]
  /// within 90 ms (audio_tools.snap_to_beat).
  bool snapToBeat;

  /// The still-image overlays (Effects & Tracking tab), in the
  /// order they were added — later ones paint over earlier ones
  /// where they overlap, and all of them paint over the video
  /// (PiP) overlays, matching the stage's stacking.
  List<ImageOverlay> imageOverlays;

  /// The procedural particle layers (Effects & Tracking tab).
  List<ParticleLayer> particles;

  /// The split-screen setting, or null when off. Written to
  /// JSON only while set.
  SplitScreenSpec? splitScreen;

  /// The 2D point tracks (Effects & Tracking tab).
  List<TrackedPoint> trackedPoints;

  /// The null objects (the Nulls round): invisible controller
  /// layers whose keyframed transforms linked children
  /// inherit. Written to JSON only while any exist.
  List<NullLayer> nulls;

  /// The project camera (the Camera round). Written to JSON
  /// only while non-default (enabled or carrying keyframes).
  CameraSpec camera;

  /// The vector layers (Phase 3): shape and pen drawings,
  /// each rendered by an [ImageOverlay] twin. Written to
  /// JSON only while any exist.
  List<ShapeLayer> shapeLayers;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'createdAt': createdAt.toIso8601String(),
      'kind': kind,
      'sourceVideoPath': sourceVideoPath,
      if (thumbnailPath != null) 'thumbnailPath': thumbnailPath,
      if (timelineZoom != null) 'timelineZoom': timelineZoom,
      if (photoDoc != null) 'photoDoc': photoDoc!.toJson(),
      if (audioDoc != null) 'audioDoc': audioDoc!.toJson(),
      if (designDoc != null) 'designDoc': designDoc,
      'trimStartMs': trimStartMs,
      'trimEndMs': trimEndMs,
      'segments': segments?.map((ClipSegment s) => s.toJson()).toList(),
      'muted': muted,
      'clips': clips?.map((EditClip c) => c.toJson()).toList(),
      'hasV2': hasV2,
      'hasA2': hasA2,
      'v2Clips': v2Clips?.map((OverlayClip c) => c.toJson()).toList(),
      'a2Clips': a2Clips?.map((OverlayClip c) => c.toJson()).toList(),
      'vTracks': vTracks
          ?.map(
            (List<OverlayClip> track) =>
                track.map((OverlayClip c) => c.toJson()).toList(),
          )
          .toList(),
      'aTracks': aTracks
          ?.map(
            (List<OverlayClip> track) =>
                track.map((OverlayClip c) => c.toJson()).toList(),
          )
          .toList(),
      'aTrackMuted': aTrackMuted,
      'filmstripColor': filmstripColor,
      'texts': texts.map((TextItem t) => t.toJson()).toList(),
      'exportPreset': exportPreset,
      if (!gradeLayersAreDefault(gradeLayers))
        'gradeLayers': <Map<String, dynamic>>[
          for (final GradeLayer l in gradeLayers) l.toJson(),
        ],
      if (maskBlur != null) 'maskBlur': maskBlur!.toJson(),
      if (normalizeAudio) 'normalizeAudio': true,
      if (beatGrid != null) 'beat_grid': beatGrid!.toJson(),
      if (snapToBeat) 'snapToBeat': true,
      if (imageOverlays.isNotEmpty)
        'imageOverlays':
            imageOverlays.map((ImageOverlay o) => o.toJson()).toList(),
      if (particles.isNotEmpty)
        'particles': particles.map((ParticleLayer p) => p.toJson()).toList(),
      if (splitScreen != null) 'splitScreen': splitScreen!.toJson(),
      if (trackedPoints.isNotEmpty)
        'trackedPoints':
            trackedPoints.map((TrackedPoint t) => t.toJson()).toList(),
      if (nulls.isNotEmpty)
        'nulls': nulls.map((NullLayer n) => n.toJson()).toList(),
      if (!camera.isDefault) 'camera': camera.toJson(),
      if (shapeLayers.isNotEmpty)
        'shapeLayers':
            shapeLayers.map((ShapeLayer s) => s.toJson()).toList(),
    };
  }
}

/// Loads and saves the project list as JSON in the app documents
/// directory (`projects.json`). Kept intentionally small: the whole list
/// is rewritten on every change, which is fine at this scale.
class ProjectStore {
  ProjectStore();

  List<Project> _projects = <Project>[];

  /// The in-memory list, newest first. Call [load] before trusting it.
  List<Project> get projects => List<Project>.unmodifiable(_projects);

  Future<File> _storeFile() async {
    final Directory dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/projects.json');
  }

  /// Reads projects.json into memory.
  ///
  /// DATA-LOSS FIX (2026-12-18): this used to treat ANY failure
  /// — a truncated file from a crash mid-write, one malformed
  /// entry among many — as "no projects", and the next save
  /// then overwrote projects.json with that empty list,
  /// destroying every project record. Now:
  /// - entries are parsed one by one; a bad entry never takes
  ///   the good ones down with it;
  /// - if the main file is unreadable, the last-good backup
  ///   (projects.json.bak, written by [_save]) is tried;
  /// - an unreadable main file is quarantined to
  ///   projects.corrupt-<stamp>.json — copied, never deleted —
  ///   before any later save can replace it, so the original
  ///   bytes survive for recovery.
  Future<List<Project>> load() async {
    final File file = await _storeFile();
    final List<Project>? main = await _tryRead(file);
    if (main != null) {
      _projects = main;
      return projects;
    }
    final File bak = File('${file.path}.bak');
    final List<Project>? backup = await _tryRead(bak);
    await _quarantine(file);
    _projects = backup ?? <Project>[];
    return projects;
  }

  /// Parses one store file, or null when it is missing, empty
  /// in a way that means "never written", or unreadable. An
  /// existing-but-corrupt file also returns null — the caller
  /// quarantines it; the distinction that matters (missing vs
  /// corrupt) is preserved by [_quarantine] only copying when
  /// a non-empty file is actually there.
  Future<List<Project>?> _tryRead(File file) async {
    try {
      if (!await file.exists()) return null;
      final String raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final List<Project> out = <Project>[];
      bool anyBad = false;
      for (final dynamic e in decoded) {
        try {
          if (e is Map<String, dynamic>) {
            out.add(Project.fromJson(e));
          } else {
            anyBad = true;
          }
        } catch (_) {
          anyBad = true;
        }
      }
      // Some entries unreadable: keep the good ones, but signal
      // partial corruption by quarantining the original too.
      if (anyBad) await _quarantine(file);
      out.sort(
        (Project a, Project b) => b.createdAt.compareTo(a.createdAt),
      );
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Copies an unreadable store file aside under a timestamped
  /// name. Never deletes or moves the original; a quarantine
  /// failure must not break loading.
  Future<void> _quarantine(File file) async {
    try {
      if (!await file.exists()) return;
      if (await file.length() == 0) return;
      final String stamp =
          '${DateTime.now().microsecondsSinceEpoch}';
      await file.copy('${file.path}.corrupt-$stamp.json');
    } catch (_) {
      // Best effort only.
    }
  }

  /// Serializes saves: overlapping update() calls used to race
  /// their whole-file writes, and the slower (staler) write
  /// could land last and silently revert the newer change.
  Future<void> _saveChain = Future<void>.value();

  /// PERF (2026-12-18): the save currently queued behind the
  /// chain, if any. A queued save encodes [_projects] when it
  /// RUNS, so it already captures every change made while it
  /// waited — further _save() calls while one is queued can
  /// share it instead of each rewriting the whole file (plus
  /// the .bak copy). A burst of N rapid updates now costs
  /// ~1-2 whole-file writes, not N. Callers still complete
  /// only after a write that includes their change: sharing
  /// happens only while the shared save has not started, and
  /// their mutation is already in [_projects] by then.
  Future<void>? _queuedSave;

  Future<void> _save() {
    final Future<void>? queued = _queuedSave;
    if (queued != null) return queued;
    late final Future<void> run;
    run = _saveChain.then((_) async {
      // No longer queued once running: the next _save() must
      // queue a fresh write behind this one.
      if (identical(_queuedSave, run)) _queuedSave = null;
      await _saveNow();
    });
    _queuedSave = run;
    // Keep the chain alive across a failed save; the caller of
    // THIS save still sees its own error via [run].
    _saveChain = run.catchError((_) {});
    return run;
  }

  /// Atomic save (2026-12-18): write the new list to a temp
  /// file, keep the previous good file as projects.json.bak,
  /// then rename over projects.json. A crash at any point
  /// leaves either the old or the new complete file — never a
  /// truncated one (the old in-place write could).
  Future<void> _saveNow() async {
    final File file = await _storeFile();
    final String raw = jsonEncode(
      _projects.map((Project p) => p.toJson()).toList(),
    );
    final File tmp = File('${file.path}.tmp');
    await tmp.writeAsString(raw, flush: true);
    try {
      if (await file.exists() && await file.length() > 0) {
        await file.copy('${file.path}.bak');
      }
    } catch (_) {
      // A failed backup must not block the save itself.
    }
    await tmp.rename(file.path);
  }

  /// Creates, persists and returns a new project with [name] and
  /// [kind] ('video' unless the user chose a photo project).
  Future<Project> create(String name, {String kind = 'video'}) async {
    final DateTime now = DateTime.now();
    final Project project = Project(
      id: '${now.microsecondsSinceEpoch}',
      name: name,
      createdAt: now,
      kind: kind,
    );
    _projects.insert(0, project);
    await _save();
    return project;
  }

  /// Persists changes to an existing project (matched by id).
  Future<void> update(Project project) async {
    final int index = _projects.indexWhere(
      (Project p) => p.id == project.id,
    );
    if (index >= 0) {
      _projects[index] = project;
    } else {
      _projects.insert(0, project);
    }
    await _save();
  }

  /// Removes the project with [id] and persists the list. The source
  /// video file itself is never touched.
  Future<void> delete(String id) async {
    _projects.removeWhere((Project p) => p.id == id);
    await _save();
  }
}
