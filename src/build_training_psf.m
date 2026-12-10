function B = build_training_psf(stacks, name, varargin)
% BUILD_TRAINING_PSF combine the good bead z-stacks into a training PSF, and say whether to train
%    B = BUILD_TRAINING_PSF(STACKS, NAME) for the bead z-stacks STACKS (a
%    z-stack folder, a cell array of them, a pattern, or a folder that
%    contains z-stack folders, e.g. a day's data folder):
%      1. reads each stack's check_bead_stack result (STACK\bead_check), or
%         runs the check where there is none; stacks marked RETAKE (or WAIT)
%         are left out, and so is a stack whose beads match their PSF much
%         worse than the others (residual > 2x the median stack and > 30 nm);
%      2. compares the stacks' PSFs with each other (correlation after the
%         best z shift; same-day stacks 0.98-0.99, across the Dec 6 2026
%         phase-mask change 0.82-0.95) and uses the group of stacks that all
%         agree with each other (every pair >= 'MinStackCorr', 0.95) with the
%         most beads; the others are left out (if they form a second group,
%         you are told: the PSF may have changed during the session). A stack
%         used whose median correlation with the others is below
%         'WarnStackCorr' (0.97) gets a warning. With only two stacks that
%         differ, both are kept and you are warned;
%      3. builds the PSF of the stacks kept (make_psf_from_beads) in a
%         staging folder (TRAINING\staging\NAME), not yet where the training
%         reads it;
%      4. compares it with every model's training PSF, and tests the most
%         similar model on it (check_model_with_beads, GPU Python);
%      5. saves and shows a one-page report (training_psf_report.png) and
%         the results (training_psf.mat) in the staging folder.
%    The verdict:
%      READY TO TRAIN    a new model is needed and there is enough bead data;
%      READY, BUT THIN   a new model is needed; fewer beads or exposures than
%                        the models so far (40-50 beads, 46-100 exposures per
%                        plane): more fields of view would make it better;
%      KEEP MODEL        the most similar existing model still fits these beads;
%      NOT ENOUGH DATA   fewer than 20 exposures per plane (or no good stack).
%    Then ACCEPT_TRAINING_PSF(NAME) copies the PSF to TRAINING\inputs\NAME,
%    writes the training config and prints the sbatch line.
%
%    NAME: e.g. 'DH_beads_20261209' (default: DH_beads_ and the date of the
%    first stack).
%
%    Options: 'Calibration' (default the lab Zyla calibration), 'Region'
%    ([769 1280 769 1280]), 'ZGrid' (default -950:50:950, narrowed if the
%    stacks do not cover it), 'TrainingDir' (default AutoDS3D\training\lab),
%    'OutputDir' (default TRAINING\staging\NAME), 'CheckDir' (where the
%    per-stack checks are kept; default each STACK\bead_check), 'Recheck'
%    (false: true = run check_bead_stack again), 'Model' (test this model
%    instead of the most similar one), 'CheckModel' (true), 'Show' (true),
%    'Exclude' (stack folder names, or parts of them, to leave out by hand),
%    'MinStackCorr' (0.95), 'WarnStackCorr' (0.97), 'MinExposures' (40),
%    'MinBeads' (20).
%
%    See also CHECK_BEAD_STACK, ACCEPT_TRAINING_PSF, MAKE_PSF_FROM_BEADS,
%    CHECK_MODEL_WITH_BEADS.

