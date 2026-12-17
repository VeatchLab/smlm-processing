function L = resolution_limit_check(S, s, limit, what, units)
% RESOLUTION_LIMIT_CHECK warn when a resolution estimate is near the fit's lower limit
%    L = RESOLUTION_LIMIT_CHECK(S, s, LIMIT, WHAT, UNITS): S is the average
%    resolution, s the values of the tau bins, LIMIT the smallest value the
%    fit may return (spacetime_resolution: the upper edge of the first
%    distance bin, i.e. the bin size). A value at the limit means the fit was
%    stopped there: the true resolution may be smaller, and the reported one
%    is then too large. Warns (calc_resolution:nearLimit) when S < 1.5*LIMIT
%    or any tau bin is within 2% of LIMIT. L: struct with limit, near (true
%    when warned), n_at_limit and n_bins.
s = s(isfinite(s));
nat = nnz(s <= 1.02*limit);
L = struct('limit', limit, 'near', S < 1.5*limit || nat > 0, 'n_at_limit', nat, 'n_bins', numel(s));
if L.near
    warning('calc_resolution:nearLimit', ['%s resolution %.1f %s is close to the smallest value the fit can ' ...
        'return (%g %s, the r bin size; %d of %d time bins are at it), so it may be overestimated. ' ...
        'Use a smaller r bin size (e.g. %g %s) in the resolution settings.'], ...
        what, S, units, limit, units, nat, numel(s), max(1, round(limit/3)), units);
end
end
