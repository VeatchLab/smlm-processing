"""PSF check for AutoDS3D models (used by psf_check.m).

For image patches around isolated localizations (counts minus background, as
the network sees them; written by psf_check.m), and for each model: the
correlation of the patch with the model's own PSF at the best-matching z
(search over the model's z range and a small xy grid), and the correlation a
perfect model would reach for the same brightness and noise (a simulated
patch: the best-matching PSF with photon noise plus the patch's own border
noise). Also the correlation at the localization's own z for the model that
made the localizations.

    python -s -E psf_check.py request.json

request: autods3d_dir, patches (.bin, float32, n x 39 x 39), table (.csv:
fx, fy, z_nm per patch), gain, models [{name, dir}], fit_model (name of the
model that made the localizations, or ''), output (.csv), xy_search_px,
xy_step_px, z_step_nm, seed.
"""
import json
import pickle
import sys
from pathlib import Path

import numpy as np
import pandas as pd

W = 39


def load_bank(d, step_nm):
    with open(Path(d) / 'param.pickle', 'rb') as f:
        p = pickle.load(f)
    if 'empirical_bank' not in p:
        raise ValueError(f'{d}: no empirical PSF in param.pickle (not an empirical-PSF model)')
    bank = np.asarray(p['empirical_bank'], dtype=np.float32)
    lo, hi = p['empirical_bounds_um']
    z = np.linspace(lo, hi, bank.shape[0]) * 1000
    keep = np.arange(0, len(z), max(1, int(round(step_nm / (z[1] - z[0])))))
    return z[keep], bank[keep]


def shift(P, fx, fy):
    """move each patch by (-fx, -fy) px (Fourier shift)"""
    ky = np.fft.fftfreq(W)[None, :, None]
    kx = np.fft.fftfreq(W)[None, None, :]
    ph = np.exp(2j * np.pi * (kx * np.asarray(fx)[:, None, None] + ky * np.asarray(fy)[:, None, None]))
    return np.real(np.fft.ifft2(np.fft.fft2(P) * ph)).astype(np.float32)


def normed(X):
    X = X.reshape(len(X), -1).astype(np.float32)
    X = X - X.mean(1, keepdims=True)
    return X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-12)


def main(req_file):
    req = json.loads(Path(req_file).read_text(encoding='utf-8'))
    sys.path.insert(0, req['autods3d_dir'])
    T = pd.read_csv(req['table'])
    P = np.fromfile(req['patches'], dtype=np.float32).reshape(-1, W, W)
    if len(P) != len(T):
        raise ValueError('patches and table differ in length')
    gain = float(req['gain'])
    rng = np.random.default_rng(int(req.get('seed', 1)))
    D = shift(P, T.fx.to_numpy(), T.fy.to_numpy())
    m = np.zeros((W, W), bool); m[:4, :] = m[-4:, :] = m[:, :4] = m[:, -4:] = True
    bvar = P[:, m].var(axis=1)
    s = np.arange(-req['xy_search_px'], req['xy_search_px'] + 1e-9, req['xy_step_px'])
    out = pd.DataFrame({'index': np.arange(len(T))})
    models = req['models'] if isinstance(req['models'], list) else [req['models']]
    for mod in models:
        name = mod['name']
        z, B = load_bank(mod['dir'], req['z_step_nm'])
        Bn = normed(B).T
        best = np.full(len(D), -np.inf, np.float32); kb = np.zeros(len(D), int); sh = np.zeros((len(D), 2))
        for sx in s:
            for sy in s:
                C = normed(shift(D, np.full(len(D), sx), np.full(len(D), sy))) @ Bn
                mx = C.max(1); better = mx > best
                best[better] = mx[better]; kb[better] = C.argmax(1)[better]; sh[better] = (sx, sy)
        Db = shift(D, sh[:, 0], sh[:, 1])
        t = B[kb]
        # brightness and offset of the best PSF; a simulated patch with the same noise
        tc = t.reshape(len(t), -1); dc = Db.reshape(len(D), -1)
        tm = tc.mean(1, keepdims=True); dm = dc.mean(1, keepdims=True)
        amp = ((tc - tm) * (dc - dm)).sum(1) / (((tc - tm) ** 2).sum(1) + 1e-12)
        off = (dm - amp[:, None] * tm)[:, 0]
        sig = amp[:, None, None] * t
        var = bvar[:, None, None] + gain * np.maximum(sig, 0)
        sim = sig + off[:, None, None] + rng.standard_normal(sig.shape).astype(np.float32) * np.sqrt(var)
        r_exp = (normed(sim) * normed(t)).sum(1)
        out[f'r_{name}'] = best
        out[f'r_expected_{name}'] = r_exp
        out[f'z_best_{name}'] = z[kb]
        out[f'photons_{name}'] = amp / gain
        if name == req.get('fit_model', ''):
            zi = np.clip(np.interp(T.z_nm.to_numpy(), z, np.arange(len(z))), 0, len(z) - 1).round().astype(int)
            out[f'r_at_fit_z_{name}'] = (normed(D) * normed(B[zi])).sum(1)
        print(f'psf_check: {name}: median correlation {np.median(best):.3f} (perfect model: {np.median(r_exp):.3f})', flush=True)
    out.to_csv(req['output'], index=False)


if __name__ == '__main__':
    main(sys.argv[1])
