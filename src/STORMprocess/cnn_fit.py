"""Localize emitters with a trained AutoDS3D network (called by cnn_fit_movie.m).

Usage:  python cnn_fit.py request.json

request.json (written by cnn_fit_movie.m):
  autods3d_dir  folder containing the AutoDS3D package DS3Dplus
  model_dir     folder with net.pt and param.pickle (from AutoDS3D training)
  input         raw float32 file: frames of the preprocessed movie, C order (frame, row, column)
  shape         [frames, rows, columns]
  output        CSV file to write: frame, x_px, y_px, z_nm, score
  threshold     detection threshold of the AutoDS3D decoder
  device        'auto' (CUDA GPU, Apple GPU, else CPU), 'cuda', 'mps' or 'cpu'
  pixel_nm      expected pixel size in the sample (camera pixel / magnification), checked
                against the model (optional)
  merge_capped_px  (optional, default 0.5) merge radius in pixels for capped detections, see
                below; 0 turns the merging off
  ghost_radius_px  (optional, default 2) radius in pixels of the ghost filter, see below;
                0 turns it off
  ghost_dz_nm   (optional, default 100) and ghost_ratio (optional, default 0.5): see below

Coordinates: x_px, y_px are 1-based pixel coordinates in the input image (the centre of the
first pixel is 1); the AutoDS3D decoder gives positions relative to the image centre.
z_nm is in the axial coordinate of the model (nm). score is the decoder's peak value.

Capped detections: the network's output stops at the model's blob_maxv (1000), so an emitter
brighter than the training range gives a flat-topped blob, and the decoder reports every
voxel of the flat top as a detection, all with score = blob_maxv and (nearly) the same position
(Dec 2026: 29% of the localizations in a bright 3D cell were such copies). Capped detections in
the same frame closer than merge_capped_px in x, y are merged into one at their mean position;
the number merged is printed. Uncapped detections are not changed.

Ghosts: next to a bright emitter the network also reports faint detections at other z (a few
hundred nm to over 1 um away, within ~2 px in x, y, with scores just above the threshold
whatever the emitter's brightness). In 3D cells they appear as thin layers above and below
bright structures (Dec 2026, N50k model at threshold 30: 6-21% of the localizations of a domain
off its plane, 0.7-2% after this filter). A detection is removed if a detection in the same frame
within ghost_radius_px in x, y and more than ghost_dz_nm away in z has a score at least
1/ghost_ratio times its own. This is done after the capped merge; the number removed is printed.

Works on Windows, macOS and Linux; needs torch, numpy, and for DS3Dplus scipy, scikit-learn,
scikit-image and matplotlib.
"""
import csv
import json
import os
import pickle
import sys
import time
from pathlib import Path

import numpy as np
import torch

os.environ.setdefault('MPLBACKEND', 'Agg')  # DS3Dplus imports matplotlib; batch nodes have no display


def pick_device(name):
    if name == 'auto':
        if torch.cuda.is_available():
            return torch.device('cuda:0')
        if getattr(torch.backends, 'mps', None) is not None and torch.backends.mps.is_available():
            return torch.device('mps')
        return torch.device('cpu')
    return torch.device(name)


def merge_capped(xyz, scores, cap, radius_um):
    """Merge capped detections (score >= cap) closer than radius_um in x, y into one each
    (mean position). Returns xyz, scores and the number of detections removed."""
    capped = np.flatnonzero(scores >= cap * (1 - 1e-6))
    if radius_um <= 0 or len(capped) < 2:
        return xyz, scores, 0
    from scipy.sparse import coo_matrix
    from scipy.sparse.csgraph import connected_components
    from scipy.spatial import cKDTree
    pairs = cKDTree(xyz[capped, :2]).query_pairs(radius_um, output_type='ndarray')
    if len(pairs) == 0:
        return xyz, scores, 0
    n = len(capped)
    graph = coo_matrix((np.ones(len(pairs)), (pairs[:, 0], pairs[:, 1])), shape=(n, n))
    ngroups, group = connected_components(graph, directed=False)
    merged = np.zeros((ngroups, 3))
    np.add.at(merged, group, xyz[capped])
    merged /= np.bincount(group, minlength=ngroups)[:, None]
    keep = np.ones(len(scores), bool)
    keep[capped] = False
    xyz = np.concatenate([xyz[keep], merged])
    scores = np.concatenate([scores[keep], np.full(ngroups, scores[capped].max())])
    return xyz, scores, n - ngroups


