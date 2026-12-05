import 'dart:math' as math;

/// Phase 7 (Audio Editor): the audio document model.
///
/// An [AudioDoc] is a list of stacked tracks, each holding
/// clips placed on one shared timeline. Clips carry their own
/// trim (a span of their source file), gain, fades and an
/// [AudioFx] chain; the FX render (a derived file) is what the
/// mixdown reads when the chain is non-neutral. The document
/// persists inside the project JSON (key 'audioDoc').

/// One clip's effect chain. Every field defaults to neutral;
/// the chain renders natively (renderAudioFx) in this order:
/// reverse → noise reduce → noise gate → pitch → tempo → EQ →
/// compressor → reverb → echo → voice enhance → normalize.
class AudioFx {
  const AudioFx({
    this.pitch = 0.0,
    this.tempo = 1.0,
    this.eqLow = 0.0,
    this.eqMid = 0.0,
    this.eqHigh = 0.0,
    this.compOn = false,
    this.compThresholdDb = -18.0,
    this.compRatio = 3.0,
    this.reverbMix = 0.0,
    this.echoDelayMs = 0,
    this.echoMix = 0.0,
    this.reverse = false,
    this.normalize = false,
    this.voiceEnhance = false,
    this.noiseStrength = 0.0,
    this.noiseGateDb,
    this.noiseLearnStartMs,
    this.noiseLearnEndMs,
  });

  /// Resample-style pitch shift in semitones, −12..+12. Pitch
  /// and formant move together (v1, labelled as such in the
  /// panel); the clip's duration scales by 2^(−pitch/12).
  final double pitch;

  /// WSOLA time-stretch ratio 0.5..2.0 (pitch preserved);
  /// duration scales by 1/tempo.
  final double tempo;

  /// EQ band gains in dB, −15..+15: low shelf ~200 Hz,
  /// peaking ~1 kHz, high shelf ~4 kHz.
  final double eqLow;
  final double eqMid;
  final double eqHigh;

  /// Compressor: threshold dBFS and ratio 1..10.
  final bool compOn;
  final double compThresholdDb;
  final double compRatio;

  /// Reverb wet mix 0..1 (Schroeder comb + allpass).
  final double reverbMix;

  /// Echo: delay ms (0 = off) and wet mix 0..0.8.
  final int echoDelayMs;
  final double echoMix;

  final bool reverse;
  final bool normalize;

  /// The video side's Voice Enhance chain (rumble cut,
  /// presence, light compression, loudness target).
  final bool voiceEnhance;

  /// Noise Reduce (spectral gating): strength 0..1, 0 = off.
  final double noiseStrength;

  /// Noise gate threshold in dBFS (−80..−20); null = off.
  final double? noiseGateDb;

  /// The learned noise profile region, in SOURCE ms of the
  /// clip (a noise-only span the user picked); null = the
  /// render auto-profiles the quietest 0.5 s of the span.
  final int? noiseLearnStartMs;
  final int? noiseLearnEndMs;

  bool get isNeutral =>
      pitch == 0.0 &&
      tempo == 1.0 &&
      eqLow == 0.0 &&
      eqMid == 0.0 &&
      eqHigh == 0.0 &&
      !compOn &&
      reverbMix == 0.0 &&
      echoDelayMs == 0 &&
      !reverse &&
      !normalize &&
      !voiceEnhance &&
      noiseStrength == 0.0 &&
      noiseGateDb == null;

  /// How the chain scales the clip's duration: pitch resample
  /// by 2^(pitch/12) and tempo by [tempo] both divide it.
  double get durationDivisor =>
      math.pow(2.0, pitch / 12.0).toDouble() * tempo;

