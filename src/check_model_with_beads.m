function R = check_model_with_beads(beads, model_dir, varargin)
% CHECK_MODEL_WITH_BEADS does an existing 'cnn' model still fit new bead data, or should a new one be trained?
%    R = CHECK_MODEL_WITH_BEADS(BEADS, MODEL_DIR) tests the AutoDS3D model in
%    MODEL_DIR on new bead z-stacks and prints a verdict. BEADS is a z-stack
%    folder, a cell array of them, a pattern (e.g. 'L:\data\...\beads_*'), or a
%    folder containing z-stack folders; or the output folder of
%    make_psf_from_beads (option 'PSFDir').
%
%    1. The PSF and z labels of the new beads are made with
%       make_psf_from_beads (drift from the beads; 'Region', default the
%       central 512 x 512 px), as for training.
%    2. The model localizes every plane of it (the mean image and each single
%       exposure), as the training script scores its held-out planes, inside
%       the model's z range. The fitted z is compared with the labels:
%         - offset: the fitted z at label 0. It does not count: z = 0 is set
%           by the focus at the start of each bead stack, so it is arbitrary;
%         - z scale: slope of fitted z vs label (1 = right);
%         - remaining error: RMS after removing offset and scale.
%       The remaining error is compared with the model's own held-out error
%       (heldout_summary.csv in MODEL_DIR).
%    3. The PSF shape: each new plane vs the model's own PSF (correlation at
%       the best-matching z).
%    Verdict: retrain if the remaining error of the mean images is more than
%    'MaxRatio' (1.5) times the model's own AND more than 'MinExtra' (5) nm
%    worse, or if the z scale is off by more than 'MaxScale' (0.02 = 2%).
%    The field correction map is not checked.
%
%    Options: 'Region' ([769 1280 769 1280]), 'ZGrid' (default: -950:50:950,
%    narrowed if the bead stacks do not cover it), 'PSFDir' (use or keep the
%    PSF there; default a temporary folder), 'Calibration' (default the lab
%    Zyla calibration), 'MaxRatio', 'MinExtra', 'MaxScale', 'Threshold'
%    (decoder, 40, as in training), 'Plot' (true).
%
%    R: the numbers, the verdict (R.retrain, R.verdict) and the per-plane table.
%
%    See also MAKE_PSF_FROM_BEADS, PSF_CHECK.
p = inputParser;
p.addParameter('Region', [769 1280 769 1280]);
p.addParameter('ZGrid', []);
p.addParameter('PSFDir', '');
p.addParameter('Calibration', '');
p.addParameter('MaxRatio', 1.5);
p.addParameter('MinExtra', 5);
p.addParameter('MaxScale', 0.02);
p.addParameter('Threshold', 40);
p.addParameter('Plot', true);
p.parse(varargin{:});
o = p.Results;
model_dir = char(lab_path(model_dir));
if ~isfile(fullfile(model_dir, 'net.pt'))
    error('check_model_with_beads:model', 'No model (net.pt) in %s.', model_dir);
end

% ---- the new beads' PSF
psfdir = o.PSFDir;
if ~isempty(psfdir) && isfile(fullfile(psfdir, 'training_labels.csv'))
    fprintf('check_model_with_beads: using the PSF in %s\n', psfdir);
else
    stacks = find_stacks(beads);
    if isempty(psfdir), psfdir = fullfile(tempdir, ['check_model_psf_' char(datetime('now', 'Format', 'yyyyMMdd_HHmmss'))]); end
    cal = o.Calibration;
    if isempty(cal)
        r0 = SP_record_default(1, 'cnn');
        cal = r0.SPspecs.camera_specs.calibration_fname;
    end
    fprintf('check_model_with_beads: PSF of %d bead stack(s) -> %s\n', numel(stacks), psfdir);
    grids = {o.ZGrid};
    if isempty(o.ZGrid), grids = {-950:50:950, -900:50:900, -850:50:850, -800:50:800}; end
    made = false;
    for g = 1:numel(grids)
        try
            make_psf_from_beads(stacks, cal, 'Region', o.Region, 'ZGrid', grids{g}, 'OutputDir', psfdir);
            made = true;
            break
        catch ME
            if ~strcmp(ME.identifier, 'make_psf_from_beads:range') || g == numel(grids), rethrow(ME); end
            fprintf('   (%s; trying a smaller z range)\n', ME.message);
        end
    end
    if ~made, error('check_model_with_beads:psf', 'Could not make the PSF.'); end