def remove_ghosts(xyz, scores, radius_um, dz_um, ratio):
    """Remove detections that have a much brighter detection (score >= own / ratio) within
    radius_um in x, y and more than dz_um away in z. Returns xyz, scores and the number removed."""
    if radius_um <= 0 or len(scores) < 2:
        return xyz, scores, 0
    from scipy.spatial import cKDTree
    pairs = cKDTree(xyz[:, :2]).query_pairs(radius_um, output_type='ndarray')
    if len(pairs) == 0:
        return xyz, scores, 0
    i, j = pairs[:, 0], pairs[:, 1]
    far = np.abs(xyz[i, 2] - xyz[j, 2]) > dz_um
    ghost = np.zeros(len(scores), bool)
    ghost[i[far & (scores[i] * (1 / ratio) <= scores[j])]] = True
    ghost[j[far & (scores[j] * (1 / ratio) <= scores[i])]] = True
    return xyz[~ghost], scores[~ghost], int(ghost.sum())


def main(request_file):
    req = json.loads(Path(request_file).read_text(encoding='utf-8'))
    sys.path.insert(0, str(Path(req['autods3d_dir'])))
    from DS3Dplus.ds3d_utils import Volume2XYZ  # also needed to unpickle the network

    device = pick_device(req.get('device', 'auto'))
    model_dir = Path(req['model_dir'])
    with open(model_dir / 'param.pickle', 'rb') as f:
        params = pickle.load(f)
    params = dict(params, device=device, threshold=float(req['threshold']))
    # net.pt holds the whole network object (AutoDS3D saves it that way)
    checkpoint = torch.load(model_dir / 'net.pt', map_location='cpu', weights_only=False)
    net = checkpoint['net']
    net.load_state_dict(checkpoint['state_dict'])
    net = net.to(device).eval()
    decoder = Volume2XYZ(params)

    ps_um = float(params['ps_xy'])
    if req.get('pixel_nm') and abs(ps_um * 1000 - req['pixel_nm']) > 0.01 * req['pixel_nm']:
        raise ValueError(f"The model was trained for {ps_um * 1000:.2f} nm pixels, but the camera "
                         f"settings give {req['pixel_nm']:.2f} nm (pixel size / magnification).")
    if params.get('project_01', False):
        print('cnn_fit: this model normalizes each frame to 0-1 (project_01)', flush=True)

    n, h, w = (int(v) for v in req['shape'])
    stack = np.fromfile(req['input'], dtype=np.float32).reshape(n, h, w)
    print(f'cnn_fit: {n} frames of {h} x {w} px on {device}; model z range '
          f'{params["zrange"][0] * 1000:.0f} to {params["zrange"][1] * 1000:.0f} nm', flush=True)

    cap = float(params['blob_maxv'])
    merge_um = float(req.get('merge_capped_px', 0.5)) * ps_um
    nmerged = 0
    ghost_um = float(req.get('ghost_radius_px', 2)) * ps_um
    ghost_dz_um = float(req.get('ghost_dz_nm', 100)) / 1000
    ghost_ratio = float(req.get('ghost_ratio', 0.5))
    nghost = 0
    t0 = time.time()
    rows = []
    for k in range(n):
        im = np.ascontiguousarray(stack[k])
        if params.get('project_01', False):
            span = float(im.max() - im.min())
            im = (im - im.min()) / span if span > 0 else np.zeros_like(im)
        with torch.inference_mode():
            vol = net(torch.from_numpy(im)[None, None].to(device))
            xyz, scores = decoder(vol)
        if xyz is None:
            continue
        xyz, scores, m = merge_capped(np.asarray(xyz, float), np.asarray(scores, float), cap, merge_um)
        nmerged += m
        xyz, scores, g = remove_ghosts(xyz, scores, ghost_um, ghost_dz_um, ghost_ratio)
        nghost += g
        for (x, y, z), s in zip(xyz, scores):
            rows.append((k + 1, x / ps_um + (w + 1) / 2, y / ps_um + (h + 1) / 2, z * 1000, float(s)))
    with open(req['output'], 'w', newline='') as f:
        writer = csv.writer(f)
        writer.writerow(['frame', 'x_px', 'y_px', 'z_nm', 'score'])
        writer.writerows(rows)
    merged = (f'; {nmerged} copies of capped (score {cap:g}) detections merged' if merge_um > 0
              else '; capped detections not merged')
    merged += f'; {nghost} ghosts removed' if ghost_um > 0 else '; ghost filter off'
    print(f'cnn_fit: {len(rows)} localizations ({time.time() - t0:.0f} s{merged})', flush=True)


if __name__ == '__main__':
    main(sys.argv[1])
