function tformdata = apply_transform(indata, tform, maxval)
if nargin<3
    maxval = 1e5;
end

orig_state = warning; % getting original warning options for this user
% An LWM transform (tform_maker_gui) cannot be evaluated beyond the reach of
% its control points (beads): MATLAB warns, once per frame, and returns huge
% values there, which are dropped below (maxval) and counted in the "lost"
% line. So only that warning is turned off here (all others still show).
warning('off', 'images:inv_lwm:cannotEvaluateTransfAtSomeOutputLocations');

tformdata = indata;

dumped = 0; total = 0;

for i=1:size(indata,1)
    for j=1:size(indata,2)
        % call helper function, below
        [tformdata(i,j),n,d] = apply_tform_once(indata(i,j),tform,maxval);
        dumped = dumped + d; total = total + n; % update totals
    end
end

disp('Channel Registration Complete')
disp(['lost ' num2str(dumped) ' of ' num2str(total)...
    ' localizations (' num2str(100*double(dumped)/double(total), 2) '%: outside the area the transform covers).'])

warning(orig_state); % reset warnings


% Helper function that transforms one struct worth of data
function [out,n,lost] = apply_tform_once(indata,tform,maxval)
x = indata.x; y = indata.y;

n = numel(x);

keep = ~isnan(x+y); % check transformed data are good

% %%%%%%%%%%%%%%%%%%%%%% do the transform %%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
if ~isempty(tform)
    [y,x] = tforminv(tform,y(keep),x(keep)); % note x and y are reversed in the tform!!
end

keep = (max(x,y) < maxval); % check transformed data are good
lost = n - sum(keep);

out = structfun(@(q) q(keep), indata, 'UniformOutput', false);
out.x = x(keep); out.y = y(keep);
