# Fitting with a trained network (fit method `'cnn'`)

`'cnn'` localizes emitters (x, y and z) with a network trained by
[AutoDS3D](https://github.com/dafeixiao/AutoDS3D), e.g. for the double-helix
PSF on the sCMOS camera. STORMprocess reads and calibrates each movie as for
the other fit methods (sCMOS: per-pixel calibration, bad pixels repaired; see
`calibrate_scmos`), and `cnn_fit_movie` then:

1. scales calibrated sCMOS images back to camera counts with the median gain
   (the 2026 model was trained on counts),
2. subtracts the background: the per-pixel minimum over blocks of
   `cnn_bg_frames` (100) frames, as in training,
3. runs the network in Python (`cnn_fit.py`), on the GPU if there is one.

Settings (fitting settings window, or `cnn_specs_default`): the model folder
(`net.pt` and `param.pickle`), the detection threshold (35), `calibrated` or
`raw` images, and the background block. In coriolis, choose "DoubleHelix" for
a new record.

## z in the sample (refractive index; interim, Dec 2026)

The fitted z is in units of stage movement: the models are trained on bead
stacks on the coverslip. Molecules sit in water above the glass, where the
focus moves less than the stage, so fitted z distances are too large. The
geometry step in coriolis therefore multiplies z of all 3D data by
`record.z_scale_factor` (`apply_z_scale`), after the field correction, which is
in stage units. Records without the setting get the lab default from
`z_scale_default`: **0.71**, from the simplest calculation (NA 1.49, uniform
pupil weighting, no supercritical-angle light). The real factor is probably
0.70-0.80; the value will be replaced by a measurement (e.g. bilayer-coated
spheres of known radius). z settings in nm after the geometry step (culling
limits, drift and z-jump settings, grouping, resolution) act on the scaled z,
so z resolutions come out smaller by the same factor. Set
`record.z_scale_factor = 1` for the unscaled (stage-unit) z.

## Setting up a computer (once)

The network needs Python with PyTorch. Any Windows, macOS or Linux computer
works; a GPU makes it ~10x faster (NVIDIA: CUDA; Apple silicon: MPS).

The lab computers have setup scripts; the lab code then finds the Python by
itself (see `cnn_setup`), with nothing else to set:

- **Windows** (each computer, in PowerShell; installs in
  `%LOCALAPPDATA%\autods3d-python`):

        powershell -ExecutionPolicy Bypass -File "L:\global mfiles\STORManalysis\batch\setup_windows_python.ps1"

- **Great Lakes** (once for the lab, on a login node; shared environment in
  `/nfs/turbo/lsa-sveatch/group/Software/autods3d-python`):

        bash "/nfs/turbo/lsa-sveatch/group/global mfiles/STORManalysis/batch/setup_greatlakes_python.sh"

By hand (e.g. on a Mac), or for another location:

1. Make a Python environment (Python 3.10-3.12), for example with
   [miniforge](https://github.com/conda-forge/miniforge):

        conda create -n autods3d python=3.12
        conda activate autods3d

2. Install PyTorch (see https://pytorch.org for the command for your
   computer; for an NVIDIA GPU on Windows/Linux, e.g.
   `pip install torch==2.5.1 --index-url https://download.pytorch.org/whl/cu121`;
   on a Mac, `pip install torch==2.5.1`), then:

        pip install numpy==1.26.4 scipy scikit-learn tifffile matplotlib scikit-image tqdm pandas

3. The AutoDS3D code and the lab's trained models are in
   `L:\global mfiles\AutoDS3D` (see its README); the code there is used by
   default, and new "Double helix" records use the model
   `models\DH_beads_20261207_D100_blob1` and its field correction map
   `field_correction_DH_beads_20261207_D100_blob1_combined.mat` there,
   combined from 11 bead stacks of 6-11 Dec 2026 (see the MODEL.md files
   there). Before 13 Dec 2026 the default was `models\DH_beads_20261204`.
   Data taken before the optics changed (12 Nov 2026 and earlier) may be
   better with
   `models\B06_drift_corrected_20261203`; `psf_check` tells which model's PSF
   fits a dataset better.

4. In MATLAB, tell the lab code where the Python is (saved for this computer):

        cnn_setup('python', '<path to the environment''s python>')

   or use "Python setup (this computer)..." in the fitting settings window.
   The python is `...\envs\autods3d\python.exe` on Windows and
   `.../envs/autods3d/bin/python` on macOS/Linux.

Tested Dec 2026: Windows 11, Python 3.12, torch 2.5.1 (CUDA 12.1, NVIDIA T1000):
~16 s per 100 frames of 512 x 512 px. The B06 model (Yuhan, Nov 2026)
reproduces his fits exactly with `raw` images.

Note: when all channels use `'cnn'`, MATLAB does not use the GPU (the
network runs in Python). GPUs in exclusive-process mode, as on Great Lakes,
allow only one program, so a run that mixes `'cnn'` with GPU-fitted MATLAB
channels (`gaussianPSF`, `spline`, `multiemitter`) fails there.
