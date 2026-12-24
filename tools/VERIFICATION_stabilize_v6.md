# Stabilizer v6 (LockSteady v6) — verification 2026-12-24

Local only, not pushed. Kotlin twin NativeMedia.kt `stabilizeClip`,
cache `locksteady6`. Python twin tools/stabilize_v6.py.
Compile gate = first Actions build (no Kotlin toolchain on VM).

## Uploaded file audit (stabilizer_20_ctor.py, 83 lines)
LK affine steps (goodFeatures 300 + PyrLK + estimateAffinePartial2D),
Gaussian path smoothing radius 30 sigma 15 reflect-odd, gain 1.0 all
DOF, fixed zoom 1.08 (7.4% crop), BORDER_REFLECT, ffmpeg audio copy.
No cut handling, no crop solver, no soft-knee, no scale DOF.

## Bench (5 real clips 480-wide + synthetic truth, independent LK
## tracker, position-HF jitter / rot jitter, cuts excluded)
| clip | orig | v5 jit/rot/crop | upload jit/rot/crop | v6 jit/rot/crop |
|---|---|---|---|---|
| ll2p 240f 3 cuts | 2.458/.237 | 1.436/.257/4.9 | **12.631/.996/7.4** | **1.070/.098/7.0** |
| ujge 240f | 2.086/.031 | 1.251/.044/6.6 | **0.820**/.161/7.4 | 1.232/.047/6.2 |
| t035 192f | 0.175/.088 | 0.172/.089/4.0 | **0.137/.086**/7.4 | 0.172/.088/4.0 |
| zbqm 192f | 0.994/.102 | 0.743/.104/4.0 | 0.823/.082/7.4 | **0.734**/.103/4.0 |
| eqgg portrait 145f | 1.874/.246 | 1.760/.302/11.2 | **0.799/.100/7.4** | 1.743/.346/9.9 |
| synthetic truth 180f | 2.664/.722 | 1.620/.381/8.0 | **0.996/.036/7.4** | 1.011/.382/8.4 |

Upload catastrophic on cuts: comp jump 847px, 83 frames over margin
(max exceed 392px) — reflect-border smear. Rejected as-is.

## Decomposition (what actually won)
- Estimator truth synthetic: phase step err RMS 0.232, LK 0.212 —
  near equal. LK steps in v6 frame: eqgg 1.026, ujge 1.175, t035
  0.131 better; ll2p rot 0.192, zbqm 0.782 worse. No OpenCV in app;
  LK-in-Kotlin deferred, phase estimator kept.
- Gaussian smoothing + gain 1.0 adopted (upload's win).
- Plain median-of-3 step filter measured harmful: synthetic jitter
  1.01 -> 1.64, rot 0.045 -> 0.35. Replaced with spike-gated median
  (dev > 6px trans / 0.5deg rot only).
- Trend-3 blend with Gaussian measured worse (synthetic 1.01 ->
  1.32); dropped. House B extreme-shake retest owed (clip not in
  workspace; v5 trend win there was with LOESS).
- Rot gain: full (1.0) worse rot on ujge/eqgg; v5 soft affine gain
  0.75*smoothstep kept. Soft-knee/cuts/recenter/crop solver kept.

## Adopted v6
Gaussian sigma 0.625s reflect-odd, trans gain 1.0, spike-gated
median, v5 estimator/cuts/recenter/soft-knee/crop/affine gain.
ll2p jitter -25%, rot -62% vs v5 (crop 4.9 -> 7.0% trade);
ujge/zbqm/eqgg jitter slightly better, crop lower on ujge/eqgg;
t035 equal; synthetic jitter 1.62 -> 1.01.
Speed: upload estimator+render 1.6-2.6s/clip vs phase 4.0-10.5s
(Python bench, not device).

## Bug found + fixed
Kotlin phaseShift fixed 256 FFT buffer overflowed on portrait
(480x854 small frame -> 240x427 quadrant, index out of bounds).
Now next pow2 >= quadrant. Peak scale at 512 unmeasured on device.

## Honest limits
Upload still wins ujge/t035/eqgg jitter (LK estimator, deferred);
eqgg rot jitter worse than v5 (0.346 vs 0.302); ll2p crop up;
lag proxy unstable on ll2p (recenter offsets); Kotlin uncompiled;
Sheroz eye + CapCut A/B gate. Tests: test_stabilize_v6.py PASS.
Proof: photo_proofs/stabilizer_upload_2026_12_24/proof_grid.png
(orig | v5 | v6 | upload, 6 rows). Bench scripts
stabilizer_upload_bench{,2,3,4,5}_2026_12_24.py, results*.json.
