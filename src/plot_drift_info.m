function figs = plot_drift_info(di, label)
% PLOT_DRIFT_INFO plot the drift found by the drift correction
%    PLOT_DRIFT_INFO(DRIFT_INFO) plots the drift of record.drift_info (from
%    compute_drift_block): the x-y drift (one point per time bin, with its
%    error) and, for 3D data, the z drift over the frames with the fitted
%    curve and the segment edges (z jumps); with find_z_jumps, also the step
%    found at each time-bin edge of the jump search.
%    PLOT_DRIFT_INFO(DRIFT_INFO, LABEL) adds LABEL to the figure names.
%    FIGS: the figures (own figures, so nothing is drawn into a GUI).
%
%    Used after the drift correction (compute_drift_block) and by the "Show
%    Drift" button of coriolis_gui.
if nargin < 2, label = ''; end
if isempty(di) || ~isstruct(di) || ~isfield(di, 'drift')
    error('plot_drift_info:empty', 'No drift results to plot.');
end
suffix = '';
if ~isempty(label), suffix = [' | ' label]; end
figs = gobjects(0);

% ---- x-y drift
figs(end + 1) = figure('Name', ['XY drift' suffix], 'NumberTitle', 'off');
ax = axes(figs(end));
errorbar(ax, di.drift(:,1), di.drift(:,2), di.stderr(:,2), di.stderr(:,2), di.stderr(:,1), di.stderr(:,1), 'b-o')
xlabel(ax, 'X-Drift (nm)')
ylabel(ax, 'Y-Drift (nm)')
axis(ax, 'equal')
if ~isempty(label), title(ax, label, 'Interpreter', 'none'); end

% ---- z drift (3D)
if ~isfield(di, 'zfit') || size(di.drift, 2) < 3
    return
end
t = di.timings_frames(:);
zj = [];
if isfield(di, 'zjumps')
    zj = di.zjumps;
end
detected = isstruct(zj) && isfield(zj, 'rough');
figs(end + 1) = figure('Name', ['Z drift' suffix], 'NumberTitle', 'off');
fig = figs(end);
if detected
    ax = subplot(2, 1, 1, 'Parent', fig);
else
    ax = axes(fig);
end
errorbar(ax, di.midtiming_frames, di.drift(:,3), di.stderr(:,3), 'bo')
hold(ax, 'on');
plot(ax, t, di.zfit, 'b-')
starts = cellfun(@(s) s(1), di.segments(2:end));
if ~isempty(starts)
    xline(ax, t(starts), '--m');
end
xlabel(ax, 'frame');
ylabel(ax, 'z drift (nm)');
if numel(di.segments) > 1
    src = '';
    if isstruct(zj) && isfield(zj, 'source'), src = zj.source; end
    title(ax, sprintf('%d z jumps (%s); frames next to them left out', ...
        numel(di.segments) - 1, src), 'Interpreter', 'none');
elseif ~isempty(label)
    title(ax, label, 'Interpreter', 'none');
end
if detected
    ax2 = subplot(2, 1, 2, 'Parent', fig);
    r = zj.rough;
    stem(ax2, r.edges, r.step, 'k', 'Marker', 'none');
    hold(ax2, 'on');
    yline(ax2, zj.options.min_jump*[-1 1], ':b');
    if ~isempty(zj.jump_frames)
        xline(ax2, zj.jump_frames, '--m');
    end
    xlabel(ax2, 'frame');
    ylabel(ax2, 'step (nm)');
    title(ax2, sprintf('z jump search: step at each %d-frame bin edge (threshold %g)', ...
        zj.options.bin_frames, zj.options.min_jump));
end