if nargin < 2, name = ''; end
p = inputParser;
p.addParameter('Calibration', '');
p.addParameter('Region', [769 1280 769 1280]);
p.addParameter('ZGrid', []);
p.addParameter('TrainingDir', '');
p.addParameter('OutputDir', '');
p.addParameter('CheckDir', '');
p.addParameter('Recheck', false);
p.addParameter('Model', '');
p.addParameter('CheckModel', true);
p.addParameter('Show', true);
p.addParameter('Exclude', {});
p.addParameter('MinStackCorr', 0.95);
p.addParameter('WarnStackCorr', 0.97);
p.addParameter('MinExposures', 40);
p.addParameter('MinBeads', 20);
p.parse(varargin{:});
o = p.Results;
t_start = tic;
stacks = find_stacks(stacks);
if isempty(name), name = default_name(stacks{1}); end
setup = cnn_setup();
tdir = o.TrainingDir;
if isempty(tdir), tdir = fullfile(char(lab_path(setup.autods3d_dir)), 'training', 'lab'); end
outdir = o.OutputDir;
if isempty(outdir), outdir = fullfile(tdir, 'staging', name); end
if ~isfolder(outdir), mkdir(outdir); end
cal = o.Calibration;
if isempty(cal)
    r0 = SP_record_default(1, 'cnn');
    cal = r0.SPspecs.camera_specs.calibration_fname;
end
fprintf('build_training_psf: %s, %d bead stack(s) -> %s\n', name, numel(stacks), outdir);

% ---- 1. the check of each stack
n = numel(stacks);
T = table('Size', [n 10], 'VariableTypes', {'string', 'string', 'double', 'double', 'double', 'double', ...
    'double', 'logical', 'string', 'string'}, 'VariableNames', {'stack', 'check', 'beads', 'exposures', ...
    'residual_nm', 'drift_nm', 'median_stack_corr', 'used', 'reason', 'check_dir'});
for k = 1:n
    [~, sn] = fileparts(stacks{k});
    cdir = fullfile(stacks{k}, 'bead_check');
    if ~isempty(o.CheckDir), cdir = fullfile(o.CheckDir, sn); end
    R = [];
    f = fullfile(cdir, 'bead_check.mat');
    if ~o.Recheck && isfile(f)
        s = load(f, 'R'); R = s.R;
        stale = ~isfield(R, 'options') || ~isequal(R.options.Region, o.Region) || ...
            ~isfield(R.acquisition, 'complete') || ~R.acquisition.complete;
        if stale, R = []; else, fprintf('  %s: check from %s (%s)\n', sn, char(string(R.date)), R.verdict); end
    end
    if isempty(R)
        R = check_bead_stack(stacks{k}, 'OutputDir', cdir, 'Show', false, 'Calibration', cal, 'Region', o.Region);
    end
    T.stack(k) = sn; T.check(k) = R.verdict; T.check_dir(k) = cdir;
    T.beads(k) = NaN; T.exposures(k) = NaN; T.residual_nm(k) = NaN; T.drift_nm(k) = NaN; T.median_stack_corr(k) = NaN;
    built = isfield(R, 'psf') && R.psf.built && isfile(fullfile(cdir, 'training_bead_mean.tif'));
    if built
        T.beads(k) = R.psf.beads_used; T.exposures(k) = R.psf.exposures_per_plane;
        T.residual_nm(k) = R.psf.residual_nm; T.drift_nm(k) = R.psf.drift_range_nm;
    end
    T.used(k) = built && ismember(R.verdict, {'OK', 'CHECK'});
    if ~T.used(k)
        m = R.messages(strcmp(R.messages(:, 1), R.verdict), 2);
        if isempty(m), m = {'no PSF'}; end
        T.reason(k) = sprintf('check %s: %s', R.verdict, m{1});
    end
end
% left out by hand
ex = cellstr(o.Exclude);
for k = 1:n
    if T.used(k) && any(cellfun(@(e) contains(T.stack(k), e), ex))
        T.used(k) = false; T.reason(k) = "left out by hand ('Exclude')";
    end
end
% residual far above the other stacks'
u = T.used;
if any(u)
    med = median(T.residual_nm(u));
    bad = u & T.residual_nm > max(2*med, 30);
    T.reason(bad) = compose('residual %.0f nm vs a median of %.0f nm over the stacks', T.residual_nm(bad), med);
    T.used(bad) = false;
end

