function S = read_bead_stack(stackdir, calibration_fname, varargin)
% READ_BEAD_STACK crops of every isolated bead in a round-trip z-stack folder
%    S = READ_BEAD_STACK(STACKDIR, CALIBRATION_FNAME) reads the completed
%    planes of a z-stack taken with the lab's z-stack acquisition
%    (zstack_metadata.mat, one file per plane; also a stack still being
%    acquired: only the planes marked complete are used), finds the isolated
%    beads (blurred max projection of the first pass) and returns their
%    sCMOS-calibrated, background-subtracted crops, with the stage readback
%    (relative to the first pass's 0 nm plane), time and pass of every frame.
%    Used by MAKE_PSF_FROM_BEADS and CHECK_BEAD_STACK.
%
%    Options: 'Region' (sensor [row1 row2 col1 col2] of the beads marked
%    S.inregion, default [769 1280 769 1280]), 'MinSeparation' (px, 45),
%    'Crop' (half size, 19), 'Cycles' (use only these cycles; default all).
%
%    A stack whose beads look the same at the two ends of the first pass (the
%    focus did not move with the stage readback, e.g. focus lock on) is
%    returned with no beads and a warning; S.focus_corr is that correlation.
%
%    See also MAKE_PSF_FROM_BEADS, CHECK_BEAD_STACK.

p = inputParser;
p.addParameter('Region', [769 1280 769 1280]);
p.addParameter('MinSeparation', 45);
p.addParameter('Crop', 19);
p.addParameter('Cycles', []);
p.parse(varargin{:});
o = p.Results;
R = o.Crop;
camspec = struct('type', 'scmos', 'calibration_fname', calibration_fname, 'add_read_var', false);

m = load(fullfile(stackdir, 'zstack_metadata.mat'));
md = m.metadata;
cam = md.camera;
okplane = md.planeCompleted(:)' & ~cellfun(@isempty, md.files(:)');
if ~isempty(o.Cycles), okplane = okplane & ismember(md.cycleIndex(:)', o.Cycles); end
ok = find(okplane);
if isempty(ok), error('read_bead_stack:empty', '%s: no completed planes yet.', stackdir); end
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
focus_corr = median(cends);
if nb > 0 && focus_corr > 0.95
    warning('make_psf_from_beads:noFocusChange', ['%s: the beads look the same at %+.0f and %+.0f nm ' ...
        '(correlation %.2f): the focus did not move with the stage readback. Stack left out.'], ...
        stackdir, nominal(i1(a1)), nominal(i1(a2)), focus_corr);
    inreg(:) = false; nb = 0; C = C(:, :, :, []); r = r([]); c = c([]); srow = srow([]); scol = scol([]); inreg = inreg([]);
end
S = struct('dir', stackdir, 'C', C, 'r', r, 'c', c, 'srow', srow, 'scol', scol, 'inregion', inreg, ...
    'nb', nb, 'nregion', nnz(inreg), 'stage', stage(:), 't', t(:), 'pass', pass(:), 'nominal', nominal(:), 'z0', z0, ...
    'focus_corr', focus_corr, 'cycle', cyc(:));
end
