function Mo = compare_psf_with_models(psf_mean, z_nm)
% COMPARE_PSF_WITH_MODELS a measured PSF vs the training PSF of every AutoDS3D model
%    MO = COMPARE_PSF_WITH_MODELS(PSF_MEAN, Z_NM) correlates a PSF stack
%    (H x W x planes at heights Z_NM, e.g. psf.mean and psf.z_nm of
%    make_psf_from_beads) with the training PSF of every model in
%    AutoDS3D\models that has a run.json (its bead_tif and labels_csv), after
%    the best z shift (psf_correlation). MO: name, dir, corr (mean per-plane
%    correlation), min_corr, shift_nm per model, and the best match (best,
%    best_dir, best_corr, best_curve, best_z_nm).
%    On the Dec 2026 beads: >= 0.97 the same PSF (stacks vs their own day's
%    model 0.96-0.995), < 0.95 a different one (0.82-0.95 across the Dec 6
%    phase-mask change).
%
%    See also PSF_CORRELATION, CHECK_BEAD_STACK, BUILD_TRAINING_PSF.

Mo = struct('name', {{}}, 'dir', {{}}, 'corr', [], 'min_corr', [], 'shift_nm', [], 'best', '', 'best_dir', '', ...
    'best_corr', NaN, 'best_curve', [], 'best_z_nm', []);
if isempty(psf_mean), return, end
setup = cnn_setup();
root = fullfile(char(lab_path(setup.autods3d_dir)), 'models');
L = dir(fullfile(root, '*', 'run.json'));
done = {};
for k = 1:numel(L)
    try
        r = jsondecode(fileread(fullfile(L(k).folder, 'run.json')));
        tif = char(lab_path(r.config.bead_tif));
        lab = char(lab_path(r.config.labels_csv));
    catch
        continue
    end
    if ~isfile(tif) || any(strcmp(done, tif)), continue, end
    done{end+1} = tif; %#ok<AGROW>
    info = imfinfo(tif);
    B = zeros(info(1).Height, info(1).Width, numel(info));
    for i = 1:numel(info), B(:, :, i) = imread(tif, i); end
    zb = 1e3*readtable(lab).training_z_um';
    [c, mc, s, curve, zc] = psf_correlation(psf_mean, z_nm, B, zb);
    [~, name] = fileparts(L(k).folder);
    Mo.name{end+1} = name; Mo.dir{end+1} = L(k).folder;
    Mo.corr(end+1) = c; Mo.min_corr(end+1) = mc; Mo.shift_nm(end+1) = s;
    if ~(c <= Mo.best_corr)
        Mo.best = name; Mo.best_dir = L(k).folder; Mo.best_corr = c; Mo.best_curve = curve; Mo.best_z_nm = zc;
    end
end
end