% ---- 2. the stacks' PSFs vs each other
msgs = cell(0, 2);
[C, T, gnote] = stack_consistency(T, o.MinStackCorr);
if ~isempty(gnote), msgs(end+1, :) = {'CHECK', gnote}; end
u = find(T.used);
if numel(u) == 2 && C(u(1), u(2)) < o.WarnStackCorr
    msgs(end+1, :) = {'CHECK', sprintf(['The two stacks'' PSFs differ (correlation %.3f; same-day stacks so far 0.98-0.99): ' ...
        'did the PSF change between them? Both are used.'], C(u(1), u(2)))};
elseif numel(u) >= 3
    for k = u(T.median_stack_corr(u) < o.WarnStackCorr)'
        msgs(end+1, :) = {'CHECK', sprintf(['%s: PSF somewhat different from the other stacks (median correlation %.3f; ' ...
            'same-day stacks so far 0.98-0.99). Used; to leave it out: ''Exclude'', ''%s''.'], ...
            short(T.stack(k)), T.median_stack_corr(k), short(T.stack(k)))}; %#ok<AGROW>
    end
end
for k = find(~T.used)'
    fprintf('  left out %s: %s\n', T.stack(k), T.reason(k));
end

% ---- 3. the PSF of the stacks kept
psf = [];
sel = stacks(T.used);
if ~isempty(sel)
    grids = {o.ZGrid};
    if isempty(o.ZGrid), grids = {-950:50:950, -900:50:900, -850:50:850, -800:50:800}; end
    for g = 1:numel(grids)
        try
            psf = make_psf_from_beads(sel, cal, 'Region', o.Region, 'ZGrid', grids{g}, 'OutputDir', outdir);
            break
        catch ME
            if ~strcmp(ME.identifier, 'make_psf_from_beads:range'), rethrow(ME); end
            fprintf('   (%s; trying a smaller z range)\n', ME.message);
        end
    end
end

% ---- 4. vs the models
Mo = compare_psf_with_models([], []); Rm = []; model = '';
if ~isempty(psf)
    Mo = compare_psf_with_models(psf.mean, psf.z_nm);
    model = o.Model;
    if isempty(model), model = Mo.best_dir; end
    if o.CheckModel && ~isempty(model)
        try
            Rm = check_model_with_beads([], model, 'PSFDir', outdir, 'Plot', false);
        catch ME
            msgs(end+1, :) = {'note', ['The model test (check_model_with_beads) failed: ' ME.message]};
        end
    end
end

% ---- verdict
nexp = 0; nbeads = 0;
if ~isempty(psf), nexp = psf.n_exposures; nbeads = nnz(psf.beads.used); end
[~, mname] = fileparts(model);
if isempty(psf)
    verdict = 'NOT ENOUGH DATA';
    msgs = [{'NOT ENOUGH DATA', 'No stack passed the check: take new bead stacks (check each with check_bead_stack).'}; msgs];
elseif nexp < 20
    verdict = 'NOT ENOUGH DATA';
    msgs = [{'NOT ENOUGH DATA', sprintf(['Only %d exposures per plane from %d beads (the models so far: 46-100 per plane, ' ...
        '40-50 beads): take more fields of view.'], nexp, nbeads)}; msgs];
elseif ~isempty(Rm) && ~Rm.retrain
    verdict = 'KEEP MODEL';
    msgs = [{'KEEP MODEL', sprintf('%s still fits these beads: %s', mname, Rm.verdict)}; msgs];
else
    thin = nexp < o.MinExposures || nbeads < o.MinBeads;
    if thin, verdict = 'READY, BUT THIN'; else, verdict = 'READY TO TRAIN'; end
    if ~isempty(Rm)
        why = sprintf('%s does not fit these beads: %s', mname, Rm.verdict);
    else
        why = 'No model was tested.';
    end
    msgs = [{verdict, why}; msgs];
    if thin
        msgs(end+1, :) = {'CHECK', sprintf(['%d beads, %d exposures per plane: fewer than the models so far (40-50 beads, ' ...
            '46-100 per plane). It can be trained; more fields of view would make it better.'], nbeads, nexp)};
    end
