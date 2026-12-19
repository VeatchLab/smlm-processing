function cfg = accept_training_psf(name, varargin)
% ACCEPT_TRAINING_PSF move a checked training PSF to the training inputs and write its config
%    CFG = ACCEPT_TRAINING_PSF(NAME) takes the PSF that BUILD_TRAINING_PSF
%    made in TRAINING\staging\NAME and
%      - copies it to TRAINING\inputs\NAME (where the training reads it),
%      - writes the training config TRAINING\train_NAME_D100_blob1_N50k_sqrt.json
%        (the lab settings: D = 100, blob_sigma 1.0, blob_r 3; emitters of
%        5,000-50,000 counts, blob_maxv 2000 and square-root labels,
%        label_power 0.5, since Dec 2026: fewer ghost detections, see
%        models\DH_beads_20261207_D100_blob1_N50k_sqrt\MODEL.md; the most
%        similar existing model as 'previous_model', for comparison),
%      - prints the sbatch line for Great Lakes.
%    It refuses a PSF whose verdict was NOT ENOUGH DATA (unless 'Force',
%    true) and an existing inputs\NAME or config (unless 'Overwrite', true).
%    CFG is the config (Great Lakes paths); CFG.file is where it was written.
%
%    Options: 'TrainingDir' (default AutoDS3D\training\lab), 'Force',
%    'Overwrite', 'Settings' (struct of training settings, default
%    struct('D', 100, 'blob_sigma', 1.0, 'blob_r', 3, 'Nsig_range', [5000 50000],
%    'blob_maxv', 2000, 'label_power', 0.5)), 'Suffix' (model name = NAME +
%    Suffix, default '_D100_blob1_N50k_sqrt').
%
%    See also BUILD_TRAINING_PSF, CHECK_BEAD_STACK.

p = inputParser;
p.addParameter('TrainingDir', '');
p.addParameter('Force', false);
p.addParameter('Overwrite', false);
p.addParameter('Settings', struct('D', 100, 'blob_sigma', 1.0, 'blob_r', 3, ...
    'Nsig_range', [5000 50000], 'blob_maxv', 2000, 'label_power', 0.5));
p.addParameter('Suffix', '_D100_blob1_N50k_sqrt');
p.parse(varargin{:});
o = p.Results;
setup = cnn_setup();
autods = char(lab_path(setup.autods3d_dir));
tdir = o.TrainingDir;
if isempty(tdir), tdir = fullfile(autods, 'training', 'lab'); end
stage = fullfile(tdir, 'staging', name);
f = fullfile(stage, 'training_psf.mat');
if ~isfile(f)
    error('accept_training_psf:none', 'No %s: run build_training_psf first.', f);
end
s = load(f, 'B'); B = s.B;
if strcmp(B.verdict, 'NOT ENOUGH DATA') && ~o.Force
    error('accept_training_psf:verdict', ['build_training_psf said NOT ENOUGH DATA for %s (%d exposures per plane, ' ...
        '%d beads). Take more bead stacks, or pass ''Force'', true.'], name, B.n_exposures, B.n_beads);
end
if strcmp(B.verdict, 'KEEP MODEL')
    [~, m] = fileparts(B.model);
    fprintf('accept_training_psf: note: build_training_psf found that %s still fits these beads.\n', m);
end
need = {'training_bead_mean.tif', 'bead_centered_410frames.tif', 'training_labels.csv'};
for k = 1:numel(need)
    if ~isfile(fullfile(stage, need{k})), error('accept_training_psf:files', 'Missing %s in %s.', need{k}, stage); end
end
inputs = fullfile(tdir, 'inputs', name);
model = [name o.Suffix];
cfgfile = fullfile(tdir, ['train_' model '.json']);
if (isfolder(inputs) || isfile(cfgfile)) && ~o.Overwrite
    error('accept_training_psf:exists', '%s or %s already exists (pass ''Overwrite'', true to replace it).', inputs, cfgfile);
end
if ~isfolder(inputs), mkdir(inputs); end
L = dir(stage); L = L(~[L.isdir]);
for k = 1:numel(L)
    copyfile(fullfile(stage, L(k).name), fullfile(inputs, L(k).name));
end
fprintf('accept_training_psf: copied %d files to %s\n', numel(L), inputs);

gl = @to_greatlakes;
cfg = struct('autods3d_dir', gl(autods), ...
    'bead_tif', gl(fullfile(inputs, 'training_bead_mean.tif')), ...
    'exposure_tif', gl(fullfile(inputs, 'bead_centered_410frames.tif')), ...
    'labels_csv', gl(fullfile(inputs, 'training_labels.csv')), ...
    'output_dir', gl(fullfile(tdir, 'runs', model)));
if ~isempty(B.model), cfg.previous_model = gl(B.model); end
cfg.settings = o.Settings;
fid = fopen(cfgfile, 'w');
fwrite(fid, jsonencode(cfg, 'PrettyPrint', true), 'char');
fclose(fid);
cfg.file = cfgfile;
fprintf('  wrote %s\n', cfgfile);
fprintf(['\nOn Great Lakes (login node), cd to the folder where you want the log (train-<jobid>.log), then:\n\n' ...
    '  sbatch "%s" "%s"\n\n'], gl(fullfile(tdir, 'train_greatlakes.sbatch')), gl(cfgfile));
fprintf(['Check it with: squeue -u $USER. The model ends up in %s/<time>/training_results/;\n' ...
    'then copy it to models\\%s, make its field map (field_map_from_beads) and write MODEL.md (see %s).\n'], ...
    gl(fullfile(tdir, 'runs', model)), model, fullfile(tdir, 'README.md'));
end

function q = to_greatlakes(p)
% a path on L: (the lab's Turbo storage) as seen on Great Lakes
q = strrep(char(p), '\', '/');
if numel(q) >= 3 && strcmpi(q(1:3), 'L:/')
    q = ['/nfs/turbo/lsa-sveatch/group/' q(4:end)];
end
end