end

% ---- the model on it (Python)
setup = cnn_setup();
tmp = [tempname, '_checkmodel'];
cleanup = onCleanup(@() cellfun(@(e) delete_if([tmp, e]), {'.json', '_planes.csv', '_shape.csv', '_info.json'}));
req = struct('autods3d_dir', lab_path(setup.autods3d_dir), 'model_dir', model_dir, 'psf_dir', psfdir, ...
    'threshold', o.Threshold, 'device', setup.device, 'output', [tmp, '_planes.csv'], ...
    'shape_output', [tmp, '_shape.csv'], 'info_output', [tmp, '_info.json']);
fid = fopen([tmp, '.json'], 'w'); fwrite(fid, jsonencode(req), 'char'); fclose(fid);
script = fullfile(fileparts(which('cnn_fit_images')), 'check_model_psf.py');
cmd = sprintf('"%s" -s -E -B -W ignore "%s" "%s"', lab_path(setup.python), script, [tmp, '.json']);
if system(cmd, '-echo') ~= 0
    error('check_model_with_beads:python', 'The Python step failed (see above).');
end
T = readtable([tmp, '_planes.csv']);
Sh = readtable([tmp, '_shape.csv']);
info = jsondecode(fileread([tmp, '_info.json']));
zr = info.zrange_nm(:)';

% ---- the numbers
inr = T.label_nm >= zr(1) & T.label_nm <= zr(2);
[mi, si] = deal(T.exposure == 0 & inr, T.exposure > 0 & inr);
R = struct();
R.model = model_dir; R.psf_dir = psfdir; R.model_zrange_nm = zr;
R.mean = fit_one(T(mi, :));
R.single = fit_one(T(si, :));
own = own_errors(model_dir);
R.own_mean_rmse_nm = own(1); R.own_single_rmse_nm = own(2);
if ~isempty(Sh)
    u = Sh.label_nm >= zr(1) & Sh.label_nm <= zr(2);
    R.shape_correlation = median(Sh.correlation(u));
    R.shape_correlation_min = min(Sh.correlation(u));
    sh = Sh.best_model_z_nm(u) - Sh.label_nm(u);
    R.shape_shift_sd_nm = std(sh - median(sh));
else
    [R.shape_correlation, R.shape_correlation_min, R.shape_shift_sd_nm] = deal(NaN);
end
limit = max(o.MaxRatio*R.own_mean_rmse_nm, R.own_mean_rmse_nm + o.MinExtra);
reasons = {};
if isfinite(limit) && R.mean.rmse_nm > limit
    reasons{end + 1} = sprintf('remaining error %.1f nm > %.1f nm (own held-out %.1f nm)', R.mean.rmse_nm, limit, R.own_mean_rmse_nm);
end
if abs(R.mean.scale - 1) > o.MaxScale
    reasons{end + 1} = sprintf('z scale %.3f (off by more than %.0f%%)', R.mean.scale, 100*o.MaxScale);
end
if R.mean.detected < 0.9
    reasons{end + 1} = sprintf('only %.0f%% of the planes detected', 100*R.mean.detected);
end
R.retrain = ~isempty(reasons);
R.reasons = reasons;
R.limit_nm = limit;
if R.retrain
    R.verdict = ['Train a new model: ' strjoin(reasons, '; ') '.'];
else
    R.verdict = sprintf(['Keep the model: remaining error %.1f nm (own held-out %.1f nm, limit %.1f nm), ' ...
        'z scale %.3f; only a z offset of %+.0f nm (arbitrary: z = 0 is set at each bead stack''s focus).'], ...
        R.mean.rmse_nm, R.own_mean_rmse_nm, limit, R.mean.scale, R.mean.offset_nm);
end
R.planes = T; R.shape = Sh;

fprintf('\ncheck_model_with_beads: %s on %s\n', model_dir, psfdir);
fprintf('  model z range %+.0f to %+.0f nm; %d planes inside it\n', zr, nnz(mi));
fprintf('  mean images:      offset %+6.1f nm, z scale %.3f, remaining error %5.1f nm (offset only: %5.1f), detected %3.0f%%  | own held-out %.1f nm\n', ...
    R.mean.offset_nm, R.mean.scale, R.mean.rmse_nm, R.mean.rmse_offset_only_nm, 100*R.mean.detected, R.own_mean_rmse_nm);
