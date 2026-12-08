function [labels, iscore, info] = dbscan_localizations(X, epsilon, minpts, varargin)
% DBSCAN_LOCALIZATIONS density-based clustering (DBSCAN) of 2D or 3D localizations
%    LABELS = DBSCAN_LOCALIZATIONS(X, EPSILON, MINPTS) clusters the points X
%    (n x 2: x, y; or n x 3: x, y, z; same units as EPSILON, e.g. nm).
%    Standard DBSCAN (Ester et al. 1996, as MATLAB's dbscan):
%      - a point is a core point if at least MINPTS points, counting itself,
%        are within EPSILON of it;
%      - core points within EPSILON of each other are in the same cluster;
%      - a non-core point within EPSILON of a core point (a border point)
%        joins the cluster of its nearest core point;
%      - all other points are noise.
%    LABELS(i) is the cluster of point i (1, 2, ...) or 0 for noise.
%
%    [LABELS, ISCORE, INFO] = ... also returns which points are core points
%    and INFO (numbers of clusters, core, border and noise points, pairs).
%
%    3D: z is usually less precise than x and y. With 'ZScale', s, z is
%    divided by s before distances are measured, i.e. two points are
%    neighbours if  dx^2 + dy^2 + (dz/s)^2 < EPSILON^2  (s = 2: a z
%    difference counts half). Default 1.
%
%    Options: 'ZScale' (1), 'MaxPairs' (5e8: the most neighbour pairs held in
%    memory; an error says so if there are more).
%
%    Neighbours are found with crosspairs_indices (lab crosspairs code) in x
%    and y, then, for 3D data, kept if they are within EPSILON in 3D (a 3D
%    distance below EPSILON implies an x-y distance below EPSILON). Works on
%    Windows and Linux; no Statistics Toolbox needed.
%
%    Replaces L:\Users\Thomas\matlab\dbscan\dbscan_new.m (2D only), which
%    counts each neighbour pair twice: its MINPTS acts like
%    ceil(MINPTS/2) + 1 here (e.g. dbscan_new(X, eps, 10) gives the clusters
%    of dbscan_localizations(X, eps, 6)), and it leaves one border point
%    unassigned.

p = inputParser;
p.addParameter('ZScale', 1);
p.addParameter('MaxPairs', 5e8);
p.parse(varargin{:});
o = p.Results;

if size(X, 2) < 2 || size(X, 2) > 3
    error('dbscan_localizations:input', 'X must have 2 (x, y) or 3 (x, y, z) columns.');
end
n = size(X, 1);
labels = zeros(n, 1); iscore = false(n, 1);
info = struct('nclusters', 0, 'ncore', 0, 'nborder', 0, 'nnoise', n, 'npairs', 0);
if n == 0, return, end
X = double(X);
ok = all(isfinite(X), 2);
if ~all(ok)
    error('dbscan_localizations:input', '%d points have NaN or Inf coordinates.', nnz(~ok));
end
x = X(:, 1); y = X(:, 2);
t = zeros(n, 1);

% ---- neighbour pairs (i, j), i ~= j; crosspairs_indices returns both orders
[is, js, status] = crosspairs_indices(x, y, t, x, y, t + 1, epsilon, 0.5, 2, o.MaxPairs);
if status
    error('dbscan_localizations:pairs', ['More than %g neighbour pairs: use a smaller EPSILON or fewer ' ...
        'points, or raise ''MaxPairs'' (needs memory).'], o.MaxPairs);
end
is = double(is(:)); js = double(js(:));
keep = is ~= js;
if size(X, 2) == 3
    zs = X(:, 3)/o.ZScale;
    keep = keep & ((x(is) - x(js)).^2 + (y(is) - y(js)).^2 + (zs(is) - zs(js)).^2 < epsilon^2);
end
is = is(keep); js = js(keep);

% ---- core points: neighbours + the point itself >= minpts
nneigh = accumarray([is; n], [ones(size(is)); 0], [n 1]);   % (the extra 0 entry: also with no pairs)
iscore = nneigh + 1 >= minpts;

% ---- clusters: connected components of the core points
cc = iscore(is) & iscore(js);
G = graph(is(cc), js(cc), [], n);
comp = conncomp(G)';
labels(iscore) = comp(iscore);

% ---- border points: the cluster of the nearest core neighbour
b = ~iscore(is) & iscore(js);
if any(b)
    bi = is(b); bj = js(b);
    d2 = (x(bi) - x(bj)).^2 + (y(bi) - y(bj)).^2;
    if size(X, 2) == 3, d2 = d2 + (zs(bi) - zs(bj)).^2; end
    [~, order] = sortrows([bi, d2]);
    bi = bi(order); bj = bj(order);
    [ub, first] = unique(bi, 'first');
    labels(ub) = comp(bj(first));
end

% ---- renumber the clusters 1..K (in order of their first point)
[u, ~, k] = unique(labels(labels > 0), 'stable');
labels(labels > 0) = k;

info.nclusters = numel(u);
info.ncore = nnz(iscore);
info.nborder = nnz(labels > 0 & ~iscore);
info.nnoise = nnz(labels == 0);
info.npairs = numel(is)/2;
end
