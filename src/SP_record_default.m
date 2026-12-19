function record =  SP_record_default(nchan, fit_type, varargin)

if nargin < 1
    nchan = 2; % dualview by default
end

record.cullspecs = repmat({cull_defaults(fit_type)}, 1, nchan);
record.dv_transform_fname = '';
record.field_correction_fname = ''; % map of position errors across the camera (apply_field_correction)
record.z_scale_factor = z_scale_default(); % 3D: fitted z -> height in the sample (apply_z_scale; interim value)

% new in version 0.1
if nchan == 1
    record.tform_channel = [];
else
    record.tform_channel = 2;
end

record.driftspecs = [];
record.drift_info = [];
record.cullinds = cell(size(record.cullspecs));
record.fits_fname = 'fits.mat';
record.transformed_fname = '';
record.dilated_fname = 'transformed.mat';
record.culled_fname = '';
record.final_fname = 'final.mat';
record.fit_type = fit_type;

% new in version 0.2
record.grouped_fname = '';
record.res_specs = [];
record.grouping_specs = grouping_default('nm');

record.version = 0.2;

% Process arguments
i = find(strcmp(varargin, 'transform'));
if ~isempty(i)
    record.dv_transform_fname = varargin{i + 1};
    % extra args will go into stormprocess specs
    inds = 1:numel(varargin);
    inds = (inds ~= i & inds ~= i+1);
    SP_args = varargin(inds);
else
    record.dv_transform_fname = '';
    SP_args = varargin;
end

switch fit_type
    case 'gaussianPSF'
        if nchan == 1
            record.SPspecs = default_specs_singleview(SP_args{:});
        elseif nchan == 2
            record.SPspecs = default_specs_dualview(SP_args{:});
        end
    case 'spline'
        record.SPspecs = default_specs_spline([], SP_args{:});
    case 'cnn' % trained network (AutoDS3D), e.g. double helix on the sCMOS camera
        record.SPspecs = default_specs_singleview(SP_args{:});
        [record.SPspecs.fit_method] = deal('cnn');
        record.SPspecs.camera_specs.type = 'scmos';
        record.SPspecs.camera_specs.name = 'ZYLA-4.2P-USB3';
        record.SPspecs.camera_specs.pixel_size = 6.5;
        record.SPspecs.camera_specs.magnification = 60;
        % lab calibration of this camera (make_scmos_calibration, Dec 2026); found
        % on any lab computer via lab_path
        record.SPspecs.camera_specs.calibration_fname = ...
            'L:\Users\Thomas\matlab\microscopy-guis-3060C\zyla42P_scmos_calibration_20261201.mat';
        % lab model (see L:\global mfiles\AutoDS3D\models and its MODEL.md): PSF
        % from 44 beads of the 7 Dec 2026 bead stacks, after the phase plate was
        % adjusted again (make_psf_from_beads); retrained 18 Dec 2026 for
        % emitters up to 50,000 counts (N50k; the 7 Dec model's output capped
        % at 25,000), with square-root labels (19 Dec 2026: ~20x fewer ghost
        % detections next to bright emitters; its score is ~ sqrt(counts))
        [record.SPspecs.cnn_model_dir] = deal('L:\global mfiles\AutoDS3D\models\DH_beads_20261207_D100_blob1_N50k_sqrt');
        % threshold 120 (on its square-root score scale): as many emitters that
        % repeat in the next frame as N50k at 35, on two cells (see its MODEL.md)
        [record.SPspecs.cnn_threshold] = deal(120);
        % its field correction: xy and z biases across the cell AOI, including
        % the ones that grow with z, combined from 11 bead stacks of 6-11 Dec
        % (field_map_from_beads, 'Tilt', 'per_stack'; the median tilt; MinScore 215)
        record.field_correction_fname = ...
            'L:\global mfiles\AutoDS3D\models\DH_beads_20261207_D100_blob1_N50k_sqrt\field_correction_DH_beads_20261207_D100_blob1_N50k_sqrt_combined_minscore215.mat';
end
