function res = enf_forensics(x, fs, cfg)
%ENF_FORENSICS Electrical Network Frequency tracking and splice forensics.
%
%   res = enf_forensics(x, fs, cfg)
%   res = enf_forensics(x, cfg)
%
%   x    : mono audio column vector.
%   fs   : sampling rate in Hz (defaults to cfg.fs when cfg is supplied).
%   cfg  : configuration struct from default_cfg().
%
%   The detector extracts the narrow-band ENF signature around the Turkish /
%   European nominal grid frequency (50 Hz) together with its 100/150 Hz
%   harmonics.  The processing chain is:
%
%       1. ideal zero-phase FFT band-pass around f0 +/- cfg.enf.band_hz,
%       2. decimation by cfg.enf.decimate (safe after the narrow band-pass),
%       3. overlapping Hann-windowed zoom FFTs with four-fold zero padding,
%       4. parabolic interpolation of the peak magnitude for a sub-bin
%          instantaneous frequency estimate.
%
%   In addition to the frequency contour, the complex ENF demodulator gives
%   an unwrapped phase contour.  A cut-and-paste edit produces a discontinuity
%   in that phase (and usually a short frequency excursion), which is flagged
%   by robust phase/frequency jump tests.  A recording with no 50 Hz signature
%   (silence / synthetic device only) or with a 60 Hz US grid signature is
%   rejected before any splice decision is made.
%
%   Result fields (at least):
%       grid_valid         logical
%       reason             'ok' | 'missing_enf' | 'grid_60hz_detected' | ...
%       grid_hz            detected grid frequency (NaN when invalid)
%       time_sec           frame-centre timestamps for the contour [s]
%       enf_hz_trace       instantaneous ENF frequency [Hz]
%       phase_rad_trace    unwrapped ENF phase [rad]
%       trace_amplitude    relative zoom-FFT peak magnitude
%       tampered           logical splice/tamper decision
%       splice_sec         estimated splice time [s] (NaN if none)
%       harmonic_traces    cell array of 50/100/150 Hz trace structs
%
%   The function is deterministic and uses only built-in Octave functions
%   (no octave-signal / statistics package is required).
%
%   Run tests with: make test

  if nargin < 1 || isempty(x)
    error('enf_forensics:badSignal', 'x must be a non-empty numeric vector.');
  end
  if nargin < 3 || isempty(cfg)
    cfg = default_cfg();
  end
  if nargin >= 2 && isstruct(fs)
    cfg = fs;
    fs  = cfg.fs;
  elseif nargin < 2 || isempty(fs)
    fs = cfg.fs;
  end

  if ~isnumeric(x) || ~isvector(x)
    error('enf_forensics:badSignal', 'x must be a numeric vector.');
  end
  x = x(:);
  if ~all(isfinite(x))
    error('enf_forensics:badSignal', 'x must contain only finite samples.');
  end
  if ~isnumeric(fs) || ~isscalar(fs) || ~isfinite(fs) || fs <= 0
    error('enf_forensics:badFs', 'fs must be a positive finite scalar.');
  end
  if ~isstruct(cfg)
    error('enf_forensics:badCfg', 'cfg must be a struct.');
  end
  cfg = local_cfg(cfg);

  n     = numel(x);
  rms_x = sqrt(mean(x.^2));
  f0    = cfg.enf.nominal_hz;
  alt_hz = 60;

  if n < 2 || rms_x <= cfg.enf.silence_rms
    res = base_result(fs, cfg, n, rms_x);
    res.reason = 'missing_enf';
    return;
  end
  if f0 + cfg.enf.band_hz >= fs/2
    error('enf_forensics:badFs', ...
          'Sampling rate is too low for the requested ENF band.');
  end

  % ---- Grid signature: 50 Hz (EU/TR) versus 60 Hz (US) -----------------
  % Use both a whole-file DFT and a local-frame estimate.  A cut-and-paste
  % splice can make two halves cancel in the full DFT when they contain
  % opposite ENF phases; the local estimate still sees the live grid in each
  % half and prevents a false "missing ENF" verdict.
  a_nom  = max(tone_amplitude(x, fs, f0), ...
               local_tone_amplitude(x, fs, f0));
  a_alt  = max(tone_amplitude(x, fs, alt_hz), ...
               local_tone_amplitude(x, fs, alt_hz));
  a_harm = zeros(numel(cfg.enf.harmonics_hz), 1);
  for k = 1:numel(cfg.enf.harmonics_hz)
    a_harm(k) = max(tone_amplitude(x, fs, cfg.enf.harmonics_hz(k)), ...
                    local_tone_amplitude(x, fs, cfg.enf.harmonics_hz(k)));
  end

  min_amp = cfg.enf.min_grid_amplitude_rel * max(rms_x, eps);
  res = base_result(fs, cfg, n, rms_x);
  res.grid_amp_50 = a_nom;
  res.grid_amp_60 = a_alt;
  res.harmonic_amplitudes = a_harm;

  if a_nom >= min_amp && a_nom >= cfg.enf.grid_mismatch_ratio * a_alt
    res.grid_valid = true;
    res.grid_hz    = f0;
    res.reason     = 'ok';
  elseif a_alt >= min_amp && a_alt > a_nom
    res.grid_valid = false;
    res.grid_hz    = alt_hz;
    res.reason     = 'grid_60hz_detected';
    res.grid_confidence = a_alt / max(a_nom + a_alt, eps);
    return;
  elseif a_nom >= min_amp && a_nom > a_alt
    % A weak 60 Hz component may coexist with a dominant 50 Hz component.
    res.grid_valid = true;
    res.grid_hz    = f0;
    res.reason     = 'ok';
  elseif any(a_harm(2:end) >= min_amp)
    res.grid_valid = false;
    res.reason     = 'missing_enf_fundamental';
    return;
  else
    res.grid_valid = false;
    res.reason     = 'missing_enf';
    return;
  end
  res.grid_confidence = a_nom / max(a_nom + a_alt, eps);

  % ---- Fundamental ENF contour -----------------------------------------
  trace = extract_trace(x, fs, cfg, f0);
  if isempty(trace.time_sec)
    res.grid_valid = false;
    res.reason     = 'signal_too_short';
    return;
  end
  res.time_sec        = trace.time_sec;
  res.enf_hz_trace    = trace.enf_hz_trace;
  res.phase_rad_trace = trace.phase_rad_trace;
  res.trace_amplitude = trace.amplitude;

  % ---- Harmonic contours (100/150 Hz when present) ---------------------
  harm_cell = cell(0, 1);
  for k = 1:numel(cfg.enf.harmonics_hz)
    hz = cfg.enf.harmonics_hz(k);
    if hz <= 0 || hz + cfg.enf.band_hz >= fs/2
      continue;
    end
    if abs(hz - f0) < eps
      htr = trace;
    else
      htr = extract_trace(x, fs, cfg, hz);
    end
    if isempty(htr.time_sec)
      continue;
    end
    item = struct();
    item.hz              = hz;
    item.time_sec        = htr.time_sec;
    item.enf_hz_trace    = htr.enf_hz_trace;
    item.phase_rad_trace = htr.phase_rad_trace;
    item.amplitude       = htr.amplitude;
    harm_cell{end+1, 1} = item; %#ok<AGROW>
  end
  res.harmonic_traces = harm_cell;

  % ---- Splice / tamper detection ---------------------------------------
  [tampered, splice_sec, jump_stats] = detect_splice(res, cfg, x, fs);
  res.tampered        = tampered;
  res.splice_sec      = splice_sec;
  res.splice_score    = jump_stats.score;
  res.splice_jump_hz  = jump_stats.jump_hz;
  res.splice_jump_rad = jump_stats.jump_rad;
  res.splice_frame    = jump_stats.frame;
