
function varargout = coriolis_gui(varargin) %#ok<*NASGU>
% CORIOLIS_GUI MATLAB code for coriolis_gui.fig
%      CORIOLIS_GUI, by itself, creates a new CORIOLIS_GUI or raises the existing
%      singleton*.
%
%      H = CORIOLIS_GUI returns the handle to a new CORIOLIS_GUI or the handle to
%      the existing singleton*.
%
%      CORIOLIS_GUI('CALLBACK',hObject,eventData,handles,...) calls the local
%      function named CALLBACK in CORIOLIS_GUI.M with the given input arguments.
%
%      CORIOLIS_GUI('Property','Value',...) creates a new CORIOLIS_GUI or raises the
%      existing singleton*.  Starting from the left, property value pairs are
%      applied to the GUI before coriolis_gui_OpeningFcn gets called.  An
%      unrecognized property name or invalid value makes property application
%      stop.  All inputs are passed to coriolis_gui_OpeningFcn via varargin.
%
%      *See GUI Options on GUIDE's Tools menu.  Choose "GUI allows only one
%      instance to run (singleton)".
%
% See also: GUIDE, GUIDATA, GUIHANDLES

% Edit the above text to modify the response to help coriolis_gui

% Last Modified by GUIDE v2.5 16-Aug-2019 14:40:26

% Begin initialization code - DO NOT EDIT
gui_Singleton = 0;
gui_State = struct('gui_Name',       mfilename, ...
                   'gui_Singleton',  gui_Singleton, ...
                   'gui_OpeningFcn', @coriolis_gui_OpeningFcn, ...
                   'gui_OutputFcn',  @coriolis_gui_OutputFcn, ...
                   'gui_LayoutFcn',  [] , ...
                   'gui_Callback',   []);
if nargin && ischar(varargin{1})
    gui_State.gui_Callback = str2func(varargin{1});
end

if nargout
    [varargout{1:nargout}] = gui_mainfcn(gui_State, varargin{:});
else
    gui_mainfcn(gui_State, varargin{:});
end
% End initialization code - DO NOT EDIT

function coriolis_gui_OpeningFcn(hObject, ~, handles, varargin)
handles.output = hObject;
handles = add_field_correction_button(handles);
handles = add_show_drift_button(handles);
handles = add_show_lsf_button(handles);
guidata(hObject, handles);

handles.datasets = {'fits', 'transformed', 'dilated', 'culled', 'final', 'grouped'};

% Deal with files and stuff
handles.here = cd;
if exist(fullfile(pwd,'record.mat'), 'file')
    handles.record_fname = 'record.mat';
    handles = load_all(handles);
    guidata(hObject, handles);
else
    % ask whether to load another file or make a new one
    question = 'record.mat not found: make new record or open record with other name?';
    answer = questdlg(question, 'record...', 'New record', 'Open record', 'Cancel',...
                        'New record');
    switch answer
        case 'Cancel'
            % exit immediately
            close(handles.figure1);
            return;
        case 'New record'
            % Ask: single or dual, and a filename
            new_button_Callback(handles.new_button, [], handles)
        case 'Open record'
            % like pressing 'choose'
            choose_button_Callback(handles.choose_button, [], handles)
    end

end

function varargout = coriolis_gui_OutputFcn(hObject, ~, handles)
if ~isempty(handles)
    varargout{1} = handles.output;
end

function figure1_CloseRequestFcn(hObject, eventdata, handles)
if data_since_last_save(handles)
    answer = questdlg({'At least one dataset has been modified since last save.',...
        'Close without saving?'});

    switch answer
        case {'No', 'Cancel'}
            return;
    end
end
delete(hObject);

%% My functions
function set_fname_fields(handles)
record = handles.record;

set(handles.fname_text, 'String', handles.record_fname);

% set edit fields to show real filenames
snames = handles.datasets;
fname_edits = cellfun(@(name) [name '_fname_edit'], snames, 'UniformOutput', false);
fnames = cellfun(@(name) [name '_fname'], snames, 'UniformOutput', false);
cellfun(@(ed,fn) set(handles.(ed), 'String', record.(fn)), fname_edits, fnames);

% enable/disable transform stuff depending on record.tform_channel
function tform_uielements_enable_disable(handles)
tform_channel = handles.record.tform_channel;

if isempty(tform_channel)
    set(handles.choose_transform_button, 'Enable', 'off');
    set(handles.transformed_fname_edit, 'Enable', 'off');
    set(handles.tform_checkbox, 'Value', false);
else
    set(handles.choose_transform_button, 'Enable', 'on');
    set(handles.transformed_fname_edit, 'Enable', 'on');
    set(handles.tform_checkbox, 'Value', true);
end

function handles = load_all(handles)
% record: load if it exists, make a new one if not
% CHANGE this when record struct is updated
record_version = 0.2;

if exist(handles.record_fname, 'file')
    record = validate_record(load(handles.record_fname), record_version);
    handles.nchannels = numel(record.SPspecs);
