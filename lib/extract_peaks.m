function varargout = extract_peaks(x, fs, cfg)
%EXTRACT_PEAKS STFT spectrogram + 2D local-maximum constellation picker.
%
%   peaks = extract_peaks(x, fs, cfg) returns a struct with fields:
%       time_idx, freq_idx, mag_db   (column vectors, contract fields)
%       time_sec, freq_hz            (physical bin-centre coordinates)
%       freq_refined_hz              (parabolic log-magnitude estimate)
%       fs, nfft, win_len, hop_len, n_frames, n_bins
%
%   [time_idx, freq_idx, mag_db] = extract_peaks(x, fs, cfg) returns the
%   three contract vectors directly.
%
%   Peaks are plateau-aware 2D local maxima over a +/- neighborhood_time
%   frame and +/- neighborhood_freq bin window, required to be above a global
%   relative floor and to exceed their strongest neighbour by
%   min_prominence_db. Frequency competition uses local_max_tol_db while
%   frame-to-frame repeats use temporal_tol_db, so stationary tones survive.
%   At most max_per_frame peaks survive per frame, chosen by magnitude.

  if nargin < 3 || isempty(cfg), cfg = default_cfg(); end
  if nargin < 2 || isempty(fs),  fs  = cfg.fs; end
  if nargin > 3
    error('extract_peaks:badArgs', 'At most three outputs are supported.');
  end

  x = x(:);
  if isempty(x)
    error('extract_peaks:emptyInput', 'Input signal must not be empty.');
  end
  if any(~isfinite(x))
    error('extract_peaks:nonFinite', ...
          'Input signal contains NaN or Inf samples.');
  end
  if cfg.stft.remove_dc
    x = x - mean(x);
  end

  [S_db, n_frames, n_bins, nfft] = stft_db(x, cfg);
  [time_idx, freq_idx, mag_db] = pick_peaks(S_db, cfg);
  freq_refined_hz = refine_freqs(S_db, time_idx, freq_idx, fs, nfft);

  if nargout <= 1
    peaks = struct();
    peaks.time_idx = time_idx;
    peaks.freq_idx = freq_idx;
    peaks.mag_db   = mag_db;
    peaks.time_sec = (time_idx - 1) * cfg.stft.hop_len / fs;
    peaks.freq_hz  = (freq_idx - 1) * fs / nfft;
    peaks.freq_refined_hz = freq_refined_hz;
    peaks.fs       = fs;
    peaks.nfft     = nfft;
    peaks.win_len  = cfg.stft.win_len;
    peaks.hop_len  = cfg.stft.hop_len;
    peaks.n_frames = n_frames;
    peaks.n_bins   = n_bins;
    varargout{1} = peaks;
  elseif nargout == 2
    varargout{1} = time_idx;
    varargout{2} = freq_idx;
  else
    varargout{1} = time_idx;
    varargout{2} = freq_idx;
    varargout{3} = mag_db;
  end
end

% =======================================================================
% Local helpers
% =======================================================================
function [S_db, n_frames, n_bins, nfft] = stft_db(x, cfg)
  win_len = cfg.stft.win_len;
  hop_len = cfg.stft.hop_len;
  nfft    = max(cfg.stft.nfft, win_len);

  if win_len < 2 || hop_len < 1
    error('extract_peaks:badCfg', ...
          'stft.win_len must be >= 2 and stft.hop_len >= 1.');
  end

  w = make_window(cfg.stft.window, win_len);
  n = numel(x);
  if n < win_len
    x = [x; zeros(win_len - n, 1)];
    n = win_len;
  end

  n_frames = floor((n - win_len) / hop_len) + 1;
  n_bins   = floor(nfft / 2) + 1;
  S_db     = zeros(n_bins, n_frames);

  for k = 1:n_frames
    idx = (k-1)*hop_len + (1:win_len);
    X = fft(w .* x(idx), nfft);
    S_db(:, k) = 20*log10(abs(X(1:n_bins)) + eps);
  end
end

function w = make_window(spec, win_len)
  if ischar(spec)
    switch lower(spec)
      case {'hann', 'hanning'}
        w = hanning(win_len);
      case {'rect', 'rectangular', 'boxcar', 'none'}
        w = ones(win_len, 1);
      otherwise
        error('extract_peaks:badWindow', 'Unknown window "%s".', spec);
    end
  else
    w = spec(:);
    if numel(w) ~= win_len
      error('extract_peaks:badWindow', ...
            'Explicit window length must equal stft.win_len.');
    end
  end
  w = w(:);
end