end


% =======================================================================
% Local helpers
% =======================================================================
function cfg = local_cfg(cfg)
  if ~isfield(cfg, 'fs') || isempty(cfg.fs), cfg.fs = 44100; end
  if ~isfield(cfg, 'enf') || ~isstruct(cfg.enf), cfg.enf = struct(); end

  defaults = struct( ...
    'nominal_hz', 50, ...
    'harmonics_hz', [50 100 150], ...
    'band_hz', 1.0, ...
    'decimate', 10, ...
    'trace_win_sec', 0.45, ...
    'trace_hop_sec', 0.10, ...
    'fft_pad_factor', 4, ...
    'min_grid_amplitude_rel', 1e-3, ...
    'grid_mismatch_ratio', 2.0, ...
    'grid_candidates_hz', [50 60], ...
    'silence_rms', 1e-12, ...
    'splice_jump_hz', 0.05, ...
    'splice_phase_rad', 0.35, ...
    'splice_mad_sigma', 3.0, ...
    'splice_score_min', 1.0);

  names = fieldnames(defaults);
  for k = 1:numel(names)
    if ~isfield(cfg.enf, names{k}) || isempty(cfg.enf.(names{k}))
      cfg.enf.(names{k}) = defaults.(names{k});
    end
  end

  cfg.enf.harmonics_hz = cfg.enf.harmonics_hz(:)';
  cfg.enf.grid_candidates_hz = cfg.enf.grid_candidates_hz(:)';
  if cfg.enf.nominal_hz <= 0 || cfg.enf.band_hz <= 0
    error('enf_forensics:badCfg', ...
          'nominal_hz and band_hz must be positive.');
  end
  if cfg.enf.decimate < 1 || cfg.enf.decimate ~= round(cfg.enf.decimate)
    error('enf_forensics:badCfg', 'decimate must be a positive integer.');
  end
  if cfg.enf.trace_win_sec <= 0 || cfg.enf.trace_hop_sec <= 0
    error('enf_forensics:badCfg', ...
          'trace_win_sec and trace_hop_sec must be positive.');
  end
  if cfg.enf.fft_pad_factor < 1
    error('enf_forensics:badCfg', 'fft_pad_factor must be >= 1.');
  end
  if cfg.enf.min_grid_amplitude_rel <= 0 || ...
     cfg.enf.grid_mismatch_ratio <= 0
    error('enf_forensics:badCfg', ...
          'grid amplitude thresholds must be positive.');
  end
