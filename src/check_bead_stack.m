function R = check_bead_stack(stackdir, varargin)
% CHECK_BEAD_STACK is a bead z-stack good enough for a training PSF? (run at the microscope)
%    R = CHECK_BEAD_STACK(STACKDIR) checks one round-trip bead z-stack taken
%    with the lab's z-stack acquisition (zstack_metadata.mat; also a stack
%    still being acquired: the completed cycles are used), builds its PSF
%    alone, and saves a one-page diagnostic figure (bead_check.png) and the
%    results (bead_check.mat, plus the PSF files of make_psf_from_beads) in
%    'OutputDir' (default STACKDIR\bead_check). The verdict:
%      OK      the stack can be used for a training PSF;
%      CHECK   usable, but look at the warnings (e.g. few beads);
%      RETAKE  do not use it; the message says why and what to change;
%      WAIT    no cycle of the stack is complete yet.
%
%    Checks:
%      1. drift without a PSF (fast): every frame of each bead is matched to
%         the same bead's first pass, giving the focus drift relative to the
%         first pass. A focus still settling (sinking by ~1 um during the
%         stack) shows here even when no PSF can be built from the stack;
%      2. the PSF from this stack alone (make_psf_from_beads: drift from the
%         beads, beads used, matching residual per bead);
%      3. the PSF of each cycle against the first cycle (did the PSF change
%         during the stack?);
%      4. the PSF against the training PSF of every model in
%         AutoDS3D\models (is it the same PSF as an existing model?).
%    Limits ('MaxDrift' 800 nm, 'MaxRate' 6 nm/s over 30 s, 'MaxResidual'
%    35 nm per bead (median), 'MinBeads' 5, 'MinCycleCorr' 0.97: median over
%    planes) come from 18 bead stacks of 4-9 Dec 2026 (stacks used for
%    models: drift <= 515 nm, <= 4.6 nm/s, residual 10-26 nm, cycles >= 0.986;
%    bad: drift 1.1-1.2 um, >= 7.4 nm/s). PSF vs a model: >= 0.97 same PSF
%    (stacks vs their own day's model 0.96-0.995), < 0.95 different (Dec 4
%    stacks vs the models after the Dec 6 phase-mask change: 0.82-0.95).
%    Only complete cycles are used; with none yet the verdict is WAIT.
%
%    Run it at the command line of a second MATLAB (not the one running the
%    acquisition GUI, which it would block for ~1 min), after a stack or a
%    cycle is saved:
%      check_bead_stack('C:\WORK\DATA\...\zstack_...')
%    The figure opens in a MATLAB window when the check is done ('Show',
%    default true) and is saved as bead_check.png.
%
%    Options: 'OutputDir', 'Calibration' (default the lab Zyla calibration),
%    'Region' ([769 1280 769 1280], the beads used for the PSF), 'ZGrid'
%    (default -950:50:950, narrowed if the stack does not cover it), 'Cycles'
%    (use only these), 'Quick' (false: true = only check 1), 'Show', and the
%    limits above.
%
%    See also MAKE_PSF_FROM_BEADS, READ_BEAD_STACK, CHECK_MODEL_WITH_BEADS.

p = inputParser;
p.addParameter('OutputDir', '');
p.addParameter('Calibration', '');
p.addParameter('Region', [769 1280 769 1280]);
p.addParameter('ZGrid', []);
p.addParameter('Cycles', []);
p.addParameter('Quick', false);
p.addParameter('Show', true);
p.addParameter('MaxDrift', 800);
p.addParameter('MaxRate', 6);
p.addParameter('MaxResidual', 35);
p.addParameter('MinBeads', 5);
p.addParameter('MinCycleCorr', 0.97);
p.parse(varargin{:});
o = p.Results;
stackdir = char(stackdir);
outdir = o.OutputDir;
if isempty(outdir), outdir = fullfile(stackdir, 'bead_check'); end
if ~isfolder(outdir), mkdir(outdir); end
cal = o.Calibration;
if isempty(cal)
    r0 = SP_record_default(1, 'cnn');
    cal = r0.SPspecs.camera_specs.calibration_fname;
end
t_start = tic;
fprintf('check_bead_stack: %s\n', stackdir);

% ---- the acquisition
m = load(fullfile(stackdir, 'zstack_metadata.mat'));
md = m.metadata;
A = acquisition_summary(md);
fprintf('  %s\n', A.text);

