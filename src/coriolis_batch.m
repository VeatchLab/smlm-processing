function ok = coriolis_batch(folders, steps, varargin)
% CORIOLIS_BATCH run chosen steps of the coriolis_gui pipeline without the GUI
%    CORIOLIS_BATCH(FOLDERS, STEPS) does, in each dataset folder, what the
%    coriolis_gui buttons do for the chosen steps, using the settings saved
%    in the folder's record.mat (set them once in coriolis_gui and save).
%
%    FOLDERS is a folder name, a cell array of folder names, or the name of
%    a text file with one folder per line (empty lines and lines starting
%    with # are ignored). Paths from any lab computer work (see lab_path).
%
%    STEPS is a step name or a cell array of them. They always run in
%    pipeline order:
%      'fit'         "Do fits": STORMprocess -> fits (camera px)
%      'geometry'    "Calculate geometry": dual-view transform saved in the
%                    record, px -> nm, field correction (if chosen), z scale
%                    -> transformed, dilated
%      'cull'        "Cull" with the record's cull settings -> culled
%      'drift'       "Compute drift" with the record's drift settings -> final
%      'apply_drift' "Apply Existing": the drift stored in the record -> final
%      'resolution'  "Calculate" resolution. Uses the region of interest
%                    saved in the record (draw it once in coriolis_gui)
%      'group'       "Group" with the record's grouping settings -> grouped
%      'all'         'fit', 'geometry', 'cull', 'drift' (the "Run all" button)
%    A step that starts the run reads its input from the file named in the
%    record (e.g. 'cull' alone reads record.dilated_fname). Each result is
%    saved to the file named in the record (no file if that name is empty,
%    as in coriolis_gui), and record.mat is saved after each step.
%
%    Name-value options:
%      'Record'  record file name in each folder (default 'record.mat')
%
%    Examples:
%      coriolis_batch(pwd, {'fit', 'geometry'})      % fit, then transform
%      coriolis_batch('folders.txt', {'geometry', 'cull', 'drift'})
%      coriolis_batch({'L:\data\me\cell1', 'L:\data\me\cell2'}, 'all')
%
%    Errors in one folder stop that folder's remaining steps, not the other
%    folders. OK = CORIOLIS_BATCH(...) returns true for each folder whose
%    steps all ran; without an output argument an error is raised at the end
%    if any folder failed.
%
%    See also coriolis_gui, fit_folders.

order = {'fit', 'geometry', 'cull', 'drift', 'apply_drift', 'resolution', 'group'};
p = inputParser;
p.addParameter('Record', 'record.mat', @(s) ischar(s) || isstring(s));
p.parse(varargin{:});
record_fname = char(p.Results.Record);

steps = cellstr(steps);
steps = lower(strtrim(steps));
if any(strcmp(steps, 'all'))
    steps = [setdiff(steps, {'all'}), {'fit', 'geometry', 'cull', 'drift'}];
end
bad = setdiff(steps, order);
if ~isempty(bad)
    error('coriolis_batch:step', 'unknown step(s): %s. Steps: %s, all', strjoin(bad, ', '), strjoin(order, ', '));
end
steps = order(ismember(order, steps)); % pipeline order, each once
if all(ismember({'drift', 'apply_drift'}, steps))
    error('coriolis_batch:step', 'choose ''drift'' (compute) or ''apply_drift'' (use the stored drift), not both');
end

folders = folder_list(folders);
ok = false(1, numel(folders));
msgs = cell(1, numel(folders));
here = pwd;
restore = onCleanup(@() cd(here));
fprintf('coriolis_batch: steps %s\n', strjoin(steps, ' -> '));

for i = 1:numel(folders)
    fprintf('\n=== [%d/%d] %s\n', i, numel(folders), folders{i});
    t0 = tic;
    done = {};
    try
        cd(lab_path(folders{i}));
        if ~exist(record_fname, 'file')
            error('coriolis_batch:noRecord', 'no %s in this folder (set up the dataset in coriolis_gui and save)', record_fname);
        end
        record = validate_record(load(record_fname), 0.2); % as coriolis_gui
        D = struct(); % datasets made in this run
        for s = steps
            t1 = tic;
            fprintf('--- %s\n', s{1});
            [record, D] = run_step(s{1}, record, D);
            save(record_fname, '-struct', 'record');
            done{end + 1} = s{1}; %#ok<AGROW>
            fprintf('--- %s done (%.0f s)\n', s{1}, toc(t1));
        end
        ok(i) = true;
        msgs{i} = sprintf('done: %s (%.0f s)', strjoin(done, ', '), toc(t0));
    catch ME
        msgs{i} = sprintf('FAILED in %s: %s', strjoin(setdiff(steps, done, 'stable'), '/'), ME.message);
        if ~isempty(done)
            msgs{i} = sprintf('%s (done before: %s)', msgs{i}, strjoin(done, ', '));
        end
        fprintf(2, 'FAILED: %s\n', getReport(ME, 'extended', 'hyperlinks', 'off'));
    end
    cd(here);
    fprintf('%s\n', msgs{i});
end

fprintf('\n=== Summary\n');
for i = 1:numel(folders)
    st = 'FAILED'; if ok(i), st = 'ok'; end
    fprintf('%-8s %s\n   %s\n', st, folders{i}, msgs{i});
end
if nargout == 0
    if ~all(ok)
        error('coriolis_batch:failed', '%d of %d folders failed (see above)', nnz(~ok), numel(folders));
    end
    clear ok
end
end


function [record, D] = run_step(step, record, D)
switch step
    case 'fit'
        if ~isfield(record, 'SPspecs') || ~check_STORMprocess_specs(record.SPspecs)
            error('coriolis_batch:noSpecs', 'the record has no valid fitting settings (SPspecs)');
        end
        [data, ~, metadata] = STORMprocess(record.SPspecs);
        fits = struct('data', {data}, 'date', datetime, 'produced_by', 'STORMprocess', 'units', 'px');
        record.metadata = metadata;
        if ~isfield(record, 'cullspecs'), record.cullspecs = {}; end
        for c = 1:min(numel(record.SPspecs), numel(record.cullspecs))
            [record.cullspecs{c}, changed] = cullspecs_for_fit_method(record.cullspecs{c}, ...
                record.SPspecs(c).fit_method);
            if changed
                fprintf('channel %d (%s): culling settings adapted (see cullspecs_for_fit_method)\n', ...
                    c, record.SPspecs(c).fit_method);
            end
        end
        D = keep(D, record, 'fits', fits);

    case 'geometry'
        [fits, D] = need(D, record, 'fits');
        transformed = transform_block(fits, record);
        D = keep(D, record, 'transformed', transformed);
        dilated = dilate_block(transformed, record, 'nm');
        if isfield(record, 'field_correction_fname') && ~isempty(record.field_correction_fname)
            fprintf('field correction: %s\n', record.field_correction_fname);
            dilated = apply_field_correction(dilated, record);
        end
        if ~isfield(record, 'z_scale_factor') || isempty(record.z_scale_factor)
            record.z_scale_factor = z_scale_default();
            fprintf('z scale: this record had no z_scale_factor; using the lab default %.3g (stored in the record)\n', ...
                record.z_scale_factor);
        end
        dilated = apply_z_scale(dilated, record);
        D = keep(D, record, 'dilated', dilated);

    case 'cull'
        if ~isfield(record, 'cullspecs'), record.cullspecs = {}; end
        for c = 1:min(numel(record.SPspecs), numel(record.cullspecs)) % 'cnn' defaults, as coriolis_gui
            if strcmp(record.SPspecs(c).fit_method, 'cnn')
                record.cullspecs{c} = cullspecs_for_fit_method(record.cullspecs{c}, 'cnn');
            end
        end
        if ~isfield(record, 'cullspecs') || isempty(record.cullspecs) || any(cellfun(@isempty, record.cullspecs))
            error('coriolis_batch:noCullspecs', 'the record has no cull settings (set them in coriolis_gui)');
        end
        [dilated, D] = need(D, record, 'dilated');
        [culled, record.cullinds] = cull_block(dilated, record);
        D = keep(D, record, 'culled', culled);

    case 'drift'
        [culled, D] = need(D, record, 'culled');
        if ~isfield(record, 'driftspecs') || isempty(record.driftspecs)
            record.driftspecs = drift_default(culled);
            warning('coriolis_batch:driftspecs', 'No driftspecs in the record, using defaults');
        else
            record.driftspecs = validate_driftspecs(record.driftspecs, 0.3, culled);
        end
        [final, record.drift_info] = compute_drift_block(culled, record);
        D = keep(D, record, 'final', final);

    case 'apply_drift'
        if ~isfield(record, 'drift_info') || isempty(record.drift_info)
            error('coriolis_batch:noDrift', 'the record has no stored drift correction (run ''drift'' first)');
        end
        [culled, D] = need(D, record, 'culled');
        final = apply_drift_block(culled, record);
        D = keep(D, record, 'final', final);

    case 'resolution'
        [final, D] = need(D, record, 'final');
        if ~isfield(record, 'res_specs') || isempty(record.res_specs)
            record.res_specs = resolution_default('nm');
        else
            record.res_specs = validate_res_specs(record.res_specs, 0.3);
        end
        sw = record.res_specs.spacewin;
        if isempty(sw) || (exist('spacewin_isvalid', 'file') && ~spacewin_isvalid(sw))
            error('coriolis_batch:noROI', ['no region of interest saved for the resolution: calculate the ' ...
                'resolution once in coriolis_gui (it saves the region in the record)']);
        end
        res = cell(1, numel(final.data)); info = res;
        for c = 1:numel(final.data)
            switch record.SPspecs(c).fit_method
                case {'gaussianPSF', 'multiemitter'}
                    [res{c}, info{c}] = calc_resolution_lsf(final.data{c}, record, record.res_specs);
                case {'spline', 'cnn'}
                    [res{c}, info{c}] = calc_resolution_lsf_3d(final.data{c}, record, record.res_specs);
            end
            if ~isempty(res{c})
                fprintf('channel %d resolution: %s %s\n', c, num2str(res{c}(:)', 3), final.units);
            end
        end
        record.resolution = res;
        record.resolution_info = info;

    case 'group'
        [final, D] = need(D, record, 'final');
        if isfield(record, 'grouping_specs')
            options = validate_grouping_specs(record.grouping_specs);
        else
            options = grouping_default('nm');
        end
        record.grouping_specs = options;
        res = [];
        if isfield(record, 'resolution'), res = record.resolution; end
        [groupr, how_used, zgroupr, zhow_used] = grouping_radii(options, res, numel(final.data));
        grouped.data = cellfun(@(d, r, rz) groupSTORM(d, r, rz), final.data, groupr, zgroupr, 'UniformOutput', false);
        grouped.date = datetime;
        grouped.produced_by = 'apply_grouping';
        grouped.units = 'nm';
        grouped.groupr = groupr;
        grouped.groupr_how = how_used;
        hasz = cellfun(@(d) ~isempty(d) && isfield(d, 'z'), final.data);
        zgroupr(~hasz) = {Inf};
        zhow_used(~hasz) = {'2D data'};
        grouped.zgroupr = zgroupr;
        grouped.zgroupr_how = zhow_used;
        for c = 1:numel(how_used)
            fprintf('grouping channel %d: radius %.3g %s (%s)\n', c, groupr{c}, options.units, how_used{c});
        end
        D = keep(D, record, 'grouped', grouped);
end
end

function D = keep(D, record, name, d)
% keep a dataset for the next steps and save it to the file named in the record
D.(name) = d;
fn = '';
if isfield(record, [name '_fname']), fn = record.([name '_fname']); end
if isempty(fn)
    fprintf('%s: not saved (no file name in the record)\n', name);
else
    fprintf('saving %s to %s\n', name, fn);
    save(fn, '-struct', 'd', '-v7.3');
end
end

function [d, D] = need(D, record, name)
% a dataset made or loaded earlier in this run, or else the one saved in the
% folder (then kept for the next steps)
if isfield(D, name)
    d = D.(name);
    return
end
fn = '';
if isfield(record, [name '_fname']), fn = record.([name '_fname']); end
if isempty(fn) || ~exist(fn, 'file')
    error('coriolis_batch:noInput', ['no %s data: the record has no %s file%s. Include the step ' ...
        'that makes it in this run.'], name, name, ternary(isempty(fn), ' name', [' (' fn ')']));
end
fprintf('loading %s from %s\n', name, fn);
d = load(fn);
D.(name) = d;
end

function folders = folder_list(folders)
if ischar(folders) || isstring(folders)
    folders = char(folders);
    if exist(folders, 'file') == 2      % a text file with one folder per line
        lines = strtrim(splitlines(fileread(folders)));
        folders = lines(~cellfun(@isempty, lines) & ~startsWith(lines, '#'))';
    else
        folders = {folders};
    end
end
folders = cellfun(@char, cellstr(folders), 'UniformOutput', false);
folders = regexprep(strtrim(folders), '^"(.*)"$', '$1'); % quotes from "Copy as path"
end

function s = ternary(c, a, b)
if c, s = a; else, s = b; end
end
