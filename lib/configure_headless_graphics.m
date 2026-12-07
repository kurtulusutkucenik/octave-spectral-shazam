function configure_headless_graphics()
%CONFIGURE_HEADLESS_GRAPHICS Make Octave plotting reliable on CI/headless hosts.
%
%   On a machine without a display server Octave may fall back to the Qt
%   toolkit and fail while creating axes.  Select the non-interactive gnuplot
%   toolkit when no DISPLAY is available, force figures to stay invisible, and
%   use a font family that is present in minimal Ubuntu images.  The helper is
%   intentionally best-effort: a missing optional backend must not stop the
%   numerical verification itself.

  try
    set(0, 'defaultfigurevisible', 'off');
  catch
    % Older Octave builds may not expose this root property.
  end

  headless = isempty(getenv('DISPLAY')) || ...
             strcmpi(getenv('CI'), 'true');
  if headless
    try
      toolkits = available_graphics_toolkits();
      if any(strcmp(toolkits, 'gnuplot'))
        graphics_toolkit('gnuplot');
      end
    catch err
      warning('configure_headless_graphics:toolkit', ...
              'Could not select the gnuplot toolkit: %s', err.message);
    end
  end

  try
    set(0, 'defaultaxesfontname', 'DejaVu Sans');
    set(0, 'defaulttextfontname', 'DejaVu Sans');
  catch
    % Font defaults are optional; the renderer will use its own fallback.
  end
end