% only complete cycles (a stack in progress, or stopped early)
cycles = o.Cycles;
if isempty(cycles), cycles = A.complete_cycles; end
if isempty(cycles)
    if A.complete || ~isempty(A.stop_reason) || ~isempty(A.failure)
        verdict = 'RETAKE';
        msg = sprintf('The stack stopped before its first cycle was complete (%d of %d planes; %s).', ...
            A.planes_done, A.planes_total, strtrim([A.stop_reason ' ' A.failure]));
    else
        verdict = 'WAIT';
        msg = sprintf('No complete cycle yet (%d of %d planes): run the check again after the first cycle.', ...
            A.planes_done, A.planes_total);
    end
    R = struct('stackdir', stackdir, 'verdict', verdict, 'messages', {{verdict, msg}}, 'acquisition', A, ...
        'output_dir', outdir, 'options', o, 'date', datetime, 'retake', strcmp(verdict, 'RETAKE'));
    fprintf('  verdict: %s\n    %s\n', verdict, msg);
    save(fullfile(outdir, 'bead_check.mat'), 'R');
    [~, name] = fileparts(stackdir);
    fig = figure('Visible', 'off', 'Position', [0 0 1200 220], 'Color', 'w');
    ax = axes(fig, 'Position', [0.02 0 0.96 1]); axis(ax, [0 1 0 1]); axis(ax, 'off');
    if strcmp(verdict, 'RETAKE'), cv = [0.8 0.1 0.1]; else, cv = [0.85 0.5 0]; end
    text(ax, 0, 0.75, sprintf('%s:  %s', name, verdict), 'FontSize', 20, 'FontWeight', 'bold', 'Color', cv, 'Interpreter', 'none');
    text(ax, 0, 0.45, A.text, 'FontSize', 10, 'Interpreter', 'none');
    text(ax, 0, 0.25, msg, 'FontSize', 11, 'Interpreter', 'none');
    png = fullfile(outdir, 'bead_check.png');
    exportgraphics(fig, png, 'Resolution', 90);
    show_figure(fig, o.Show, name, verdict);
    return
end

% ---- 1. bead crops, and the drift without a PSF
S = read_bead_stack(stackdir, cal, 'Region', o.Region, 'Cycles', cycles);
Q = drift_vs_first_pass(S);
Q.range_nm = range([0; Q.drift_nm(isfinite(Q.drift_nm))]);
Q.rate_nm_per_s = max_rate(S.t, Q.drift_nm);
fprintf('  drift without a PSF (vs the first pass): range %.0f nm, fastest %.1f nm/s (%d beads)\n', ...
    Q.range_nm, Q.rate_nm_per_s, S.nb);

% ---- 2. the PSF from this stack alone
psf = []; psf_error = '';
if ~o.Quick && S.nb > 0
    grids = {o.ZGrid};
    if isempty(o.ZGrid), grids = {-950:50:950, -900:50:900, -850:50:850, -800:50:800, -700:50:700}; end
    for g = 1:numel(grids)
        try
            psf = make_psf_from_beads({stackdir}, cal, 'Region', o.Region, 'ZGrid', grids{g}, ...
                'StackData', S, 'KeepCrops', true, 'OutputDir', outdir);
            break
        catch ME
            psf_error = ME.message;
            if ~strcmp(ME.identifier, 'make_psf_from_beads:range'), break, end
            fprintf('   (%s; trying a smaller z range)\n', ME.message);
        end
    end
    if ~isempty(psf), psf_error = ''; end
end
P = psf_summary(psf, S);

% ---- 3. the PSF of each cycle vs the first
Cy = cycle_consistency(psf, S);

% ---- 4. the PSF vs the models' training PSFs
Mo = model_similarity(psf);

% ---- verdict
[verdict, msgs] = judge(A, S, Q, P, Cy, Mo, psf_error, o);
R = struct('stackdir', stackdir, 'verdict', verdict, 'messages', {msgs}, 'acquisition', A, ...
    'drift_without_psf', Q, 'psf', P, 'cycles', Cy, 'models', Mo, 'psf_error', psf_error, ...
    'output_dir', outdir, 'options', o, 'date', datetime);
R.retake = strcmp(verdict, 'RETAKE');

fprintf('  verdict: %s\n', verdict);
for k = 1:size(msgs, 1), fprintf('    [%s] %s\n', msgs{k, 1}, msgs{k, 2}); end

fig = draw(R, S, Q, psf, Cy, Mo, o);
png = fullfile(outdir, 'bead_check.png');
exportgraphics(fig, png, 'Resolution', 90);
save(fullfile(outdir, 'bead_check.mat'), 'R');
fprintf('  wrote %s (%.0f s)\n', png, toc(t_start));
show_figure(fig, o.Show, name_of(stackdir), verdict);
end

