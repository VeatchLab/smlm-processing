function out = fitpsf_gpumfa(boxes, specs, bgboxes)
% FITPSF_GPUMFA multi-emitter fits of square regions on the GPU
%    OUT = FITPSF_GPUMFA(BOXES, SPECS) fits each region of BOXES (sz x sz x N,
%    calibrated photons) with 1 to specs.mfa_nmax emitters (symmetric
%    Gaussian PSF of fixed width specs.PSFwidth, pixel-integrated) plus a
%    background, by Poisson maximum likelihood, using the CUDA kernel in
%    mfa/mfa_free.cu (compiled to mfa/mfa_free.ptx; see mfa/README.md).
%    An extra emitter is kept only if it improves the fit significantly
%    (nested likelihood-ratio test, p < specs.mfa_pvalue), has at least
%    specs.mfa_minI photons and is at least specs.mfa_minsep pixels from the
%    others. Each kept emitter's PSF width is then measured separately.
%
%    OUT = FITPSF_GPUMFA(BOXES, SPECS, BGBOXES) holds the background of each
%    pixel fixed at BGBOXES (same size as BOXES, e.g. the median image cut out
%    with the same regions, see SEGMENT_MFA) plus one fitted flat offset per
%    region. OUT.bg is then the background at the region centre (BGBOXES
%    there + offset) and OUT.offset the fitted offset.
%
%    OUT fields (N x nmax unless noted; positions 0-based in the region,
%    x = column, y = row, pixel centres at integers; unused slots are 0):
%      n (N x 1, emitters kept), x, y, I, dx, dy, dI (CRLB standard
%      deviations), w, dw (width and its CRLB), bg, dbg, LL (N x 1).
%    Requires the Parallel Computing Toolbox and an NVIDIA GPU.

persistent kernels ptxfile
here = fileparts(mfilename('fullpath'));
if isempty(kernels) || ~strcmp(ptxfile, fullfile(here, 'mfa', 'mfa_free.ptx'))
    ptxfile = fullfile(here, 'mfa', 'mfa_free.ptx');
    args = ['const int, const float, const int, const int, const float, const float, ' ...
        'const float, float *, float *, float *, float *, float *, float *, const int'];
    kernels.flat = parallel.gpu.CUDAKernel(ptxfile, ['const float *, ' args], 'mfa_free');
    kernels.image = parallel.gpu.CUDAKernel(ptxfile, ['const float *, const float *, ' args], 'mfa_bgimage');
    kernels.flat.ThreadBlockSize = 64; kernels.image.ThreadBlockSize = 64;
end
usebg = nargin > 2 && ~isempty(bgboxes);
if usebg && ~isequal(size(bgboxes), size(boxes))
    error('fitpsf_gpumfa: BGBOXES must be the same size as BOXES');
end

nmax = min(max(round(specs.mfa_nmax), 1), 5);
sz = size(boxes, 1); n = size(boxes, 3); np = 3*nmax + 1;
hc = (sz + 1)/2; % centre pixel of a region
if sz > 11
    error('fitpsf_gpumfa: regions larger than 11 x 11 pixels are not supported (r_centroid <= 5)');
end

out = struct('n', zeros(n, 1), 'x', zeros(n, nmax), 'y', zeros(n, nmax), 'I', zeros(n, nmax), ...
    'dx', zeros(n, nmax), 'dy', zeros(n, nmax), 'dI', zeros(n, nmax), 'w', zeros(n, nmax), ...
    'dw', zeros(n, nmax), 'bg', zeros(n, 1), 'dbg', zeros(n, 1), 'LL', zeros(n, 1));
if usebg
    out.offset = zeros(n, 1);
end
chunk = 2^17; % regions per kernel launch (keeps each launch short)
t0 = tic;
for first = 1:chunk:n
    idx = first:min(n, first + chunk - 1); m = numel(idx);
    z = @(k) zeros(k, 1, 'single', 'gpuArray');
    rest = {int32(sz), single(specs.PSFwidth), int32(specs.mfa_iters), int32(nmax), ...
        single(specs.mfa_pvalue), single(specs.mfa_minI), single(specs.mfa_minsep), ...
        z(m*np), z(m*np), z(m), z(m), z(m*nmax), z(m*nmax), int32(m)};
    if usebg
        kernels.image.GridSize = ceil(m/64);
        [P, C, N, LL, W, dW] = feval(kernels.image, gpuArray(single(boxes(:,:,idx))), ...
            gpuArray(single(bgboxes(:,:,idx))), rest{:});
    else
        kernels.flat.GridSize = ceil(m/64);
        [P, C, N, LL, W, dW] = feval(kernels.flat, gpuArray(single(boxes(:,:,idx))), rest{:});
    end
    P = double(reshape(gather(P), np, m)'); C = double(reshape(gather(C), np, m)');
    out.n(idx) = double(gather(N)); out.LL(idx) = double(gather(LL));
    out.x(idx,:) = P(:, 1:3:3*nmax); out.y(idx,:) = P(:, 2:3:3*nmax); out.I(idx,:) = P(:, 3:3:3*nmax);
    out.dx(idx,:) = sqrt(C(:, 1:3:3*nmax)); out.dy(idx,:) = sqrt(C(:, 2:3:3*nmax)); out.dI(idx,:) = sqrt(C(:, 3:3:3*nmax));
    out.bg(idx) = P(:, end); out.dbg(idx) = sqrt(C(:, end));
    if usebg
        out.offset(idx) = P(:, end);
        out.bg(idx) = P(:, end) + double(squeeze(bgboxes(hc, hc, idx)));
    end
    out.w(idx,:) = double(reshape(gather(W), nmax, m)'); out.dw(idx,:) = double(reshape(gather(dW), nmax, m)');
end
fprintf('multi-emitter GPU fitting: %d regions -> %d emitters in %.2f s\n', n, sum(out.n), toc(t0));
end