else
    % This is here because load_all is called after a new record_fname is chosen
    record = SP_record_default(handles.nchannels, handles.fit_method);
    record = validate_record(record, record_version);
end

handles.record = record;

set_fname_fields(handles);

cd(handles.here);

% enable/disable buttons/fields depending on nchannels
if handles.nchannels == 1
    set(handles.cullspec2_button, 'Enable', 'off');
elseif handles.nchannels == 2
    set(handles.cullspec2_button, 'Enable', 'on');
else
    warning('I don''t know how to handle that number of channels, proceed at own risk');
end

% see if you can apply_shifts
if isfield(record, 'drift_info') && ~isempty(record.drift_info)
    set([handles.apply_drift_button, handles.show_drift_button], 'Enable', 'on');
else
    set([handles.apply_drift_button, handles.show_drift_button], 'Enable', 'off');
end
% enable/disable transform stuff depending on record.transform_channel
tform_uielements_enable_disable(handles);

% datasets
snames = handles.datasets;
fnames = cellfun(@(name) record.([name, '_fname']), snames,...
    'UniformOutput', false);

ask_if_older = true;

% for each dataset
for i = 1:numel(fnames)
    if isfield(handles, snames{i})
        s = handles.(snames{i});
    else
        s = [];
    end
    
    % decide whether to load, depending on dates and user input
    if exist(fnames{i}, 'file')
        ss = load(fnames{i}, 'date');
        
        if ~isfield(handles, snames{i}) || isempty(handles.(snames{i}))
            timediff = Inf;
        else
            timediff = ss.date - handles.(snames{i}).date;
        end
        
        if timediff == 0
            % loaded file and saved file are the same
            loadthis = false;
        elseif timediff < 0 && ask_if_older
            % file is older, ask what to do
            msg = {sprintf(...
                'File for %s is older than the struct in memory',...
                snames{i}), 'What should I do?'};
            answer = questdlg(msg, 'Overwrite struct?', ...
                'Load', 'Skip', 'Load all',...
                'Load');
            switch answer
                case 'Skip'
                    loadthis = false;
                case 'Load all'
                    loadthis = true;
                    ask_if_older = false;
                case 'Load'
                    loadthis = true;
            end
        else
            loadthis = true;
        end
    else
        loadthis = false;
    end
    
    stat_field = [snames{i} '_stat'];        
    if loadthis
        s.date = ss.date;
        s.data = [];
        s.fname = fnames{i};
        status_str = {'loaded from file', char(s.date)};
        if isfield(handles, stat_field)
            set(handles.(stat_field), 'String', status_str);
        end
    end

    handles.(snames{i}) = s;

    update_geo_text(handles, record);

end

% resolution: kept in the record (not a dataset file), so show it here
st = resolution_status(record);
if ~isempty(st)
    handles.resolution_text.String = st;
end

handles.last_save_date = datetime;
guidata(handles.figure1, handles);

% Save everything that should be saved
function save_all(handles)
tic;
record = handles.record;

here_now = cd;
cd(handles.here);

% save record
fprintf('Saving record as %s\n', handles.record_fname);
save(handles.record_fname, '-struct', 'record');

% save datasets
datanames = handles.datasets;
cellfun(@(name) savedataset(handles, name), datanames);

fprintf('Done with save_all: %f s\n', toc);
handles.last_save_date = datetime;
guidata(handles.figure1, handles);
cd(here_now);

function tf = data_since_last_save(handles)
t_data = [];
datanames = handles.datasets;
for i = 1:numel(datanames)
    if isfield(handles, datanames{i}) && isfield(handles.(datanames{i}), 'date')
        d = handles.(datanames{i}).date;
        if isempty(t_data) || (d - t_data) > 0
            t_data = d;
        end
    end
end

if isempty(t_data)
    tf = false;
else
    tf = ((t_data - handles.last_save_date) > 0);
end

% Get filename for new record
function fname = ask_for_record_fname(titlestr)
answer = inputdlg({'Input name for new record file:'}, titlestr, 1, {'record.mat'});

if isempty(answer) % user pressed cancel
    fname = '';
else
    fname = mat_ify(answer{1});
end

% add .mat if appropriate
function fname = mat_ify(fname)
if isempty(fname)
    return;
elseif length(fname) < 4 || ~strcmp(fname((end-3):end), '.mat')
    fname = [fname '.mat'];
end

function specs = getspecs(handles)
r = handles.record;
if isfield(r, 'SPspecs') && check_STORMprocess_specs(r.SPspecs)
    specs = r.SPspecs;
else
    error('record didn''t have a valid specs yet');
end

function d = getdataset(handles, name)
if isempty(handles.(name))
    d = [];
    return;
end

if ~isempty(handles.(name).data) % data is in memory
    d = handles.(name);
else
    now_here = cd;
    cd(handles.here);
    handles.(name) = load(handles.(name).fname);
    d = handles.(name);
    guidata(handles.figure1, handles);
    cd(now_here);