end

function res = base_result(fs, cfg, n, rms_x)
  res = struct();
  res.fs                = fs;
  res.n_samples         = n;
  res.rms               = rms_x;
  res.nominal_hz        = cfg.enf.nominal_hz;
  res.grid_candidates_hz = cfg.enf.grid_candidates_hz;
  res.grid_hz           = NaN;
  res.grid_valid        = false;
  res.grid_confidence   = 0;
  res.reason            = 'missing_enf';
  res.grid_amp_50       = 0;
  res.grid_amp_60       = 0;
  res.harmonic_amplitudes = zeros(numel(cfg.enf.harmonics_hz), 1);
  res.harmonic_hz       = cfg.enf.harmonics_hz;
  res.time_sec          = zeros(0, 1);
  res.enf_hz_trace      = zeros(0, 1);
  res.phase_rad_trace   = zeros(0, 1);
  res.trace_amplitude   = zeros(0, 1);
  res.harmonic_traces   = cell(0, 1);
  res.tampered          = false;
  res.splice_sec        = NaN;
  res.splice_score      = 0;
  res.splice_jump_hz    = 0;
  res.splice_jump_rad   = 0;
  res.splice_frame      = NaN;
end

function amp = tone_amplitude(x, fs, frequency)
  x = x(:);
  n = numel(x);
  if n < 2 || frequency <= 0 || frequency >= fs/2
    amp = 0;
    return;
  end
  w = hanning(n);
  if sum(w) <= 0
    w = ones(n, 1);
  end
  t = (0:n-1)' / fs;
  amp = 2 * abs(sum(w .* x .* exp(-1j*2*pi*frequency*t))) / sum(w);
end

function amp = local_tone_amplitude(x, fs, frequency)
  % Median short-time amplitude.  This is intentionally robust to a phase
  % reversal between two spliced halves, which can cancel in a whole-file DFT.
  x = x(:);
  n = numel(x);
  amp_global = tone_amplitude(x, fs, frequency);
  if n < 8 || frequency <= 0 || frequency >= fs/2
    amp = amp_global;
    return;
  end

  wlen = min(round(0.5 * fs), n);
  if wlen < 8
    amp = amp_global;
    return;
  end
  hop = max(1, round(wlen / 2));
  nf  = floor((n - wlen) / hop) + 1;
  if nf < 1
    amp = amp_global;
    return;
  end

  w = hanning(wlen);
  tloc = (0:wlen-1)' / fs;
  vals = zeros(nf, 1);
  for k = 1:nf
    s0 = (k - 1) * hop + 1;
    seg = x(s0:s0+wlen-1);
    vals(k) = 2 * abs(sum(w .* seg .* exp(-1j*2*pi*frequency*tloc))) / sum(w);
  end
  amp = max(amp_global, median(vals));
end

