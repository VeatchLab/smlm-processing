function psf = make_psf_from_beads(stackdirs, calibration_fname, varargin)
% MAKE_PSF_FROM_BEADS measured PSF from many beads in round-trip z-stacks, drift corrected
%    PSF = MAKE_PSF_FROM_BEADS(STACKDIRS, CALIBRATION_FNAME) makes a PSF
%    (and z labels) for training an AutoDS3D model from the beads in one or
%    more z-stack folders (STACKDIRS: a folder or a cell array of folders)
%    taken with the lab's z-stack acquisition in round-trip mode
%    (zstack_metadata.mat; up-and-down passes through the same planes, one
%    file per plane; any camera AOI, e.g. the full sensor).
%    CALIBRATION_FNAME: the sCMOS calibration (see calibrate_scmos).
%
%    The stage that reports z sits on another stage that drifts, so the
%    beads' z relative to the focus is
%        z(bead b, frame f) = s(f) + d(t_f) + o(b)
%    s: stage readback (relative to the first pass's 0 nm plane), d: drift
%    (smooth in time, d = 0 at the first pass's 0 nm plane), o: the bead's
%    focus offset (field curvature; mean 0 over the beads used). Every frame
%    has many beads and every height is passed several times (at different
%    times), so d and o are found from the beads themselves:
%      1. labels from the current s + d + o; the PSF P(z) on a fine z grid is
%         the label-weighted average of the beads' (centred, normalized)
%         crops;
%      2. each crop is matched to P(z) (normalized correlation, sub-step
%         peak), giving its z; d and o are fitted to (matched z - s)
%         (robust; d a smoothing spline in time with knots every
%         'DriftKnots' s, so the stage readback stays the z ruler);
%      3. xy likewise: each crop's centroid minus P's centroid at its label
%         = xy drift (common to all beads, smooth in time) + the bead's
%         position + its own xy change with z (beads off the axis shift
%         sideways with z); crops are shifted to remove all three;
%      repeated until the labels change by < 0.5 nm (typically 20-40
%      iterations). Because the PSF is rebuilt from the labels, a drift that
%      repeated with the stage height could not be told from a relabelled
%      PSF; round trips visit every plane symmetrically in time, so the
%      drift averaged over the visits to a plane is required to be the same
%      for all planes (this keeps the stage readback as the z ruler).
%    Each stack (field of view) has its own focus, so z = 0 is the focus of
%    the average bead used, and bead offsets only compare within a stack.
%    A stack whose beads do not change through the pass (the focus did not
%    move with the stage readback) is left out with a warning.
%    The output PSF is on a regular grid ('ZGrid', nm): for every bead and
%    pass the two frames that bracket each grid height are interpolated to
%    it, so each plane has single exposures at its own height.
%
%    Beads: isolated spots ('MinSeparation' px, default 45) in 'Region'
%    (sensor [row1 row2 col1 col2], default [769 1280 769 1280], the AOI of
%    the cell data) build the PSF. All isolated beads in the frame are
%    matched to the final PSF and listed in PSF.all_beads (focus offset and
%    xy change with z across the field: a field map).
%
%    Options: 'Region', 'MinSeparation', 'Crop' (half size, default 19:
%    39 x 39 px, as the training expects), 'ZGrid' (default -1000:50:1000),
%    'DriftKnots' (s, default 10), 'MinQuality' (correlation with P for a
%    bead to be used, default 0.85), 'MaxExposures' (per plane, default 100),
%    'Iterations' (default 50), 'OutputDir' (writes training_bead_mean.tif,
%    bead_centered_410frames.tif (the single exposures, plane by plane;
%    the name is kept for the training script), training_labels.csv,
%    psf.mat, beads.csv and psf_diagnostics.png).
%
%    See also MAKE_PSF_FROM_BEADSTACK (one bead, older single-pass stacks).

p = inputParser;
p.addParameter('Region', [769 1280 769 1280]);
p.addParameter('MinSeparation', 45);
p.addParameter('Crop', 19);
p.addParameter('ZGrid', -1000:50:1000);
p.addParameter('DriftKnots', 10);
p.addParameter('MinQuality', 0.85);
p.addParameter('MaxExposures', 100);
p.addParameter('Iterations', 50);
p.addParameter('OutputDir', '');
p.parse(varargin{:});
o = p.Results;
if ischar(stackdirs) || isstring(stackdirs), stackdirs = cellstr(stackdirs); end
R = o.Crop; W = 2*R + 1;
psize = 6500/60; % nm (Zyla 4.2 PLUS, 60x)
cal = load(lab_path(calibration_fname), 'summary');
camspec = struct('type', 'scmos', 'calibration_fname', calibration_fname, 'add_read_var', false);

% ---- read all stacks: crops of every isolated bead
S = struct([]);
for k = 1:numel(stackdirs)
    S = [S, read_stack(stackdirs{k}, camspec, R, o)]; %#ok<AGROW>
end
% all crops in one list: frame index (global), bead index (global)
nst = numel(S);
nbt = sum([S.nb]);
fprintf('make_psf_from_beads: %d stack(s), %d isolated beads, %d in the region\n', nst, nbt, sum([S.nregion]));

% beads used for the PSF (region), and their frames
[C, info] = gather(S, true);   % C: W x W x n crops, normalized to unit total intensity per bead
n = size(C, 3);
nb = max(info.bead);
nfr = max(info.frame);
stage = info.stage_by_frame;   % per global frame
tfr = info.time_by_frame;      % s (within its stack)
stk = info.stack_by_frame;

% ---- iterate
d = zeros(nfr, 1);        % z drift per frame
ob = zeros(nb, 1);        % bead focus offsets
dxy = zeros(nfr, 2);      % xy drift per frame (px)
pb = info.bead_centroid0 - (R + 1); % bead position relative to the crop centre (px, [row col])
tb = zeros(nb, 2);        % bead's xy change with z (px per um)
zfine = (min(o.ZGrid) - 150):10:(max(o.ZGrid) + 150);
usebead = true(nb, 1);
for it = 1:o.Iterations
    z = stage(info.frame) + d(info.frame) + ob(info.bead);
    sh = shifts(info, dxy, pb, tb, z);
    Cs = shift_frames(C, -sh);
    use = usebead(info.bead);
    P = kernel_psf(Cs(:, :, use), z(use), zfine, 50);
    [zm, qm] = match(Cs, P, zfine);
    % z drift and offsets: zm - stage = d(t) + o(b)
    inrange = qm > 0.5 & zm > zfine(1) + 100 & zm < zfine(end) - 100;
    good = use & inrange;
    r = zm - stage(info.frame);
    [dnew, obnew] = fit_drift(r(good), info.frame(good), info.bead(good), nb, tfr, stk, o.DriftKnots, info);
    % xy: centroid of each crop vs P's centroid at its label
    cP = centroids(P);
    cz = [interp1(zfine, cP(:, 1), z, 'linear', 'extrap'), interp1(zfine, cP(:, 2), z, 'linear', 'extrap')];
    cc = info.centroid - cz;        % crop position relative to P (px)
    [dxy, pb, tb] = fit_xy(cc, z, good, info.frame, info.bead, nb, tfr, stk, o.DriftKnots, info);
    qb = accumarray(info.bead(inrange), qm(inrange), [nb 1], @median, NaN);
    usebead = qb > o.MinQuality;
    change = max(abs([dnew(:) - d(:); obnew(:) - ob(:)]));
    d = dnew; ob = obnew;
    fprintf(['  iteration %d: z drift %+.0f to %+.0f nm, bead offsets %+.0f to %+.0f nm, ' ...
        'xy drift up to %.0f nm, %d of %d beads used; label change %.1f nm\n'], it, min(d), max(d), ...
        min(ob(usebead)), max(ob(usebead)), max(hypot(dxy(:, 1), dxy(:, 2)))*psize, nnz(usebead), nb, change);
    if change < 0.5 && it > 2, break, end
end
z = stage(info.frame) + d(info.frame) + ob(info.bead);
sh = shifts(info, dxy, pb, tb, z);
Cs = shift_frames(C, -sh);
use = usebead(info.bead);
P = kernel_psf(Cs(:, :, use), z(use), zfine, 50);
[zm, qm] = match(Cs, P, zfine);
res = zm - z;   % matching residual (nm)

% ---- the PSF on the grid: interpolate each bead's pass to the grid heights
[mean_psf, exposures, nexp] = grid_psf(Cs, z, info, usebead, o.ZGrid, o.MaxExposures);
photons = median(info.bead_photons(usebead));
mean_psf = mean_psf*photons; exposures = exposures*photons;
% centre: the z = 0 plane's centroid at the crop centre
[~, i0] = min(abs(o.ZGrid));
c0 = centroids(mean_psf(:, :, i0)) - (R + 1);
exposures = shift_frames(reshape(exposures, W, W, []), -c0);
exposures = reshape(exposures, W, W, nexp, numel(o.ZGrid));
mean_psf = mean(exposures, 3); mean_psf = reshape(mean_psf, W, W, []);

% ---- all beads in the field: offsets and xy change with z, from the final PSF
all_beads = map_all_beads(S, P, zfine, stage, d, R, psize);

% ---- output
psf.mean = single(mean_psf);
psf.frames = single(exposures);           % W x W x exposures x planes
psf.z_nm = o.ZGrid(:)';
psf.n_exposures = nexp;
psf.photons = photons;
psf.pixel_nm = psize;
psf.drift = table(stk(:), tfr(:), stage(:), d(:), dxy(:, 1)*psize, dxy(:, 2)*psize, ...
    'VariableNames', {'stack', 'time_s', 'stage_nm', 'drift_z_nm', 'drift_x_nm', 'drift_y_nm'});
bt = info.beads;
bt.offset_nm = ob; bt.dxdz_nm_per_um = tb(:, 2)*psize; bt.dydz_nm_per_um = tb(:, 1)*psize;
bt.quality = qb; bt.used = usebead;
% (offset_nm also holds each stack's own focus at its first 0 nm plane;
% offset_in_stack_nm compares beads of the same stack only)
bt.offset_in_stack_nm = ob;
for k = unique(bt.stack)'
    u = bt.stack == k;
    bt.offset_in_stack_nm(u) = ob(u) - median(ob(u));
end
bt.residual_nm = accumarray(info.bead, res, [nb 1], @(x) 1.4826*median(abs(x - median(x))), NaN);
psf.beads = bt;
psf.all_beads = all_beads;
psf.match_residual_nm = res(use & qm > 0.5);
psf.settings = struct('stackdirs', {stackdirs}, 'calibration', calibration_fname, 'crop', W, ...
    'region', o.Region, 'min_separation', o.MinSeparation, 'drift_knots_s', o.DriftKnots, ...
    'min_quality', o.MinQuality, 'gain_median', cal.summary.gain_median, 'iterations', it, 'date', datetime);
fprintf(['  PSF: %d planes (%+.0f to %+.0f nm), %d exposures per plane from %d beads; ' ...
    'matching residual %.1f nm (robust sd); z drift %+.0f to %+.0f nm\n'], numel(o.ZGrid), o.ZGrid(1), o.ZGrid(end), ...
    nexp, nnz(usebead), 1.4826*median(abs(psf.match_residual_nm - median(psf.match_residual_nm))), min(d), max(d));
if ~isempty(o.OutputDir)
    write_outputs(psf, o.OutputDir);
end
end


% ======================================================================
function S = read_stack(stackdir, camspec, R, o)
m = load(fullfile(stackdir, 'zstack_metadata.mat'));
md = m.metadata;
cam = md.camera;
ok = find(md.planeCompleted(:)' & ~cellfun(@isempty, md.files(:)'));
files = md.files(ok);
nf = numel(ok);
fwd = strcmp(md.scanDirection(ok), 'forward');
cyc = md.cycleIndex(ok);
nominal = 1e3*md.offsetZUm(ok);
read = 1e3*mean(md.positionReadingsUm(ok, :), 2)';
z0 = find(abs(nominal) < 1 & cyc == cyc(1) & fwd == fwd(1), 1);
if isempty(z0), [~, z0] = min(abs(nominal)); end
stage = read - read(z0);
t = 86400*((md.captureCallStartedAt(ok) + md.captureCallEndedAt(ok))/2 - md.captureCallStartedAt(ok(1)));
pass = (cyc - min(cyc))*2 + ~fwd + 1;     % 1, 2, ... in time order (forward then reverse)
fprintf('  %s: %d frames, %d passes\n', stackdir, nf, numel(unique(pass)));

% beads: blurred max projection of the first pass (the two lobes merge)
mx = [];
for j = find(pass == 1)
    a = double(readTiffFast(fullfile(stackdir, strrep(files{j}, '\', filesep))));
    if isempty(mx), mx = a; else, mx = max(mx, a); end
end
sm = imgaussfilt(mx - median(mx(:)), 5);
b = 1.4826*median(abs(sm(:) - median(sm(:))));
pk = imregionalmax(sm) & sm > max(150, 20*b);
[r, c] = find(pk);
Dm = pdist2([r c], [r c]); Dm(Dm == 0) = Inf; nn = min(Dm, [], 2);
keep = nn > o.MinSeparation & r > R + 1 & c > R + 1 & r < size(mx, 1) - R & c < size(mx, 2) - R;
r = r(keep); c = c(keep);
srow = r + cam.AOITop - 1; scol = c + cam.AOILeft - 1;       % sensor coordinates
inreg = srow >= o.Region(1) & srow <= o.Region(2) & scol >= o.Region(3) & scol <= o.Region(4);
nb = numel(r);

% crops, calibrated, background (median of the 2-px edge) subtracted
W = 2*R + 1;
C = zeros(W, W, nf, nb, 'single');
for j = 1:nf
    a = double(readTiffFast(fullfile(stackdir, strrep(files{j}, '\', filesep))));
    for k = 1:nb
        rr = r(k) - R:r(k) + R; cc = c(k) - R:c(k) + R;
        ts = struct('cropdims', [srow(k) - R, srow(k) + R, scol(k) - R, scol(k) + R], 'exposure', cam.exposure);
        x = calibrate_scmos(a(rr, cc), camspec, ts);
        e = [reshape(x(1:2, :), 1, []), reshape(x(end-1:end, :), 1, []), reshape(x(:, 1:2), 1, []), reshape(x(:, end-1:end), 1, [])];
        C(:, :, j, k) = x - median(e);
    end
end
% check that the focus really moved: the beads must look different at the two
% ends of the first pass (a stack where the stage readback moved but the
% focus did not, e.g. with the focus lock on, is left out)
i1 = find(pass == 1);
[~, a1] = min(nominal(i1)); [~, a2] = max(nominal(i1));
cends = zeros(nb, 1);
for k = 1:nb
    x1 = double(C(:, :, i1(a1), k)); x2 = double(C(:, :, i1(a2), k));
    cc = corrcoef(x1(:), x2(:)); cends(k) = cc(2);
end
if nb > 0 && median(cends) > 0.95
    warning('make_psf_from_beads:noFocusChange', ['%s: the beads look the same at %+.0f and %+.0f nm ' ...
        '(correlation %.2f): the focus did not move with the stage readback. Stack left out.'], ...
        stackdir, nominal(i1(a1)), nominal(i1(a2)), median(cends));
    inreg(:) = false; nb = 0; C = C(:, :, :, []); r = r([]); c = c([]); srow = srow([]); scol = scol([]); inreg = inreg([]);
end
S = struct('dir', stackdir, 'C', C, 'r', r, 'c', c, 'srow', srow, 'scol', scol, 'inregion', inreg, ...
    'nb', nb, 'nregion', nnz(inreg), 'stage', stage(:), 't', t(:), 'pass', pass(:), 'nominal', nominal(:), 'z0', z0);
end

function [C, info] = gather(S, regiononly)
% stack the crops of all stacks (beads in the region if REGIONONLY) into one list
W = size(S(1).C, 1);
ntot = 0;
for k = 1:numel(S)
    ntot = ntot + numel(S(k).stage)*nnz(~regiononly | S(k).inregion);
end
C = zeros(W, W, ntot);
fr = []; bd = []; pas = [];
stage = []; tt = []; st = []; zf = []; gp = []; bt = table(); ph = []; cent = []; c0 = [];
foff = 0; boff = 0; coff = 0;
for k = 1:numel(S)
    sel = find(~regiononly | S(k).inregion);
    nf = numel(S(k).stage);
    for b = sel(:)'
        X = double(S(k).C(:, :, :, b));
        tot = squeeze(sum(sum(max(X, 0), 1), 2));
        ph(end+1, 1) = median(tot); %#ok<AGROW>
        X = X/ph(end);
        boff = boff + 1;
        C(:, :, coff + (1:nf)) = X;
        coff = coff + nf;
        fr = [fr; foff + (1:nf)']; %#ok<AGROW>
        bd = [bd; repmat(boff, nf, 1)]; %#ok<AGROW>
        pas = [pas; S(k).pass]; %#ok<AGROW>
        cc = centroids(X);
        cent = [cent; cc]; %#ok<AGROW>
        c0(boff, :) = median(cc, 1); %#ok<AGROW>
        bt = [bt; table(k, S(k).srow(b), S(k).scol(b), 'VariableNames', {'stack', 'sensor_row', 'sensor_col'})]; %#ok<AGROW>
    end
    stage = [stage; S(k).stage]; tt = [tt; S(k).t]; st = [st; repmat(k, nf, 1)]; %#ok<AGROW>
    zf = [zf, foff + S(k).z0]; %#ok<AGROW>
    [~, ~, g] = unique(round(S(k).nominal));
    gp = [gp; 1000*k + g(:)]; %#ok<AGROW>
    foff = foff + nf;
end
[~, ~, gp] = unique(gp);
info = struct('frame', fr, 'bead', bd, 'pass', pas, 'stage_by_frame', stage, 'time_by_frame', tt, ...
    'stack_by_frame', st, 'zero_frames', zf, 'plane_by_frame', gp, 'beads', bt, 'bead_photons', ph, ...
    'centroid', cent, 'bead_centroid0', c0);
end

function sh = shifts(info, dxy, pb, tb, z)
% shift (px, [row col]) of each crop's bead from the crop centre
sh = dxy(info.frame, :) + pb(info.bead, :) + tb(info.bead, :).*(z/1e3);
end

function P = kernel_psf(C, z, zg, h)
% PSF at heights ZG: triangular-kernel (half width H nm) weighted mean of the crops
[W, ~, n] = size(C);
X = reshape(C, W*W, n);
w = max(0, 1 - abs(zg(:) - z(:)')/h);   % ng x n
w = w./max(sum(w, 2), eps);
P = reshape((X*w')', [], W, W);
P = permute(P, [2 3 1]);
end

function [zm, q] = match(C, P, zg)
[W, ~, n] = size(C);
X = reshape(C, W*W, n); X = X - mean(X, 1); X = X./max(vecnorm(X), eps);
Y = reshape(P, W*W, []); Y = Y - mean(Y, 1); Y = Y./max(vecnorm(Y), eps);
cc = X'*Y;                       % n x ng
[q, k] = max(cc, [], 2);
k = min(max(k, 2), numel(zg) - 1);
i1 = sub2ind(size(cc), (1:n)', k - 1); i2 = sub2ind(size(cc), (1:n)', k); i3 = sub2ind(size(cc), (1:n)', k + 1);
y1 = cc(i1); y2 = cc(i2); y3 = cc(i3);
den = y1 - 2*y2 + y3;
dk = zeros(n, 1); okk = den < 0;
dk(okk) = 0.5*(y1(okk) - y3(okk))./den(okk);
dk = max(-1, min(1, dk));
zm = zg(k)' + dk*(zg(2) - zg(1));
end

function [d, ob] = fit_drift(r, fr, bd, nb, t, stk, knots, info)
% r = d(t(fr)) + ob(bd): d a linear spline in time per stack (knots every KNOTS s),
% robust (Huber-like reweighting); d = 0 at each stack's first 0 nm plane,
% mean(ob) = 0, and no part of d repeats with the stage height (see gauge_rows)
nfr = numel(t);
[B, nk] = spline_basis(t, stk, knots);       % nfr x nk
G = gauge_rows(B, info);
A = [B(fr, :), sparse((1:numel(bd))', bd, 1, numel(bd), nb)];
w = ones(numel(r), 1);
% constraints: d(zero frame of each stack) = 0, mean(ob) = 0 over the beads
% in the fit (as heavy rows); a tiny ridge keeps beads/knots without data at 0
inb = accumarray(bd(:), 1, [nb 1]) > 0;
Ac = [B(info.zero_frames, :), sparse(numel(info.zero_frames), nb); sparse(1, nk), double(inb')/nnz(inb); ...
    G, sparse(size(G, 1), nb)];
Rg = 1e-4*speye(nk + nb);
for it = 1:5
    M = [spdiags(sqrt(w), 0, numel(w), numel(w))*A; 1e3*Ac; Rg];
    x = M\[r.*sqrt(w); zeros(size(Ac, 1) + nk + nb, 1)];
    e = r - A*x;
    s = 1.4826*median(abs(e)) + eps;
    w = 1./max(1, abs(e)/(2*s));
end
d = full(B*x(1:nk));
ob = full(x(nk+1:end));
d = d(:); ob = ob(:);
if nfr ~= numel(d), error('fit_drift: size'); end
end

function [dxy, pb, tb] = fit_xy(cc, z, good, fr, bd, nb, t, stk, knots, info)
% cc (crop position vs P, px) = dxy(t) + pb(bead) + tb(bead)*z/1e3
[B, nk] = spline_basis(t, stk, knots);
G = gauge_rows(B, info);
g = find(good);
n = numel(g);
A = [B(fr(g), :), sparse((1:n)', bd(g), 1, n, nb), sparse((1:n)', bd(g), z(g)/1e3, n, nb)];
% xy drift 0 at each stack's 0 nm plane, mean bead xy-vs-z change 0 (the PSF's own axis)
inb = accumarray(bd(g), 1, [nb 1]) > 0;
Ac = [B(info.zero_frames, :), sparse(numel(info.zero_frames), 2*nb); sparse(1, nk + nb), double(inb')/nnz(inb); ...
    G, sparse(size(G, 1), 2*nb)];
Rg = 1e-4*speye(nk + 2*nb);
dxy = zeros(numel(t), 2); pb = zeros(nb, 2); tb = zeros(nb, 2);
for j = 1:2
    y = cc(g, j); w = ones(n, 1);
    for it = 1:5
        M = [spdiags(sqrt(w), 0, n, n)*A; 1e3*Ac; Rg];
        x = M\[y.*sqrt(w); zeros(size(Ac, 1) + nk + 2*nb, 1)];
        e = y - A*x;
        s = 1.4826*median(abs(e)) + eps;
        w = 1./max(1, abs(e)/(2*s));
    end
    dxy(:, j) = full(B*x(1:nk));
    pb(:, j) = full(x(nk+1:nk+nb));
    tb(:, j) = full(x(nk+nb+1:end));
end
% pb: positions relative to P (the PSF centre); keep the crops centred on P
end

function G = gauge_rows(B, info)
% The PSF is rebuilt from the labels, so a drift that repeats with the stage
% height (the same at every visit to a plane) could not be told apart from a
% relabelled PSF. Round trips visit each plane symmetrically in time, so the
% mean of a smooth drift over the visits to a plane is (nearly) the same for
% every plane: require exactly that. Rows: mean of d over the frames of each
% plane minus the mean over its stack's frames = 0.
ng = max(info.plane_by_frame);
nfr = size(B, 1);
Mg = sparse(info.plane_by_frame, (1:nfr)', 1, ng, nfr);
Mg = spdiags(1./sum(Mg, 2), 0, ng, ng)*Mg;
gs = accumarray(info.plane_by_frame, info.stack_by_frame, [ng 1], @max);
Ms = sparse(info.stack_by_frame, (1:nfr)', 1, max(info.stack_by_frame), nfr);
Ms = spdiags(1./sum(Ms, 2), 0, size(Ms, 1), size(Ms, 1))*Ms;
G = (Mg - Ms(gs, :))*B;
end

function [B, nk] = spline_basis(t, stk, knots)
% linear B-spline (hat) basis in time, separate per stack
cols = {};
for k = unique(stk(:))'
    i = find(stk == k);
    tk = t(i);
    kn = linspace(min(tk), max(tk), max(2, ceil((max(tk) - min(tk))/knots) + 1));
    h = kn(2) - kn(1);
    Bk = max(0, 1 - abs(tk(:) - kn)/h);
    Bf = zeros(numel(t), numel(kn)); Bf(i, :) = Bk;
    cols{end+1} = Bf; %#ok<AGROW>
end
B = sparse([cols{:}]);
nk = size(B, 2);
end

function c = centroids(X)
% [row col] centroid of the bright part (> 30% of max) of each frame
[W, ~, n] = size(X);
[cx, cy] = meshgrid(1:W, 1:W);
c = zeros(n, 2);
for k = 1:n
    x = X(:, :, k);
    w = max(x - 0.3*max(x(:)), 0);
    s = sum(w(:));
    c(k, :) = [sum(w(:).*cy(:)), sum(w(:).*cx(:))]/s;
end
end

function [Pm, E, nexp] = grid_psf(Cs, z, info, usebead, zg, maxexp)
% for each used bead and pass, interpolate between the frames that bracket
% each grid height; the same number of exposures for every plane
W = size(Cs, 1);
ng = numel(zg);
ex = repmat({zeros(W, W, 0)}, 1, ng);
for b = find(usebead)'
    for pa = unique(info.pass(info.bead == b))'
        i = find(info.bead == b & info.pass == pa);
        [zs, o] = sort(z(i)); i = i(o);
        for g = 1:ng
            k = find(zs <= zg(g), 1, 'last');
            if isempty(k) || k == numel(zs), continue, end
            if zs(k + 1) - zs(k) > 120, continue, end   % (a gap: frame dropped)
            f = (zg(g) - zs(k))/(zs(k + 1) - zs(k));
            ex{g}(:, :, end + 1) = (1 - f)*Cs(:, :, i(k)) + f*Cs(:, :, i(k + 1));
        end
    end
end
counts = cellfun(@(e) size(e, 3), ex);
nexp = min([counts, maxexp]);
if nexp < 5
    error('make_psf_from_beads:range', ['Only %d exposures at the grid ends (heights %s nm have %s): ' ...
        'use a smaller ZGrid range.'], nexp, mat2str(zg(counts < 5)), mat2str(counts(counts < 5)));
end
rng(1);
E = zeros(W, W, nexp, ng);
for g = 1:ng
    k = randperm(counts(g), nexp);
    E(:, :, :, g) = ex{g}(:, :, k);
end
Pm = squeeze(mean(E, 3));
end

function T = map_all_beads(S, P, zg, stage, d, R, psize)
% match every isolated bead (whole field) to the final PSF: focus offset and xy change with z
T = table();
foff = 0;
cP = centroids(P);
for k = 1:numel(S)
    nf = numel(S(k).stage);
    fr = foff + (1:nf)';
    for b = 1:S(k).nb
        X = double(S(k).C(:, :, :, b));
        X = X/max(median(squeeze(sum(sum(max(X, 0), 1), 2))), eps);
        % centre each crop on the PSF (centroid vs P's at the matched z), twice
        Xc = X;
        for rep = 1:2
            [zm, q] = match(Xc, P, zg);
            cc = centroids(X) - [interp1(zg, cP(:, 1), zm, 'linear', 'extrap'), interp1(zg, cP(:, 2), zm, 'linear', 'extrap')];
            Xc = shift_frames(X, -cc);
        end
        [zm, q] = match(Xc, P, zg);
        zs = stage(fr) + d(fr);
        u = q > 0.5 & zm > zg(1) + 100 & zm < zg(end) - 100;
        off = NaN; sx = NaN; sy = NaN;
        if nnz(u) > 20
            off = median(zm(u) - zs(u));
            cc = centroids(X) - [interp1(zg, cP(:, 1), zm, 'linear', 'extrap'), interp1(zg, cP(:, 2), zm, 'linear', 'extrap')];
            px = polyfit(zm(u)/1e3, cc(u, 2), 1); py = polyfit(zm(u)/1e3, cc(u, 1), 1);
            sx = px(1)*psize; sy = py(1)*psize;
        end
        T = [T; table(k, S(k).srow(b), S(k).scol(b), S(k).inregion(b), off, median(q(u)), sx, sy, ...
            'VariableNames', {'stack', 'sensor_row', 'sensor_col', 'in_region', 'offset_nm', 'quality', ...
            'dxdz_nm_per_um', 'dydz_nm_per_um'})]; %#ok<AGROW>
    end
    foff = foff + nf;
end
% offsets relative to the beads in the region of the same stack (each field
% of view has its own unknown focus, so only offsets within a stack compare)
for k = unique(T.stack)'
    u = T.stack == k;
    ref = T.offset_nm(u & T.in_region);
    if all(isnan(ref)), ref = T.offset_nm(u); end
    T.offset_nm(u) = T.offset_nm(u) - median(ref, 'omitnan');
end
end

function B = shift_frames(A, sh)
% sub-pixel shift of each frame of A by sh (frames x 2: [drow dcol] px, or 1 x 2)
[h, w, n] = size(A);
if size(sh, 1) == 1, sh = repmat(sh, n, 1); end
[u, v] = meshgrid(ifftshift(-floor(w/2):ceil(w/2) - 1)/w, ifftshift(-floor(h/2):ceil(h/2) - 1)/h);
B = zeros(size(A));
for k = 1:n
    B(:, :, k) = real(ifft2(fft2(A(:, :, k)).*exp(-2i*pi*(v*sh(k, 1) + u*sh(k, 2)))));
end
end

function write_outputs(psf, out)
if ~isfolder(out), mkdir(out); end
write_stack(fullfile(out, 'training_bead_mean.tif'), psf.mean);
fr = reshape(psf.frames, size(psf.frames, 1), size(psf.frames, 2), []);  % exposures of plane 1, plane 2, ...
write_stack(fullfile(out, 'bead_centered_410frames.tif'), fr);
n = numel(psf.z_nm);
L = table((1:n)', psf.z_nm(:)/1e3, repmat(psf.n_exposures, n, 1), ...
    'VariableNames', {'plane', 'training_z_um', 'exposures'});
writetable(L, fullfile(out, 'training_labels.csv'));
writetable(psf.beads, fullfile(out, 'beads.csv'));
writetable(psf.all_beads, fullfile(out, 'all_beads.csv'));
writetable(psf.drift, fullfile(out, 'drift.csv'));
save(fullfile(out, 'psf.mat'), '-struct', 'psf', '-v7.3');
fig = figure('Visible', 'off', 'Position', [0 0 1300 800]);
t = tiledlayout(fig, 2, 3);
ax = nexttile(t); hold(ax, 'on');
for k = unique(psf.drift.stack)'
    u = psf.drift.stack == k;
    plot(ax, psf.drift.time_s(u), psf.drift.drift_z_nm(u), '-', 'DisplayName', sprintf('stack %d', k));
end
xlabel(ax, 'time (s)'); ylabel(ax, 'z drift (nm)'); title(ax, 'z drift (from the beads)'); grid(ax, 'on'); legend(ax);
ax = nexttile(t); hold(ax, 'on');
for k = unique(psf.drift.stack)'
    u = psf.drift.stack == k;
    plot(ax, psf.drift.time_s(u), psf.drift.drift_x_nm(u), '-', psf.drift.time_s(u), psf.drift.drift_y_nm(u), '--');
end
xlabel(ax, 'time (s)'); ylabel(ax, 'nm'); title(ax, 'xy drift (solid x, dashed y)'); grid(ax, 'on');
ax = nexttile(t); histogram(ax, psf.match_residual_nm, -100:2:100); xlabel(ax, 'matched z - label (nm)'); title(ax, 'matching residual, beads used');
ax = nexttile(t);
A = psf.all_beads; g = isfinite(A.offset_nm);
scatter(ax, A.sensor_col(g), A.sensor_row(g), 40, A.offset_nm(g), 'filled'); axis(ax, 'ij', 'equal');
xlim(ax, [0 2048]); ylim(ax, [0 2048]); colormap(ax, turbo); colorbar(ax); title(ax, 'bead focus offset (nm)');
rr = psf.settings.region; rectangle(ax, 'Position', [rr(3), rr(1), rr(4) - rr(3), rr(2) - rr(1)], 'EdgeColor', 'm');
ax = nexttile(t, [1 2]);
m = psf.mean(:, :, 1:4:end);
imagesc(ax, reshape(permute(m, [1 2 3]), size(m, 1), [])); axis(ax, 'image', 'off'); colormap(ax, hot);
title(ax, sprintf('PSF every 200 nm (%+.0f to %+.0f nm)', psf.z_nm(1), psf.z_nm(end)));
exportgraphics(fig, fullfile(out, 'psf_diagnostics.png'), 'Resolution', 80);
close(fig);
fprintf('  wrote %s\n', out);
end

function write_stack(fn, S)
if isfile(fn), delete(fn); end
t = Tiff(fn, 'w8'); c = onCleanup(@() t.close());
tag = struct('ImageLength', size(S, 1), 'ImageWidth', size(S, 2), 'Photometric', Tiff.Photometric.MinIsBlack, ...
    'BitsPerSample', 32, 'SamplesPerPixel', 1, 'SampleFormat', Tiff.SampleFormat.IEEEFP, ...
    'PlanarConfiguration', Tiff.PlanarConfiguration.Chunky);
for k = 1:size(S, 3)
    if k > 1, t.writeDirectory(); end
    t.setTag(tag);
    t.write(single(S(:, :, k)));
end
end