  AudioFx copyWith({
    double? pitch,
    double? tempo,
    double? eqLow,
    double? eqMid,
    double? eqHigh,
    bool? compOn,
    double? compThresholdDb,
    double? compRatio,
    double? reverbMix,
    int? echoDelayMs,
    double? echoMix,
    bool? reverse,
    bool? normalize,
    bool? voiceEnhance,
    double? noiseStrength,
    double? noiseGateDb,
    bool clearNoiseGate = false,
    int? noiseLearnStartMs,
    int? noiseLearnEndMs,
    bool clearNoiseLearn = false,
  }) {
    return AudioFx(
      pitch: pitch ?? this.pitch,
      tempo: tempo ?? this.tempo,
      eqLow: eqLow ?? this.eqLow,
      eqMid: eqMid ?? this.eqMid,
      eqHigh: eqHigh ?? this.eqHigh,
      compOn: compOn ?? this.compOn,
      compThresholdDb: compThresholdDb ?? this.compThresholdDb,
      compRatio: compRatio ?? this.compRatio,
      reverbMix: reverbMix ?? this.reverbMix,
      echoDelayMs: echoDelayMs ?? this.echoDelayMs,
      echoMix: echoMix ?? this.echoMix,
      reverse: reverse ?? this.reverse,
      normalize: normalize ?? this.normalize,
      voiceEnhance: voiceEnhance ?? this.voiceEnhance,
      noiseStrength: noiseStrength ?? this.noiseStrength,
      noiseGateDb:
          clearNoiseGate ? null : (noiseGateDb ?? this.noiseGateDb),
      noiseLearnStartMs: clearNoiseLearn
          ? null
          : (noiseLearnStartMs ?? this.noiseLearnStartMs),
      noiseLearnEndMs: clearNoiseLearn
          ? null
          : (noiseLearnEndMs ?? this.noiseLearnEndMs),
    );
  }

  /// A stable signature for render caching.
  String get signature {
    return 'p${pitch.toStringAsFixed(2)};t${tempo.toStringAsFixed(3)};'
        'eq$eqLow,$eqMid,$eqHigh;c$compOn,$compThresholdDb,$compRatio;'
        'rv$reverbMix;ec$echoDelayMs,$echoMix;r$reverse;n$normalize;'
        'v$voiceEnhance;nr$noiseStrength;ng$noiseGateDb;'
        'nl$noiseLearnStartMs,$noiseLearnEndMs';
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (pitch != 0.0) 'pitch': pitch,
      if (tempo != 1.0) 'tempo': tempo,
      if (eqLow != 0.0) 'eqL': eqLow,
      if (eqMid != 0.0) 'eqM': eqMid,
      if (eqHigh != 0.0) 'eqH': eqHigh,
      if (compOn) 'comp': true,
      if (compThresholdDb != -18.0) 'compThr': compThresholdDb,
      if (compRatio != 3.0) 'compRatio': compRatio,
      if (reverbMix != 0.0) 'rev': reverbMix,
      if (echoDelayMs != 0) 'echoMs': echoDelayMs,
      if (echoMix != 0.0) 'echoMix': echoMix,
      if (reverse) 'rev2': true,
      if (normalize) 'norm': true,
      if (voiceEnhance) 'voice': true,
      if (noiseStrength != 0.0) 'nr': noiseStrength,
      if (noiseGateDb != null) 'gate': noiseGateDb,
      if (noiseLearnStartMs != null) 'nlS': noiseLearnStartMs,
      if (noiseLearnEndMs != null) 'nlE': noiseLearnEndMs,
    };
  }

  factory AudioFx.fromJson(Map<String, Object?> json) {
    return AudioFx(
      pitch: (json['pitch'] as num?)?.toDouble() ?? 0.0,
      tempo: (json['tempo'] as num?)?.toDouble() ?? 1.0,
      eqLow: (json['eqL'] as num?)?.toDouble() ?? 0.0,
      eqMid: (json['eqM'] as num?)?.toDouble() ?? 0.0,
      eqHigh: (json['eqH'] as num?)?.toDouble() ?? 0.0,
      compOn: json['comp'] == true,
      compThresholdDb: (json['compThr'] as num?)?.toDouble() ?? -18.0,
      compRatio: (json['compRatio'] as num?)?.toDouble() ?? 3.0,
      reverbMix: (json['rev'] as num?)?.toDouble() ?? 0.0,
      echoDelayMs: (json['echoMs'] as num?)?.toInt() ?? 0,
      echoMix: (json['echoMix'] as num?)?.toDouble() ?? 0.0,
      reverse: json['rev2'] == true,
      normalize: json['norm'] == true,
      voiceEnhance: json['voice'] == true,
      noiseStrength: (json['nr'] as num?)?.toDouble() ?? 0.0,
      noiseGateDb: (json['gate'] as num?)?.toDouble(),
      noiseLearnStartMs: (json['nlS'] as num?)?.toInt(),
      noiseLearnEndMs: (json['nlE'] as num?)?.toInt(),
    );
  }

  /// The channel map for the native FX render.
  Map<String, Object?> toNativeMap() {
    return <String, Object?>{
      'pitch': pitch,
      'tempo': tempo,
      'eqLow': eqLow,
      'eqMid': eqMid,
      'eqHigh': eqHigh,
      'compOn': compOn,
      'compThresholdDb': compThresholdDb,
      'compRatio': compRatio,
      'reverbMix': reverbMix,
      'echoDelayMs': echoDelayMs,
      'echoMix': echoMix,
      'reverse': reverse,
      'normalize': normalize,
      'voiceEnhance': voiceEnhance,
      'noiseStrength': noiseStrength,
      if (noiseGateDb != null) 'noiseGateDb': noiseGateDb,
      if (noiseLearnStartMs != null)
        'noiseLearnStartMs': noiseLearnStartMs,
      if (noiseLearnEndMs != null) 'noiseLearnEndMs': noiseLearnEndMs,
    };
  }
}