function y = fft_bandpass(x, fs, lo, hi)
  x = x(:);
  n = numel(x);
  if n < 2 || lo <= 0 || hi <= lo || hi >= fs/2
    y = zeros(n, 1);
    return;
  end
  X = fft(x);
  f = (0:n-1)' * fs / n;
  mask = (f >= lo & f <= hi) | (f >= fs-hi & f <= fs-lo);
  X(~mask) = 0;
  y = real(ifft(X));
  y = y(:);
end


function trace = extract_trace(x, fs, cfg, f0)
  trace = struct();
  trace.time_sec        = zeros(0, 1);
  trace.enf_hz_trace    = zeros(0, 1);
  trace.phase_rad_trace = zeros(0, 1);
  trace.amplitude       = zeros(0, 1);

  band = cfg.enf.band_hz;
  lo   = f0 - band;
  hi   = f0 + band;
  if lo <= 0 || hi >= fs/2
    return;
  end

  % Stage 1: narrow zero-phase FFT band-pass around the chosen harmonic.
  y = fft_bandpass(x, fs, lo, hi);
  if max(abs(y)) <= 0
    return;
  end

  % Stage 2: decimate after the anti-alias-safe narrow band-pass.
  D   = cfg.enf.decimate;
  xd  = y(1:D:end);
  fsd = fs / D;
  if numel(xd) < 2
    return;
  end

  wlen = max(8, round(cfg.enf.trace_win_sec * fsd));
  wlen = min(wlen, numel(xd));
  hop  = max(1, round(cfg.enf.trace_hop_sec * fsd));
  if wlen < 8
    return;
  end
  nf = floor((numel(xd) - wlen) / hop) + 1;
  if nf < 1
    return;
  end

  nfft = 2^nextpow2(max(1024, round(wlen * cfg.enf.fft_pad_factor)));
  w    = hanning(wlen);
  fax  = (0:nfft/2)' * fsd / nfft;
  sel  = find(fax >= lo & fax <= hi);
  if isempty(sel)
    sel = [max(1, round(lo/fsd*nfft)), ...
           min(nfft/2+1, round(hi/fsd*nfft))];
  end

  fhat = zeros(nf, 1);
  amp  = zeros(nf, 1);
  ph   = zeros(nf, 1);
  tt   = zeros(nf, 1);
  tloc = (0:wlen-1)' / fsd;
  demod = exp(-1j*2*pi*f0*tloc);

  for k = 1:nf
    s0  = (k - 1) * hop + 1;
    seg = xd(s0:s0+wlen-1);

    % Zoom FFT of the narrow-band stream.  The peak is refined with a
    % parabolic fit to the log magnitude, giving sub-bin frequency accuracy.
    Xs = fft(w .* seg, nfft);
    m  = abs(Xs(1:nfft/2+1));
    [~, ii] = max(m(sel));
    im = sel(ii);
    delta = 0;
    if im > 1 && im < numel(m)
      a = log(m(im-1) + eps);
      b = log(m(im)   + eps);
      c = log(m(im+1) + eps);
      den = a - 2*b + c;
      if abs(den) > eps
        delta = 0.5 * (a - c) / den;
        delta = max(-0.5, min(0.5, delta));
      end
    end
    fhat(k) = (im - 1 + delta) * fsd / nfft;
    fhat(k) = max(lo, min(hi, fhat(k)));
    amp(k)  = m(im);

    % Complex demodulation at the nominal frequency.  Averaging the
    % complex baseband over the window suppresses AWGN while preserving an
    % abrupt phase discontinuity introduced by a splice.
    z    = sum(seg .* w .* demod);
    ph(k) = angle(z);
    tt(k) = (s0 - 1 + (wlen - 1)/2) / fsd;
  end

  ph = unwrap(ph);
  trace.time_sec        = tt;
  trace.enf_hz_trace    = fhat;
  trace.phase_rad_trace = ph;
  trace.amplitude       = amp;
  trace.band_hz         = band;
  trace.decimate        = D;
  trace.decimated_fs_hz = fsd;
  trace.window_sec      = wlen / fsd;
  trace.hop_sec         = hop / fsd;
end

