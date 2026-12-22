function specs = mfa_specs_default(specs)
% MFA_SPECS_DEFAULT add default multi-emitter fitting settings to STORMprocess specs
%    SPECS = MFA_SPECS_DEFAULT(SPECS) adds any of the following fields that are
%    missing (to every channel of SPECS). Existing values are kept. They are
%    used when specs.fit_method = 'multiemitter' (see FITPSF_GPUMFA):
%
%      mfa_nmax     maximum number of emitters fitted in one region (1-5)    5
%      mfa_pvalue   p-value an extra emitter must beat (nested likelihood
%                   ratio test)                                              1e-6
%      mfa_minI     minimum intensity of an emitter (calibrated photons)     30
%      mfa_minsep   minimum separation of two emitters (pixels)              0.5
%      mfa_thresh   detection threshold, in units of the background noise
%                   of the filtered image                                    5
%      mfa_iters    Newton iterations per fit                                50
%      mfa_check_width  stop after the first movie if PSFwidth does not match
%                   the measured width (see PSF_WIDTH_FROM_FITS)             true
%      mfa_width_range  allowed PSFwidth / measured width. A too-wide fixed
%                   width merges close molecules; a narrower one costs
%                   little (simulations), hence the asymmetric range         [0.8 1.1]
%
%      mfa_bg       background model of each region: 'median' (the movie's
%                   median image, held fixed, plus one fitted flat offset;
%                   removes dim structure that is present in every frame)
%                   or 'flat' (one fitted value; the only model before
%                   12/2026, so specs saved before then get 'median' when
%                   they are fitted again)                                   'median'
%
%    The fixed PSF width (specs.PSFwidth) and region radius (specs.r_centroid,
%    region = 2*r_centroid+1 pixels square) are shared with the other methods.

defaults = struct('mfa_nmax', 5, 'mfa_pvalue', 1e-6, 'mfa_minI', 30, ...
    'mfa_minsep', 0.5, 'mfa_thresh', 5, 'mfa_iters', 50, ...
    'mfa_check_width', true, 'mfa_width_range', [0.8 1.1], 'mfa_bg', 'median');
f = fieldnames(defaults);
for k = 1:numel(f)
    if ~isfield(specs, f{k})
        [specs.(f{k})] = deal(defaults.(f{k}));
    else
        for i = 1:numel(specs)
            if isempty(specs(i).(f{k}))
                specs(i).(f{k}) = defaults.(f{k});
            end
        end
    end
end