end

function savedataset(handles, name)
% check whether dataset should be saved and if dataset exists and is nonempty
if ~isempty(handles.record.([name, '_fname']))...
            && isfield(handles, name) && ~isempty(handles.(name))
    now_here = cd;
    cd(handles.here);

    fname_to_save = handles.record.([name, '_fname']);

    % don't save if the dataset is uncached data from the same file
    if ~(isempty(handles.(name).data) && strcmp(handles.(name).fname, fname_to_save))
        save_it = true;
        if exist(fname_to_save, 'file') % also check times
            ss = load(fname_to_save, 'date');
            if (handles.(name).date - ss.date) == 0
                save_it = false;
            end
        end
        
        if save_it
            fprintf('saving %s data to %s\n', name, fname_to_save);
            d = getdataset(handles, name);
            save(fname_to_save, '-struct', 'd', '-v7.3')
        end
    end

    cd(now_here);
end

%% Callbacks
function choose_button_Callback(hObject, ~, handles) %#ok<*DEFNU>
[fname, fpath] = uigetfile('.mat','Choose a processing record...');
if fname == 0 % This means user pressed cancel
    return; % do nothing
end

handles.here = fpath;
cd(fpath);

handles.record_fname = fname;

handles = load_all(handles);

guidata(hObject, handles);

function new_button_Callback(hObject, ~, handles)
% Ask what kind of data: sets the channels, fit method and camera of the new
% record (defaults in SP_record_default; all can be changed afterwards)
kinds = {'Single color, 2D (Gaussian fits, EMCCD)', 1, 'gaussianPSF'
         'Two colors, 2D: dual view (Gaussian fits, EMCCD)', 2, 'gaussianPSF'
         '3D, spline fits (EMCCD)', 1, 'spline'
         'Double helix 3D: trained network ''cnn'' (sCMOS Zyla, DH_beads_20261207_D100_blob1_N50k_sqrt model)', 1, 'cnn'};
[pick, ok] = listdlg('Name', 'channels', 'PromptString', 'What kind of data is this record for?', ...
    'ListString', kinds(:, 1), 'SelectionMode', 'single', 'InitialValue', 2, 'ListSize', [380 90]);
if ~ok
    return % cancelled
end
handles.nchannels = kinds{pick, 2};
handles.fit_method = kinds{pick, 3}; % 'cnn': see cnn_fit_movie and SP_record_default

record_fname = ask_for_record_fname('New record...');

if isempty(record_fname)
    error('new record: aborted by user');
end

handles.record_fname = record_fname;

handles = load_all(handles);
guidata(hObject, handles);

function runall_button_Callback(hObject, ~, handles)
dofits_button_Callback(hObject, [], handles);
geo_button_Callback(hObject, [], guidata(hObject));
cull_button_Callback(hObject, [], guidata(hObject));
compute_drift_button_Callback(hObject, [], guidata(hObject));

function edit_fitspecs_button_Callback(hObject, ~, handles)
handles.record.SPspecs = SPspec_gui(handles.record.SPspecs);
guidata(hObject,handles);

function dofits_button_Callback(hObject, ~, handles)
% Handle prereqs
specs = getspecs(handles);

% Do fitting
set(handles.fits_stat, 'String', 'Fitting ...');
drawnow;
[data, ~, metadata] = STORMprocess(specs);

fits.data = data;
fits.date = datetime;
fits.produced_by = 'STORMprocess';
fits.units = 'px';

handles.fits = fits;

handles.record.metadata = metadata;

% multi-emitter channels: switch off culling on xroi/yroi (see cullspecs_for_fit_method)
note = '';
for i = 1:min(numel(specs), numel(handles.record.cullspecs))
    [handles.record.cullspecs{i}, changed] = cullspecs_for_fit_method(...
        handles.record.cullspecs{i}, specs(i).fit_method);
    if changed && strcmp(specs(i).fit_method, 'cnn')
        fprintf('Channel %d was fitted with ''cnn'': culling settings set to the ''cnn'' defaults (z, score).\n', i);
        note = 'cnn culling defaults';
    elseif changed
        fprintf(['Channel %d was fitted with ''multiemitter'': culling on xroi/yroi switched off ' ...
            '(culltype ''none''; can be switched back on in the culling window).\n'], i);
        note = 'xroi/yroi culling off';
    end
end
guidata(hObject, handles);
set(handles.fits_stat, 'String', [{'done', char(fits.date)}, repmat({note}, 1, ~isempty(note))]);

function choose_transform_button_Callback(hObject, ~, handles)
[fname, fpath] = uigetfile('.mat','Choose a transform...');
if fname == 0 % This means user pressed cancel
    return; % do nothing
end

fname = [fpath, fname];

handles.record.dv_transform_fname = fname;

update_geo_text(handles, handles.record);

guidata(hObject, handles);

function geo_button_Callback(hObject, ~, handles)
% Prereqs
SPspecs = getspecs(handles);
cspecs = SPspecs.camera_specs;