function [tampered, splice_sec, stats] = detect_splice(res, cfg, x, fs)
  fh = res.enf_hz_trace(:);
  ph = res.phase_rad_trace(:);
  tt = res.time_sec(:);
  t_center = tt;                  % window-centre timestamps of the ENF trace
  n  = numel(fh);

  stats = struct('score', 0, 'jump_hz', 0, 'jump_rad', 0, 'frame', NaN);
  tampered   = false;
  splice_sec = NaN;
  if n < 3
    return;
  end

  df = diff(fh);
  dp = diff(ph);

  % Robust MAD thresholds adapt to the quiet jitter of a continuous
  % recording; the configured hard limits prevent a noiseless clean trace
  % from being declared tampered merely because its MAD is zero.
  th_f = max(cfg.enf.splice_jump_hz, ...
             cfg.enf.splice_mad_sigma * robust_sigma(df));
  th_p = max(cfg.enf.splice_phase_rad, ...
             cfg.enf.splice_mad_sigma * robust_sigma(dp));

  score_f = abs(df) / max(th_f, eps);
  score_p = abs(dp) / max(th_p, eps);
  score   = max(score_f, score_p);
  [best, ibest] = max(score);

  if isfinite(best) && best >= cfg.enf.splice_score_min
    tampered = true;
    % The jump is observed between frame ibest and ibest+1.  The later
    % frame centre is only a coarse estimate: the analysis window is 450 ms
    % wide, so the actual edit can lie up to about half a window away.
    frame_idx  = min(ibest + 1, n);
    coarse_sec = t_center(frame_idx);
    splice_sec = refine_splice_time(x, fs, cfg, coarse_sec);
    stats.score     = best;
    % Report the strongest frequency and phase jumps anywhere in the
    % contour, not only at the score-maximising phase boundary.
    stats.jump_hz   = max(abs(df));
    stats.jump_rad  = max(abs(dp));
    stats.frame     = frame_idx;
  end
end


function t_est = refine_splice_time(x, fs, cfg, t_center)
%REFINE_SPLICE_TIME Locate the edit with adjacent-window phase comparison.
%
% The long zoom-FFT trace is deliberately smooth and has a wide temporal
% support.  Once a splice has been detected, a short (150 ms) pair of
% adjacent Hann windows is placed on either side of candidate boundary
% times.  Both windows are demodulated with the same absolute 50 Hz
% reference, so their complex phases coincide for a continuous ENF tone and
% differ by the splice phase step at the true edit.  Searching around the
% coarse window-centre estimate recovers the boundary to a few hundredths of
% a second without changing the robust detector itself.

  t_est = t_center;
  x = x(:);
  n = numel(x);
  if ~isfinite(t_center) || n < 64
    return;
  end

  f0 = cfg.enf.nominal_hz;
  if f0 <= 0 || f0 >= fs/2
    return;
  end

  % Positive-frequency analytic signal removes the negative-frequency image
  % that otherwise makes short complex-demodulation phases ambiguous.
  X = fft(x);
  f = (0:n-1)' * fs / n;
  X(f > fs/2) = 0;
  xa = 2 * ifft(X);

  wlen = max(8, round(0.15 * fs));
  wlen = min(wlen, floor(n / 3));
  if wlen < 8
    return;
  end
  w = hanning(wlen);

  % The coarse estimate can be off by roughly one long analysis window.
  radius = max(0.75, 2.5 * cfg.enf.trace_win_sec);
  step   = max(1, round(0.01 * fs));
  lo = max(wlen + 1, round((t_center - radius) * fs));
  hi = min(n - wlen, round((t_center + radius) * fs));
  if hi <= lo
    return;
  end

  candidates = lo:step:hi;
  scores = zeros(numel(candidates), 1);
  for k = 1:numel(candidates)
    s = candidates(k);
    aL = (s - wlen + 1):s;
    aR = (s + 1):(s + wlen);
    zL = sum(xa(aL) .* w .* ...
             exp(-1j*2*pi*f0*((aL(:) - s) / fs)));
    zR = sum(xa(aR) .* w .* ...
             exp(-1j*2*pi*f0*((aR(:) - s) / fs)));
    if abs(zL) > 0 && abs(zR) > 0
      scores(k) = abs(angle(zR * conj(zL)));
    end
  end

  [best, ibest] = max(scores);
  % A continuous 50 Hz tone gives a near-zero phase difference.  Keep the
  % coarse centre when noise has not produced a convincing local step.
  if isfinite(best) && best >= 0.20
    t_est = (candidates(ibest) - 1) / fs;
  end
end

function s = robust_sigma(v)
  v = v(:);
  if isempty(v)
    s = 0;
    return;
  end
  s = 1.4826 * median(abs(v - median(v)));
  if ~isfinite(s)
    s = 0;
  end
end

