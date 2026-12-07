function [x, info] = synth_device(profile, duration_sec, cfg, opts)
%SYNTH_DEVICE Deterministic synthetic acoustic side-channel generator.
%
%   [x, info] = synth_device(profile, duration_sec, cfg, opts)
%
%   profile      : 'fan_coil_A' | 'mech_key_enter' | 'mic_floor_B'
%                  or a struct with the same fields as the built-in profiles.
%   duration_sec : clip length in seconds ([] -> cfg.synth.duration_sec).
%   cfg          : config struct from default_cfg ([] -> default_cfg()).
%   opts         : optional struct with fields:
%                    snr_db     target AWGN SNR in dB (Inf -> clean)
%                    seed       RNG seed (integer)
%                    hum        true/false include 50/100/150 Hz ENF hum
%                    hum_hz     nominal grid frequency override (e.g. 60)
%                    transients true/false include keystroke/mechanical clicks
%
%   x    : n_samples x 1 double column vector, unit-RMS device signal plus
%          optional AWGN at the requested SNR.
%   info : generation metadata (profile, fs, seed, snr_db, event times, ...).
%
%   The generator is fully deterministic: identical inputs and seed always
%   produce bit-identical output.

  if nargin < 4 || isempty(opts),          opts = struct(); end
  if nargin < 3 || isempty(cfg),           cfg = default_cfg(); end
  if nargin < 2 || isempty(duration_sec),  duration_sec = cfg.synth.duration_sec; end
  if nargin < 1 || isempty(profile),       profile = cfg.synth.profiles{1}; end

  fs = cfg.fs;
  n  = max(1, round(duration_sec * fs));
  t  = (0:n-1)' / fs;

  P        = resolve_profile(profile);
  snr_db   = opt_get(opts, 'snr_db',     cfg.synth.snr_db);
  seed     = opt_get(opts, 'seed',       cfg.synth.seed);
  use_hum  = opt_get(opts, 'hum',        true);
  hum_hz   = opt_get(opts, 'hum_hz',     cfg.synth.hum.nominal_hz);
  use_clk  = opt_get(opts, 'transients', true);
  if ~isnumeric(hum_hz) || ~isscalar(hum_hz) || ~isfinite(hum_hz) || hum_hz <= 0
    error('synth_device:badHumHz', 'hum_hz must be a positive finite scalar.');
  end

  % One RNG stream drives transient scheduling, click gains and AWGN.
  rng(seed);

  x = zeros(n, 1);

  % ---- Stationary harmonic/comber tones -------------------------------
  for k = 1:numel(P.tones_hz)
    x = x + P.tones_amp(k) * sin(2*pi*P.tones_hz(k)*t + P.tones_phase(k));
  end

  % ---- Electrical network hum (50/100/150 Hz) -------------------------
  if use_hum && cfg.synth.hum.enabled
    for k = 1:numel(cfg.synth.hum.harmonics)
      fk = hum_hz * cfg.synth.hum.harmonics(k);
      x  = x + (cfg.synth.hum.amp * P.hum_scale / k) * ...
               sin(2*pi*fk*t + 0.35*k);
    end
  end

  % ---- Transient clicks (keystrokes / mechanical events) --------------
  event_sec = zeros(0, 1);
  if use_clk && P.click_rate > 0
    [event_sec, x] = add_clicks(x, P, fs, duration_sec, n);
  end

  % Normalise the device signal to unit RMS before applying AWGN.
  p0 = mean(x.^2);
  if p0 > 0
    x = x / sqrt(p0);
  end

  % ---- Additive white Gaussian noise ----------------------------------
  if isfinite(snr_db)
    p_sig = mean(x.^2);
    w = randn(n, 1);
    p_w = mean(w.^2);
    if p_sig > 0 && p_w > 0
      w = w * sqrt(p_sig / (p_w * 10^(snr_db/10)));
    end
    x = x + w;
  end

  info = struct();
  info.profile       = P.name;
  info.fs            = fs;
  info.n_samples     = n;
  info.duration_sec  = n / fs;
  info.snr_db        = snr_db;
  info.seed          = seed;
  info.hum_enabled   = use_hum && cfg.synth.hum.enabled;
  info.hum_nominal_hz = hum_hz;
  info.hum_hz        = hum_hz * cfg.synth.hum.harmonics;
  info.transients_on = use_clk && P.click_rate > 0;
  info.event_sec     = event_sec;
end

% =======================================================================
% Local helpers
% =======================================================================
function [events, x] = add_clicks(x, P, fs, duration_sec, n)
  events = zeros(0, 1);
  if P.click_amp <= 0 || isempty(P.click_freq_hz)
    return;
  end

  % Deterministic Poisson-like event schedule (exponential inter-arrivals).
  tcur = 0.03 + 0.02 * rand();
  while tcur < duration_sec - 0.03
    events(end+1, 1) = tcur; %#ok<AGROW>
    tcur = tcur - log(max(rand(), eps)) / P.click_rate;
  end
  if isempty(events)
    return;
  end

  L  = max(1, round(P.click_len_sec * fs));
  tt = (0:L-1)' / fs;
  env = exp(-tt / P.click_decay_sec);

  ratios = P.click_amp_ratio;
  if isempty(ratios)
    ratios = ones(numel(P.click_freq_hz), 1);
  end
  ratios = ratios(:);

  burst = zeros(L, 1);
  for r = 1:numel(P.click_freq_hz)
    burst = burst + ratios(r) * sin(2*pi*P.click_freq_hz(r)*tt);
  end
  burst = env .* burst;

  for e = 1:numel(events)
    s0 = round(events(e) * fs) + 1;
    if s0 > n
      break;
    end
    Luse = min(L, n - s0 + 1);
    gain = 0.65 + 0.70 * rand();
    x(s0:s0+Luse-1) = x(s0:s0+Luse-1) + ...
        P.click_amp * gain * burst(1:Luse);
  end