/// One clip on an audio track.
class AudioClipItem {
  const AudioClipItem({
    required this.id,
    required this.name,
    required this.sourcePath,
    required this.startMs,
    required this.sourceStartMs,
    required this.sourceEndMs,
    this.volume = 1.0,
    this.fadeInMs = 0,
    this.fadeOutMs = 0,
    this.fx = const AudioFx(),
    this.fxRenderPath,
  });

  final String id;
  final String name;
  final String sourcePath;

  /// Position on the shared timeline.
  final int startMs;

  /// The kept span of the source file.
  final int sourceStartMs;
  final int sourceEndMs;

  final double volume;
  final int fadeInMs;
  final int fadeOutMs;
  final AudioFx fx;

  /// The derived file with [fx] baked (media dir), or null
  /// while the chain is neutral / not yet rendered.
  final String? fxRenderPath;

  int get spanMs => sourceEndMs - sourceStartMs;

  /// The clip's length on the timeline: the source span as
  /// scaled by the FX chain (pitch/tempo change duration).
  int get durationMs => (spanMs / fx.durationDivisor).round();

  int get endMs => startMs + durationMs;

  /// The file + span the mixdown should read: the FX render
  /// (whose own timeline starts at 0) when one exists.
  String get effectivePath => fxRenderPath ?? sourcePath;
  int get effectiveStartMs => fxRenderPath != null ? 0 : sourceStartMs;
  int get effectiveEndMs =>
      fxRenderPath != null ? durationMs : sourceEndMs;

  AudioClipItem copyWith({
    String? name,
    String? sourcePath,
    int? startMs,
    int? sourceStartMs,
    int? sourceEndMs,
    double? volume,
    int? fadeInMs,
    int? fadeOutMs,
    AudioFx? fx,
    String? fxRenderPath,
    bool clearFxRender = false,
  }) {
    return AudioClipItem(
      id: id,
      name: name ?? this.name,
      sourcePath: sourcePath ?? this.sourcePath,
      startMs: startMs ?? this.startMs,
      sourceStartMs: sourceStartMs ?? this.sourceStartMs,
      sourceEndMs: sourceEndMs ?? this.sourceEndMs,
      volume: volume ?? this.volume,
      fadeInMs: fadeInMs ?? this.fadeInMs,
      fadeOutMs: fadeOutMs ?? this.fadeOutMs,
      fx: fx ?? this.fx,
      fxRenderPath: clearFxRender ? null : (fxRenderPath ?? this.fxRenderPath),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      'src': sourcePath,
      'start': startMs,
      'ss': sourceStartMs,
      'se': sourceEndMs,
      if (volume != 1.0) 'vol': volume,
      if (fadeInMs != 0) 'fi': fadeInMs,
      if (fadeOutMs != 0) 'fo': fadeOutMs,
      if (!fx.isNeutral) 'fx': fx.toJson(),
      if (fxRenderPath != null) 'fxr': fxRenderPath,
    };
  }

  factory AudioClipItem.fromJson(Map<String, Object?> json) {
    final Object? rawFx = json['fx'];
    return AudioClipItem(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Clip',
      sourcePath: json['src'] as String? ?? '',
      startMs: (json['start'] as num?)?.toInt() ?? 0,
      sourceStartMs: (json['ss'] as num?)?.toInt() ?? 0,
      sourceEndMs: (json['se'] as num?)?.toInt() ?? 0,
      volume: (json['vol'] as num?)?.toDouble() ?? 1.0,
      fadeInMs: (json['fi'] as num?)?.toInt() ?? 0,
      fadeOutMs: (json['fo'] as num?)?.toInt() ?? 0,
      fx: rawFx is Map
          ? AudioFx.fromJson(
              rawFx.map((k, v) => MapEntry(k.toString(), v)))
          : const AudioFx(),
      fxRenderPath: json['fxr'] as String?,
    );
  }
}

