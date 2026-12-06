function L = cnn_fit_images(I, model_dir, gain, varargin)
% CNN_FIT_IMAGES localize beads in single images of any size with an AutoDS3D model (in tiles)
%    L = CNN_FIT_IMAGES(I, MODEL_DIR, GAIN) fits the images I (rows x columns
%    x n, calibrated: photo-electrons) with the AutoDS3D model in MODEL_DIR,
%    for bead calibration images (cnn_fit_movie is for movies: its
%    background, the per-pixel minimum over frames, would remove the beads).
%    The model expects camera counts minus background, so each image is
%    multiplied by GAIN (the calibration's median gain) and a smooth
%    background (median filter of a 1/8 size image) is subtracted.
%    The image is cut into tiles ('Tile' px, default 512, overlapping by
%    'Overlap', default 64; a 2048 x 2048 frame does not fit in a small GPU),
%    and each localization is kept from the tile where it is furthest from
%    the tile edge.
%
%    Options: 'Tile', 'Overlap', 'Threshold' (decoder threshold, default 40),
%    'Region' ([row1 row2 col1 col2]: only tiles covering it).
%
%    L: table with image, x_px, y_px (1-based pixels of I: x = column),
%    z_nm (the model's z), score, edge_px.
%
%    Bead images are much brighter than the training range of the lab
%    models (5000-25000 photons): scale I down (e.g. by 0.3) or the network
%    finds extra spots around each bead.
%
%    See also CNN_FIT_MOVIE, FIELD_MAP_FROM_BEADS.
p = inputParser;
p.addParameter('Tile', 512);
p.addParameter('Overlap', 64);
p.addParameter('Threshold', 40);
p.addParameter('Region', []);
p.parse(varargin{:});
o = p.Results;
[h, w, n] = size(I);
T = o.Tile; st = T - o.Overlap;
reg = o.Region; if isempty(reg), reg = [1 h 1 w]; end
r0 = tile_starts(reg(1), reg(2), T, st, h);
c0 = tile_starts(reg(3), reg(4), T, st, w);
nt = numel(r0)*numel(c0);
X = zeros(T, T, n*nt, 'single');
meta = zeros(n*nt, 3);
k = 0;
for i = 1:n
    a = double(I(:, :, i))*gain;
    bg = imresize(medfilt2(imresize(a, 1/8, 'box'), [9 9], 'symmetric'), [h w], 'bilinear');
    a = a - bg;
    for rr = r0
        for cc = c0
            k = k + 1;
            X(:, :, k) = a(rr:rr + T - 1, cc:cc + T - 1);
            meta(k, :) = [i, rr, cc];
        end
    end
end
setup = cnn_setup();
if isempty(setup.python) || isempty(setup.autods3d_dir)
    error('cnn_fit_images:setup', 'Python and AutoDS3D are not set up on this computer (see cnn_setup).');
end
tmp = [tempname, '_cnnimg'];
cleanup = onCleanup(@() delete_files({[tmp, '.bin'], [tmp, '.json'], [tmp, '.csv']}));
fid = fopen([tmp, '.bin'], 'w'); fwrite(fid, permute(X, [2 1 3]), 'single'); fclose(fid);
clear X
req = struct('autods3d_dir', lab_path(setup.autods3d_dir), 'model_dir', lab_path(model_dir), ...
    'input', [tmp, '.bin'], 'shape', [n*nt T T], 'output', [tmp, '.csv'], ...
    'threshold', o.Threshold, 'device', setup.device, 'pixel_nm', 6500/60);
fid = fopen([tmp, '.json'], 'w'); fwrite(fid, jsonencode(req), 'char'); fclose(fid);
script = fullfile(fileparts(mfilename('fullpath')), 'cnn_fit.py');
cmd = sprintf('"%s" -s -E -B -W ignore::SyntaxWarning "%s" "%s"', lab_path(setup.python), script, [tmp, '.json']);
for attempt = 1:2 % the Python step occasionally dies while starting (GPU/memory); try again once
    status = system(cmd, '-echo');
    if status == 0 && isfile([tmp, '.csv'])
        break
    end
    if attempt == 1
        fprintf(2, '\ncnn_fit_images: the Python step stopped (exit code %d); trying again\n', status);
        pause(5);
    else
        error('cnn_fit_images:python', 'cnn_fit_images: the Python step failed twice (exit code %d; see above).', status);
    end
end
R = readmatrix([tmp, '.csv']);
vars = {'image', 'x_px', 'y_px', 'z_nm', 'score', 'edge_px'};
if isempty(R)
    L = array2table(zeros(0, 6), 'VariableNames', vars);
    return
end
img = meta(R(:, 1), 1); rr = meta(R(:, 1), 2); cc = meta(R(:, 1), 3);
x = R(:, 2) + cc - 1; y = R(:, 3) + rr - 1;
de = min([R(:, 2) - 1, T - R(:, 2), R(:, 3) - 1, T - R(:, 3)], [], 2);
% the same spot found in two overlapping tiles: keep the one furthest from its tile edge
keep = true(size(x));
for i = unique(img)'
    u = find(img == i);
    D = pdist2([x(u) y(u)], [x(u) y(u)]);
    for a = 1:numel(u)
        dup = find(D(a, :) < 3 & (1:numel(u)) ~= a);
        if any(de(u(dup)) > de(u(a)) | (de(u(dup)) == de(u(a)) & dup' < a))
            keep(u(a)) = false;
        end
    end
end
L = table(img(keep), x(keep), y(keep), R(keep, 4), R(keep, 5), de(keep), 'VariableNames', vars);
end

function s = tile_starts(a, b, T, st, n)
s = max(1, a):st:max(1, b - T + 1);
if isempty(s) || s(end) + T - 1 < min(b, n), s(end + 1) = min(n, b) - T + 1; end
s = unique(max(1, min(s, n - T + 1)));
end

function delete_files(files)
for k = 1:numel(files)
    if isfile(files{k}), delete(files{k}); end
end
end
