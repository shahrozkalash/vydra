/// Vydra Copy Edit — import a reference picture, paste its lighting/
/// colour edit onto the user's picture. Inside the EXISTING Colour/
/// Filters tool (71 tools is enough, no new tile).
///
/// App-side maths: fingerprint both pictures from sampled RGBA bytes
/// (per-channel mean/std, luma, saturation, warmth, vignette, grain),
/// then build one 4x5 ColorFilter.matrix (mean/std transfer per channel
/// with saturation + warmth folded in, all gains clipped) plus
/// vignette/grain amounts for the existing overlays. The measured
/// reference implementation (Lab Reinhard + partial histogram match +
/// skin-safe blend) is tools/copy_edit.py; this matrix is its fast
/// preview/export approximation and also yields ordinary Colour-slider
/// values so the user can tweak after pasting.
library;

import 'dart:math' as math;
import 'dart:typed_data';

class CopyEditStats {
  const CopyEditStats(this.mean, this.std, this.lumaMean, this.lumaStd,
      this.saturation, this.warmth, this.vignette);
  final List<double> mean; // RGB 0..255
  final List<double> std;
  final double lumaMean, lumaStd, saturation, warmth, vignette;
}

class CopyEditResult {
  const CopyEditResult(this.matrix, this.vignette, this.grain, this.sliders);
  final List<double> matrix; // 20 values, ColorFilter.matrix layout
  final double vignette; // 0..0.35
  final double grain; // sigma, add only
  final Map<String, double> sliders; // brightness/contrast/saturation/temperature
}

/// Fingerprint from RGBA bytes (sampled, [width]x[height]).
CopyEditStats copyEditAnalyze(Uint8List rgba, int width, int height) {
  final int step = math.max(1, (width * height) ~/ 20000);
  final List<double> sum = <double>[0, 0, 0], sum2 = <double>[0, 0, 0];
  double lumaSum = 0, luma2 = 0, satSum = 0;
  double centre = 0, corner = 0;
  int n = 0, nCentre = 0, nCorner = 0;
  for (int i = 0; i < width * height; i += step) {
    final int o = i * 4;
    final double r = rgba[o].toDouble(),
        g = rgba[o + 1].toDouble(),
        b = rgba[o + 2].toDouble();
    sum[0] += r; sum[1] += g; sum[2] += b;
    sum2[0] += r * r; sum2[1] += g * g; sum2[2] += b * b;
    final double luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    lumaSum += luma; luma2 += luma * luma;
    final double mx = math.max(r, math.max(g, b));
    final double mn = math.min(r, math.min(g, b));
    satSum += mx > 0 ? (mx - mn) / mx : 0;
    final int x = i % width, y = i ~/ width;
    if (x > width ~/ 3 && x < 2 * width ~/ 3 &&
        y > height ~/ 3 && y < 2 * height ~/ 3) {
      centre += luma; nCentre++;
    } else if ((x < width ~/ 6 || x > 5 * width ~/ 6) &&
        (y < height ~/ 6 || y > 5 * height ~/ 6)) {
      corner += luma; nCorner++;
    }
    n++;
  }
  final List<double> mean = <double>[for (int c = 0; c < 3; c++) sum[c] / n];
  final List<double> std = <double>[
    for (int c = 0; c < 3; c++)
      math.sqrt(math.max(0, sum2[c] / n - mean[c] * mean[c]))
  ];
  final double lumaMean = lumaSum / n;
  final double vignette = (nCentre > 0 && nCorner > 0 && centre > 0)
      ? (1 - (corner / nCorner) / (centre / nCentre)).clamp(0.0, 0.8)
      : 0.0;
  return CopyEditStats(mean, std, lumaMean,
      math.sqrt(math.max(0, luma2 / n - lumaMean * lumaMean)),
      satSum / n, mean[0] - mean[2], vignette);
}

/// Build the paste: matrix + vignette/grain + slider values.
/// [strength] 0..1.5, 1 = full copy.
CopyEditResult copyEditMatch(CopyEditStats src, CopyEditStats ref,
    {double strength = 1.0}) {
  final double s = strength.clamp(0.0, 1.5);
  // per-channel mean/std transfer, clipped so a wild reference is safe
  final List<double> gain = <double>[
    for (int c = 0; c < 3; c++)
      1 + ((ref.std[c] / math.max(src.std[c], 1)).clamp(0.55, 1.8) - 1) * s
  ];
  final List<double> offset = <double>[
    for (int c = 0; c < 3; c++)
      ((src.mean[c] + (ref.mean[c] - src.mean[c]) * math.min(s, 1.0)) -
              gain[c] * src.mean[c])
          .clamp(-70.0, 70.0)
  ];
  // fold saturation ratio into the matrix around luma
  final double sat = 1 +
      ((ref.saturation / math.max(src.saturation, 0.001)).clamp(0.4, 2.0) - 1) *
          0.7 * math.min(s, 1.0);
  const List<double> luma = <double>[0.2126, 0.7152, 0.0722];
  final List<double> m = List<double>.filled(20, 0);
  for (int row = 0; row < 3; row++) {
    for (int col = 0; col < 3; col++) {
      final double base = row == col ? gain[row] : 0.0;
      m[row * 5 + col] =
          luma[col] * (1 - sat) * gain[row] + (row == col ? base * sat : 0.0);
    }
    m[row * 5 + 4] = offset[row];
  }
  m[18] = 1; // alpha
  final double vig =
      math.min(0.35, math.max(0.0, ref.vignette - src.vignette) * s);
  return CopyEditResult(m, vig, 0, <String, double>{
    'brightness': (1 + (ref.lumaMean / math.max(src.lumaMean, 1) - 1) * s)
        .clamp(0.5, 1.8),
    'contrast': (1 + (ref.lumaStd / math.max(src.lumaStd, 1) - 1) * s)
        .clamp(0.5, 1.8),
    'saturation':
        (1 + (ref.saturation / math.max(src.saturation, 0.001) - 1) * s)
            .clamp(0.2, 2.2),
    'temperature': ((ref.warmth - src.warmth) / 60 * s).clamp(-1.0, 1.0),
  });
}
