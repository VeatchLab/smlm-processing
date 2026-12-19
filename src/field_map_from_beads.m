function [M, info] = field_map_from_beads(snake_dirs, zstack_dirs, psf_dir, model_dir, calibration_fname, varargin)
% FIELD_MAP_FROM_BEADS field correction map (with z terms) for a CNN model, from bead snakes and z-stacks
%    M = FIELD_MAP_FROM_BEADS(SNAKE_DIRS, ZSTACK_DIRS, PSF_DIR, MODEL_DIR, CALIBRATION_FNAME)
%    makes a map for apply_field_correction for the AutoDS3D model in
%    MODEL_DIR, from bead data taken with the lab's z-stack acquisition:
%      SNAKE_DIRS   z-stack folders with a complete xy_snake (the beads moved
%                   by the stage on a grid, at several heights, with returns
%                   to the start between grid points)
%      ZSTACK_DIRS  round-trip z-stack folders (as for make_psf_from_beads)
%      PSF_DIR      the output folder of make_psf_from_beads for those
%                   stacks (its psf.mat has the z drift of every frame)
%    All images are fitted with the model (cnn_fit_images), so the map holds
%    the model's own position errors (optics and PSF changes across the
%    field).
%
%    xy: self-calibration. The sample is rigid, so for bead i in image k
%        G(p, z) = s_i + D_k
%    G maps the camera position p (and the model's z) to the sample: a
%    linear part, polynomial terms up to 'Order', and the same terms times z;
%    s_i (bead positions) and D_k (each image's translation: stage + drift)
%    are unknown. The shape of G follows from the beads alone; only its
%    linear part (scale, rotation, shear) needs the stage, which enters as
%    rows tying each snake grid image's D to its stage readback and to the
%    drift of the return images on either side (weighted by the slip
%    between them). In the z-stacks D_k is free (drift). The stage-based
%    linear part is reported (M.stage_pixel_nm) but not applied: the stage's
%    own calibration and axis squareness limit it (~1%).
%
%    z: the model's z minus the true height (stage readback + drift from
%    make_psf_from_beads) = c(field of view) + B(p) + Bz(p)*z, with B and Bz
%    smooth polynomials. Beads are assumed to be at one height (a flat
%    coverslip): a coverslip tilt looks like a tilt of B.
%
%    Several stacks (a combined map): give the stacks as cell arrays (the
%    same folders in SNAKE_DIRS and ZSTACK_DIRS, each with its xy snake),
%    PSF_DIR as a cell array of one make_psf_from_beads folder per stack (or
%    one folder made from all of them), and, to skip the CNN fitting, 'Fits'
%    as a cell array of one 'SaveFits' file per stack (same order). The tilt
%    of the field (z bias linear in the position) changes from stack to
%    stack (hours; not the slide), so with 'Tilt', 'per_stack' every stack
%    gets its own z offset and tilt, and only the curvature, the z scale
%    terms and all xy terms are shared. The map then carries the tilt
%    'TiltValue' ([x y], nm of z per 100 camera px; default [] = the median
%    of the stacks' tilts); M.stack_tilt_nm_per_100px lists each stack's.
%    'Tilt', 'joint' (default) fits one tilt for all stacks, as before.
%
%    Map (on 'AOI' = [left top width height] of the sensor, default
%    [769 769 512 512]): dx_nm, dy_nm (nonlinear part at z = 0),
%    dxdz_nm_per_um, dydz_nm_per_um (xy bias per um of the model's z),
%    dz_nm (z bias at z = 0), dzdz (z scale error); all zero at the AOI
%    centre except dzdz. 'OutputFile' saves it.
%
%    Options: 'Order' (3), 'Region' (fitted sensor area [r1 r2 c1 c2],
%    default [500 1550 500 1550]), 'AOI', 'Scale' (image scale into the
%    model's training brightness, default 0.3), 'MinScore' (150), 'Fits'
%    (a .mat from a previous run: skips the CNN fitting), 'SaveFits' (.mat
%    file to keep the fits), 'OutputFile', 'MapId', 'CoverageMargin' (px,
%    default 25: the map is NaN outside the convex outline of the beads plus
%    this margin, where the polynomials would extrapolate; -1 = everywhere),
%    'Tilt' ('joint' or 'per_stack', see above), 'TiltValue'.
%
%    INFO has the fits, residuals and the cross-checks.
%
%    See also MAKE_PSF_FROM_BEADS, APPLY_FIELD_CORRECTION, CNN_FIT_IMAGES.

p = inputParser;
p.addParameter('Order', 3);
p.addParameter('Region', [500 1550 500 1550]);
p.addParameter('AOI', [769 769 512 512]);
p.addParameter('Scale', 0.3);
p.addParameter('MinScore', 150);
p.addParameter('Fits', '');
p.addParameter('SaveFits', '');
p.addParameter('OutputFile', '');
p.addParameter('MapId', '');
p.addParameter('CoverageMargin', 25);
p.addParameter('Tilt', 'joint');
p.addParameter('TiltValue', []);
p.parse(varargin{:});
o = p.Results;
o.Tilt = validatestring(o.Tilt, {'joint', 'per_stack'});
snake_dirs = cellstr(snake_dirs); zstack_dirs = cellstr(zstack_dirs);
psize = 6500/60; pxum = psize/1e3;

% ---- CNN fits
if iscell(o.Fits)
    if numel(o.Fits) ~= numel(zstack_dirs) || ~isequal(normalize_dir(snake_dirs), normalize_dir(zstack_dirs))
        error('field_map_from_beads:fits', ['''Fits'' as a list needs one file per stack, and the same stacks ' ...
            'as SNAKE_DIRS and ZSTACK_DIRS (in the same order).']);
    end
    S = merge_fits(o.Fits);
elseif ~isempty(o.Fits)
    S = load(o.Fits);
else
    cal = load(lab_path(calibration_fname), 'summary');
    camspec = struct('type', 'scmos', 'calibration_fname', calibration_fname, 'add_read_var', false);
    S = struct();
    [S.Ls, S.Rs] = fit_snake_images(snake_dirs, model_dir, camspec, cal.summary.gain_median, o);
    [S.Lz, S.Fz] = fit_zstack_images(zstack_dirs, model_dir, camspec, cal.summary.gain_median, o);
    if ~isempty(o.SaveFits), save(o.SaveFits, '-struct', 'S'); end
end

% ---- true heights of the z-stack frames (stage readback + drift)
S.Fz.ztrue = nan(height(S.Fz), 1);
for k = 1:numel(zstack_dirs)
    if iscell(psf_dir), pd = psf_dir{k}; else, pd = psf_dir; end
    P = load(fullfile(char(lab_path(pd)), 'psf.mat'), 'drift', 'settings');
    j = find(strcmp(normalize_dir(P.settings.stackdirs), normalize_dir(zstack_dirs(k))));
    if isempty(j), error('field_map_from_beads:psf', '%s is not one of the stacks in %s.', zstack_dirs{k}, pd); end
    u = find(S.Fz.fov == k); v = find(P.drift.stack == j);
    if numel(u) ~= numel(v), error('field_map_from_beads:frames', 'Frame count of %s differs from psf.mat.', zstack_dirs{k}); end
    S.Fz.ztrue(u) = P.drift.stage_nm(v) + P.drift.drift_z_nm(v);
end

% ---- xy: self-calibration
X = selfcal(S, o, pxum);
% ---- z bias
Z = zbias(S, o);

% ---- the map
lt = o.AOI(1:2); wd = o.AOI(3); ht = o.AOI(4);
[cc, rr] = meshgrid(lt(1) + (0:wd - 1), lt(2) + (0:ht - 1));
q1 = (cc(:) - 1024.5)/1000; q2 = (rr(:) - 1024.5)/1000;
Phi = basis(q1, q2, o.Order);
np1 = numel(X.cx)/2;
[U, ~, V] = svd(X.Lin); Rot = U*V';      % rotation part of camera -> stage
G0 = [Phi*X.cx(1:np1), Phi*X.cy(1:np1)];
Gl = [Phi(:, 1:2)*X.cx(1:2), Phi(:, 1:2)*X.cy(1:2)];
dxy0 = -(G0 - Gl)*Rot*1e3;               % bias = apparent - true (nm, camera axes)
dxyz = -([Phi*X.cx(np1 + 1:end), Phi*X.cy(np1 + 1:end)]*Rot)*1e3;   % nm per um z
i0 = sub2ind([ht wd], round(ht/2) + 1, round(wd/2) + 1);
dxy0 = dxy0 - dxy0(i0, :);
cB = Z.cB;
if ~isempty(o.TiltValue), cB(1:2) = 10*o.TiltValue(:); end   % nm per 100 px -> per 1000 px
Bm = basis(q1, q2, o.Order)*cB; Bm = Bm - Bm(i0);
Bz = [ones(size(q1)), basis(q1, q2, 2)]*Z.cBz;
M.dx_nm = reshape(dxy0(:, 1), ht, wd);
M.dy_nm = reshape(dxy0(:, 2), ht, wd);
M.dz_nm = reshape(Bm, ht, wd);
M.dxdz_nm_per_um = reshape(dxyz(:, 1), ht, wd);
M.dydz_nm_per_um = reshape(dxyz(:, 2), ht, wd);
M.dzdz = reshape(Bz, ht, wd);
% only where there were beads: inside the convex outline of the beads of the
% z map (plus 'CoverageMargin' px); outside, the polynomials extrapolate, so
% the map is NaN there (apply_field_correction drops those localizations)
coverage = true(ht, wd);
if o.CoverageMargin >= 0
    bx = accumarray(Z.L.bead, Z.L.x_px, [], @median); by = accumarray(Z.L.bead, Z.L.y_px, [], @median);
    k = convhull(bx, by);
    inside = inpolygon(cc, rr, bx(k), by(k));
    near = bwdist(inside) <= o.CoverageMargin;
    coverage = inside | near;
    for f = {'dx_nm', 'dy_nm', 'dz_nm', 'dxdz_nm_per_um', 'dydz_nm_per_um', 'dzdz'}
        M.(f{1})(~coverage) = NaN;
    end
end
M.coverage_fraction = mean(coverage(:));
M.nm_per_px = psize;
M.camera_aoi_left_top_one_based = int32(lt);
[~, mname] = fileparts(char(model_dir));
M.map_id = o.MapId; if isempty(M.map_id), M.map_id = [mname, '_field_map']; end
M.model_dir = char(model_dir);
M.snake_dirs = snake_dirs; M.zstack_dirs = zstack_dirs;
if iscell(psf_dir), M.psf_dir = cellfun(@char, psf_dir, 'UniformOutput', false); else, M.psf_dir = char(psf_dir); end
M.tilt_mode = o.Tilt;
M.tilt_nm_per_100px = cB(1:2)'/10;      % z bias per 100 px in x and y carried by the map
M.stack_tilt_nm_per_100px = Z.stack_tilt_nm_per_100px;   % per stack ('per_stack'; else [])
M.stage_linear_um_per_1000px = X.Lin;
M.stage_pixel_nm = [norm(X.Lin(:, 1)), norm(X.Lin(:, 2))];
M.order = o.Order;
M.notes = ['dx_nm, dy_nm: nonlinear part at z = 0 (stage-based linear part not applied); ' ...
    'dxdz/dydz: xy bias per um of the model z; dz_nm: z bias at z = 0; dzdz: z scale error ' ...
    '(z_model = z + dz_nm + dzdz*z). All zero at the AOI centre except dzdz.'];
M.date = datetime;
if ~isempty(o.OutputFile)
    save(o.OutputFile, '-struct', 'M');
    fprintf('field_map_from_beads: wrote %s\n', o.OutputFile);
end
mag = @(a, b) hypot(a(coverage), b(coverage));
fprintf(['field_map_from_beads: %.0f%% of the AOI covered by beads; there: xy bias at z = 0 up to %.0f nm (rms %.0f); ' ...
    'xy per um z up to %.0f nm; z bias %.0f nm peak to peak; z scale %.3f to %.3f; stage pixel size %.2f / %.2f nm\n'], ...
    100*M.coverage_fraction, max(mag(M.dx_nm, M.dy_nm)), rms(mag(M.dx_nm, M.dy_nm)), max(mag(M.dxdz_nm_per_um, M.dydz_nm_per_um)), ...
    max(M.dz_nm(coverage)) - min(M.dz_nm(coverage)), 1 + min(M.dzdz(coverage)), 1 + max(M.dzdz(coverage)), M.stage_pixel_nm);
fprintf('field_map_from_beads: tilt of the map %.1f / %.1f nm per 100 px (x / y)\n', M.tilt_nm_per_100px);
info = struct('fits', S, 'xy', X, 'z', Z);
end


% ======================================================================
function [L, R] = fit_snake_images(dirs, model_dir, camspec, gain, o)
L = table(); R = table(); nimg = 0;
for k = 1:numel(dirs)
    lt = aoi_left_top(dirs{k});
    lv = dir(fullfile(dirs{k}, 'xy_snake', 'level_*'));
    for l = 1:numel(lv)
        r = dir(fullfile(lv(l).folder, lv(l).name, '0*.mat'));
        I = zeros(2048, 2048, numel(r), 'single'); n = 0; recs = table();
        for j = 1:numel(r)
            s = load(fullfile(r(j).folder, r(j).name));
            if ~isfield(s, 'record'), continue, end
            rec = s.record;
            a = double(readTiffFast(fullfile(r(j).folder, rec.file)));
            if n == 0, I = zeros(size(a, 1), size(a, 2), numel(r), 'single'); end
            n = n + 1;
            I(:, :, n) = calibrate_scmos(a, camspec, struct('cropdims', aoi_cropdims(lt, a), 'exposure', rec.exposure_s));
            off = sscanf(regexprep(lv(l).name, '.*offset_', ''), '%f');
            recs = [recs; table(nimg + n, k, l, off, string(rec.role), (rec.preXYZ_um(1:2) + rec.postXYZ_um(1:2))/2, ...
                rec.measuredColRow_px(:)', 'VariableNames', {'image', 'fov', 'level', 'level_offset_nm', 'role', ...
                'stage_um', 'measured_colrow_px'})]; %#ok<AGROW>
        end
        Li = cnn_fit_images(I(:, :, 1:n)*o.Scale, model_dir, gain, 'Region', image_region(o.Region, lt, I));
        Li = to_sensor(Li, lt);
        Li.image = Li.image + nimg;
        L = [L; Li]; R = [R; recs]; %#ok<AGROW>
        nimg = nimg + n;
        fprintf('  snake %d, %s: %d images, %d localizations\n', k, lv(l).name, n, height(Li));
    end
end
end

function [L, F] = fit_zstack_images(dirs, model_dir, camspec, gain, o)
L = table(); F = table(); nimg = 0;
for k = 1:numel(dirs)
    m = load(fullfile(dirs{k}, 'zstack_metadata.mat')); md = m.metadata;
    lt = aoi_left_top(dirs{k});
    ok = find(md.planeCompleted(:)' & ~cellfun(@isempty, md.files(:)'));
    for b0 = 1:41:numel(ok)
        blk = ok(b0:min(b0 + 40, numel(ok)));
        I = [];
        for j = 1:numel(blk)
            a = double(readTiffFast(fullfile(dirs{k}, strrep(md.files{blk(j)}, '\', filesep))));
            if j == 1, I = zeros(size(a, 1), size(a, 2), numel(blk), 'single'); end
            I(:, :, j) = calibrate_scmos(a, camspec, struct('cropdims', aoi_cropdims(lt, a), 'exposure', md.camera.exposure));
        end
        Li = cnn_fit_images(I*o.Scale, model_dir, gain, 'Region', image_region(o.Region, lt, I));
        Li = to_sensor(Li, lt);
        Li.image = Li.image + nimg;
        L = [L; Li]; %#ok<AGROW>
        idx = b0:b0 + numel(blk) - 1;
        F = [F; table(nimg + (1:numel(blk))', repmat(k, numel(blk), 1), idx', 'VariableNames', {'image', 'fov', 'frame'})]; %#ok<AGROW>
        nimg = nimg + numel(blk);
    end
    fprintf('  z-stack %d: %d frames, %d localizations so far\n', k, numel(ok), height(L));
end
end

function lt = aoi_left_top(stackdir)
% [left top] sensor pixel of the camera AOI of a z-stack folder (its
% zstack_metadata; the snake images there use the same AOI)
m = load(fullfile(stackdir, 'zstack_metadata.mat'), 'metadata');
lt = double([m.metadata.camera.AOILeft, m.metadata.camera.AOITop]);
end

function cd = aoi_cropdims(lt, a)
% sensor rows and columns of an image of the AOI (for calibrate_scmos)
cd = [lt(2), lt(2) + size(a, 1) - 1, lt(1), lt(1) + size(a, 2) - 1];
end

function r = image_region(region, lt, I)
% the fitted region (sensor [r1 r2 c1 c2]) in image pixels, inside the image
r = [max(1, region(1) - lt(2) + 1), min(size(I, 1), region(2) - lt(2) + 1), ...
     max(1, region(3) - lt(1) + 1), min(size(I, 2), region(4) - lt(1) + 1)];
end

function L = to_sensor(L, lt)
% image pixels -> sensor pixels
L.x_px = L.x_px + lt(1) - 1;
L.y_px = L.y_px + lt(2) - 1;
end

function X = selfcal(S, o, pxum)
% bead positions, image translations and G, by linear least squares
Ls = S.Ls(S.Ls.score > o.MinScore, :);
Lz = S.Lz(S.Lz.score > o.MinScore, :);
Rs = S.Rs; ns = height(Rs);
nz = height(S.Fz);
fs = max(Rs.fov);
L = [Ls; Lz];
L.image(height(Ls) + 1:end) = Lz.image + ns;
nimg = ns + nz;
fov = [Rs.fov; S.Fz.fov + fs];
role = [Rs.role; repmat("zstack", nz, 1)];
stage = [Rs.stage_um; zeros(nz, 2)];
level = [Rs.level; zeros(nz, 1)];
% stage -> camera direction from the axis probe records ([dcol drow] px per um)
A = stage_to_camera(Rs);
ref = zeros(nimg, 1);
for k = unique(fov)'
    u = find(fov == k); ref(u) = u(1);
end
sh = (stage - stage(ref, :))*A';         % predicted [dcol drow]
% each image's shift: the most common displacement between its beads and
% the reference image's (within 25 px of the prediction), then the median
% of the displacements near it
nlink = zeros(nimg, 1);
for k = 1:nimg
    a = L(L.image == ref(k), :); b = L(L.image == k, :);
    if isempty(a) || isempty(b), continue, end
    dx = b.x_px' - a.x_px - sh(k, 1); dy = b.y_px' - a.y_px - sh(k, 2);
    u = abs(dx) < 25 & abs(dy) < 25;
    dx = dx(u); dy = dy(u);
    if numel(dx) < 3, continue, end
    H = accumarray([round(dx) + 26, round(dy) + 26], 1, [51 51]);
    H = conv2(H, ones(3), 'same');
    [~, i] = max(H(:)); [i1, i2] = ind2sub(size(H), i);
    v = abs(dx - (i1 - 26)) < 1.5 & abs(dy - (i2 - 26)) < 1.5;
    if nnz(v) >= 3
        sh(k, :) = sh(k, :) + [median(dx(v)), median(dy(v))];
        nlink(k) = nnz(v);
    end
end
if any(nlink == 0)
    warning('field_map_from_beads:link', '%d images could not be linked to their reference image.', nnz(nlink == 0));
end
% bead identities: cluster the positions shifted back to the reference image
L.u = L.x_px - sh(L.image, 1); L.v = L.y_px - sh(L.image, 2);
L.fov = fov(L.image);
L.bead = zeros(height(L), 1); nb = 0;
for k = unique(L.fov)'
    u = find(L.fov == k);
    [~, s2] = sort(L.score(u), 'descend'); u = u(s2);
    cen = zeros(0, 2); ids = zeros(0, 1);
    for q = u'
        if ~isempty(cen)
            [mm, j] = min(hypot(cen(:, 1) - L.u(q), cen(:, 2) - L.v(q)));
            if mm < 2, L.bead(q) = ids(j); continue, end
        end
        nb = nb + 1; cen(end + 1, :) = [L.u(q), L.v(q)]; ids(end + 1, 1) = nb; L.bead(q) = nb; %#ok<AGROW>
    end
end
[~, s3] = sortrows([L.image, L.bead, -L.score]); L = L(s3, :);
[~, first] = unique([L.image, L.bead], 'rows', 'first'); L = L(first, :);
cnt = accumarray(L.bead, 1); L = L(cnt(L.bead) >= 6, :);
[~, ~, L.bead] = unique(L.bead); nb = max(L.bead);
% design: G(p, z) = s_bead + D_image
n = height(L);
qx = (L.x_px - 1024.5)/1000; qy = (L.y_px - 1024.5)/1000; z = L.z_nm/1000;
Phi = basis(qx, qy, o.Order); Phi = [Phi, Phi.*z];
np = size(Phi, 2);
iD = 2*np + 2*nb; nu = iD + 2*nimg;
Ax = [sparse(Phi), sparse(n, np), -sparse(1:n, L.bead, 1, n, nb), sparse(n, nb), -sparse(1:n, L.image, 1, n, nimg), sparse(n, nimg)];
Ay = [sparse(n, np), sparse(Phi), sparse(n, nb), -sparse(1:n, L.bead, 1, n, nb), sparse(n, nimg), -sparse(1:n, L.image, 1, n, nimg)];
% stage rows for the snake grid/probe images
isret = role == "return" | role == "baseline" | role == "probe_return";
Sr = []; Sv = []; Sw = [];
for k = find(~isret & role ~= "zstack")'
    same = find(fov == fov(k) & level == level(k) & role ~= "zstack");
    prev = same(find(same < k & isret(same), 1, 'last'));
    next = same(find(same > k & isret(same), 1, 'first'));
    if isempty(prev) || isempty(next), continue, end
    sig = max(0.005, hypot(sh(next, 1) - sh(prev, 1), sh(next, 2) - sh(prev, 2))*pxum/2);
    for c = 1:2
        r = sparse(1, nu);
        r(iD + (c - 1)*nimg + [k prev next]) = [1 -0.5 -0.5];
        Sr = [Sr; r]; Sv = [Sv; stage(k, c) - 0.5*(stage(prev, c) + stage(next, c))]; Sw = [Sw; 1/sig]; %#ok<AGROW>
    end
end
Gr = [];
for k = unique(ref)'
    for c = 1:2
        r = sparse(1, nu); r(iD + (c - 1)*nimg + k) = 1; Gr = [Gr; r]; %#ok<AGROW>
    end
end
A = [Ax; Ay];
w = ones(2*n, 1)/0.010;
for it = 1:6
    Mx = [spdiags(w, 0, 2*n, 2*n)*A; spdiags(Sw, 0, numel(Sw), numel(Sw))*Sr; 1e4*Gr; 1e-6*speye(nu)];
    x = Mx\[zeros(2*n, 1); Sw.*Sv; zeros(size(Gr, 1) + nu, 1)];
    e = A*x;
    s = 1.4826*median(abs(e)) + eps;
    w = (1/0.010)./max(1, abs(e)/(3*s));
end
res = 1e3*reshape(e, n, 2);
X.cx = x(1:np); X.cy = x(np + 1:2*np);
X.Lin = [X.cx(1:2)'; X.cy(1:2)'];
X.residual_nm = 1.4826*median(abs(res));
X.L = L; X.res = res; X.nb = nb;
fprintf('  xy: %d localizations of %d beads in %d images; residual %.1f / %.1f nm (x / y, robust sd)\n', ...
    n, nb, numel(unique(L.image)), X.residual_nm);
end

function A = stage_to_camera(R)
% [dcol drow] px per um of stage [X Y], from the axis probes (vs the baseline)
A = [];
for k = unique(R.fov)'
    for l = unique(R.level(R.fov == k))'
        u = find(R.fov == k & R.level == l);
        b = u(R.role(u) == "baseline");
        pr = u(R.role(u) == "axis_probe");
        if isempty(b) || numel(pr) < 2, continue, end
        dS = R.stage_um(pr, :) - R.stage_um(b(1), :);
        dP = R.measured_colrow_px(pr, :) - R.measured_colrow_px(b(1), :);
        if any(~isfinite(dP(:))), continue, end
        A = cat(3, A, (dS\dP)');
    end
end
if isempty(A)
    error('field_map_from_beads:probe', 'No axis probe images to find the stage directions.');
end
A = median(A, 3);
end

function Z = zbias(S, o)
L = S.Lz(S.Lz.score > o.MinScore, :);
L.fov = S.Fz.fov(L.image); L.ztrue = S.Fz.ztrue(L.image);
L.bead = zeros(height(L), 1); nb = 0;
for k = unique(L.fov)'
    u = find(L.fov == k);
    P = [L.x_px(u), L.y_px(u)];
    ids = zeros(numel(u), 1); cen = zeros(0, 2);
    [~, s2] = sort(L.score(u), 'descend');
    for q = s2'
        if ~isempty(cen)
            [mm, j] = min(hypot(cen(:, 1) - P(q, 1), cen(:, 2) - P(q, 2)));
            if mm < 3, ids(q) = j; continue, end
        end
        cen(end + 1, :) = P(q, :); ids(q) = size(cen, 1); %#ok<AGROW>
    end
    L.bead(u) = ids + nb; nb = nb + size(cen, 1);
end
% beads seen in most frames: 100 localizations, or 60% of the frames of a
% shorter stack (e.g. 41 planes x 2 passes = 82 frames)
c = accumarray(L.bead, 1);
nfr = accumarray(S.Fz.fov, 1);
L = L(c(L.bead) >= min(100, 0.6*nfr(L.fov)) & abs(L.ztrue) < 800, :);
if isempty(L), error('field_map_from_beads:zbeads', 'No bead is seen in enough z-stack frames.'); end
[~, ~, L.bead] = unique(L.bead);
fl = unique(L.fov)'; nf = numel(fl);
e = L.z_nm - L.ztrue;
qx = (L.x_px - 1024.5)/1000; qy = (L.y_px - 1024.5)/1000; zz = L.ztrue/1000;
B = basis(qx, qy, o.Order);
Bz = [ones(size(qx)), basis(qx, qy, 2)];
F = double(L.fov == fl);
if strcmp(o.Tilt, 'per_stack')
    % own offset and tilt per stack; curvature and z scale shared
    A = [F, F.*qx, F.*qy, B(:, 3:end), Bz.*zz];
else
    A = [F, B, Bz.*zz];
end
w = ones(size(e));
for it = 1:6
    x = (A.*w)\(e.*w);
    r = e - A*x;
    s = 1.4826*median(abs(r));
    w = 1./max(1, abs(r)/(3*s));
end
nB = size(B, 2);
Z.const = x(1:nf);
Z.stack_tilt_nm_per_100px = [];
if strcmp(o.Tilt, 'per_stack')
    T = nan(max(S.Fz.fov), 2);                       % rows = stacks
    T(fl, :) = [x(nf + 1:2*nf), x(2*nf + 1:3*nf)]/10;
    Z.stack_tilt_nm_per_100px = T;
    Z.cB = [10*median(T(fl, :), 1)'; x(3*nf + 1:3*nf + nB - 2)];
    Z.cBz = x(3*nf + nB - 1:end)/1000;
    for k = fl
        fprintf('  z: stack %d tilt %.1f / %.1f nm per 100 px (x / y)\n', k, T(k, :));
    end
else
    Z.cB = x(nf + 1:nf + nB); Z.cBz = x(nf + nB + 1:end)/1000;
end
rb = accumarray(L.bead, r, [], @median);
Z.residual_nm = s; Z.bead_scatter_nm = 1.4826*median(abs(rb - median(rb)));
Z.L = L; Z.r = r;
fprintf('  z: %d localizations of %d beads; residual %.0f nm per localization, bead-to-bead %.0f nm (robust)\n', ...
    height(L), max(L.bead), Z.residual_nm, Z.bead_scatter_nm);
end

function S = merge_fits(files)
% one 'SaveFits' file per stack -> one set of fits, stack k = fov k
S = struct('Ls', table(), 'Rs', table(), 'Lz', table(), 'Fz', table());
ns = 0; nz = 0; nfov = 0;
for k = 1:numel(files)
    T = load(char(lab_path(files{k})));
    T.Ls.image = T.Ls.image + ns; T.Rs.image = T.Rs.image + ns; T.Rs.fov = T.Rs.fov + nfov;
    T.Lz.image = T.Lz.image + nz; T.Fz.image = T.Fz.image + nz; T.Fz.fov = T.Fz.fov + nfov;
    if max(T.Fz.fov) - nfov ~= 1 || max(T.Rs.fov) - nfov ~= 1
        error('field_map_from_beads:fits', '%s has fits of more than one stack.', files{k});
    end
    ns = ns + height(T.Rs); nz = nz + height(T.Fz); nfov = nfov + 1;
    for f = {'Ls', 'Rs', 'Lz', 'Fz'}, S.(f{1}) = [S.(f{1}); T.(f{1})]; end
end
end

function Phi = basis(qx, qy, N)
% monomials qx^a qy^b, 1 <= a+b <= N (linear terms first)
Phi = [];
for deg = 1:N
    for a = deg:-1:0
        Phi = [Phi, qx.^a.*qy.^(deg - a)]; %#ok<AGROW>
    end
end
end

function d = normalize_dir(d)
% (lab_path first: a psf.mat made on Windows lists its stacks as L:\..., which on
% Great Lakes are /nfs/turbo/...; both must compare equal)
d = cellfun(@(x) char(lab_path(x)), cellstr(d), 'UniformOutput', false);
d = lower(strrep(strrep(d, '/', '\'), '\\', '\'));
d = regexprep(d, '\\$', '');
end
