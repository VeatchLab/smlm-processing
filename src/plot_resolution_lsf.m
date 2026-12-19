function ax = plot_resolution_lsf(info, units, name)
% PLOT_RESOLUTION_LSF plot resolution vs. tau from a resolution calculation
%    AX = PLOT_RESOLUTION_LSF(INFO, UNITS) plots the resolution estimate of
%    each tau bin, with its error bar, in a new figure. INFO is the second
%    output of CALC_RESOLUTION_LSF (2D: INFO.corrdata) or
%    CALC_RESOLUTION_LSF_3D (3D: INFO.xy and INFO.z), as saved in
%    record.resolution_info{channel}. UNITS (default 'nm') labels the axis.
%    NAME (optional) is added to the figure name and title, e.g. the
%    channel. 2D error bars are the bootstrap ones when they were
%    calculated (res_specs.lsf_Bootstrap), otherwise those of the fit.
%
%    Used by the calculations (res_specs.lsf_show_plot) and by the
%    "Show LSF" button in coriolis_gui.
if nargin < 2 || isempty(units), units = 'nm'; end
if nargin < 3, name = ''; end
figname = 'Resolution';
if ~isempty(name), figname = sprintf('Resolution: %s', name); end

if isfield(info, 'corrdata')            % 2D (calc_resolution_lsf)
    c = info.corrdata;
    tau = c.taubincenters(1:end-1);
    if isfield(c, 'confint') && ~isempty(c.confint) && all(isfinite(c.confint))
        err = c.confint; errlabel = 'bootstrap';
    else
        err = c.ds; errlabel = 'fit';
    end
    % own figure and axes, so nothing is drawn into a GUI window (coriolis)
    ax = axes(figure('Name', figname));
    errorbar(ax, tau, c.s, err, 'o-', 'MarkerFaceColor', 'auto');
    set(ax, 'XScale', 'log');
    xlabel(ax, '\tau (s)');
    ylabel(ax, sprintf('resolution estimate (%s)', units));
    title(ax, with_name(sprintf('Average resolution %.1f \\pm %.1f %s (%s errors)', ...
        c.S, c.dS, units, errlabel), name));
elseif isfield(info, 'xy') && isfield(info, 'z')   % 3D (calc_resolution_lsf_3d)
    tc = info.taubincenters(1:end-1);
    ax = axes(figure('Name', [figname ' (3D)']));
    errorbar(ax, tc, info.xy.s, info.xy.ds, 'o-', 'MarkerFaceColor', 'auto'); hold(ax, 'on')
    errorbar(ax, tc, info.z.s, info.z.ds, 's-', 'MarkerFaceColor', 'auto');
    set(ax, 'XScale', 'log'); xlabel(ax, '\tau (s)');
    ylabel(ax, sprintf('resolution estimate (%s)', units));
    if isfield(info, 'cuts')
        legend(ax, sprintf('xy (|dz| < %g)', info.cuts.zcut), ...
            sprintf('z (r_{xy} < %g)', info.cuts.xycut), 'Location', 'best');
    else
        legend(ax, 'xy', 'z', 'Location', 'best');
    end
    title(ax, with_name(sprintf('Average resolution: xy %.1f \\pm %.1f, z %.1f \\pm %.1f %s', ...
        info.xy.S, info.xy.dS, info.z.S, info.z.dS, units), name));
else
    error('plot_resolution_lsf:unknownInfo', ...
        'Not the output of calc_resolution_lsf or calc_resolution_lsf_3d (no corrdata, or xy and z).');
end
end

function t = with_name(t, name)
% the name (e.g. a folder) as plain text in a TeX title: escape \ _ ^ { }
if ~isempty(name), t = {regexprep(name, '([\\_^{}])', '\\$1'), t}; end
end