function show_figure(fig, show, name, verdict)
% show the (saved) figure in a MATLAB window that fits the screen
if ~show
    close(fig);
    return
end
scr = get(groot, 'ScreenSize');
pos = get(fig, 'Position');
s = min([1, 0.9*scr(3)/pos(3), 0.85*scr(4)/pos(4)]);
w = s*pos(3); h = s*pos(4);
set(fig, 'Position', [scr(1) + (scr(3) - w)/2, scr(2) + (scr(4) - h)/2, w, h], ...
    'Name', sprintf('bead check: %s  %s', name, verdict), 'NumberTitle', 'off', 'Visible', 'on');
drawnow;
end

function name = name_of(stackdir)
[~, name] = fileparts(stackdir);
end


% ======================================================================
function A = acquisition_summary(md)
nplane = numel(md.planeCompleted);
done = nnz(md.planeCompleted);
cyc = md.cycleIndex(:)';
ncyc = max(cyc);
cfull = [];
for c = 1:ncyc
    if all(md.planeCompleted(cyc == c)), cfull(end+1) = c; end %#ok<AGROW>
end
cdone = numel(cfull);
A = struct('planes_done', done, 'planes_total', nplane, 'cycles_done', cdone, 'cycles_total', ncyc, ...
    'complete_cycles', cfull, ...
    'complete', isfield(md, 'scanComplete') && logical(md.scanComplete), 'stop_reason', '', 'failure', '', ...
    'snake', '', 'exposure_s', NaN, 'created', '', 'duration_min', NaN);
if isfield(md, 'stopReason'), A.stop_reason = char(md.stopReason); end
if isfield(md, 'failureMessage'), A.failure = char(md.failureMessage); end
if isfield(md, 'xyStatus'), A.snake = char(md.xyStatus); end
if isfield(md, 'camera') && isfield(md.camera, 'exposure'), A.exposure_s = md.camera.exposure; end
if isfield(md, 'createdAt'), A.created = char(md.createdAt); end
ok = find(md.planeCompleted);
if ~isempty(ok)
    A.duration_min = 1440*(md.captureCallEndedAt(ok(end)) - md.captureCallStartedAt(ok(1)));
end
A.text = sprintf('%d of %d planes (%d of %d cycles) in %.1f min, %.2f s exposures; snake: %s', ...
    done, nplane, cdone, ncyc, A.duration_min, A.exposure_s, A.snake);
end