fprintf('  single exposures: offset %+6.1f nm, z scale %.3f, remaining error %5.1f nm (offset only: %5.1f), detected %3.0f%%  | own held-out %.1f nm\n', ...
    R.single.offset_nm, R.single.scale, R.single.rmse_nm, R.single.rmse_offset_only_nm, 100*R.single.detected, R.own_single_rmse_nm);
fprintf('  PSF shape vs the model''s own PSF: correlation %.3f (min %.3f) at the best z; z shift varies by %.0f nm (sd)\n', ...
    R.shape_correlation, R.shape_correlation_min, R.shape_shift_sd_nm);
fprintf('  -> %s\n', R.verdict);

if o.Plot
    fig = figure('Name', 'check_model_with_beads', 'NumberTitle', 'off', 'Position', [100 100 1100 420]);
    t = tiledlayout(fig, 1, 2);
    ax = nexttile(t); hold(ax, 'on');
    m = T(mi, :); s = T(si, :);
    plot(ax, s.label_nm, s.prediction_nm - s.label_nm, '.', 'Color', [0.7 0.7 0.9], 'DisplayName', 'single exposures');
    plot(ax, m.label_nm, m.prediction_nm - m.label_nm, 'bo-', 'DisplayName', 'mean images');
    plot(ax, m.label_nm, R.mean.offset_nm + (R.mean.scale - 1)*m.label_nm, 'k--', 'DisplayName', 'offset + scale');
    xlabel(ax, 'label z (nm)'); ylabel(ax, 'fitted z - label (nm)'); legend(ax, 'Location', 'best'); grid(ax, 'on');
    title(ax, 'model on the new beads');
    ax = nexttile(t); hold(ax, 'on');
    plot(ax, m.label_nm, m.prediction_nm - (R.mean.offset_nm + R.mean.scale*m.label_nm), 'bo-');
    yline(ax, 0); yline(ax, [-1 1]*limit, ':r');
    xlabel(ax, 'label z (nm)'); ylabel(ax, 'after removing offset and scale (nm)'); grid(ax, 'on');
    title(ax, sprintf('remaining error %.1f nm (limit %.1f)', R.mean.rmse_nm, limit));
end
end

function F = fit_one(T)
ok = isfinite(T.prediction_nm);
F = struct('n', height(T), 'detected', mean(ok), 'offset_nm', NaN, 'scale', NaN, 'rmse_nm', NaN, 'rmse_offset_only_nm', NaN);
if nnz(ok) < 3, return, end
z = T.label_nm(ok); y = T.prediction_nm(ok);
c = [ones(size(z)), z]\y;
F.offset_nm = c(1); F.scale = c(2);
F.rmse_nm = sqrt(mean((y - [ones(size(z)), z]*c).^2));
F.rmse_offset_only_nm = sqrt(mean((y - z - median(y - z)).^2));
end

function e = own_errors(model_dir)
e = [NaN NaN];
f = fullfile(model_dir, 'heldout_summary.csv');
if ~isfile(f), return, end
H = readtable(f, 'TextType', 'string');
u = H.model == "new";
a = find(u & H.input == "mean image", 1); b = find(u & H.input == "single exposure", 1);
if ~isempty(a), e(1) = H.rmse_nm(a); end
if ~isempty(b), e(2) = H.rmse_nm(b); end
end

function stacks = find_stacks(beads)
% z-stack folders (with zstack_metadata.mat) from a folder, list or pattern
if ischar(beads) || isstring(beads), beads = cellstr(beads); end
stacks = {};
for k = 1:numel(beads)
    b = char(lab_path(beads{k}));
    if contains(b, '*')
        d = dir(b); d = d([d.isdir] & ~ismember({d.name}, {'.', '..'}));
        cand = fullfile({d.folder}, {d.name});
    else
        cand = {b};
    end
    for c = cand
        if isfile(fullfile(c{1}, 'zstack_metadata.mat'))
            stacks{end + 1} = c{1}; %#ok<AGROW>
        else
            s = dir(fullfile(c{1}, '**', 'zstack_metadata.mat'));
            stacks = [stacks, unique({s.folder})]; %#ok<AGROW>
        end
    end
end
stacks = unique(stacks, 'stable');
if isempty(stacks)
    error('check_model_with_beads:stacks', 'No z-stack folders (zstack_metadata.mat) found in %s.', strjoin(cellstr(beads), ', '));
end
end

function delete_if(f)
if isfile(f), delete(f); end
end