/// One stacked audio track.
class AudioTrackItem {
  const AudioTrackItem({
    required this.id,
    required this.name,
    this.volume = 1.0,
    this.pan = 0.0,
    this.muted = false,
    this.solo = false,
    this.clips = const <AudioClipItem>[],
  });

  final String id;
  final String name;

  /// 0..2.
  final double volume;

  /// −1 (left) .. +1 (right).
  final double pan;
  final bool muted;
  final bool solo;
  final List<AudioClipItem> clips;

  int get endMs {
    int end = 0;
    for (final AudioClipItem clip in clips) {
      if (clip.endMs > end) end = clip.endMs;
    }
    return end;
  }

  AudioTrackItem copyWith({
    String? name,
    double? volume,
    double? pan,
    bool? muted,
    bool? solo,
    List<AudioClipItem>? clips,
  }) {
    return AudioTrackItem(
      id: id,
      name: name ?? this.name,
      volume: volume ?? this.volume,
      pan: pan ?? this.pan,
      muted: muted ?? this.muted,
      solo: solo ?? this.solo,
      clips: clips ?? this.clips,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'name': name,
      if (volume != 1.0) 'vol': volume,
      if (pan != 0.0) 'pan': pan,
      if (muted) 'muted': true,
      if (solo) 'solo': true,
      'clips': clips.map((c) => c.toJson()).toList(),
    };
  }

  factory AudioTrackItem.fromJson(Map<String, Object?> json) {
    final Object? rawClips = json['clips'];
    return AudioTrackItem(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Track',
      volume: (json['vol'] as num?)?.toDouble() ?? 1.0,
      pan: (json['pan'] as num?)?.toDouble() ?? 0.0,
      muted: json['muted'] == true,
      solo: json['solo'] == true,
      clips: rawClips is List
          ? rawClips
              .whereType<Map>()
              .map((m) => AudioClipItem.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const <AudioClipItem>[],
    );
  }
}

/// The audio document: tracks + the loop region.
class AudioDoc {
  const AudioDoc({
    this.tracks = const <AudioTrackItem>[],
    this.loopStartMs,
    this.loopEndMs,
  });

  final List<AudioTrackItem> tracks;
  final int? loopStartMs;
  final int? loopEndMs;

  int get totalMs {
    int total = 0;
    for (final AudioTrackItem track in tracks) {
      if (track.endMs > total) total = track.endMs;
    }
    return total;
  }

  bool get hasSolo => tracks.any((AudioTrackItem t) => t.solo);

  /// The tracks that should sound in a mix: when anything is
  /// soloed, only solo tracks; muted tracks never sound.
  List<AudioTrackItem> get audibleTracks {
    final bool soloMode = hasSolo;
    return tracks
        .where((AudioTrackItem t) =>
            !t.muted && (!soloMode || t.solo))
        .toList();
  }

  AudioDoc copyWith({
    List<AudioTrackItem>? tracks,
    int? loopStartMs,
    int? loopEndMs,
    bool clearLoop = false,
  }) {
    return AudioDoc(
      tracks: tracks ?? this.tracks,
      loopStartMs: clearLoop ? null : (loopStartMs ?? this.loopStartMs),
      loopEndMs: clearLoop ? null : (loopEndMs ?? this.loopEndMs),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'tracks': tracks.map((t) => t.toJson()).toList(),
      if (loopStartMs != null) 'loopS': loopStartMs,
      if (loopEndMs != null) 'loopE': loopEndMs,
    };
  }

  factory AudioDoc.fromJson(Map<String, Object?> json) {
    final Object? rawTracks = json['tracks'];
    return AudioDoc(
      tracks: rawTracks is List
          ? rawTracks
              .whereType<Map>()
              .map((m) => AudioTrackItem.fromJson(
                  m.map((k, v) => MapEntry(k.toString(), v))))
              .toList()
          : const <AudioTrackItem>[],
      loopStartMs: (json['loopS'] as num?)?.toInt(),
      loopEndMs: (json['loopE'] as num?)?.toInt(),
    );
  }
}