fits = getdataset(handles, 'fits');
%fits = handles.fits;
if isempty(fits)
    error('geometry: No fits yet, aborting');
end

set(handles.dilated_stat, 'String', 'Applying Transform ...');
drawnow;
handles.transformed = transform_block(fits, handles.record);

% pixel size
set(handles.dilated_stat, 'String', 'Converting to nm ...');
drawnow;

handles.dilated = dilate_block(handles.transformed, handles.record, 'nm');

% field correction (position errors across the camera), if a map is chosen
if isfield(handles.record, 'field_correction_fname') && ~isempty(handles.record.field_correction_fname)
    set(handles.dilated_stat, 'String', 'Field correction ...');
    drawnow;
    handles.dilated = apply_field_correction(handles.dilated, handles.record);
end

% z: from bead-calibration (stage) units to height in the sample (refractive
% index; see z_scale_default). Records without a factor get the lab default.
if ~isfield(handles.record, 'z_scale_factor') || isempty(handles.record.z_scale_factor)
    handles.record.z_scale_factor = z_scale_default();
    fprintf('z scale: this record had no z_scale_factor; using the lab default %.3g (stored in the record)\n', ...
        handles.record.z_scale_factor);
end
handles.dilated = apply_z_scale(handles.dilated, handles.record);
update_geo_text(handles, handles.record);

guidata(hObject, handles);
set(handles.dilated_stat, 'String', {'done', char(handles.dilated.date)});

function cullspec1_button_Callback(hObject, ~, handles)
handles = cnn_cullspecs(handles);
handles.record.cullspecs{1} = edit_cullspec(handles, 1);
guidata(hObject, handles);

function cullspec2_button_Callback(hObject, ~, handles)
handles = cnn_cullspecs(handles);
handles.record.cullspecs{2} = edit_cullspec(handles, 2);
guidata(hObject, handles);

function cs = edit_cullspec(handles, channel)
% cull settings of one channel; with the data from the geometry step if there
% is any (histograms), else without (the settings can still be set)
dilated = getdataset(handles, 'dilated');
if ~isempty(dilated) && numel(dilated.data) >= channel && ~isempty(dilated.data{channel})
    cs = cullspec_gui(handles.record.cullspecs{channel}, dilated.data{channel});
else
    fprintf('Cull settings, channel %d: no data from the geometry step yet, so no histograms.\n', channel);
    cs = cullspec_gui(handles.record.cullspecs{channel});
end

