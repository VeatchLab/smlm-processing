function fig = view_localizations_3d(x, y, z, varargin)
% VIEW_LOCALIZATIONS_3D rotatable 3D view of localizations, coloured by z, brightness by local count
%    FIG = VIEW_LOCALIZATIONS_3D(X, Y, Z) shows the points in a new figure,
%    with equal scales on all axes (camera y downwards, as in the images).
%    Drag to rotate; Ctrl + scroll wheel to zoom; "Save view as PNG...".
%
%    Brightness by count (on by default; checkbox in the window): the
%    localizations are counted in voxels ('VoxelSize'), and each point is
%    darkened by min(1, count / the 90th percentile of the voxel counts), on
%    a black background, as "Brightness by count" of the 2D average map in
%    inspect_STORMdata: sparse regions are dim and dense ones bright (with
%    plain points both look filled). Points in voxels with fewer than
%    'MinCount' localizations are hidden. Counts are made with all points,
%    before the random subset that is drawn ('MaxPoints').
%
%    Options (name, value):
%      'Units'      units of X, Y (default 'nm'; nm are shown in um); Z in nm
%      'Colormap'   colormap name or matrix (default 'parula')
%      'CLim'       colour range for z (default: 1st-99th percentile)
%      'MaxPoints'  at most this many points are drawn, a random subset, so
%                   rotating stays smooth (default 200000)
%      'Title'      title text
%      'BrightnessByCount'  true (default) or false
%      'VoxelSize'  [xy z] (xy in the units of X, Y; z in nm); default [30 60] nm
%      'MinCount'   default 1
%      'MarkerSize' point size (default 4; also a box in the window)
%
%    Used by inspect_STORMdata ("View in 3D...", with the pixel size and min.
%    count of its average map). Based on Yuhan's cnn_3d_viewer (2026).

p = inputParser;
p.addParameter('Units', 'nm');
p.addParameter('Colormap', 'parula');
p.addParameter('CLim', []);
p.addParameter('MaxPoints', 2e5);
p.addParameter('Title', '');
p.addParameter('BrightnessByCount', true);
p.addParameter('VoxelSize', []);
p.addParameter('MinCount', 1);
p.addParameter('MarkerSize', 4);
p.parse(varargin{:});
o = p.Results;

x = double(x(:)); y = double(y(:)); z = double(z(:));
ok = isfinite(x) & isfinite(y) & isfinite(z);
x = x(ok); y = y(ok); z = z(ok);
if isempty(x)
    error('view_localizations_3d:empty', 'No localizations with finite x, y and z.');
end
n = numel(x);
vox = o.VoxelSize;
if isempty(vox)
    vox = [30 60];
    if ~strcmp(o.Units, 'nm'), vox(1) = 0.25; end % (px)
end
mincount = max(1, round(o.MinCount));
% a fixed random order: the drawn subset is the first points of it that pass
% the min. count
order = randperm(n)';
clim = o.CLim;
if isempty(clim) || ~(clim(2) > clim(1))
    s = sort(z);
    clim = s(max(1, round([0.01 0.99]*numel(s))))';
    if ~(clim(2) > clim(1)), clim = clim + [-1 1]; end
end
cmap = o.Colormap;
if ischar(cmap) || isstring(cmap), cmap = feval(char(cmap), 256); end
fac = 1; u = o.Units;
if strcmp(o.Units, 'nm')
    fac = 1e-3; u = [char(181) 'm'];
end

fig = figure('Name', ['3D view' title_suffix(o.Title)], 'NumberTitle', 'off', 'Color', 'w', ...
    'Tag', 'view_localizations_3d');
ax = axes(fig, 'Units', 'normalized', 'Position', [0.1 0.22 0.7 0.68]);
msize = o.MarkerSize;
if ~(isscalar(msize) && msize > 0), msize = 4; end
h = scatter3(ax, NaN, NaN, NaN, msize, [0 0 0], '.');
xlabel(ax, ['x (' u ')']); ylabel(ax, ['y (' u ')']); zlabel(ax, ['z (' u ')']);
colormap(ax, cmap); caxis(ax, clim);
cb = colorbar(ax); cb.Label.String = sprintf('z (%s)', o.Units);
grid(ax, 'on');

% controls
mk = @(style, str, pos, varargin) uicontrol(fig, 'Style', style, 'String', str, ...
    'Units', 'normalized', 'Position', pos, varargin{:});
c.bright = mk('checkbox', 'Brightness by count', [0.02 0.08 0.25 0.05], 'Value', o.BrightnessByCount, ...
    'Tooltip', ['Darken points with few localizations around them (full strength at the 90th ' ...
    'percentile of the voxel counts)'], 'Callback', @(~, ~) refresh(false));
c.t1 = mk('text', 'voxel x, y', [0.27 0.075 0.1 0.045], 'HorizontalAlignment', 'right');
c.vxy = mk('edit', num2str(vox(1)), [0.375 0.08 0.07 0.05], ...
    'Tooltip', sprintf('voxel size in x and y (%s)', o.Units), 'Callback', @(~, ~) refresh(true));
c.t2 = mk('text', 'z', [0.45 0.075 0.03 0.045], 'HorizontalAlignment', 'right');
c.vz = mk('edit', num2str(vox(2)), [0.485 0.08 0.07 0.05], 'Tooltip', 'voxel size in z (nm)', ...
    'Callback', @(~, ~) refresh(true));
c.t3 = mk('text', 'min. count', [0.56 0.075 0.11 0.045], 'HorizontalAlignment', 'right');
c.minc = mk('edit', num2str(mincount), [0.675 0.08 0.06 0.05], ...
    'Tooltip', 'Points in voxels with fewer localizations than this are hidden', ...
    'Callback', @(~, ~) refresh(false));
