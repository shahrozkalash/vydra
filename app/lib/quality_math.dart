/// Quality Inspector maths (+96) — the Dart twin of
/// tools/quality_check.py's thresholds, for the Export tab's
/// Quality Inspector card. Pure functions on plain values:
/// the editor feeds it export/timeline/text facts and sampled
/// frame pixels (RGBA from ui.instantiateImageCodec over the
/// native extractFrames stills), and every check comes back
/// with a measured value — no number here is invented.
///
/// Thresholds carried over from the engine (quality_check.py):
///  * black frame: mean luma < 4% (BLACK_LUMA_MAX 0.04)
///  * clipped highlights / crushed blacks: >= 5% of pixels
///    pinned at a rail (RAIL_HIGH 250 / RAIL_LOW 2, CLIP_PCT)
///  * blur: Laplacian variance < 35% of the edit's OWN median
///    sample sharpness (BLUR_RATIO) — relative, so a soft
///    source style passes and only a real drop flags
///  * frozen: mean absolute change between consecutive
///    samples < 1 grey level (FREEZE_DIFF_MAX)
///  * dark chroma noise: >= 1% of deep-shadow pixels
///    (luma <= 6%) carrying chroma excess > 0.15, on frames
///    that are at least 1% deep shadow
///  * caption safe area: centre inside 5% margins
///    (SAFE_MARGIN_X/Y); reading speed > 20 chars/sec warns
///    (the broadcast caption guideline the panel states).
///
/// One honest difference from the engine: the engine samples
/// a finished file at 5 fps; the app samples the SOURCE
/// picture before export (grade/overlays/texts not yet
/// composited) at about 2 samples/sec, capped, so a defect
/// shorter than the sample spacing can slip between samples.
/// A flagged stretch therefore needs two consecutive flagged
/// samples (one, when the whole edit produced <= 2 samples).
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// One inspector row's verdict. [info] is a measured fact the
/// app cannot judge (e.g. source fps is not probed) — it is
/// never counted as a warning.
enum QcStatus { pass, warn, info }

/// One Quality Inspector check: what was measured, the value
/// it measured, and what to do about it.
class QcCheck {
  const QcCheck({
    required this.id,
    required this.name,
    required this.status,
    required this.value,
    required this.advice,
  });

  final String id;
  final String name;
  final QcStatus status;

  /// The measured value, in plain words with its number.
  final String value;

  /// What to do — or why it is fine.
  final String advice;
}

// Engine thresholds (see the library doc).
const double kQcBlackLumaMax = 0.04;
const int kQcRailLow = 2;
const int kQcRailHigh = 250;
const double kQcClipPct = 0.05;
const double kQcBlurRatio = 0.35;
const double kQcFreezeDiffMax = 1.0;
const double kQcDarkChromaLumaMax = 0.06;
const double kQcDarkChromaExcessMin = 0.15;
const double kQcDarkChromaMinDarkFrac = 0.01;
const double kQcDarkChromaFramePct = 0.01;
const double kQcSafeMargin = 0.05;
const double kQcMaxCaptionCps = 20.0;