function handles = cnn_cullspecs(handles)
% 'cnn' channels: culling settings for another fit method (fields the fits
% don't have) are replaced by the 'cnn' defaults (see cullspecs_for_fit_method)
if ~isfield(handles.record, 'cullspecs'), return, end
for i = 1:min(numel(handles.record.SPspecs), numel(handles.record.cullspecs))
    if strcmp(handles.record.SPspecs(i).fit_method, 'cnn')
        [handles.record.cullspecs{i}, changed] = cullspecs_for_fit_method(...
            handles.record.cullspecs{i}, 'cnn');
        if changed
            fprintf(['Channel %d (''cnn''): the culling settings were for another fit method; ' ...
                'set to the ''cnn'' defaults (z, score).\n'], i);
        end
    end
end

function cull_button_Callback(hObject, ~, handles)
% Prerequisites
handles = cnn_cullspecs(handles);
if ~isfield(handles.record, 'cullspecs')
    nocs = 1;
else
    nocs = 0;
    cs = handles.record.cullspecs;
end

if nocs || isempty(cs) || any(cellfun(@isempty, cs))
    error('cull: no cull specs, aborting');
end

if isempty(handles.dilated)
    error('cull: no data from geometry step, aborting');
end

% do culling
set(handles.culled_stat, 'String', 'Culling ...');
drawnow;

dilated = getdataset(handles, 'dilated');

[handles.culled, handles.record.cullinds] = cull_block(dilated, handles.record);

guidata(hObject, handles);
set(handles.culled_stat, 'String', {'done ' char(handles.culled.date)});

function edit_driftspec_button_Callback(hObject, ~, handles)
%error('not implemented');
% validate driftspecs
% the settings can be set before there is culled data (e.g. for coriolis_batch)
culled = getdataset(handles, 'culled');
fit_type = 'gaussianPSF'; % 2D/3D defaults for a record without drift settings
if any(ismember({handles.record.SPspecs.fit_method}, {'spline', 'cnn'}))
    fit_type = 'spline';
end
specs = handles.record.driftspecs;
if isempty(specs) && isempty(culled)
    % no settings and no data yet: defaults as drift_default gives with data
    % (one alignment point per movie)
    specs = drift_default('nm', fit_type);
    specs.npoints_for_alignment = max(2, numel(handles.record.SPspecs(1).movie_fnames));
end
handles.record.driftspecs = driftspecs_gui(specs, culled, fit_type);
guidata(hObject,handles);

function compute_drift_button_Callback(hObject, ~, handles)
culled = getdataset(handles, 'culled');
if isempty(handles.culled)
    error('drift correction: no culled data, aborting');
end

% check prereqs
if ~isfield(handles.record, 'driftspecs') || isempty(handles.record.driftspecs)
    handles.record.driftspecs = drift_default(culled);
    warning('No driftspecs provided, using defaults')
else
    driftspecs_version = 0.3;
    handles.record.driftspecs = validate_driftspecs(handles.record.driftspecs, driftspecs_version, culled);
    driftspecs = handles.record.driftspecs;
end
driftspecs = handles.record.driftspecs;

% do drift correction
set(handles.final_stat, 'String', 'Correcting Drift ...');
drawnow;

[handles.final, handles.record.drift_info] = compute_drift_block(culled, handles.record);

guidata(hObject, handles);
set([handles.apply_drift_button, handles.show_drift_button], 'Enable', 'on');
set(handles.final_stat, 'String', {'done', char(handles.final.date)});

function apply_drift_button_Callback(hObject, ~, handles)
% check prereqs
if ~isfield(handles.record, 'drift_info')
    nods = 1;
else
    nods = 0;
    drift_info = handles.record.drift_info;
end

if nods || isempty(drift_info)
    error('drift correction: no preexisting drift correction, aborting');
end

if isempty(handles.culled)
    error('drift correction: no culled data, aborting');
end

set(handles.final_stat, 'String', 'Applying Drift Correction ...');
drawnow;

culled = getdataset(handles, 'culled');

handles.final = apply_drift_block(culled, handles.record);

guidata(hObject, handles);
set(handles.final_stat, 'String', {'done', char(handles.final.date)});

function save_button_Callback(~, ~, handles)
save_all(handles);

function fname_edit_Callback(hObject, ~, handles)
fname_name = hObject.Tag(1:end-5);
fname = get(hObject, 'String');
if iscell(fname) % This happened once, never figured out why
    fname = fname{1};
end

fname = mat_ify(fname); % add .mat if appropriate
set(hObject, 'String', fname);

handles.record.(fname_name) = fname;

guidata(hObject, handles);

function fork_record_button_Callback(hObject, ~, handles)
% Get filename for new record
titlestr = 'Fork record...';
record_fname = ask_for_record_fname(titlestr);
if isempty(record_fname) % user pressed cancel
    return;
end

record = handles.record;
% Ask user where fork should happen
liststr = {'fits', 'transform', 'dilation', 'culling', 'drift correction'};
prompt = 'What processing step do you want to fork before?';

[selection, ok] = listdlg('PromptString', prompt, 'ListString', liststr,...
    'SelectionMode', 'single', 'Name', titlestr, 'ListSize', [250, 100]);

if ok == 0 % user pressed cancel
    return;
end

% Prefix to prepend to new filenames
answer = inputdlg('Choose a prefix for the new data file names:', titlestr);
if isempty(answer) % user pressed cancel
    return;
end

prefix = answer{1};

% put prefix on the filenames that will be different after the fork
if selection < 2 && ~isempty(record.fits_fname) % fits gets renamed
    record.fits_fname = [prefix, record.fits_fname];
end
if selection < 3 && ~isempty(record.transformed_fname) % tf gets renamed
    record.transformed_fname = [prefix, record.transformed_fname];
end
if selection < 4 && ~isempty(record.dilated_fname) % dilated gets renamed
    record.dilated_fname = [prefix, record.dilated_fname];
end
if selection < 5 && ~isempty(record.culled_fname) % dilated gets renamed
    record.culled_fname = [prefix, record.culled_fname];
end
if selection < 6 && ~isempty(record.final_fname) % final gets renamed
    record.final_fname = [prefix, record.final_fname];
end

handles.record = record;
handles.record_fname = record_fname;

set_fname_fields(handles);
guidata(hObject, handles);

function inspect_button_Callback(hObject, ~, handles)
tokens = regexp(hObject.Tag, '(\w+)_inspect_button','tokens');
if isempty(tokens)
    error('button tag not named right... check it out');
end
data_name = tokens{1}{1};
d = getdataset(handles, data_name);
inspect_STORMdata(d);

function tform_checkbox_Callback(hObject, ~, handles)
if get(hObject, 'Value')
    handles.record.tform_channel = handles.nchannels;
else
    handles.record.tform_channel = [];
end
tform_uielements_enable_disable(handles);
guidata(hObject, handles);

function resgroup_specs_button_Callback(hObject, eventdata, handles)
% (3D channels give fit errors only: the bootstrap option is greyed out if all are 3D)
all3d = all(ismember({handles.record.SPspecs.fit_method}, {'spline', 'cnn'}));
handles.record.res_specs = res_specs_gui(handles.record.res_specs, all3d);
guidata(hObject,handles);

function calc_resolution_button_Callback(hObject, ~, handles)
handles.resolution_text.String = 'Calculating...';
drawnow
t0 = tic;
fprintf('Resolution: loading the final localizations\n');
final = getdataset(handles, 'final');
data = final.data;
if ~isfield(handles.record, 'res_specs') || isempty(handles.record.res_specs)
    handles.record.res_specs = resolution_default('nm');
else
    res_specs_version = 0.3;
    handles.record.res_specs = validate_res_specs(handles.record.res_specs, res_specs_version);
end

% the published method (2D, and its 3D extension) needs a region of interest:
% draw it the first time, then offer to reuse it
if any(ismember({handles.record.SPspecs.fit_method}, {'gaussianPSF', 'multiemitter', 'spline', 'cnn'}))
    fprintf('Resolution [%4.0f s]: region of interest\n', toc(t0));
    [handles.record.res_specs.spacewin, ok] = get_resolution_spacewin(...
        handles.record.res_specs.spacewin, data);
    if ~ok
        handles.resolution_text.String = 'Cancelled (no region of interest).';
        guidata(hObject, handles);
        return
    end
end
record = handles.record;
options = handles.record.res_specs;

for i=1:length(data)
    fprintf('Resolution [%4.0f s]: channel %d (%s)\n', toc(t0), i, record.SPspecs(i).fit_method);
    switch record.SPspecs(i).fit_method
        case {'gaussianPSF', 'multiemitter'} % 2D
            try
                [res{i}, info{i}] = calc_resolution_lsf(data{i}, record, options);
            catch ME
                handles.resolution_text.String = 'Resolution failed (see error).';
                guidata(hObject, handles);
                errordlg(ME.message, 'Resolution', 'modal');
                rethrow(ME);
            end
        case {'spline', 'cnn'} % 3D: published method extended to z
            try
                [res{i}, info{i}] = calc_resolution_lsf_3d(data{i}, record, options);
            catch ME
                handles.resolution_text.String = 'Resolution failed (see error).';
                guidata(hObject, handles);
                errordlg(ME.message, 'Resolution', 'modal');
                rethrow(ME);
            end
    end
end

record.resolution = res;
record.resolution_info = info;
record.res_specs = handles.record.res_specs;
st = resolution_status(record, final.units);
handles.resolution_text.String = st;
fprintf('Resolution [%4.0f s]: %s\n', toc(t0), st);
drawnow

handles.record = record;
guidata(hObject, handles);

function [spacewin, ok] = get_resolution_spacewin(spacewin, data)
% Region of interest for the resolution calculation: reuse the saved one or
% draw a new one with spacewin_gui (from smlm-analysis).
ok = true;
if ~exist('spacewin_gui', 'file')
    errordlg(['The resolution calculation needs the smlm-analysis code ', ...
        '(https://github.com/VeatchLab/smlm-analysis) on the MATLAB path.'], ...
        'Resolution', 'modal');
    ok = false;
    return
end
if ~isempty(spacewin) && spacewin_isvalid(spacewin)
    answer = questdlg('Use the saved region of interest for the resolution calculation, or draw a new one?', ...
        'Region of interest', 'Use saved', 'Draw new', 'Cancel', 'Use saved');
    switch answer
        case 'Use saved'
            return
        case 'Draw new'
            % fall through to drawing
        otherwise
            ok = false;
            return
    end
end
% spacewin_gui shows the points of each channel; it needs x, y, t per channel
pts = struct('x', {}, 'y', {}, 't', {});
for i = 1:numel(data)
    d = reshape(data{i}', 1, []);
    n = arrayfun(@(s) numel(s.x), d);
    pts(i).x = [d.x];
    pts(i).y = [d.y];
    pts(i).t = repelem(1:numel(d), n);
end
fprintf(['Resolution: draw the region of interest in the "Spatial Window gui" window ' ...
    '(it may open behind other windows): "add polygon", then "Close and return spacewin"\n']);
newwin = spacewin_gui(pts);
if isempty(newwin) || ~spacewin_isvalid(newwin) || spacewin_area(newwin) <= 0 % nothing drawn
    ok = false;
    return
end
spacewin = newwin;

function grouping_button_Callback(hObject, ~, handles)
final = getdataset(handles, 'final');
record = handles.record;

if isfield(record, 'grouping_specs')
    options = validate_grouping_specs(record.grouping_specs);
else
    options = grouping_default('nm');
end
record.grouping_specs = options;

% radius per channel: a multiple of the resolution, or fixed
% (and a z radius for 3D data, unless options.use_z is false)
[groupr, how_used, zgroupr, zhow_used] = grouping_radii(options, record_resolution(record), numel(final.data));

handles.grouped_stat.String = 'Grouping...';
drawnow

grouped.data = cellfun(@(d,r,rz) groupSTORM(d, r, rz), final.data, groupr, zgroupr, 'UniformOutput', false);

grouped.date = datetime;
grouped.produced_by = 'apply_grouping';
grouped.units = 'nm';
grouped.groupr = groupr;
grouped.groupr_how = how_used;
hasz = cellfun(@(d) ~isempty(d) && isfield(d, 'z'), final.data);
zgroupr(~hasz) = {Inf};            % 2D channels: no z radius
zhow_used(~hasz) = {'2D data'};
grouped.zgroupr = zgroupr;
grouped.zgroupr_how = zhow_used;

handles.grouped = grouped;
handles.record = record;
guidata(hObject, handles);

radii = strjoin(cellfun(@(r) sprintf('%.3g', r), groupr, 'UniformOutput', false), ', ');
handles.grouped_stat.String = sprintf('Grouping complete (radius %s %s)', radii, options.units);
for i = 1:numel(how_used)
    fprintf('Grouping channel %d: radius %.3g %s (%s)\n', i, groupr{i}, options.units, how_used{i});
    if isfinite(zgroupr{i})
        fprintf('Grouping channel %d: z radius %.3g %s (%s)\n', i, zgroupr{i}, options.units, zhow_used{i});
    end
end
drawnow

function st = resolution_status(record, units)
% text for the "Resolution" status from record.resolution ('' if none yet):
% one value for 2D channels, x-y and z for 3D channels
if nargin < 2, units = 'nm'; end   % (the final localizations are in nm)
st = '';
if ~isfield(record, 'resolution') || isempty(record.resolution) || ~iscell(record.resolution)
    return
end
st = 'Done: ';
for i = 1:numel(record.resolution)
    r = record.resolution{i};
    if isempty(r) || ~isnumeric(r)
        continue
    end
    is3d = i <= numel(record.SPspecs) && any(strcmp(record.SPspecs(i).fit_method, {'spline', 'cnn'}));
    if is3d && numel(r) >= 2
        st = [st 'sxy=' num2str(r(1), 2) units ', sz=' num2str(r(2), 2) units '. ']; %#ok<AGROW>
    else
        st = [st 'chan' num2str(i) '=' num2str(r(1), 2) units '. ']; %#ok<AGROW>
    end
    if near_fit_limit(record, i)
        st = [st '(near the fit limit: use a smaller r bin size) ']; %#ok<AGROW>
    end
end

function tf = near_fit_limit(record, i)
% whether the resolution of channel i is near its fit's lower limit
% (resolution_limit_check; records from before it: false)
tf = false;
if ~isfield(record, 'resolution_info') || numel(record.resolution_info) < i, return, end
in = record.resolution_info{i};
if ~isstruct(in), return, end
if isfield(in, 'limit'), tf = in.limit.near; end                          % 2D
if isfield(in, 'xy') && isfield(in.xy, 'limit'), tf = tf || in.xy.limit.near; end   % 3D
if isfield(in, 'z') && isfield(in.z, 'limit'), tf = tf || in.z.limit.near; end

function res = record_resolution(record)
% record.resolution, or [] if the resolution has not been calculated
if isfield(record, 'resolution')
    res = record.resolution;
else
    res = [];
end

function grouping_specs_button_Callback(hObject, ~, handles)
if isfield(handles.record, 'grouping_specs')
    specs = handles.record.grouping_specs;
else
    specs = grouping_default('nm');
end
handles.record.grouping_specs = grouping_specs_gui(specs, ...
    record_resolution(handles.record), numel(handles.record.SPspecs));
guidata(hObject, handles);


% --- field correction (map of position errors across the camera, see
% apply_field_correction): button in the geometry panel; applied in the
% geometry step after the conversion to nm
function handles = add_show_drift_button(handles)
% "Show Drift" next to the apply button (made half as wide: "Apply Existing")
b = handles.apply_drift_button;
u = get(b, 'Units');
set(b, 'Units', 'normalized');
pos = get(b, 'Position');
gap = 0.02*pos(3);
w = (pos(3) - gap)/2;
set(b, 'Position', [pos(1), pos(2), w, pos(4)], 'String', 'Apply Existing', ...
    'Tooltip', 'apply the stored drift correction to the culled data');
handles.show_drift_button = uicontrol(get(b, 'Parent'), 'Style', 'pushbutton', 'Units', 'normalized', ...
    'Position', [pos(1) + w + gap, pos(2), w, pos(4)], 'String', 'Show Drift', ...
    'FontUnits', get(b, 'FontUnits'), 'FontSize', get(b, 'FontSize'), 'Enable', get(b, 'Enable'), ...
    'Tag', 'show_drift_button', 'Tooltip', 'plot the drift stored in the record (record.drift_info)', ...
    'Callback', @(h, e) show_drift_button_Callback(h, e, guidata(h)));
set(b, 'Units', u);

function show_drift_button_Callback(~, ~, handles)
if ~isfield(handles.record, 'drift_info') || isempty(handles.record.drift_info)
    errordlg('This record has no drift correction yet.', 'Show Drift', 'modal');
    return
end
label = '';
if isfield(handles, 'here'), label = handles.here; end   % the dataset folder
try
    plot_drift_info(handles.record.drift_info, label);
catch ME
    errordlg(ME.message, 'Show Drift', 'modal');
end

function handles = add_show_lsf_button(handles)
% "Show LSF" next to the resolution button (made half as wide: "Calculate")
b = handles.calc_resolution_button;
u = get(b, 'Units');
set(b, 'Units', 'normalized');
pos = get(b, 'Position');
gap = 0.04*pos(3);
w = (pos(3) - gap)/2;
set(b, 'Position', [pos(1), pos(2), w, pos(4)], 'String', 'Calculate', ...
    'Tooltip', 'calculate the resolution (localization spread function) of the final localizations');
handles.show_lsf_button = uicontrol(get(b, 'Parent'), 'Style', 'pushbutton', 'Units', 'normalized', ...
    'Position', [pos(1) + w + gap, pos(2), w, pos(4)], 'String', 'Show LSF', ...
    'FontUnits', get(b, 'FontUnits'), 'FontSize', get(b, 'FontSize'), 'Enable', get(b, 'Enable'), ...
    'Tag', 'show_lsf_button', 'Tooltip', 'plot resolution vs. tau stored in the record (record.resolution_info)', ...
    'Callback', @(h, e) show_lsf_button_Callback(h, e, guidata(h)));
set(b, 'Units', u);

function show_lsf_button_Callback(~, ~, handles)
r = handles.record;
if ~isfield(r, 'resolution_info') || isempty(r.resolution_info) || ...
        all(cellfun(@isempty, r.resolution_info))
    errordlg('This record has no resolution calculation yet.', 'Show LSF', 'modal');
    return
end
here = '';
if isfield(handles, 'here'), here = handles.here; end   % the dataset folder
units = 'nm';
if isfield(r, 'res_specs') && isfield(r.res_specs, 'units'), units = r.res_specs.units; end
n = numel(r.resolution_info);
for i = 1:n
    if isempty(r.resolution_info{i}), continue, end
    name = here;
    if n > 1
        name = sprintf('channel %d', i);
        if ~isempty(here), name = sprintf('%s, channel %d', here, i); end
    end
    try
        plot_resolution_lsf(r.resolution_info{i}, units, name);
    catch ME
        errordlg(sprintf('Channel %d: %s', i, ME.message), 'Show LSF', 'modal');
    end
end

function handles = add_field_correction_button(handles)
p = get(handles.choose_transform_button, 'Parent');
handles.field_correction_button = uicontrol(p, 'Style', 'pushbutton', 'Units', 'normalized', ...
    'Position', [0.057 0.535 0.434 0.149], 'String', 'Field correction...', ...
    'FontUnits', get(handles.choose_transform_button, 'FontUnits'), ...
    'FontSize', get(handles.choose_transform_button, 'FontSize'), ...
    'Tag', 'field_correction_button', ...
    'Tooltip', 'map of position errors across the camera (bead scan), applied after the conversion to nm', ...
    'Callback', @(h, e) field_correction_button_Callback(h, e, guidata(h)));

function field_correction_button_Callback(hObject, ~, handles)
cur = '';
if isfield(handles.record, 'field_correction_fname'), cur = handles.record.field_correction_fname; end
start = pwd;
if ~isempty(cur) && isfolder(fileparts(lab_path(cur, pwd))), start = fileparts(lab_path(cur, pwd)); end
[f, d] = uigetfile(fullfile(start, '*.mat'), 'Field correction map (dx_nm, dy_nm, dz_nm)');
if isequal(f, 0)
    if ~isempty(cur) && strcmp(questdlg(sprintf('Keep the field correction %s?', cur), ...
            'Field correction', 'Keep', 'Remove', 'Keep'), 'Remove')
        handles.record.field_correction_fname = '';
    end
else
    v = whos('-file', fullfile(d, f));
    if ~all(ismember({'dx_nm', 'dy_nm', 'nm_per_px', 'camera_aoi_left_top_one_based'}, {v.name}))
        errordlg(sprintf('%s is not a field correction map (see apply_field_correction).', f), ...
            'Field correction', 'modal');
        return
    end
    handles.record.field_correction_fname = fullfile(d, f);
end
update_geo_text(handles, handles.record);
guidata(hObject, handles);

function update_geo_text(handles, record)
% geometry panel: the transform and field correction files
if isempty(record.dv_transform_fname)
    s = {'No transform selected'};
else
    s = {record.dv_transform_fname};
end
if isfield(record, 'field_correction_fname') && ~isempty(record.field_correction_fname)
    [~, n, e] = fileparts(record.field_correction_fname);
    s{end+1} = ['Field correction: ' n e];
    set(handles.field_correction_button, 'Tooltip', record.field_correction_fname);
else
    s{end+1} = 'No field correction';
end
if isfield(record, 'z_scale_factor') && ~isempty(record.z_scale_factor)
    s{end+1} = sprintf('z scale (3D): %.3g', record.z_scale_factor);
else
    s{end+1} = sprintf('z scale (3D): lab default %.3g', z_scale_default());
end
handles.tform_fname_text.String = s;