c.hint = mk('text', 'Drag to rotate  |  Ctrl + scroll wheel to zoom', [0.02 0.015 0.38 0.045], ...
    'HorizontalAlignment', 'left');
c.t4 = mk('text', 'point size', [0.40 0.015 0.1 0.045], 'HorizontalAlignment', 'right');
c.ms = mk('edit', num2str(msize), [0.505 0.02 0.06 0.05], 'Tooltip', 'size of the points (default 4)', ...
    'Callback', @(~, ~) set_marker_size());
c.save = mk('pushbutton', 'Save view as PNG...', [0.6 0.012 0.25 0.055], 'Callback', @(~, ~) save_view());

counts = []; g = []; nv = [];
refresh(true);
axis(ax, 'tight'); axis(ax, 'vis3d'); daspect(ax, [1 1 1]); ax.YDir = 'reverse';
view(ax, [-32 28]);

% drag to rotate and Ctrl + wheel to zoom (MATLAB's rotate mode would take
% over the scroll wheel)
disableDefaultInteractivity(ax);
ax.ButtonDownFcn = @start_drag;
h.ButtonDownFcn = @start_drag;
fig.WindowScrollWheelFcn = @(src, evt) wheel_zoom(src.CurrentModifier, evt.VerticalScrollCount);

    function refresh(recount)
        % voxel counts (all points), then the drawn subset and its colours
        v = [str2double(c.vxy.String), str2double(c.vz.String)];
        if ~all(v > 0), v = vox; end
        vox = v; c.vxy.String = num2str(vox(1)); c.vz.String = num2str(vox(2));
        m = round(str2double(c.minc.String));
        if ~(m >= 1), m = mincount; end
        mincount = m; c.minc.String = num2str(mincount);
        if recount || isempty(counts)
            [~, ~, g] = unique([floor(x/vox(1)), floor(y/vox(1)), floor(z/vox(2))], 'rows');
            nv = accumarray(g, 1);              % localizations per voxel
            counts = nv(g);                     % ... for each point
        end
        keep = order(counts(order) >= mincount);
        nkeep = numel(keep);
        if nkeep > o.MaxPoints, keep = keep(1:o.MaxPoints); end
        bright = logical(c.bright.Value);
        k = size(cmap, 1);
        idx = min(max(round((z(keep) - clim(1))/(clim(2) - clim(1))*(k - 1)) + 1, 1), k);
        rgb = cmap(idx, :);
        if bright && ~isempty(keep)
            vc = sort(nv(nv >= mincount));      % counts of the voxels shown
            cref = vc(max(1, ceil(0.9*numel(vc))));
            rgb = rgb.*min(1, counts(keep)/cref);
        end
        if isempty(keep)
            set(h, 'XData', NaN, 'YData', NaN, 'ZData', NaN, 'CData', [0 0 0]);
        else
            set(h, 'XData', x(keep)*fac, 'YData', y(keep)*fac, 'ZData', z(keep)*fac, 'CData', rgb);
        end
        theme(bright);
        if numel(keep) < nkeep
            t = sprintf('%d of %d localizations shown (random subset)', numel(keep), nkeep);
        else
            t = sprintf('%d localizations shown', nkeep);
        end
        if nkeep < n, t = sprintf('%s; %d in voxels with < %d hidden', t, n - nkeep, mincount); end
        t = {t};
        if bright, t{end + 1} = sprintf('brightness by count (voxels %g x %g x %g)', vox(1), vox(1), vox(2)); end
        if ~isempty(o.Title), t = [{o.Title}, t]; end
        title(ax, t, 'Interpreter', 'none');
    end

    function theme(dark)
        if dark
            fg = [0.9 0.9 0.9]; bgc = [0 0 0];
        else
            fg = [0.15 0.15 0.15]; bgc = [1 1 1];
        end
        fig.Color = bgc; ax.Color = bgc;
        set(ax, 'XColor', fg, 'YColor', fg, 'ZColor', fg, 'GridColor', fg);
        ax.Title.Color = fg; cb.Color = fg;
        set([c.bright, c.t1, c.t2, c.t3, c.t4, c.hint], 'BackgroundColor', bgc, 'ForegroundColor', fg);
    end

    function set_marker_size()
        v = str2double(c.ms.String);
        if ~(v > 0), v = msize; end
        msize = min(v, 500);
        c.ms.String = num2str(msize);
        h.SizeData = msize;
    end

    function wheel_zoom(mods, steps)
        if any(strcmpi(mods, 'control')) && isfinite(steps) && steps ~= 0
            ax.CameraViewAngle = max(0.01, min(150, ax.CameraViewAngle*1.18^max(-12, min(12, steps))));
        end
    end

    function start_drag(~, ~)
        if ~strcmp(fig.SelectionType, 'normal'), return, end
        origin = fig.CurrentPoint; v0 = ax.View;
        fig.WindowButtonMotionFcn = @drag;
        fig.WindowButtonUpFcn = @(~, ~) set(fig, 'WindowButtonMotionFcn', [], 'WindowButtonUpFcn', []);
        function drag(~, ~)
            d = fig.CurrentPoint - origin;
            a = ax.CameraViewAngle;
            view(ax, v0(1) - 0.4*d(1), max(-89.9, min(89.9, v0(2) - 0.4*d(2))));
            ax.CameraViewAngle = a;
        end
    end

    function save_view()
        [f, d] = uiputfile('*.png', 'Save 3D view', '3d_view.png');
        if isequal(f, 0), return, end
        exportgraphics(ax, fullfile(d, f), 'Resolution', 220, 'BackgroundColor', fig.Color);
    end
end

function s = title_suffix(t)
if isempty(t), s = ''; else, s = [' | ' t]; end
end
