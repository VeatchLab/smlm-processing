function out = apply_z_scale(data, record)
% APPLY_Z_SCALE scale z from bead-calibration (stage) units to height in the sample
%    OUT = APPLY_Z_SCALE(DATA, RECORD) multiplies z of every channel of DATA
%    (in nm, after dilate_block and apply_field_correction) that has a z
%    field by RECORD.z_scale_factor (see z_scale_default for why, and for the
%    current lab value). Channels without z are unchanged. A factor of 1, or
%    data without z, returns DATA unchanged (apart from the note below).
%    If RECORD has no z_scale_factor, the lab default (z_scale_default) is
%    used; the geometry step in coriolis_gui stores it in the record first.
%
%    OUT.z_scale records what was done: factor, note, and the channels scaled.
%
%    See also Z_SCALE_DEFAULT, APPLY_FIELD_CORRECTION.
[f0, note] = z_scale_default();
if isfield(record, 'z_scale_factor') && ~isempty(record.z_scale_factor)
    factor = double(record.z_scale_factor);
    if factor ~= f0
        note = sprintf('set in the record (lab default %.3g: %s)', f0, note);
    end
else
    factor = f0;
end
if ~isscalar(factor) || ~isfinite(factor) || factor <= 0
    error('apply_z_scale:factor', 'z_scale_factor must be one positive number (got %s).', mat2str(factor));
end
out = data;
scaled = [];
for c = 1:numel(data.data)
    d = data.data{c};
    if isempty(d) || ~isfield(d, 'z'), continue, end
    if factor ~= 1
        if ~strcmp(data.units, 'nm')
            error('apply_z_scale:units', 'z scaling needs data in nm (after the conversion to nm).');
        end
        for k = 1:numel(d)
            d(k).z = d(k).z*factor;
        end
        out.data{c} = d;
    end
    scaled(end + 1) = c; %#ok<AGROW>
end
out.z_scale = struct('factor', factor, 'note', note, 'channels', scaled);
if ~isempty(scaled)
    fprintf('z scale: z of channel(s) %s multiplied by %.3g (%s)\n', mat2str(scaled), factor, note);
    if isfield(data, 'produced_by'), out.produced_by = [data.produced_by, ', apply_z_scale']; end
end
end