end
if ~isempty(psf)
    msgs(end+1, :) = {'note', sprintf('PSF: %d stack(s), %d beads, %d exposures per plane, %+.0f to %+.0f nm.', ...
        numel(sel), nbeads, nexp, psf.z_nm(1), psf.z_nm(end))};
    msgs(end+1, :) = {'note', sprintf('Most similar model PSF: %s (correlation %.3f).', Mo.best, Mo.best_corr)};
end
if ~isempty(psf) && ~strcmp(verdict, 'NOT ENOUGH DATA')
    next = sprintf('Next: accept_training_psf(''%s'') copies it to inputs\\%s and writes the training config.', name, name);
    if strcmp(verdict, 'KEEP MODEL'), next = ['Not needed; to train anyway: ' next(7:end)]; end
    msgs(end+1, :) = {'note', next};
end

B = struct('name', name, 'verdict', verdict, 'messages', {msgs}, 'stacks', T, 'stack_corr', C, ...
    'staging_dir', outdir, 'training_dir', tdir, 'model', model, 'models', Mo, 'n_exposures', nexp, 'n_beads', nbeads, ...
    'options', o, 'date', datetime);
B.model_check = [];
if ~isempty(Rm)
    B.model_check = struct('verdict', Rm.verdict, 'retrain', Rm.retrain, 'relative_scale', Rm.relative_scale, ...
        'rmse_nm', Rm.mean.rmse_nm, 'own_rmse_nm', Rm.own_mean_rmse_nm, 'offset_nm', Rm.mean.offset_nm, 'planes', Rm.planes);
end
if ~isempty(psf), B.z_nm = psf.z_nm; end
save(fullfile(outdir, 'training_psf.mat'), 'B');
fprintf('\nbuild_training_psf: %s\n', verdict);
for k = 1:size(msgs, 1), fprintf('  [%s] %s\n', msgs{k, 1}, msgs{k, 2}); end

fig = draw(B, psf, T, C, Mo, Rm, o);
png = fullfile(outdir, 'training_psf_report.png');
exportgraphics(fig, png, 'Resolution', 90);
fprintf('  wrote %s (%.0f s)\n', png, toc(t_start));
if o.Show
    scr = get(groot, 'ScreenSize'); pos = get(fig, 'Position');
    s = min([1, 0.9*scr(3)/pos(3), 0.85*scr(4)/pos(4)]);
    set(fig, 'Position', [scr(1) + (scr(3) - s*pos(3))/2, scr(2) + (scr(4) - s*pos(4))/2, s*pos(3), s*pos(4)], ...
        'Name', sprintf('training PSF %s: %s', name, verdict), 'NumberTitle', 'off', 'Visible', 'on');
    drawnow;
else
    close(fig);
end
end


% ======================================================================
function [C, T, note] = stack_consistency(T, minc)
% correlation of every pair of stack PSFs (mean of both directions); with 3+
% stacks, use the group of stacks that all agree with each other (every pair
% >= MINC) with the most beads, and leave out the rest (stacks from two
% different PSFs, e.g. the PSF changed during the session, fall into two
% groups; dropping the worst stack one at a time can keep a mix of both)
note = '';
n = height(T);
C = NaN(n);
P = cell(n, 1); Z = cell(n, 1);
for k = 1:n
    f = fullfile(T.check_dir(k), 'training_bead_mean.tif');
    if ~isfile(f), continue, end      % (every stack with a PSF: shown in the report)
    info = imfinfo(f);
    P{k} = zeros(info(1).Height, info(1).Width, numel(info));
    for i = 1:numel(info), P{k}(:, :, i) = imread(f, i); end
    Z{k} = 1e3*readtable(fullfile(T.check_dir(k), 'training_labels.csv')).training_z_um';
end
for i = 1:n
    for j = i+1:n
        if isempty(P{i}) || isempty(P{j}), continue, end
        C(i, j) = (psf_correlation(P{i}, Z{i}, P{j}, Z{j}) + psf_correlation(P{j}, Z{j}, P{i}, Z{i}))/2;
        C(j, i) = C(i, j);
    end
