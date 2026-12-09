"""Score an AutoDS3D model on a bead PSF (used by check_model_with_beads.m).

For each plane of a PSF folder made by make_psf_from_beads (the mean image
and every single exposure), the model localizes the bead exactly as the
training script scores its held-out planes (background = mean of the corners,
the detection nearest the crop centre within 0.5 um, highest score). Also the
correlation of each new plane with the model's own PSF (from param.pickle)
after the best z alignment.

    python -s -E check_model_psf.py request.json

request: autods3d_dir, model_dir, psf_dir, threshold, device, output (.csv),
shape_output (.csv), info_output (.json: the model's z range).
"""
import json
import pickle
import sys
from pathlib import Path

import numpy as np
import pandas as pd
import tifffile
import torch


def pick_device(name):
    if name in ('auto', '', None):
        if torch.cuda.is_available():
            return torch.device('cuda:0')
        return torch.device('cpu')
    return torch.device(name)


def main(req_file):
    req = json.loads(Path(req_file).read_text(encoding='utf-8'))
    sys.path.insert(0, req['autods3d_dir'])
    from DS3Dplus.ds3d_utils import Volume2XYZ  # also needed to unpickle the network

    device = pick_device(req.get('device', 'auto'))
    model = Path(req['model_dir'])
    with open(model / 'param.pickle', 'rb') as f:
        settings = pickle.load(f)
    decoder = Volume2XYZ(dict(settings, device=device, threshold=float(req['threshold'])))
    ck = torch.load(model / 'net.pt', map_location='cpu', weights_only=False)
    net = ck['net']; net.load_state_dict(ck['state_dict']); net.to(device).eval()

    psf = Path(req['psf_dir'])
    mean = tifffile.imread(psf / 'training_bead_mean.tif').astype(np.float32)
    zs = pd.read_csv(psf / 'training_labels.csv').training_z_um.to_numpy()
    exps = tifffile.imread(psf / 'bead_centered_410frames.tif').astype(np.float32)
    nplane = mean.shape[0]
    exps = exps.reshape(nplane, -1, mean.shape[1], mean.shape[2])

    rows = []
    for i in range(nplane):
        for e, image in enumerate([mean[i], *exps[i]]):
            corners = [image[y, x].ravel() for y in (slice(0, 7), slice(-7, None)) for x in (slice(0, 7), slice(-7, None))]
            t = torch.from_numpy(image - np.concatenate(corners).mean())[None, None].to(device)
            with torch.inference_mode():
                xyz, sc = decoder(net(t))
            ids = [] if xyz is None else np.flatnonzero(np.linalg.norm(xyz[:, :2], axis=1) <= 0.5)
            pred = float(xyz[ids[np.argmax(sc[ids])], 2]) * 1000 if len(ids) else np.nan
            rows.append(dict(plane=i + 1, exposure=e, label_nm=float(zs[i]) * 1000, prediction_nm=pred))
    pd.DataFrame(rows).to_csv(req['output'], index=False)

    # shape: each new plane vs the model's own PSF (best z)
    bank = np.asarray(settings.get('empirical_bank', []), dtype=np.float64)
    out = []
    if bank.size:
        lo, hi = settings['empirical_bounds_um']
        zb = np.linspace(lo, hi, bank.shape[0]) * 1000
        keep = np.arange(0, len(zb), 5)
        zb, bank = zb[keep], bank[keep]

        def normed(X):
            X = X.reshape(len(X), -1).astype(np.float64)
            X = X - X.mean(1, keepdims=True)
            return X / (np.linalg.norm(X, axis=1, keepdims=True) + 1e-12)
        C = normed(mean) @ normed(bank).T
        k = C.argmax(1)
        for i in range(nplane):
            out.append(dict(plane=i + 1, label_nm=float(zs[i]) * 1000, best_model_z_nm=float(zb[k[i]]), correlation=float(C[i, k[i]])))
    pd.DataFrame(out).to_csv(req['shape_output'], index=False)
    zr = settings.get('zrange', settings.get('empirical_bounds_um', [np.nan, np.nan]))
    Path(req['info_output']).write_text(json.dumps(dict(zrange_nm=[float(zr[0]) * 1000, float(zr[1]) * 1000])), encoding='utf-8')
    print(f'check_model_psf: {nplane} planes, {exps.shape[1]} exposures per plane, on {device}', flush=True)


if __name__ == '__main__':
    main(sys.argv[1])
