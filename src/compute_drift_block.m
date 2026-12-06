function [aligned, drift_info] = compute_drift_block(data, record)
% COMPUTE_DRIFT_BLOCK drift correction of the culled data (coriolis "drift" step)
%    With z jump detection on (driftspecs.zjump_detect), the jumps found are
%    kept in drift_info.zjumps with a key of what they depend on: the jump
%    settings, the meanshift settings the search uses, and the data. The next
%    run reuses them when the key matches (changing e.g. the time bins of the
%    drift correction, or the frames left out at a jump, does not repeat the
%    search); with driftspecs.zjump_reuse they are also reused after the data
%    changed (e.g. a refit), as long as the jump settings are the same.

nchannels = numel(data.data);

driftspecs = record.driftspecs;
cull_channel = driftspecs.channel;

% load notification file, if one exists
if exist(fullfile(pwd,'activenotif.mat'), 'file')
    activenotif = load('activenotif.mat');
elseif exist(fullfile(pwd,'activenotif.txt'), 'file')
    activenotif = load('activenotif.txt');
else
%     warning(strcat('No active notification file found in this folder. Please rename to', ...
%         ' activenotif.mat if one exists. Proceeding assuming the ZDC was off.'))
    activenotif = [];
end
       
if ~isfield(driftspecs, 'delta_narrow_ratio')
    driftspecs = drift_default_meanshift();
    driftspecs = driftspecs_meanshift_gui(driftspecs);
end

if driftspecs.skip_correction
    aligned.data{cull_channel} = data.data{cull_channel};
    drift_info = [];
    aligned.date = datetime;
    aligned.produced_by = 'compute_drift';
    aligned.units = 'nm';
    aligned.drift_info = drift_info;
    return
end

    
    



if driftspecs.correctz
    % z jumps (e.g. from focus hardware): from the notification file if there
    % is one, otherwise found in the data if switched on in the drift specs
    zjumps = [];
    if ~isempty(activenotif)
        zjumps.source = 'notification file (activenotif)';
    elseif isfield(driftspecs, 'zjump_detect') && driftspecs.zjump_detect
        [jf, zjumps] = z_jumps_found_or_reused(data.data{cull_channel}, driftspecs, record);
        activenotif = struct('jump_frames', jf, 'exclude', driftspecs.zjump_exclude);
    end
    [aligned.data{cull_channel}, drift_info] = compute_drift_meanshift_3D(data.data{cull_channel}, driftspecs, record, activenotif);
    drift_info.zjumps = zjumps;
    plot_z_drift(drift_info);
else
    [aligned.data{cull_channel}, drift_info] = compute_drift_meanshift_2D(data.data{cull_channel}, driftspecs, record);
end

% (own figures and axes, so nothing is drawn into the coriolis window)
ax = axes(figure('Name', 'XY drift'));
errorbar(ax, drift_info.drift(:,1), drift_info.drift(:,2), drift_info.stderr(:,2), drift_info.stderr(:,2), drift_info.stderr(:,1), drift_info.stderr(:,1), 'b-o')
xlabel(ax, 'X-Drift (nm)')
ylabel(ax, 'Y-Drift (nm)')
axis(ax, 'equal')

if nchannels > 1
    for i=find((1:nchannels) ~= cull_channel)
        [aligned.data{i}] = apply_shifts(data.data{i}, drift_info);
        if isfield(drift_info, 'zfit') && any(isnan(drift_info.zfit))
            % frames without a z drift (next to z jumps) are left out of
            % every channel, as in the drift channel
            aligned.data{i} = empty_frames(aligned.data{i}, isnan(drift_info.zfit));
        end
    end
end

aligned.date = datetime;
aligned.produced_by = 'compute_drift';
aligned.units = 'nm';
aligned.drift_info = drift_info;


function plot_z_drift(di)
% z drift with the segment edges (z jumps); with find_z_jumps, also the step
% size it found at each time bin edge
t = di.timings_frames(:);
zj = [];
if isfield(di, 'zjumps')
    zj = di.zjumps;
end
detected = isstruct(zj) && isfield(zj, 'rough');
fig = figure('Name', 'Z drift');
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
    title(ax, sprintf('%d z jumps (%s); frames next to them left out', ...
        numel(di.segments) - 1, zj.source), 'Interpreter', 'none');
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


function data = empty_frames(data, drop)
% remove all localizations in the frames where DROP is true (frames numbered
% through all movies, as in drift_info.zfit)
[nmov, nfr] = size(data);
f = fieldnames(data);
for k = find(drop(:))'
    i = ceil(k/nfr);
    j = k - (i - 1)*nfr;
    if i <= nmov
        for q = 1:numel(f)
            data(i, j).(f{q}) = [];
        end
    end
end

function [jf, zjumps] = z_jumps_found_or_reused(d, driftspecs, record)
% z jumps found earlier (record.drift_info.zjumps) if they still apply, else
% find_z_jumps
key = zjump_key(d, driftspecs);
prev = [];
if isfield(record, 'drift_info') && isstruct(record.drift_info) && isfield(record.drift_info, 'zjumps') ...
        && isstruct(record.drift_info.zjumps) && isfield(record.drift_info.zjumps, 'key')
    prev = record.drift_info.zjumps;
end
reuse_any = isfield(driftspecs, 'zjump_reuse') && driftspecs.zjump_reuse;
why = 'no z jumps found earlier';
if ~isempty(prev)
    same_settings = isequal(prev.key.settings, key.settings);
    same_data = isequal(prev.key.data, key.data);
    same_length = prev.key.data(1) == key.data(1);
    if same_settings && (same_data || (reuse_any && same_length))
        jf = prev.jump_frames;
        zjumps = prev;
        how = 'same data';
        if ~same_data, how = 'data changed, reused as set in the drift settings'; end
        zjumps.source = sprintf('reused (found %s; %s)', char(prev.found), how);
        if isempty(jf)
            fprintf('z jumps: none, as found on %s (reused: %s)\n', char(prev.found), how);
        else
            fprintf('z jumps: reused the %d found on %s (%s): frames %s\n', numel(jf), char(prev.found), ...
                how, mat2str(jf));
        end
        return
    elseif ~same_settings
        why = 'the jump search settings changed';
    elseif ~same_length
        why = 'the number of frames changed';
    else
        why = 'the data changed';
    end
end
fprintf('z jumps: searching (%s)\n', why);
[jf, zjumps] = find_z_jumps(d, driftspecs, record);
zjumps.source = 'found in the data (find_z_jumps)';
zjumps.key = key;
zjumps.found = datetime;

function key = zjump_key(d, s)
% what the jump search depends on (find_z_jumps): its own settings, the
% meanshift settings it inherits, and the data
names = {'zjump_min', 'zjump_direction', 'zjump_bin_frames', 'rmax', 'delta_broad', ...
    'delta_narrow_ratio', 'broadsweep', 'outlier_error', 'downsample_flag', 'points_per_frame', ...
    'units', 'channel'};
for k = 1:numel(names)
    if isfield(s, names{k}), key.settings.(names{k}) = s.(names{k}); else, key.settings.(names{k}) = []; end
end
if ~(isfield(s, 'downsample_flag') && s.downsample_flag)
    key.settings.points_per_frame = [];   % (not used)
end
d = reshape(d', 1, []);
n = arrayfun(@(q) numel(q.x), d);
x = [d.x]; z = [d.z];
key.data = [numel(d), sum(n), sum(n.*(1:numel(n))), round(sum(double(x))), round(sum(double(z)))];