end
u = find(T.used);
m = numel(u);
if m >= 3 && m <= 14
    best = []; bscore = -Inf;
    for mask = 1:2^m - 1
        sel = u(bitget(mask, 1:m) == 1);
        Cs = C(sel, sel); Cs(logical(eye(numel(sel)))) = 1;
        if any(Cs(:) < minc), continue, end
        score = sum(T.beads(sel)) + 1e-3*numel(sel);
        if score > bscore, bscore = score; best = sel; end
    end
    out = setdiff(u, best);
    for k = out(:)'
        T.used(k) = false;
        T.reason(k) = sprintf('PSF differs from the stacks used (correlation %s with them; limit %.2f)', ...
            strjoin(compose('%.3f', C(k, best)), ', '), minc);
    end
    if numel(out) >= 2
        Co = C(out, out); Co(logical(eye(numel(out)))) = 1;
        if all(Co(:) >= minc)
            note = sprintf(['The stacks fall into two groups with different PSFs (%s vs %s): did the PSF change during ' ...
                'the session, or between fields of view? Used the group with more beads.'], ...
                strjoin(arrayfun(@short, T.stack(best), 'UniformOutput', false), ', '), ...
                strjoin(arrayfun(@short, T.stack(out), 'UniformOutput', false), ', '));
        end
    end
end
% median correlation of each stack with the stacks used
u = find(T.used);
for k = 1:n
    oth = setdiff(u, k);
    if ~isempty(oth) && ~isempty(P{k}), T.median_stack_corr(k) = median(C(k, oth), 'omitnan'); end
end
end

function name = default_name(stackdir)
m = load(fullfile(stackdir, 'zstack_metadata.mat'));
d = '';
if isfield(m.metadata, 'createdAt'), d = regexprep(char(m.metadata.createdAt), '^(\d{4})-(\d{2})-(\d{2}).*', '$1$2$3'); end
if isempty(regexp(d, '^\d{8}$', 'once'))
    t = regexp(stackdir, '(\d{8})_\d{6}', 'tokens', 'once');
    if isempty(t), d = char(datetime('today', 'Format', 'yyyyMMdd')); else, d = t{1}; end
end
name = ['DH_beads_' d];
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
    error('build_training_psf:stacks', 'No z-stack folders (zstack_metadata.mat) found in %s.', strjoin(cellstr(beads), ', '));
end
end

% ======================================================================
function fig = draw(B, psf, T, C, Mo, Rm, o)
green = [0.1 0.55 0.2]; red = [0.8 0.1 0.1];
fig = figure('Visible', 'off', 'Position', [0 0 1500 1250], 'Color', 'w');
t = tiledlayout(fig, 4, 4, 'TileSpacing', 'compact', 'Padding', 'compact');

% verdict and messages
ax = nexttile(t, [1 4]); axis(ax, [0 1 0 1]); axis(ax, 'off');
text(ax, 0, 0.93, sprintf('training PSF %s:  %s', B.name, B.verdict), 'FontSize', 20, 'FontWeight', 'bold', ...
    'Color', colour_of(B.verdict), 'Interpreter', 'none');
y = 0.76;
for k = 1:size(B.messages, 1)
    lv = B.messages{k, 1};
    lines = wrap_text(B.messages{k, 2}, 190);
    text(ax, 0, y, lv, 'FontSize', 9, 'FontWeight', 'bold', 'Color', colour_of(lv), 'Interpreter', 'none');
    for j = 1:numel(lines)
        text(ax, 0.11, y, lines{j}, 'FontSize', 9, 'Interpreter', 'none');
        y = y - 0.085;
    end
    y = y - 0.02;
end

% the stacks
ax = nexttile(t, [1 2]); axis(ax, [0 1 0 1]); axis(ax, 'off'); title(ax, 'bead stacks');
y = 0.95;
text(ax, 0, y, sprintf('%-16s %-7s %5s %5s %6s %6s  %s', 'stack', 'check', 'beads', 'exp.', 'resid.', 'drift', 'used / why not'), ...
    'FontName', 'FixedWidth', 'FontSize', 8, 'FontWeight', 'bold', 'Interpreter', 'none');
