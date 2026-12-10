function [best, bmin, bs, curve, zc] = psf_correlation(A, za, B, zb)
% PSF_CORRELATION how alike two measured PSFs are, after the best z shift
%    [C, CMIN, SHIFT, CURVE, Z] = PSF_CORRELATION(A, ZA, B, ZB): A and B are
%    PSF stacks (H x W x planes) at heights ZA and ZB (nm). B is interpolated
%    linearly in z to A's heights shifted by SHIFT (-400 to +400 nm in 25 nm
%    steps; each bead stack's z = 0 is set by its own focus, so the shift is
%    arbitrary); C is the mean per-plane correlation at the best shift, CMIN
%    the lowest plane, CURVE the per-plane correlations at A's heights Z.
%    Shifts that leave fewer than 60% of A's planes inside B are skipped.
%
%    See also COMPARE_PSF_WITH_MODELS, CHECK_BEAD_STACK.

best = -Inf; bmin = NaN; bs = NaN; curve = []; zc = [];
A = double(A); B = double(B);
za = za(:)';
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
