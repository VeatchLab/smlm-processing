function [factor, note] = z_scale_default()
% Z_SCALE_DEFAULT the lab's factor from fitted z (bead-on-glass calibration) to height in the sample
%    [FACTOR, NOTE] = Z_SCALE_DEFAULT() returns the factor that the geometry
%    step (apply_z_scale) multiplies z by, and a note saying where it comes from.
%
%    Why: 3D calibrations (double-helix models, astigmatic splines) are made
%    by moving the stage through beads on the coverslip, so fitted z is in
%    units of stage movement. Molecules sit in water (n = 1.33) above the
%    glass (oil immersion, n = 1.518): the focus moves through the water less
%    than the stage moves, so a molecule at height h looks like a bead
%    defocused by more than h, and z distances come out too large. True
%    height ~ FACTOR x fitted z, with FACTOR < 1. Only z is affected (the
%    lateral magnification does not depend on the sample's index).
%
%    INTERIM VALUE (Dec 2026): 0.71 is the simplest calculation: NA 1.49,
%    oil 1.518, water 1.33, scalar pupil model as in AutoDS3D; for each
%    height h, the focus shift whose pupil field
%    best matches an emitter at height h in water, with every pupil angle
%    weighted equally and no supercritical-angle light; the result is 0.71
%    for 0-500 nm (580 and 670 nm emission). Real emitters weight the angles
%    differently, so the true factor is probably between 0.70 and 0.80 (the
%    paraxial value n_water/n_oil = 0.876 is known to be too high at this NA).
%    It is waiting on a measurement (e.g. bilayer-coated silica spheres of
%    known radius, in water on the coverslip). When that is done, change
%    FACTOR and NOTE here.
%
%    Order matters: the field correction (apply_field_correction) is in
%    stage units of z and is applied first; then this factor; then culling,
%    drift correction and grouping (their z settings in nm then act on the
%    scaled z).
%
%    See also APPLY_Z_SCALE.
factor = 0.71;
note = ['interim (Dec 2026): refractive-index scaling of z, simplest calculation ' ...
    '(NA 1.49 oil into water, uniform pupil weighting, no supercritical light); ' ...
    'likely 0.70-0.80; to be replaced by a measurement'];
end