end

function P = resolve_profile(profile)
  if ischar(profile)
    profiles = builtin_profiles();
    if ~isfield(profiles, profile)
      error('synth_device:unknownProfile', ...
            'Unknown synthetic profile "%s". Known: %s', ...
            profile, strjoin(fieldnames(profiles)', ', '));
    end
    P = profiles.(profile);
    return;
  end

  if ~isstruct(profile)
    error('synth_device:badProfile', ...
          'profile must be a built-in name or a struct.');
  end

  P = profile;
  defaults = struct( ...
    'name', 'custom', ...
    'tones_hz', zeros(0,1), ...
    'tones_amp', zeros(0,1), ...
    'tones_phase', zeros(0,1), ...
    'click_rate', 0, ...
    'click_amp', 0, ...
    'click_freq_hz', zeros(0,1), ...
    'click_amp_ratio', zeros(0,1), ...
    'click_decay_sec', 0.015, ...
    'click_len_sec', 0.08, ...
    'hum_scale', 1.0);
  names = fieldnames(defaults);
  for k = 1:numel(names)
    if ~isfield(P, names{k})
      P.(names{k}) = defaults.(names{k});
    end
  end
  P = validate_profile(P);
end

function v = opt_get(opts, name, default)
  if isstruct(opts) && isfield(opts, name) && ~isempty(opts.(name))
    v = opts.(name);
  else
    v = default;
  end
end


function P = builtin_profiles()
  P.fan_coil_A = validate_profile(struct( ...
    'name', 'fan_coil_A', ...
    'tones_hz', [125 250 375 500 625 750 875 1000], ...
    'tones_amp', [1.00 0.62 0.45 0.32 0.22 0.16 0.11 0.08], ...
    'tones_phase', [0.00 0.45 1.10 2.05 0.75 1.65 2.60 0.30], ...
    'click_rate', 0, ...
    'click_amp', 0, ...
    'click_freq_hz', zeros(0,1), ...
    'click_amp_ratio', zeros(0,1), ...
    'click_decay_sec', 0.015, ...
    'click_len_sec', 0.08, ...
    'hum_scale', 0.35));

  P.mech_key_enter = validate_profile(struct( ...
    'name', 'mech_key_enter', ...
    'tones_hz', [240 480 960], ...
    'tones_amp', [0.05 0.04 0.03], ...
    'tones_phase', [0.20 1.30 2.20], ...
    'click_rate', 7, ...
    'click_amp', 0.90, ...
    'click_freq_hz', [1250 2300 3500 4600], ...
    'click_amp_ratio', [1.00 0.65 0.40 0.25], ...
    'click_decay_sec', 0.012, ...
    'click_len_sec', 0.07, ...
    'hum_scale', 0.20));

  P.mic_floor_B = validate_profile(struct( ...
    'name', 'mic_floor_B', ...
    'tones_hz', [180 300 420 660 1020 1500 2340 3180], ...
    'tones_amp', [0.70 0.50 0.38 0.26 0.18 0.13 0.09 0.06], ...
    'tones_phase', [0.10 0.90 1.70 2.40 0.50 1.20 2.90 0.80], ...
    'click_rate', 1.2, ...
    'click_amp', 0.12, ...
    'click_freq_hz', [900 1800 2700], ...
    'click_amp_ratio', [1.00 0.60 0.35], ...
    'click_decay_sec', 0.030, ...
    'click_len_sec', 0.12, ...
    'hum_scale', 0.70));
end

function P = validate_profile(P)
  P.tones_hz    = P.tones_hz(:);
  P.tones_amp   = P.tones_amp(:);
  P.tones_phase = P.tones_phase(:);
  P.click_freq_hz   = P.click_freq_hz(:);
  P.click_amp_ratio = P.click_amp_ratio(:);

  if numel(P.tones_amp) ~= numel(P.tones_hz) || ...
     numel(P.tones_phase) ~= numel(P.tones_hz)
    error('synth_device:badProfile', ...
          'tones_hz, tones_amp and tones_phase must have equal lengths.');
  end
  if numel(P.tones_hz) > 0 && any(P.tones_hz <= 0)
    error('synth_device:badProfile', 'Tone frequencies must be positive.');
  end
  if P.click_rate < 0 || P.click_amp < 0
    error('synth_device:badProfile', ...
          'click_rate and click_amp must be non-negative.');
  end
  if P.click_decay_sec <= 0 || P.click_len_sec <= 0
    error('synth_device:badProfile', ...
          'click_decay_sec and click_len_sec must be positive.');
  end
end