function Q = drift_vs_first_pass(S)
% each frame of each bead vs the same bead's first-pass frames: the stage
% height that matches best, minus the frame's own stage height
nf = numel(S.stage);
D = NaN(nf, S.nb); q = NaN(nf, S.nb);
ref = find(S.pass == 1);
[hs, o] = sort(S.stage(ref)); ref = ref(o);
for b = 1:S.nb
    X = reshape(double(S.C(:, :, :, b)), [], nf);
    X = X - mean(X, 1); X = X./max(vecnorm(X), eps);
    cc = X'*X(:, ref);                       % nf x nref
    [qq, k] = max(cc, [], 2);
    inner = k > 1 & k < numel(ref);
    kk = min(max(k, 2), numel(ref) - 1);
    y1 = cc(sub2ind(size(cc), (1:nf)', kk - 1)); y2 = cc(sub2ind(size(cc), (1:nf)', kk)); y3 = cc(sub2ind(size(cc), (1:nf)', kk + 1));
    den = y1 - 2*y2 + y3; dk = zeros(nf, 1); g = den < 0; dk(g) = 0.5*(y1(g) - y3(g))./den(g);
    dk = max(-1, min(1, dk));
    h = interp1(1:numel(ref), hs, kk + dk);
    good = inner & qq > 0.7;
    D(good, b) = h(good) - S.stage(good);
    q(:, b) = qq;
end
D(S.pass == 1, :) = 0;
Q = struct('t_s', S.t, 'pass', S.pass, 'drift_nm', median(D, 2, 'omitnan'), ...
    'n_matched', sum(isfinite(D), 2), 'n_beads', S.nb, 'quality', median(q, 2, 'omitnan'));
Q.drift_nm(Q.n_matched < max(1, 0.3*S.nb)) = NaN;   % most beads out of the first pass's range
end

function r = max_rate(t, d)
% fastest drift: largest |slope| of a straight line over any 30 s
r = 0;
g = isfinite(d); t = t(g); d = d(g);
for i = 1:numel(t)
    u = t >= t(i) & t <= t(i) + 30;
    if nnz(u) >= 5 && t(find(u, 1, 'last')) - t(i) > 20
        c = polyfit(t(u), d(u), 1);
        r = max(r, abs(c(1)));
    end
end
end

function P = psf_summary(psf, S)
P = struct('built', ~isempty(psf), 'beads_isolated', S.nb, 'beads_in_region', S.nregion, 'beads_used', 0, ...
    'exposures_per_plane', 0, 'z_range_nm', [NaN NaN], 'residual_nm', NaN, 'bead_residual_nm', [], ...
    'drift_range_nm', NaN, 'drift_rate_nm_per_s', NaN);
if isempty(psf), return, end
P.beads_used = nnz(psf.beads.used);
P.exposures_per_plane = psf.n_exposures;
P.z_range_nm = psf.z_nm([1 end]);
P.bead_residual_nm = psf.beads.residual_nm(psf.beads.used);
P.residual_nm = median(P.bead_residual_nm);
P.drift_range_nm = range(psf.drift.drift_z_nm);
P.drift_rate_nm_per_s = max_rate(psf.drift.time_s, psf.drift.drift_z_nm);
end

function Cy = cycle_consistency(psf, S)
% the PSF (label-weighted mean of the used crops) of each cycle vs cycle 1
Cy = struct('cycles', [], 'z_nm', [], 'corr', [], 'min_corr', NaN, 'median_corr', NaN);
if isempty(psf), return, end
c = psf.crops;
cyc = S.cycle(c.frame);
cycles = unique(cyc(c.used))';
Cy.cycles = cycles;
Cy.z_nm = psf.z_nm;
if numel(cycles) < 2, return, end
W = size(c.C, 1);
Pc = zeros(W*W, numel(psf.z_nm), numel(cycles));
for k = 1:numel(cycles)
    u = c.used & cyc == cycles(k);
    X = reshape(double(c.C(:, :, u)), W*W, []);
    w = max(0, 1 - abs(psf.z_nm(:) - c.z_nm(u)')/50);
    n = sum(w, 2);
    Pc(:, :, k) = X*(w./max(n, eps))';         % W*W x planes
    ncrop = sum(abs(psf.z_nm(:) - c.z_nm(u)') < 50, 2);
    Pc(:, ncrop < 10, k) = NaN;                 % too few crops at that height (noisy)
end
Cy.corr = NaN(numel(cycles) - 1, numel(psf.z_nm));
for k = 2:numel(cycles)
    for g = 1:numel(psf.z_nm)
        a = Pc(:, g, 1); b = Pc(:, g, k);
        if all(isfinite([a; b])), r = corrcoef(a, b); Cy.corr(k - 1, g) = r(2); end
    end
end
Cy.min_corr = min(Cy.corr(:), [], 'omitnan');
Cy.median_corr = min(median(Cy.corr, 2, 'omitnan'));   % the worst cycle's median over planes
end

function Mo = model_similarity(psf)
% the PSF vs the training PSF of every model with a run.json (best z shift)
Mo = struct('name', {{}}, 'corr', [], 'min_corr', [], 'shift_nm', [], 'best', '', 'best_corr', NaN, ...
    'best_curve', [], 'best_z_nm', []);
if isempty(psf), return, end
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
    [c, mc, s, curve, zc] = best_alignment(double(psf.mean), psf.z_nm, B, zb);
    [~, name] = fileparts(L(k).folder);
    Mo.name{end+1} = name; Mo.corr(end+1) = c; Mo.min_corr(end+1) = mc; Mo.shift_nm(end+1) = s;
    if ~(c <= Mo.best_corr)
        Mo.best = name; Mo.best_corr = c; Mo.best_curve = curve; Mo.best_z_nm = zc;
    end
end
end

function [best, bmin, bs, curve, zc] = best_alignment(A, za, B, zb)
% mean per-plane correlation of A and B after the best z shift (50 nm steps;
% each stack's z = 0 is set by its own focus, so the shift is arbitrary)
% (B is interpolated linearly in z, so its planes need not be on A's grid)
best = -Inf; bmin = NaN; bs = NaN; curve = []; zc = [];
[zb, o] = sort(zb(:)); zb = zb'; B = B(:, :, o);
for s = -400:25:400
    ia = find(za + s >= zb(1) & za + s <= zb(end));
    if numel(ia) < 0.6*numel(za), continue, end
    c = zeros(1, numel(ia));
    for i = 1:numel(ia)
        zt = za(ia(i)) + s;
        j = min(find(zb <= zt, 1, 'last'), numel(zb) - 1);
        f = (zt - zb(j))/(zb(j + 1) - zb(j));
        y = (1 - f)*B(:, :, j) + f*B(:, :, j + 1);
        x = A(:, :, ia(i));
        r = corrcoef(x(:), y(:)); c(i) = r(2);
    end
    if mean(c) > best, best = mean(c); bmin = min(c); bs = s; curve = c; zc = za(ia); end
end
end

function [verdict, msgs] = judge(A, S, Q, P, Cy, Mo, psf_error, o)
msgs = cell(0, 2);
% the acquisition
if ~A.complete
    msgs = addmsg(msgs, 'note', sprintf('Stack not finished: %d of %d cycles checked.', A.cycles_done, A.cycles_total));
end
if ~isempty(A.failure), msgs = addmsg(msgs, 'CHECK', ['The acquisition reported: ' A.failure]); end
if ~strcmp(A.snake, 'complete')
    msgs = addmsg(msgs, 'note', 'No complete xy snake: this stack cannot be used for the field map.');
end
% focus moved with the stage?
if S.nb == 0 && S.focus_corr > 0.95
    msgs = addmsg(msgs, 'RETAKE', sprintf(['The beads look the same at both ends of the scan (correlation %.2f): the focus ' ...
        'did not move with the stage. Is the focus lock on?'], S.focus_corr));
elseif S.nb == 0
    msgs = addmsg(msgs, 'RETAKE', 'No isolated beads found. Move to a field with more (separated) beads.');
end
% drift: from the PSF if it was built, else without a PSF
if P.built
    dr = P.drift_range_nm; rate = P.drift_rate_nm_per_s; how = 'from the beads';
else
    dr = Q.range_nm; rate = Q.rate_nm_per_s; how = 'vs the first pass';
end
if S.nb > 0
    if dr > o.MaxDrift || rate > o.MaxRate
        msgs = addmsg(msgs, 'RETAKE', sprintf(['The focus drifted %.0f nm (fastest %.1f nm/s; %s; limits %d nm, %g nm/s): ' ...
            'probably still settling. Wait until the focus is stable (e.g. watch a bead for a few minutes) and retake.'], ...
            dr, rate, how, o.MaxDrift, o.MaxRate));
    else
        msgs = addmsg(msgs, 'OK', sprintf('Focus drift %.0f nm, fastest %.1f nm/s (%s).', dr, rate, how));
    end
end
% the PSF
if ~P.built && ~isempty(psf_error)
    msgs = addmsg(msgs, 'RETAKE', ['No PSF could be built from this stack: ' psf_error]);
elseif P.built
    if P.residual_nm > o.MaxResidual
        msgs = addmsg(msgs, 'RETAKE', sprintf(['The beads match their PSF poorly (median residual %.0f nm, limit %d nm; ' ...
            'good stacks 14-25 nm): the z labels would be off. Often fast drift; or check the beads/focus.'], ...
            P.residual_nm, o.MaxResidual));
    else
        msgs = addmsg(msgs, 'OK', sprintf('The beads match their PSF: median residual %.0f nm per bead.', P.residual_nm));
    end
    if P.beads_used < o.MinBeads
        msgs = addmsg(msgs, 'CHECK', sprintf(['Only %d beads used (%d isolated in the region): take more fields of view ' ...
            '(aim for 40+ beads in total over the stacks).'], P.beads_used, P.beads_in_region));
    else
        msgs = addmsg(msgs, 'OK', sprintf('%d beads used (%d isolated in the region).', P.beads_used, P.beads_in_region));
    end
    msgs = addmsg(msgs, 'note', sprintf('%d exposures per plane, %+.0f to %+.0f nm (training sets so far: 46-100 per plane).', ...
        P.exposures_per_plane, P.z_range_nm(1), P.z_range_nm(2)));
    if isfinite(Cy.median_corr)
        if Cy.median_corr < o.MinCycleCorr
            msgs = addmsg(msgs, 'CHECK', sprintf(['The PSF changed between cycles (median correlation over the planes %.3f, ' ...
                'limit %.2f): temperature or the phase plate still changing?'], Cy.median_corr, o.MinCycleCorr));
        else
            msgs = addmsg(msgs, 'OK', sprintf('Same PSF in every cycle (median correlation over the planes %.3f; lowest plane %.3f).', ...
                Cy.median_corr, Cy.min_corr));
        end
    elseif numel(Cy.cycles) < 2
        msgs = addmsg(msgs, 'note', 'One cycle only: the drift is less well determined and the cycles cannot be compared (2-3 cycles are better).');
    end
    if ~isempty(Mo.best)
        if Mo.best_corr >= 0.97
            msgs = addmsg(msgs, 'note', sprintf(['PSF close to the training PSF of %s (correlation %.3f): that model may still ' ...
                'fit; check_model_with_beads tells.'], Mo.best, Mo.best_corr));
        elseif Mo.best_corr >= 0.95
            msgs = addmsg(msgs, 'note', sprintf(['PSF similar to the training PSF of %s (correlation %.3f): ' ...
                'check_model_with_beads tells whether that model still fits.'], Mo.best, Mo.best_corr));
        else
            msgs = addmsg(msgs, 'note', sprintf(['PSF unlike every model''s training PSF (closest %s, %.3f): a new model ' ...
                'is probably needed.'], Mo.best, Mo.best_corr));
        end
    end
end
levels = msgs(:, 1);
if any(strcmp(levels, 'RETAKE')), verdict = 'RETAKE';
elseif any(strcmp(levels, 'CHECK')), verdict = 'CHECK';
else, verdict = 'OK';
end
end

function msgs = addmsg(msgs, level, text)
msgs(end+1, :) = {level, text};
end

function empty_panel(ax, ttl, why)
cla(ax); axis(ax, 'off'); title(ax, ttl);
text(ax, 0.5, 0.5, why, 'HorizontalAlignment', 'center', 'Color', [0.5 0.5 0.5], 'FontSize', 11, 'Units', 'normalized');
end

% ======================================================================
function fig = draw(R, S, Q, psf, Cy, Mo, o)
col = struct('OK', [0.1 0.55 0.2], 'CHECK', [0.85 0.5 0], 'RETAKE', [0.8 0.1 0.1], 'note', [0.35 0.35 0.35]);
fig = figure('Visible', 'off', 'Position', [0 0 1500 1250], 'Color', 'w');
t = tiledlayout(fig, 4, 4, 'TileSpacing', 'compact', 'Padding', 'compact');
[~, name] = fileparts(R.stackdir);

% verdict panel
ax = nexttile(t, [1 4]); axis(ax, [0 1 0 1]); axis(ax, 'off');
text(ax, 0, 0.93, sprintf('%s:  %s', name, R.verdict), 'FontSize', 20, 'FontWeight', 'bold', 'Color', col.(R.verdict), ...
    'Interpreter', 'none');
text(ax, 0, 0.78, sprintf('%s   (%s)', R.acquisition.text, R.stackdir), 'FontSize', 10, 'Interpreter', 'none');
y = 0.64;
for k = 1:size(R.messages, 1)
    lv = R.messages{k, 1};
    text(ax, 0, y, sprintf('%-6s', lv), 'FontSize', 10, 'FontWeight', 'bold', 'Color', col.(lv), 'FontName', 'FixedWidth');
    text(ax, 0.06, y, R.messages{k, 2}, 'FontSize', 10, 'Color', 'k', 'Interpreter', 'none');
    y = y - 0.075;
end

% z drift
ax = nexttile(t); hold(ax, 'on');
passes = unique(Q.pass)';
cm = lines(max(passes));
for pa = passes
    u = Q.pass == pa;
    plot(ax, Q.t_s(u), Q.drift_nm(u), '.', 'Color', cm(pa, :), 'MarkerSize', 8, 'HandleVisibility', 'off');
end
if ~isempty(psf)
    plot(ax, psf.drift.time_s, psf.drift.drift_z_nm, 'k-', 'LineWidth', 1.5, 'DisplayName', 'from the PSF fit');
end
plot(ax, NaN, NaN, '.', 'Color', cm(1, :), 'MarkerSize', 12, 'DisplayName', 'vs first pass (colour = pass)');
yl = ylim(ax); yl = [min(yl(1), -100), max(yl(2), 100)]; ylim(ax, yl);
xlabel(ax, 'time (s)'); ylabel(ax, 'z drift (nm)'); grid(ax, 'on');
if R.psf.built, dr = R.psf.drift_range_nm; else, dr = R.drift_without_psf.range_nm; end
title(ax, sprintf('focus drift: range %.0f nm (limit %d)', dr, o.MaxDrift));
legend(ax, 'Location', 'best', 'FontSize', 8);

% xy drift
ax = nexttile(t); hold(ax, 'on');
if ~isempty(psf)
    plot(ax, psf.drift.time_s, psf.drift.drift_x_nm, '-', psf.drift.time_s, psf.drift.drift_y_nm, '--');
    legend(ax, {'x', 'y'}, 'FontSize', 8);
    xlabel(ax, 'time (s)'); ylabel(ax, 'nm'); grid(ax, 'on'); title(ax, 'xy drift (from the PSF fit)');
else
    empty_panel(ax, 'xy drift', 'no PSF');
end

% bead map
ax = nexttile(t); hold(ax, 'on');
if S.nb > 0
    used = false(S.nb, 1); qual = NaN(S.nb, 1);
    if ~isempty(psf)
        ir = find(S.inregion);
        used(ir) = psf.beads.used; qual(ir) = psf.beads.quality;
    end
    out = ~S.inregion;
    rej = S.inregion & ~used;
    scatter(ax, S.scol(out), S.srow(out), 25, [0.6 0.6 0.6], 'filled', 'DisplayName', 'outside the region');
    scatter(ax, S.scol(used), S.srow(used), 40, col.OK, 'filled', 'DisplayName', 'used');
    scatter(ax, S.scol(rej), S.srow(rej), 60, col.RETAKE, 'x', 'LineWidth', 2, 'DisplayName', 'not used (shape)');
    for k = find(rej)'
        if isfinite(qual(k)), text(ax, S.scol(k) + 25, S.srow(k), sprintf('%.2f', qual(k)), 'FontSize', 7, 'Color', col.RETAKE); end
    end
end
rr = o.Region; rectangle(ax, 'Position', [rr(3), rr(1), rr(4) - rr(3), rr(2) - rr(1)], 'EdgeColor', 'm');
axis(ax, 'ij', 'equal'); xlim(ax, [0 2048]); ylim(ax, [0 2048]); box(ax, 'on');
title(ax, sprintf('beads: %d used, %d in region, %d isolated', R.psf.beads_used, R.psf.beads_in_region, R.psf.beads_isolated));
legend(ax, 'Location', 'southoutside', 'FontSize', 7, 'NumColumns', 3);

% residual per bead and cycle
ax = nexttile(t); hold(ax, 'on');
if ~isempty(psf)
    c = psf.crops; cyc = S.cycle(c.frame); res = c.matched_z_nm - c.z_nm;
    ub = unique(c.bead(c.used))';
    cycles = unique(cyc(c.used))';
    for b = ub
        v = NaN(1, numel(cycles));
        for k = 1:numel(cycles)
            u = c.bead == b & cyc == cycles(k) & c.quality > 0.5;
            if nnz(u) > 5, v(k) = 1.4826*median(abs(res(u) - median(res(u)))); end
        end
        plot(ax, cycles + 0.08*randn(1, numel(cycles)), v, 'o-', 'Color', [0.5 0.5 0.5], 'MarkerFaceColor', col.OK, 'MarkerSize', 4);
    end
    xlim(ax, [min(cycles) - 0.5, max(cycles) + 0.5]); xticks(ax, cycles);
    yline(ax, o.MaxResidual, 'r--', 'limit');
    xlabel(ax, 'cycle'); ylabel(ax, 'matching residual (nm, robust sd)'); grid(ax, 'on');
    title(ax, sprintf('residual per bead: median %.0f nm', R.psf.residual_nm));
else
    empty_panel(ax, 'residual per bead', 'no PSF');
end

% coverage of the z range
ax = nexttile(t); hold(ax, 'on');
if ~isempty(psf)
    c = psf.crops;
    edges = (psf.z_nm(1) - 300):50:(psf.z_nm(end) + 300);
    histogram(ax, c.z_nm(c.used), edges, 'FaceColor', [0.3 0.5 0.8]);
    xline(ax, psf.z_nm(1), 'k--'); xline(ax, psf.z_nm(end), 'k--');
    title(ax, sprintf('label z of the crops used: %d exposures per plane', psf.n_exposures));
    xlabel(ax, 'z (nm)'); ylabel(ax, 'crops per 50 nm'); grid(ax, 'on');
else
    % no PSF: how many beads still match a first-pass frame (the focus leaving the scanned range)
    plot(ax, Q.t_s, 100*Q.n_matched/max(Q.n_beads, 1), '.');
    ylim(ax, [0 105]); xlabel(ax, 'time (s)'); ylabel(ax, '% of beads'); grid(ax, 'on');
    title(ax, 'beads matching a first-pass frame');
end

% PSF of each cycle vs the first
ax = nexttile(t); hold(ax, 'on');
if ~isempty(Cy.corr)
    for k = 1:size(Cy.corr, 1)
        plot(ax, Cy.z_nm, Cy.corr(k, :), '.-', 'DisplayName', sprintf('cycle %d vs %d', Cy.cycles(k + 1), Cy.cycles(1)));
    end
    yline(ax, o.MinCycleCorr, 'r--', 'HandleVisibility', 'off');
    legend(ax, 'Location', 'south', 'FontSize', 8);
    ylim(ax, [min([0.9, Cy.corr(:)']) 1]);
    xlabel(ax, 'z (nm)'); ylabel(ax, 'correlation'); grid(ax, 'on');
    title(ax, sprintf('PSF of each cycle vs the first: median %.3f', Cy.median_corr));
elseif isempty(psf)
    empty_panel(ax, 'PSF of each cycle vs the first', 'no PSF');
else
    empty_panel(ax, 'PSF of each cycle vs the first', 'only one cycle');
end

% PSF vs the models
ax = nexttile(t);
if ~isempty(Mo.name)
    [cs, ord] = sort(Mo.corr, 'descend');
    lo = max(0.5, floor(20*min(cs))/20 - 0.05);
    barh(ax, cs, 'FaceColor', [0.4 0.4 0.7], 'BaseValue', lo);
    yticks(ax, 1:numel(ord)); yticklabels(ax, strrep(Mo.name(ord), '_', '\_')); set(ax, 'YDir', 'reverse');
    xlim(ax, [lo 1]); xline(ax, 0.97, 'k--'); xline(ax, 0.95, 'k:');
    for k = 1:numel(cs), text(ax, lo + 0.01*(1 - lo), k, sprintf('%.3f', cs(k)), 'Color', 'w', 'FontSize', 7); end
    title(ax, 'PSF vs each model''s training PSF'); xlabel(ax, 'mean correlation (best z shift)');
    set(ax, 'FontSize', 7);
else
    empty_panel(ax, 'PSF vs each model''s training PSF', 'no PSF');
end

% PSF strip
ax = nexttile(t, [1 2]);
if ~isempty(psf)
    mm = psf.mean(:, :, 1:4:end);
    imagesc(ax, reshape(mm, size(mm, 1), [])); axis(ax, 'image'); colormap(ax, hot);
    set(ax, 'XTick', (0:size(mm, 3) - 1)*size(mm, 2) + size(mm, 2)/2, 'XTickLabel', psf.z_nm(1:4:end), 'YTick', []);
    xlabel(ax, 'z (nm)'); title(ax, 'the PSF of this stack (every 200 nm)');
else
    empty_panel(ax, 'the PSF of this stack', 'no PSF');
end

% one bead at the same stage heights in every pass: with no drift the rows look the same
ax = nexttile(t, [1 2]);
if S.nb > 0
    if ~isempty(psf) && any(psf.beads.used)
        ir = find(S.inregion); [~, j] = max(psf.beads.quality); b = ir(j);
    else
        tot = squeeze(sum(sum(max(S.C(:, :, S.z0, :), 0), 1), 2));
        cand = find(S.inregion); if isempty(cand), cand = 1:S.nb; end
        [~, j] = max(tot(cand)); b = cand(j);
    end
    hts = [-800 -400 0 400 800];
    passes = unique(S.pass)';
    W = size(S.C, 1);
    % rows: stage heights; columns: passes (each tile scaled to its own max)
    M = NaN(W*numel(hts), W*numel(passes));
    for i = 1:numel(passes)
        for j = 1:numel(hts)
            f = find(S.pass == passes(i));
            [dz, k] = min(abs(S.nominal(f) - hts(j)));
            if dz < 30
                x = double(S.C(:, :, f(k), b));
                M((j - 1)*W + (1:W), (i - 1)*W + (1:W)) = max(x, 0)/max(max(x(:)), eps);
            end
        end
    end
    imagesc(ax, M, [0 1]); axis(ax, 'image'); colormap(ax, hot);
    tp = arrayfun(@(pa) median(S.t(S.pass == pa)), passes);
    set(ax, 'YTick', ((1:numel(hts)) - 0.5)*W, 'YTickLabel', arrayfun(@(h) sprintf('%+d nm', h), hts, 'UniformOutput', false), ...
        'XTick', ((1:numel(passes)) - 0.5)*W, 'XTickLabel', arrayfun(@(pa, tt) sprintf('pass %d (%.0f s)', pa, tt), passes, tp, 'UniformOutput', false));
    ylabel(ax, 'stage height');
    title(ax, sprintf('one bead (sensor row %d, col %d) in each pass: with no drift each row looks the same', S.srow(b), S.scol(b)));
else
    empty_panel(ax, 'one bead in each pass', 'no beads');
end
title(t, sprintf('check\\_bead\\_stack  %s', char(datetime('now', 'Format', 'yyyy-MM-dd HH:mm'))), 'FontSize', 9);
end
