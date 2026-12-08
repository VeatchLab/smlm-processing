function [S, T] = psf_check(recdir, varargin)
% PSF_CHECK does a model's PSF explain the data? (AutoDS3D 'cnn' fits)
%    S = PSF_CHECK uses the record in the current folder; options can be
%    given without a folder too, e.g. PSF_CHECK('Movies', [1 15 30]).
%    S = PSF_CHECK(RECDIR) uses the record in folder RECDIR (record.mat and
%    its fits file, fitted with fit method 'cnn') and its movies. For
%    isolated localizations (no other one within 25 px in the same frame),
%    the image patch the network saw (39 x 39 px, counts minus background,
%    as in cnn_fit_movie) is compared with each model's own PSF (the PSF it
%    was trained on, from param.pickle):
%      r           correlation with the PSF at the best-matching z (and a
%                  small xy search: models differ in their xy origin)
%      r_expected  the correlation a perfect model would reach for the same
%                  brightness and noise (simulated from that PSF)
%    and, for the model that made the fits, the correlation at the fitted z
%    and how far the fitted z is from the best-matching one.
%
%    How to read it:
%      - models compared on the same molecules: the one with the higher r for
%        most bright molecules explains the data better (a sensitive test,
%        e.g. for which bead calibration matches a dataset);
%      - r_expected - r ("gap"): ~0 = the model explains the patches down to
%        the noise; a gap growing with brightness, or depending on field
%        position or z, shows where a model falls short (cell background can
%        also add to it, so it is an upper limit);
%      - fitted z vs best-matching z: the network agrees with its own PSF.
%    This checks the PSF's shape only. A bias that keeps the shape (e.g. the
%    focus curvature across the field, where a molecule at one height looks
%    like the PSF at another height) is invisible here: that needs beads
%    (field_map_from_beads).
%
%    Options: 'Models' (cell array of model folders to compare; default: the
%    model the record was fitted with, record.SPspecs.cnn_model_dir),
%    'Movies' (default 1:3), 'Channel' (1), 'NMax' (patches, default 10000),
%    'FitsFile' (default the record's fits_fname), 'Plot' (true).
%
%    S: summary per model (table); T: one row per patch.
%
%    See also CNN_FIT_MOVIE, FIELD_MAP_FROM_BEADS.
opts = {'Models', 'Movies', 'Channel', 'NMax', 'FitsFile', 'Plot'};
if nargin < 1 || isempty(recdir)
    recdir = pwd;                                   % the current folder
elseif (ischar(recdir) || isstring(recdir)) && any(strcmpi(char(recdir), opts))
    varargin = [{recdir}, varargin];                % options without a folder
    recdir = pwd;
end
recdir = char(recdir);
p = inputParser;
p.addParameter('Models', {});
p.addParameter('Movies', 1:3);
p.addParameter('Channel', 1);
p.addParameter('NMax', 10000);
p.addParameter('FitsFile', '');
p.addParameter('Plot', true);
p.parse(varargin{:});
o = p.Results;
R = 19; W = 2*R + 1;
record = load(fullfile(recdir, 'record.mat'));
sp = record.SPspecs(min(o.Channel, numel(record.SPspecs)));
if ~strcmp(sp.fit_method, 'cnn')
    error('psf_check:method', 'psf_check is for ''cnn'' fits (channel %d is ''%s'').', o.Channel, sp.fit_method);
end
fitsfile = o.FitsFile;
if isempty(fitsfile), fitsfile = fullfile(recdir, record.fits_fname); end
F = load(fitsfile);
fits = F.data{o.Channel};
cam = sp.camera_specs;
models = o.Models;
if isempty(models)
    models = {sp.cnn_model_dir};   % the model the record was fitted with
end
models = cellfun(@(m) char(lab_path(m)), cellstr(models), 'UniformOutput', false);
[~, iu] = unique(lower(strrep(models, '/', '\')), 'stable'); models = models(sort(iu));
found = cellfun(@(m) isfile(fullfile(m, 'param.pickle')), models);
if ~all(found)
    warning('psf_check:model', 'No model (param.pickle) in: %s', strjoin(models(~found), ', '));
end
models = models(found);
if isempty(models)
    error('psf_check:noModel', 'psf_check: none of the models were found.');
end
names = cellfun(@model_name, models, 'UniformOutput', false);
fitname = model_name(lab_path(sp.cnn_model_dir));
gain = 1;
if strcmp(cam.type, 'scmos') && strcmp(sp.cnn_preprocess, 'calibrated')
    c = load(lab_path(cam.calibration_fname), 'summary'); gain = c.summary.gain_median;
end

% ---- patches
movies = o.Movies(o.Movies <= size(fits, 1));
P = zeros(W, W, 0, 'single'); T = table();
per = ceil(o.NMax/numel(movies));
rng(1);
for mv = movies
    f = lab_path(sp.movie_fnames{mv});
    if ~isfile(f), f = fullfile(recdir, sp.movie_fnames{mv}); end
    ts = get_timestamp(f);
    if isfield(ts, 'rot90') && ts.rot90, error('psf_check:rot90', 'Rotated movies are not supported.'); end
    I = calibrate(readTiffFast(f), cam, ts);
    I = double(I)*gain;
    nf = size(I, 3);
    B = max(2, round(sp.cnn_bg_frames));
    for s0 = 1:B:nf
        blk = s0:min(s0 + B - 1, nf);
        I(:, :, blk) = I(:, :, blk) - min(I(:, :, blk), [], 3);
    end
    cd_ = ts.cropdims;
    rows = zeros(0, 5);
    for fr = 1:min(nf, size(fits, 2))
        x = fits(mv, fr).x(:) - (cd_(3) - 1); y = fits(mv, fr).y(:) - (cd_(1) - 1);
        if isempty(x), continue, end
        D = hypot(x - x', y - y'); D(1:numel(x) + 1:end) = Inf;
        iso = min(D, [], 2) > 25 & x > R + 2 & y > R + 2 & x < size(I, 2) - R - 1 & y < size(I, 1) - R - 1;
        z = fits(mv, fr).z(:);
        rows = [rows; repmat([mv fr], nnz(iso), 1), x(iso), y(iso), z(iso)]; %#ok<AGROW>
    end
    rows = rows(randperm(size(rows, 1), min(per, size(rows, 1))), :);
    Pk = zeros(W, W, size(rows, 1), 'single');
    for j = 1:size(rows, 1)
        xr = round(rows(j, 3)); yr = round(rows(j, 4));
        Pk(:, :, j) = I(yr - R:yr + R, xr - R:xr + R, rows(j, 2));
    end
    P = cat(3, P, Pk);
    T = [T; table(rows(:, 1), rows(:, 2), rows(:, 3) + cd_(3) - 1, rows(:, 4) + cd_(1) - 1, rows(:, 5), ...
        rows(:, 3) - round(rows(:, 3)), rows(:, 4) - round(rows(:, 4)), ...
        'VariableNames', {'movie', 'frame', 'x_px', 'y_px', 'z_nm', 'fx', 'fy'})]; %#ok<AGROW>
    fprintf('psf_check: movie %d: %d patches\n', mv, size(rows, 1));
end

% ---- Python
setup = cnn_setup();
tmp = [tempname, '_psfcheck'];
cleanup = onCleanup(@() cellfun(@(e) delete_if([tmp, e]), {'.bin', '.csv', '.json', '_out.csv'}));
fid = fopen([tmp, '.bin'], 'w'); fwrite(fid, permute(P, [2 1 3]), 'single'); fclose(fid);
writetable(T, [tmp, '.csv']);
req = struct('autods3d_dir', lab_path(setup.autods3d_dir), 'patches', [tmp, '.bin'], 'table', [tmp, '.csv'], ...
    'gain', gain, 'models', struct('name', names, 'dir', models), 'fit_model', fitname, ...
    'output', [tmp, '_out.csv'], 'xy_search_px', 1.5, 'xy_step_px', 0.5, 'z_step_nm', 5, 'seed', 1);
fid = fopen([tmp, '.json'], 'w'); fwrite(fid, jsonencode(req), 'char'); fclose(fid);
script = fullfile(fileparts(mfilename('fullpath')), 'psf_check.py');
cmd = sprintf('"%s" -s -E -B -W ignore "%s" "%s"', lab_path(setup.python), script, [tmp, '.json']);
if system(cmd, '-echo') ~= 0
    error('psf_check:python', 'psf_check: the Python step failed (see above).');
end
O = readtable([tmp, '_out.csv']);
T = [T, O(:, 2:end)];

% ---- summary
bright = false(height(T), 1);
S = table();
for k = 1:numel(names)
    n = names{k};
    r = T.(['r_' n]); re = T.(['r_expected_' n]); ph = T.(['photons_' n]);
    if k == 1, bright = ph > median(ph); end
    others = setdiff(names, n, 'stable');
    wins = true(height(T), 1);
    for q = 1:numel(others), wins = wins & r >= T.(['r_' others{q}]); end
    row = table(string(n), median(r), median(re), median(re(bright) - r(bright)), ...
        median(re(ph > prctile(ph, 90)) - r(ph > prctile(ph, 90))), 100*mean(wins(bright)), ...
        'VariableNames', {'model', 'r', 'r_expected', 'gap_bright', 'gap_brightest10', 'best_for_bright_pct'});
    S = [S; row]; %#ok<AGROW>
end
fprintf('\npsf_check: %d isolated localizations from %s (fitted with %s)\n', height(T), recdir, fitname);
disp(S)
if ismember(fitname, names)
    dz = T.(['z_best_' fitname]) - T.z_nm;
    fprintf('fitted z vs best-matching z of the same model: median %+.0f nm, spread %.0f nm (robust sd)\n', ...
        median(dz), 1.4826*median(abs(dz - median(dz))));
end
fprintf(['(gap = perfect-model minus observed correlation; best_for_bright_pct = %% of the brighter half ' ...
    'of the molecules this model explains best)\n']);

if o.Plot
    fig = figure('Name', 'psf_check', 'Position', [100 100 1300 420]);
    t = tiledlayout(fig, 1, 3);
    ax = nexttile(t); hold(ax, 'on');
    for k = 1:numel(names)
        n = names{k}; ph = T.(['photons_' n]);
        e = prctile(ph, 0:10:100);
        g = arrayfun(@(i) median(T.(['r_expected_' n])(ph >= e(i) & ph < e(i + 1)) - T.(['r_' n])(ph >= e(i) & ph < e(i + 1))), 1:10);
        plot(ax, (e(1:end-1) + e(2:end))/2, g, 'o-', 'DisplayName', n);
    end
    yline(ax, 0, 'HandleVisibility', 'off'); set(ax, 'XScale', 'log'); xlabel(ax, 'photons'); ylabel(ax, 'gap (perfect - observed)');
    legend(ax, 'Location', 'northwest', 'Interpreter', 'none'); title(ax, 'how much each PSF leaves unexplained');
    ax = nexttile(t);
    if numel(names) >= 2
        d = T.(['r_' names{2}]) - T.(['r_' names{1}]);
        scatter(ax, T.x_px(bright), T.y_px(bright), 6, d(bright), 'filled'); axis(ax, 'ij', 'equal');
        colormap(ax, redblue()); caxis(ax, [-0.05 0.05]); colorbar(ax);
        title(ax, sprintf('r(%s) - r(%s), brighter half', names{2}, names{1}), 'Interpreter', 'none');
    end
    ax = nexttile(t);
    if ismember(fitname, names)
        histogram(ax, T.(['z_best_' fitname]) - T.z_nm, -300:10:300);
        xlabel(ax, 'best-matching z - fitted z (nm)'); title(ax, [fitname ': network vs its own PSF'], 'Interpreter', 'none');
    end
end
end

function n = model_name(d)
[~, n] = fileparts(regexprep(char(d), '[\\/]+$', ''));
n = matlab.lang.makeValidName(n);
end

function delete_if(f)
if isfile(f), delete(f); end
end

function c = redblue()
x = linspace(0, 1, 128)';
c = [[x; ones(128, 1)], [x; flipud(x)], [ones(128, 1); flipud(x)]];
end