function [time_idx, freq_idx, mag_db] = pick_peaks(S_db, cfg)
  [n_bins, n_frames] = size(S_db);
  rt = max(0, round(cfg.peaks.neighborhood_time));
  rf = max(0, round(cfg.peaks.neighborhood_freq));

  is_ge        = true(n_bins, n_frames);
  has_strict   = false(n_bins, n_frames);
  max_neighbor = -Inf(n_bins, n_frames);

  % Compare every cell against each neighbour offset in one vectorised block.
  % A peak may tie neighbours within tolerance (stationary tones repeat
  % almost identically in time) but must improve on at least one neighbour.
  for dt = -rt:rt
    if dt == 0
      tol = cfg.peaks.local_max_tol_db;
    else
      tol = cfg.peaks.temporal_tol_db;
    end
    for df = -rf:rf
      if dt == 0 && df == 0
        continue;
      end
      fa = max(1, 1 - df);
      fb = min(n_bins, n_bins - df);
      ta = max(1, 1 - dt);
      tb = min(n_frames, n_frames - dt);
      if fa > fb || ta > tb
        continue;
      end
      A = S_db(fa:fb, ta:tb);
      B = S_db((fa:fb) + df, (ta:tb) + dt);
      is_ge(fa:fb, ta:tb)      = is_ge(fa:fb, ta:tb) & (A >= B - tol);
      has_strict(fa:fb, ta:tb) = has_strict(fa:fb, ta:tb) | (A > B + tol);
      max_neighbor(fa:fb, ta:tb) = max(max_neighbor(fa:fb, ta:tb), B);
    end
  end

  peak_mask = is_ge & has_strict;
  peak_mask = peak_mask & (S_db >= max(S_db(:)) + cfg.peaks.floor_db);
  prominence = S_db - max_neighbor;
  prominence(~isfinite(prominence)) = Inf;   % isolated bin / zero neighbourhood
  prominence = max(prominence, 0);           % plateau ties have exactly 0
  peak_mask = peak_mask & (prominence >= cfg.peaks.min_prominence_db);

  max_per_frame = max(1, round(cfg.peaks.max_per_frame));
  cap = n_frames * max_per_frame;
  sel_t = zeros(cap, 1);
  sel_f = zeros(cap, 1);
  sel_v = zeros(cap, 1);
  cnt = 0;

  for k = 1:n_frames
    idx = find(peak_mask(:, k));
    if isempty(idx)
      continue;
    end
    vals = S_db(idx, k);
    % Magnitude descending, frequency ascending for deterministic ties.
    M = sortrows([-vals, idx]);
    take = min(max_per_frame, size(M, 1));
    rows = cnt + (1:take)';
    sel_t(rows) = k;
    sel_f(rows) = M(1:take, 2);
    sel_v(rows) = -M(1:take, 1);
    cnt = cnt + take;
  end

  if cnt == 0
    time_idx = zeros(0, 1);
    freq_idx = zeros(0, 1);
    mag_db   = zeros(0, 1);
    return;
  end

  sel_t = sel_t(1:cnt);
  sel_f = sel_f(1:cnt);
  sel_v = sel_v(1:cnt);

  if cfg.peaks.max_total > 0 && cnt > cfg.peaks.max_total
    M = sortrows([-sel_v, sel_t, sel_f]);
    M = M(1:cfg.peaks.max_total, :);
    sel_t = M(:, 2);
    sel_f = M(:, 3);
    sel_v = -M(:, 1);
    cnt   = cfg.peaks.max_total;
  end

  % Final ordering: time ascending, frequency ascending.
  M = sortrows([sel_t(1:cnt), sel_f(1:cnt), sel_v(1:cnt)], [1 2]);
  time_idx = M(:, 1);
  freq_idx = M(:, 2);
  mag_db   = M(:, 3);
end


function f_hz = refine_freqs(S_db, time_idx, freq_idx, fs, nfft)
% Parabolic interpolation of log-magnitude around each peak bin. This keeps
% the estimated frequency stable when noise flips the argmax between two
% nearly equal bins of a tone that falls between FFT bins.
  f = freq_idx(:);
  t = time_idx(:);
  f_hz = (f - 1) * fs / nfft;
  if isempty(f)
    return;
  end

  [n_bins, ~] = size(S_db);
  inner = (f > 1) & (f < n_bins);
  if ~any(inner)
    return;
  end

  idx_c = sub2ind(size(S_db), f(inner), t(inner));
  idx_l = sub2ind(size(S_db), f(inner) - 1, t(inner));
  idx_r = sub2ind(size(S_db), f(inner) + 1, t(inner));

  b = S_db(idx_c);
  a = S_db(idx_l);
  c = S_db(idx_r);
  den = a - 2*b + c;
  delta = zeros(size(b));
  good = abs(den) > 1e-12;
  delta(good) = 0.5 * (a(good) - c(good)) ./ den(good);
  delta = max(-0.5, min(0.5, delta));

  f_hz(inner) = (f(inner) - 1 + delta) * fs / nfft;
end

