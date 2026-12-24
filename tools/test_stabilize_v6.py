#!/usr/bin/env python3
"""LockSteady v6 unit checks (no video needed)."""
import numpy as np
from stabilize_v6 import build_comp_v6, gauss_smooth


def info(steps, fps=24):
    n = len(steps)
    return dict(steps=np.array(steps, float), peaks=np.ones(n),
                hd=np.zeros(n), med=1.0, smallW=480, smallH=270,
                outW=480, outH=270, n=n, fps=fps)


def main():
    # Gaussian smoothing of a linear path is identity in the interior
    # and reflect-odd keeps edges on the line too.
    path = np.stack([np.arange(100.0), 2 * np.arange(100.0),
                     np.zeros(100), np.zeros(100)], 1)
    sm = gauss_smooth(path, [0, 100], 15.0)
    assert np.abs(sm - path).max() < 1e-9, np.abs(sm - path).max()
    # Still clip: zero comp, minimum crop.
    comp, zoom, meta = build_comp_v6(info(np.zeros((60, 4))))
    assert np.abs(comp).max() < 1e-9 and meta['crop_pct'] == 4.0
    # Spike step (>6px dev) is median-replaced; normal shake is not.
    steps = np.zeros((60, 4)); steps[30, 0] = 20.0
    comp, _, _ = build_comp_v6(info(steps))
    assert np.abs(comp[:, 0]).max() < 1.0, np.abs(comp[:, 0]).max()
    steps = np.zeros((60, 4)); steps[1:, 0] = np.tile([1.0, -1.0], 30)[:59]
    comp, _, _ = build_comp_v6(info(steps))
    assert np.abs(comp[:, 0]).max() > 0.1  # shake comp survives
    print('stabilize_v6 tests PASS')


if __name__ == '__main__':
    main()