for k = 1:height(T)
    y = y - min(0.09, 0.9/max(height(T), 1));
    sn = short(T.stack(k));
    if T.used(k), why = 'used'; c = green; else, why = char(T.reason(k)); c = red; end
    if numel(why) > 62, why = [why(1:59) '...']; end
    text(ax, 0, y, sprintf('%-16s %-7s %5s %5s %6s %6s  %s', sn, T.check(k), num(T.beads(k)), num(T.exposures(k)), ...
        num(T.residual_nm(k)), num(T.drift_nm(k)), why), 'FontName', 'FixedWidth', 'FontSize', 8, 'Color', c, 'Interpreter', 'none');
end

% stack vs stack
ax = nexttile(t);
if any(isfinite(C(:)))
    imagesc(ax, C, 'AlphaData', isfinite(C)); caxis(ax, [0.9 1]); colormap(ax, parula); colorbar(ax); axis(ax, 'image');
    for i = 1:size(C, 1)
        for j = 1:size(C, 2)
            if isfinite(C(i, j)), text(ax, j, i, sprintf('%.3f', C(i, j)), 'HorizontalAlignment', 'center', 'FontSize', 7); end
        end
    end
    lab = arrayfun(@(k) sprintf('%d', k), 1:height(T), 'UniformOutput', false);
    set(ax, 'XTick', 1:height(T), 'XTickLabel', lab, 'YTick', 1:height(T), 'YTickLabel', lab);
    title(ax, sprintf('stack PSFs vs each other (leave out < %.2f, warn < %.2f)', o.MinStackCorr, o.WarnStackCorr));
    xlabel(ax, 'stack (rows of the table)');
else
    axis(ax, 'off'); title(ax, 'stack PSFs vs each other: fewer than 2 stacks');
end

% beads per stack in the combined PSF
ax = nexttile(t);
if ~isempty(psf)
    st = psf.beads.stack(psf.beads.used);
    u = find(T.used);
    nb = accumarray(st(:), 1, [numel(u) 1]);
    bar(ax, nb, 'FaceColor', [0.3 0.5 0.8]);
    set(ax, 'XTick', 1:numel(u), 'XTickLabel', arrayfun(@(k) sprintf('%d', k), u, 'UniformOutput', false));
    xlabel(ax, 'stack (rows of the table)'); ylabel(ax, 'beads used');
    title(ax, sprintf('%d beads, %d exposures per plane', nnz(psf.beads.used), psf.n_exposures)); grid(ax, 'on');
else
    axis(ax, 'off'); title(ax, 'no PSF');
end

% z drift of each stack in the combined fit
ax = nexttile(t, [1 2]); hold(ax, 'on');
if ~isempty(psf)
    u = find(T.used);
    for k = unique(psf.drift.stack)'
        w = psf.drift.stack == k;
        plot(ax, psf.drift.time_s(w), psf.drift.drift_z_nm(w), '-', 'LineWidth', 1.2, 'DisplayName', sprintf('stack %d', u(k)));
    end
    legend(ax, 'Location', 'best', 'FontSize', 8); xlabel(ax, 'time in the stack (s)'); ylabel(ax, 'z drift (nm)'); grid(ax, 'on');
    title(ax, 'z drift (from the beads, combined fit)');
else
    axis(ax, 'off');
end

