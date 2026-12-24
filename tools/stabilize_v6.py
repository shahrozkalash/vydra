"""Stabilizer v6 candidate — v5 framework, upload-proven smoothing.

2026-12-24 bench vs uploaded stabilizer (LK + Gaussian path, gain 1):
upload won position jitter on ujge/t035/eqgg/synthetic, lost zbqm and
catastrophically on ll2p cuts (no cut handling, comp jump 847px).
Estimator truth (synthetic): phase step err 0.232 vs LK 0.212 — near
equal, so the win is smoothing/gain, not estimator. v6 keeps v5 cuts,
recenter, soft-knee, crop solver, phase estimator; path smoothing and
gains parameterised for the bench grid.
"""
import numpy as np
from stabilize_v4 import ss, soft_knee, cuts_v4, smooth_path
from stabilize_v5 import trend3_smooth


def gauss_smooth(path, bounds, sigma):
    r = int(round(2 * sigma))
    x = np.arange(-r, r + 1, dtype=float)
    k = np.exp(-x * x / (2 * sigma * sigma)); k /= k.sum()
    sm = np.zeros_like(path)
    for a, b in zip(bounds[:-1], bounds[1:]):
        seg = path[a:b]
        if len(seg) < 3:
            sm[a:b] = seg; continue
        rr = min(r, len(seg) - 1)
        kk = k[r - rr:r + rr + 1]; kk = kk / kk.sum()
        pad = np.pad(seg, ((rr, rr), (0, 0)), mode='reflect', reflect_type='odd')
        for j in range(path.shape[1]):
            sm[a:b, j] = np.convolve(pad[:, j], kk, 'valid')
    return sm


def build_comp_v6(info, kernel='gauss', gain=1.0, rot_gain_mode='v5',
                  sigma_s=0.625, trend=False, median3='spike', soft=True):
    steps = info['steps'].copy(); n = info['n']; fps = info['fps']
    cuts = cuts_v4(steps, info['peaks'], info['hd'], info['med'], info['smallW'])
    bar = max(0.08, 0.25 * info['med'])
    recenter = [i for i in range(1, n) if info['peaks'][i] < bar and i not in cuts]
    bounds = [0] + sorted(cuts + recenter) + [n]
    st = steps.copy()
    if median3:
        cols = [0, 1] if median3 == 'trans' else [0, 1, 2, 3]
        for a, b in zip(bounds[:-1], bounds[1:]):
            for i in range(a + 1, b - 1):
                med = np.median(steps[i - 1:i + 2, cols], axis=0)
                if median3 == 'spike':
                    dev = np.abs(steps[i, cols] - med)
                    thr = np.array([6.0, 6.0, 0.5, 0.01])[:len(cols)]
                    st[i, cols] = np.where(dev > thr, med, steps[i, cols])
                else:
                    st[i, cols] = med
    keep = np.ones(n, bool)
    for c in cuts:
        keep[max(0, c - 2):c + 3] = False
    keep[0] = False
    rot_rms = float(np.sqrt(np.mean(st[keep, 2] ** 2)))

    def hf(x, r=15):
        k = np.ones(2 * r + 1) / (2 * r + 1)
        return x - np.convolve(np.pad(x, (r, r), mode='edge'), k, mode='valid')

    hf_t = float(np.sqrt(np.mean(hf(st[:, 0])[keep] ** 2 + hf(st[:, 1])[keep] ** 2)))
    if rot_gain_mode == 'full':
        rot_gain = 1.0 * ss(rot_rms, 0.02, 0.05)
    elif rot_gain_mode == 'v5':
        rot_gain = 0.75 * ss(rot_rms, 0.04, 0.09)
    else:
        rot_gain = float(rot_gain_mode)
    scale_gain = rot_gain if rot_gain_mode == 'v5' else 0.75 * ss(rot_rms, 0.04, 0.09)
    rs = 1.35 - 0.35 * ss(hf_t, 1.0, 2.5)
    radius = int(np.clip(round(rs * fps), 12, 72)); sigma = max(4.0, 0.5 * rs * fps)
    w_trend = ss(hf_t, 1.2, 2.5) if trend else 0.0
    ratio = np.array([info['outW'] / info['smallW'], info['outH'] / info['smallH']])

    def comp_for(bnds):
        path = np.zeros((n, 4))
        for a, b in zip(bnds[:-1], bnds[1:]):
            path[a:b] = np.cumsum(st[a:b], axis=0)
        if kernel == 'gauss':
            sm = gauss_smooth(path, bnds, sigma_s * fps)
        else:
            sm = smooth_path(path, bnds, 'loess1', radius, sigma)
        if w_trend > 0:
            sm_t = trend3_smooth(path, bnds, (sigma ** 6) / 36.0)
            sm = (1 - w_trend) * sm + w_trend * sm_t
        comp = (sm - path)
        comp[:, :2] *= gain; comp[:, 2] *= rot_gain; comp[:, 3] *= scale_gain
        comp[:, :2] *= ratio
        return comp, sm, path

    comp, sm, path = comp_for(bounds)
    if recenter:
        comp_ns, _, _ = comp_for([0] + cuts + [n])
        base = comp_ns.copy(); blend = max(1, round(0.7 * fps))
        for c in recenter:
            offset = comp_ns[c] - comp[c]
            for i in range(c, n):
                w = min(1.0, (i - c + 1) / blend); w = w * w * (3 - 2 * w)
                base[i] = comp_ns[i] - offset * w
        comp = base
    outW, outH = info['outW'], info['outH']; zoom = 0.92
    for _ in range(4):
        margin = np.array([outW, outH]) * (1 - zoom) / 2
        c2 = comp.copy()
        if soft:
            c2[:, 0] = soft_knee(c2[:, 0], 0.7 * margin[0], margin[0])
            c2[:, 1] = soft_knee(c2[:, 1], 0.7 * margin[1], margin[1])
            c2[:, 2] = soft_knee(c2[:, 2], 1.6, 3.0); c2[:, 3] = soft_knee(c2[:, 3], 0.02, 0.04)
        needx = np.percentile(np.abs(c2[:, 0]), 99.5) + np.percentile(np.abs(np.radians(c2[:, 2])), 99.5) * outH / 2
        needy = np.percentile(np.abs(c2[:, 1]), 99.5) + np.percentile(np.abs(np.radians(c2[:, 2])), 99.5) * outW / 2
        znew = float(np.clip(min(1 - 2 * needx / outW, 1 - 2 * needy / outH), 0.82, 0.96))
        if abs(znew - zoom) < 1e-4:
            zoom = znew; break
        zoom = znew
    margin = np.array([outW, outH]) * (1 - zoom) / 2
    if soft:
        comp[:, 0] = soft_knee(comp[:, 0], 0.7 * margin[0], margin[0])
        comp[:, 1] = soft_knee(comp[:, 1], 0.7 * margin[1], margin[1])
        comp[:, 2] = soft_knee(comp[:, 2], 1.6, 3.0); comp[:, 3] = soft_knee(comp[:, 3], 0.02, 0.04)
    lag = np.linalg.norm((sm - path)[:, :2], axis=1)
    meta = dict(cuts=[int(c) for c in cuts], recenter=[int(c) for c in recenter],
                hf_t=round(hf_t, 3), w_trend=round(float(w_trend), 3),
                rot_rms=round(rot_rms, 4), rot_gain=round(float(rot_gain), 3),
                zoom=round(zoom, 4), crop_pct=round(100 * (1 - zoom), 1),
                lag_rms480=round(float(np.sqrt(np.mean(lag ** 2))), 3))
    return comp, zoom, meta