/// "0:07" / "1:23" for an edit-clock millisecond offset.
String qcFmtMs(int ms) {
  final int totalSec = (ms / 1000).round();
  final int m = totalSec ~/ 60;
  final int s = totalSec % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// Seconds with one decimal, trimmed ("3.0s" -> "3s").
String qcFmtSec(double sec) {
  final String v = sec.toStringAsFixed(1);
  return '${v.endsWith('.0') ? v.substring(0, v.length - 2) : v}s';
}

String qcPct(double frac, {int digits = 1}) =>
    '${(frac * 100).toStringAsFixed(digits)}%';

/// The export frame + video bitrate the export will actually
/// use, mirroring the editor's _profileForSource: a named
/// preset's fixed frame, else the source frame with its long
/// side capped at 1920 and dimensions rounded down to even;
/// 30 fps always; bitrate = width*height*4 clamped to
/// 2–16 Mbps. Null when neither preset nor source size is
/// known (the export then falls back to a 1080p profile).
({int width, int height, int bitrate, int fps})? qcExportFrame({
  required int? presetWidth,
  required int? presetHeight,
  required double? sourceWidth,
  required double? sourceHeight,
}) {
  int width;
  int height;
  if (presetWidth != null && presetHeight != null) {
    width = presetWidth;
    height = presetHeight;
  } else if (sourceWidth != null &&
      sourceHeight != null &&
      sourceWidth > 0 &&
      sourceHeight > 0) {
    width = sourceWidth.round();
    height = sourceHeight.round();
    final int longSide = math.max(width, height);
    if (longSide > 1920) {
      final double scale = 1920 / longSide;
      width = (width * scale).round();
      height = (height * scale).round();
    }
  } else {
    return null;
  }
  int even(int v) => v < 2 ? 2 : (v.isEven ? v : v - 1);
  width = even(width);
  height = even(height);
  final int bitrate =
      (width * height * 4).clamp(2000000, 16000000).toInt();
  return (width: width, height: height, bitrate: bitrate, fps: 30);
}

/// Per-frame picture statistics from decoded RGBA pixels.
class QcFrameStats {
  const QcFrameStats({
    required this.meanLuma,
    required this.hiFrac,
    required this.loFrac,
    required this.darkFrac,
    required this.darkChromaFrac,
    required this.lapVar,
    required this.thumb,
  });

  /// Mean luma 0..1 (Rec. 709 weights, as the engine).
  final double meanLuma;

  /// Fraction of pixels with every channel at the white rail.
  final double hiFrac;

  /// Fraction of pixels with every channel at the black rail.
  final double loFrac;

  /// Fraction of pixels in deep shadow (luma <= 6%).
  final double darkFrac;

  /// Of those deep-shadow pixels, the fraction carrying
  /// strong colour (chroma excess > 0.15). 0 when there is
  /// too little shadow to judge (< 1% of the frame).
  final double darkChromaFrac;

  /// Laplacian variance of the luma plane (sharpness).
  final double lapVar;

  /// A tiny grey thumbnail (0..255 values, row-major) for the
  /// frozen-frame difference; same grid for every sample of
  /// one source shape.
  final List<double> thumb;
}

/// Computes [QcFrameStats] from raw RGBA bytes ([width] x
/// [height], 4 bytes per pixel, alpha ignored).
QcFrameStats qcFrameStats(Uint8List rgba, int width, int height) {
  final int pixels = width * height;
  if (pixels <= 0 || rgba.length < pixels * 4) {
    return const QcFrameStats(
      meanLuma: 0,
      hiFrac: 0,
      loFrac: 0,
      darkFrac: 0,
      darkChromaFrac: 0,
      lapVar: 0,
      thumb: <double>[],
    );
  }
  final Float64List luma = Float64List(pixels);
  double lumaSum = 0;
  int hi = 0;
  int lo = 0;
  int dark = 0;
  int darkChroma = 0;
  for (int i = 0; i < pixels; i++) {
    final int o = i * 4;
    final int r = rgba[o];
    final int g = rgba[o + 1];
    final int b = rgba[o + 2];
    final double y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    luma[i] = y;
    lumaSum += y;
    if (r >= kQcRailHigh && g >= kQcRailHigh && b >= kQcRailHigh) {
      hi++;
    }
    if (r <= kQcRailLow && g <= kQcRailLow && b <= kQcRailLow) {
      lo++;
    }
    if (y / 255.0 <= kQcDarkChromaLumaMax) {
      dark++;
      final int mx = math.max(r, math.max(g, b));
      final int mn = math.min(r, math.min(g, b));
      if ((mx - mn) / 255.0 > kQcDarkChromaExcessMin) darkChroma++;
    }
  }
  // Laplacian variance over the interior (4-neighbour kernel,
  // the engine's cv2.Laplacian measure).
  double lapVar = 0;
  if (width > 2 && height > 2) {
    double sum = 0;
    double sumSq = 0;
    int n = 0;
    for (int y = 1; y < height - 1; y++) {
      final int row = y * width;
      for (int x = 1; x < width - 1; x++) {
        final int i = row + x;
        final double lap = luma[i - width] +
            luma[i + width] +
            luma[i - 1] +
            luma[i + 1] -
            4 * luma[i];
        sum += lap;
        sumSq += lap * lap;
        n++;
      }
    }
    if (n > 0) {
      final double mean = sum / n;
      lapVar = sumSq / n - mean * mean;
    }
  }
  // Grey thumbnail on a fixed 32-wide grid (height follows
  // the aspect, capped) — frozen detection compares these.
  const int tw = 32;
  final int th = math.max(4, math.min(32, (32 * height / width).round()));
  final List<double> thumb = List<double>.filled(tw * th, 0);
  for (int ty = 0; ty < th; ty++) {
    final int sy = ((ty + 0.5) * height / th).floor().clamp(0, height - 1);
    for (int tx = 0; tx < tw; tx++) {
      final int sx = ((tx + 0.5) * width / tw).floor().clamp(0, width - 1);
      thumb[ty * tw + tx] = luma[sy * width + sx];
    }
  }
  final double darkFrac = dark / pixels;
  return QcFrameStats(
    meanLuma: lumaSum / pixels / 255.0,
    hiFrac: hi / pixels,
    loFrac: lo / pixels,
    darkFrac: darkFrac,
    darkChromaFrac: darkFrac < kQcDarkChromaMinDarkFrac || dark == 0
        ? 0
        : darkChroma / dark,
    lapVar: lapVar,
    thumb: thumb,
  );
}

/// Mean absolute grey-level change between two samples'
/// thumbnails; null when the grids do not match (different
/// source shapes — never compared across a cut anyway).
double? qcMeanAbsDiff(QcFrameStats a, QcFrameStats b) {
  if (a.thumb.isEmpty || a.thumb.length != b.thumb.length) return null;
  double sum = 0;
  for (int i = 0; i < a.thumb.length; i++) {
    sum += (a.thumb[i] - b.thumb[i]).abs();
  }
  return sum / a.thumb.length;
}

/// One sampled frame: where it sits on the edit clock, which
/// V1 clip it came from, and its measured statistics.
typedef QcSample = ({int editMs, int clipIndex, QcFrameStats stats});

/// Runs of consecutive flagged samples (same clip, no big
/// time hole) that are long enough to report. Returns the
/// (startMs, endMs) edit-clock spans; a span's end is the
/// last flagged sample plus one spacing, capped by the
/// caller at the edit duration.
List<({int startMs, int endMs})> _qcStretches(
  List<QcSample> samples,
  List<bool> flagged,
  int spacingMs,
) {
  final int minRun = samples.length <= 2 ? 1 : 2;
  final List<({int startMs, int endMs})> out =
      <({int startMs, int endMs})>[];
  int i = 0;
  while (i < samples.length) {
    if (!flagged[i]) {
      i++;
      continue;
    }
    int j = i;
    while (j + 1 < samples.length &&
        flagged[j + 1] &&
        samples[j + 1].clipIndex == samples[j].clipIndex &&
        samples[j + 1].editMs - samples[j].editMs <= spacingMs * 1.8) {
      j++;
    }
    if (j - i + 1 >= minRun) {
      out.add((
        startMs: samples[i].editMs,
        endMs: samples[j].editMs + spacingMs,
      ));
    }
    i = j + 1;
  }
  return out;
}

String _qcSpanList(List<({int startMs, int endMs})> spans) {
  final List<String> parts = <String>[
    for (final ({int startMs, int endMs}) s in spans.take(4))
      '${qcFmtMs(s.startMs)}–${qcFmtMs(s.endMs)}',
  ];
  if (spans.length > 4) parts.add('+${spans.length - 4} more');
  return parts.join(', ');
}

/// The six picture checks over sampled frames, in panel
/// order. [samples] must be sorted by edit time; [spacingMs]
/// is the nominal distance between samples.
List<QcCheck> qcFrameChecks(
  List<QcSample> samples,
  int spacingMs,
  int editDurationMs,
) {
  if (samples.isEmpty) return const <QcCheck>[];
  List<({int startMs, int endMs})> cap(
    List<({int startMs, int endMs})> spans,
  ) =>
      <({int startMs, int endMs})>[
        for (final ({int startMs, int endMs}) s in spans)
          (
            startMs: s.startMs,
            endMs: math.min(s.endMs, editDurationMs),
          ),
      ];
  QcCheck stretchCheck({
    required String id,
    required String name,
    required List<bool> flagged,
    required String passValue,
    required String warnAdvice,
    required String passAdvice,
  }) {
    final List<({int startMs, int endMs})> spans =
        cap(_qcStretches(samples, flagged, spacingMs));
    if (spans.isEmpty) {
      return QcCheck(
        id: id,
        name: name,
        status: QcStatus.pass,
        value: passValue,
        advice: passAdvice,
      );
    }
    return QcCheck(
      id: id,
      name: name,
      status: QcStatus.warn,
      value: '${spans.length} stretch${spans.length == 1 ? '' : 'es'} · '
          '${_qcSpanList(spans)}',
      advice: warnAdvice,
    );
  }

  double minLuma = 1;
  double maxHi = 0;
  double maxLo = 0;
  double maxChroma = 0;
  for (final QcSample s in samples) {
    minLuma = math.min(minLuma, s.stats.meanLuma);
    maxHi = math.max(maxHi, s.stats.hiFrac);
    maxLo = math.max(maxLo, s.stats.loFrac);
    maxChroma = math.max(maxChroma, s.stats.darkChromaFrac);
  }
  final int n = samples.length;

  // Blur is relative to the edit's own median sharpness.
  final List<double> laps = <double>[
    for (final QcSample s in samples) s.stats.lapVar,
  ]..sort();
  final double medianLap =
      laps.length.isOdd ? laps[laps.length ~/ 2] : (laps[laps.length ~/ 2 - 1] + laps[laps.length ~/ 2]) / 2;
  // Softest NON-black sample (black frames are excluded
  // from the blur flag, so they must not set this either).
  double minLapRatio = 1.0;
  if (medianLap > 0) {
    for (final QcSample s in samples) {
      if (s.stats.meanLuma < kQcBlackLumaMax) continue;
      minLapRatio =
          math.min(minLapRatio, s.stats.lapVar / medianLap);
    }
  }

  // Frozen: flagged pairs, reported as stretches of pairs.
  final List<bool> frozenPair = List<bool>.filled(n, false);
  double minDiff = double.infinity;
  for (int i = 1; i < n; i++) {
    if (samples[i].clipIndex != samples[i - 1].clipIndex) continue;
    final double? diff =
        qcMeanAbsDiff(samples[i - 1].stats, samples[i].stats);
    if (diff == null) continue;
    minDiff = math.min(minDiff, diff);
    if (diff < kQcFreezeDiffMax) {
      frozenPair[i - 1] = true;
      frozenPair[i] = true;
    }
  }

  return <QcCheck>[
    stretchCheck(
      id: 'black',
      name: 'Black frames',
      flagged: <bool>[
        for (final QcSample s in samples)
          s.stats.meanLuma < kQcBlackLumaMax,
      ],
      passValue: 'darkest sample ${qcPct(minLuma)} luma · $n samples',
      warnAdvice:
          'Mean luma under 4% reads as black. Check for a covered lens, '
          'a fade you did not mean, or a gap clip.',
      passAdvice: 'No sampled stretch is near-black.',
    ),
    stretchCheck(
      id: 'clipped_hi',
      name: 'Clipped highlights',
      flagged: <bool>[
        for (final QcSample s in samples) s.stats.hiFrac >= kQcClipPct,
      ],
      passValue: 'worst sample ${qcPct(maxHi)} at the white rail',
      warnAdvice:
          '5%+ of the frame is pinned at white — that detail is gone. '
          'Pull exposure/highlights down in Color Studio.',
      passAdvice: 'Highlights keep detail in every sample.',
    ),
    stretchCheck(
      id: 'crushed_lo',
      name: 'Crushed blacks',
      flagged: <bool>[
        for (final QcSample s in samples) s.stats.loFrac >= kQcClipPct,
      ],
      passValue: 'worst sample ${qcPct(maxLo)} at the black rail',
      warnAdvice:
          '5%+ of the frame is pinned at black — shadow detail is gone. '
          'Lift shadows/blacks in Color Studio.',
      passAdvice: 'Shadows keep detail in every sample.',
    ),
    if (medianLap > 0)
      stretchCheck(
        id: 'blur',
        name: 'Blurred stretches',
        flagged: <bool>[
          for (final QcSample s in samples)
            s.stats.meanLuma >= kQcBlackLumaMax &&
                s.stats.lapVar < kQcBlurRatio * medianLap,
        ],
        passValue:
            'softest sample ${(minLapRatio * 100).round()}% of median sharpness',
        warnAdvice:
            'Sharpness under 35% of this edit\'s own median — out of '
            'focus, motion smear, or a soft upscale. Clarity & Sharpen '
            'can help a little; re-shooting helps more.',
        passAdvice: 'No stretch is far softer than the rest.',
      )
    else
      const QcCheck(
        id: 'blur',
        name: 'Blurred stretches',
        status: QcStatus.info,
        value: 'median sharpness is zero (flat samples)',
        advice: 'Too little detail in the samples to judge blur.',
      ),
    stretchCheck(
      id: 'frozen',
      name: 'Frozen frames',
      flagged: frozenPair,
      passValue: minDiff.isFinite
          ? 'smallest sample-to-sample change '
              '${minDiff.toStringAsFixed(1)} grey levels'
          : 'no same-clip sample pairs to compare',
      warnAdvice:
          'Consecutive samples are near-identical (under 1 grey level '
          'of change) — a held frame or a stalled recording. A '
          'deliberate freeze frame will flag here too.',
      passAdvice: 'The picture keeps moving between samples.',
    ),
    stretchCheck(
      id: 'dark_chroma',
      name: 'Dark chroma noise',
      flagged: <bool>[
        for (final QcSample s in samples)
          s.stats.darkChromaFrac >= kQcDarkChromaFramePct,
      ],
      passValue:
          'worst sample ${qcPct(maxChroma)} of shadow pixels strongly coloured',
      warnAdvice:
          'Deep shadows carry strong colour — amplified sensor noise '
          'or colour blotching. Ease the grade\'s shadow lift or add '
          'noise reduction.',
      passAdvice: 'Shadows stay neutral in every sample.',
    ),
  ];
}

/// One text/caption as the inspector reads it (plain values
/// copied off the project's TextItems).
typedef QcText = ({
  String text,
  int startMs,
  int endMs,
  double x,
  double y,
  bool isCaption,
});

/// The text/caption checks: safe area, cue overlaps, reading
/// speed, and empty/out-of-timeline items.
List<QcCheck> qcTextChecks(List<QcText> items, int editDurationMs) {
  final List<QcText> captions = <QcText>[
    for (final QcText t in items)
      if (t.isCaption) t,
  ];
  // Safe area: the centre inside 5% margins (the engine's
  // rule; the text's own extent is not modelled, so a long
  // line centred at 6% can still touch an edge).
  final List<QcText> outside = <QcText>[
    for (final QcText t in items)
      if (t.x < kQcSafeMargin ||
          t.x > 1 - kQcSafeMargin ||
          t.y < kQcSafeMargin ||
          t.y > 1 - kQcSafeMargin)
        t,
  ];
  // Cue overlaps among captions, in start order.
  final List<QcText> sorted = List<QcText>.of(captions)
    ..sort((QcText a, QcText b) => a.startMs.compareTo(b.startMs));
  int overlaps = 0;
  int overlapMs = 0;
  for (int i = 1; i < sorted.length; i++) {
    if (sorted[i].startMs < sorted[i - 1].endMs) {
      overlaps++;
      overlapMs += sorted[i - 1].endMs - sorted[i].startMs;
    }
  }
  // Reading speed.
  double worstCps = 0;
  int fastCues = 0;
  for (final QcText t in captions) {
    final int durMs = t.endMs - t.startMs;
    if (durMs <= 0) continue;
    final double cps = t.text.trim().length / (durMs / 1000.0);
    worstCps = math.max(worstCps, cps);
    if (cps > kQcMaxCaptionCps) fastCues++;
  }
  final int empty = items.where((QcText t) => t.text.trim().isEmpty).length;
  final int offTimeline = items
      .where((QcText t) =>
          t.endMs <= t.startMs ||
          t.endMs <= 0 ||
          (editDurationMs > 0 && t.startMs >= editDurationMs))
      .length;

  return <QcCheck>[
    QcCheck(
      id: 'safe_area',
      name: 'Text safe area',
      status: outside.isEmpty ? QcStatus.pass : QcStatus.warn,
      value: items.isEmpty
          ? 'no texts or captions'
          : outside.isEmpty
              ? '${items.length} text${items.length == 1 ? '' : 's'}, '
                  'all centres inside the 5% margins'
              : '${outside.length} of ${items.length} centred inside '
                  'the 5% edge margin',
      advice: outside.isEmpty
          ? 'Platform UI chrome sits at the edges — your text clears it.'
          : 'Drag those texts inward; platform buttons and captions '
              'chrome cover the outer 5% of the frame.',
    ),
    QcCheck(
      id: 'cue_overlap',
      name: 'Caption overlaps',
      status: overlaps == 0 ? QcStatus.pass : QcStatus.warn,
      value: captions.isEmpty
          ? 'no caption cues'
          : overlaps == 0
              ? '${captions.length} cues, none overlap'
              : '$overlaps overlapping cue pair${overlaps == 1 ? '' : 's'} '
                  '(${qcFmtSec(overlapMs / 1000)} total)',
      advice: overlaps == 0
          ? 'One cue on screen at a time.'
          : 'Two cues share the screen there — trim the earlier cue\'s '
              'end in the Captions panel.',
    ),
    QcCheck(
      id: 'caption_speed',
      name: 'Caption reading speed',
      status: fastCues == 0 ? QcStatus.pass : QcStatus.warn,
      value: captions.isEmpty
          ? 'no caption cues'
          : 'fastest cue ${worstCps.toStringAsFixed(1)} chars/sec'
              '${fastCues == 0 ? '' : ' · $fastCues over 20'}',
      advice: fastCues == 0
          ? 'At or under the 20 chars/sec reading guideline.'
          : 'Over 20 chars/sec is hard to read in time — split the cue '
              'or give it a longer window.',
    ),
    QcCheck(
      id: 'empty_text',
      name: 'Empty / off-timeline text',
      status: (empty + offTimeline) == 0 ? QcStatus.pass : QcStatus.warn,
      value: items.isEmpty
          ? 'no texts or captions'
          : empty + offTimeline == 0
              ? '${items.length} items, all with words inside the edit'
              : '$empty empty · $offTimeline outside the edit window',
      advice: empty + offTimeline == 0
          ? 'Nothing invisible is riding along.'
          : 'Empty or off-timeline items export as nothing — delete '
              'them or move them into the edit.',
    ),
  ];
}