% the model on these beads
ax = nexttile(t, [1 2]); hold(ax, 'on');
if ~isempty(Rm)
    P = Rm.planes;
    m = P.exposure == 0 & isfinite(P.prediction_nm);
    s = P.exposure > 0 & isfinite(P.prediction_nm);
    plot(ax, P.label_nm(s), P.prediction_nm(s) - P.label_nm(s) - Rm.mean.offset_nm, '.', 'Color', [0.75 0.75 0.9], 'DisplayName', 'single exposures');
    plot(ax, P.label_nm(m), P.prediction_nm(m) - P.label_nm(m) - Rm.mean.offset_nm, 'bo-', 'MarkerSize', 4, 'DisplayName', 'mean images');
    zl = [min(P.label_nm) max(P.label_nm)];
    plot(ax, zl, (Rm.mean.scale - 1)*zl, 'k--', 'DisplayName', sprintf('z scale %.3f', Rm.mean.scale));
    ylim(ax, [-150 150]); grid(ax, 'on'); legend(ax, 'Location', 'best', 'FontSize', 8);
    xlabel(ax, 'z label (nm)'); ylabel(ax, 'fitted z - label - offset (nm)');
    [~, mname] = fileparts(B.model);
    if Rm.retrain, v = 'retrain'; else, v = 'still fits'; end
    title(ax, sprintf('%s on these beads: %s (error %.1f nm, own %.1f; scale %+.1f%%)', strrep(mname, '_', '\_'), v, ...
        Rm.mean.rmse_nm, Rm.own_mean_rmse_nm, 100*(Rm.relative_scale - 1)));
else
    axis(ax, 'off'); title(ax, 'model test: not run');
end

% the PSF
ax = nexttile(t, [1 2]);
if ~isempty(psf)
    mm = psf.mean(:, :, 1:4:end);
    imagesc(ax, reshape(mm, size(mm, 1), [])); axis(ax, 'image'); colormap(ax, hot);
    set(ax, 'XTick', (0:size(mm, 3) - 1)*size(mm, 2) + size(mm, 2)/2, 'XTickLabel', psf.z_nm(1:4:end), 'YTick', []);
    xlabel(ax, 'z (nm)'); title(ax, 'the combined PSF (every 200 nm)');
else
    axis(ax, 'off');
end

% vs the models' PSFs
ax = nexttile(t, [1 2]);
if ~isempty(Mo.name)
    [cs, ord] = sort(Mo.corr, 'descend');
    lo = max(0.5, floor(20*min(cs))/20 - 0.05);
    barh(ax, cs, 'FaceColor', [0.4 0.4 0.7], 'BaseValue', lo);
    yticks(ax, 1:numel(ord)); yticklabels(ax, strrep(Mo.name(ord), '_', '\_')); set(ax, 'YDir', 'reverse');
    xlim(ax, [lo 1]); xline(ax, 0.97, 'k--'); xline(ax, 0.95, 'k:');
    for k = 1:numel(cs), text(ax, lo + 0.01*(1 - lo), k, sprintf('%.3f', cs(k)), 'Color', 'w', 'FontSize', 7); end
    title(ax, 'combined PSF vs each model''s training PSF'); xlabel(ax, 'mean correlation (best z shift)');
    set(ax, 'FontSize', 8);
else
    axis(ax, 'off');
end
title(t, sprintf('build\\_training\\_psf  %s', char(datetime('now', 'Format', 'yyyy-MM-dd HH:mm'))), 'FontSize', 9);
end

function s = short(stack)
% the date and time of a z-stack folder name (zstack_20261204_124844_...), or the name
s = char(stack);
t = regexp(s, '(\d{8}_\d{6})', 'tokens', 'once');
if ~isempty(t), s = t{1}; end
end

function L = wrap_text(s, w)
% split S into lines of at most about W characters, at spaces
L = {};
while numel(s) > w
    k = find(s(1:w) == ' ', 1, 'last');
    if isempty(k), k = w; end
    L{end+1} = s(1:k); %#ok<AGROW>
    s = strtrim(s(k+1:end));
end
L{end+1} = s;
end

function s = num(x)
if isfinite(x), s = sprintf('%.0f', x); else, s = '-'; end
end

function c = colour_of(level)
switch level
    case {'READY TO TRAIN', 'OK'}, c = [0.1 0.55 0.2];
    case {'READY, BUT THIN', 'CHECK', 'WAIT'}, c = [0.85 0.5 0];
    case 'KEEP MODEL', c = [0.15 0.35 0.75];
    case {'NOT ENOUGH DATA', 'RETAKE'}, c = [0.8 0.1 0.1];
    otherwise, c = [0.35 0.35 0.35];
end
end
