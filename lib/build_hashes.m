function varargout = build_hashes(peaks, cfg)
%BUILD_HASHES Deterministic anchor->target constellation hash generator.
%
%   H = build_hashes(peaks, cfg) accepts the struct returned by
%   extract_peaks (or an Nx2/Nx3 [time_idx freq_idx ...] matrix) and returns:
%       hash         uint32 32-bit hash, [f2 | f1 | dt]
%       anchor_frame 1-based STFT frame index of the anchor
%       anchor_sec   anchor frame start time in seconds
%       f1_idx       anchor frequency bin (1-based)
%       f2_idx       target frequency bin (1-based)
%       f1_q, f2_q   quantised frequency buckets packed into the hash
%       dt           target frame - anchor frame
%       freq_mode    'refined_hz' or 'bin_stride' (matrix-input fallback)
%
%   [hash, anchor_frame] = build_hashes(...) returns the two primary vectors.
%
%   Every anchor is paired with up to cfg.hashes.fan_out target peaks whose
%   frame gap lies in [dt_min, dt_max]. Targets are sampled uniformly across
%   the candidate list (sorted by time then frequency), so the hash set is a
%   deterministic function of the constellation. Peak frequencies come from
%   peaks.freq_refined_hz (quantised at cfg.hashes.freq_quant_hz) when
%   available; otherwise the 1-based FFT-bin index is used instead.

  if nargin < 2 || isempty(cfg), cfg = default_cfg(); end
  if nargout > 3
    error('build_hashes:badArgs', 'At most three outputs are supported.');
  end

  [t_idx, f_idx, f_hz, fs, hop_len, nfft] = unpack_peaks(peaks, cfg);

  freq_bits = round(cfg.hashes.freq_bits);
  dt_bits   = round(cfg.hashes.dt_bits);
  if freq_bits < 1 || dt_bits < 1 || (2*freq_bits + dt_bits) > 32
    error('build_hashes:badCfg', ...
          'Hash layout must satisfy 2*freq_bits + dt_bits <= 32.');
  end
  max_fq = 2^freq_bits - 1;
  max_dt = 2^dt_bits - 1;
  dt_min = max(1, round(cfg.hashes.dt_min));
  dt_max = round(cfg.hashes.dt_max);
  if dt_max < dt_min || dt_max > max_dt
    error('build_hashes:badCfg', ...
          'dt_max must be >= dt_min and <= %d for dt_bits=%d.', ...
          max_dt, dt_bits);
  end
  stride = max(1, round(cfg.hashes.freq_bin_stride));
  quant_hz = cfg.hashes.freq_quant_hz;
  fan_out = max(1, round(cfg.hashes.fan_out));

  % Prefer the parabolically refined frequency (stable under noise) and
  % quantise it to a coarse Hz grid. Fall back to raw FFT-bin quantisation
  % when the caller supplied only index coordinates.
  if ~isempty(f_hz) && isfinite(quant_hz) && quant_hz > 0
    fq_all = floor(f_hz / quant_hz);
    freq_mode = 'refined_hz';
  else
    fq_all = floor((f_idx - 1) / stride);
    quant_hz = 0;
    freq_mode = 'bin_stride';
  end

  if ~isempty(fq_all) && max(fq_all) > max_fq
    error('build_hashes:badCfg', ...
          ['freq_bits=%d cannot represent quantised frequency %d. ' ...
           'Increase freq_bits or freq_quant_hz.'], ...
          freq_bits, max(fq_all));
  end

  n = numel(t_idx);
  cap = n * fan_out;
  hash_buf  = zeros(cap, 1, 'uint32');
  af_buf    = zeros(cap, 1);
  sec_buf   = zeros(cap, 1);
  f1_buf    = zeros(cap, 1);
  f2_buf    = zeros(cap, 1);
  q1_buf    = zeros(cap, 1);
  q2_buf    = zeros(cap, 1);
  dt_buf    = zeros(cap, 1);
  cnt = 0;

  [~, ord] = sortrows([t_idx, f_idx]);
  t_idx  = t_idx(ord);
  f_idx  = f_idx(ord);
  fq_all = fq_all(ord);

  for i = 1:n
    lo = find(t_idx >= t_idx(i) + dt_min, 1, 'first');
    if isempty(lo)
      continue;
    end
    hi = find(t_idx <= t_idx(i) + dt_max, 1, 'last');
    if isempty(hi) || hi < lo
      continue;
    end
    cand = (lo:hi)';
    if cfg.hashes.require_distinct_freq
      cand = cand(fq_all(cand) ~= fq_all(i));
    end
    if isempty(cand)
      continue;
    end
    if numel(cand) > fan_out
      pos  = unique(round(linspace(1, numel(cand), fan_out)));
      cand = cand(pos);
    end

    fq1 = fq_all(i);
    m   = numel(cand);
    rows = cnt + (1:m)';
    fq2 = fq_all(cand);
    dtv = t_idx(cand) - t_idx(i);
    hash_buf(rows) = uint32(fq1) + ...
                     bitshift(uint32(fq2), freq_bits) + ...
                     bitshift(uint32(dtv), 2*freq_bits);
    af_buf(rows)  = t_idx(i);
    sec_buf(rows) = (t_idx(i) - 1) * hop_len / fs;
    f1_buf(rows)  = f_idx(i);
    f2_buf(rows)  = f_idx(cand);
    q1_buf(rows)  = fq1;
    q2_buf(rows)  = fq2;
    dt_buf(rows)  = dtv;
    cnt = cnt + m;
  end

  H = struct();
  H.hash         = hash_buf(1:cnt);
  H.anchor_frame = af_buf(1:cnt);
  H.anchor_sec   = sec_buf(1:cnt);
  H.f1_idx       = f1_buf(1:cnt);
  H.f2_idx       = f2_buf(1:cnt);
  H.f1_q         = q1_buf(1:cnt);
  H.f2_q         = q2_buf(1:cnt);
  H.dt           = dt_buf(1:cnt);
  H.fs           = fs;
  H.hop_len      = hop_len;
  H.nfft         = nfft;
  H.freq_bits    = freq_bits;
  H.dt_bits      = dt_bits;
  H.freq_quant_hz   = quant_hz;
  H.freq_mode       = freq_mode;
  H.freq_bin_stride = stride;

  if nargout <= 1
    varargout{1} = H;
  elseif nargout == 2
    varargout{1} = H.hash;
    varargout{2} = H.anchor_frame;
  else
    varargout{1} = H.hash;
    varargout{2} = H.anchor_frame;
    varargout{3} = H.anchor_sec;
  end
end

% =======================================================================
% Local helpers
% =======================================================================
function [t_idx, f_idx, f_hz, fs, hop_len, nfft] = unpack_peaks(peaks, cfg)
  fs      = cfg.fs;
  hop_len = cfg.stft.hop_len;
  nfft    = max(cfg.stft.nfft, cfg.stft.win_len);
  f_hz    = [];

  if isstruct(peaks)
    if ~isfield(peaks, 'time_idx') || ~isfield(peaks, 'freq_idx')
      error('build_hashes:badPeaks', ...
            'peaks struct must contain time_idx and freq_idx.');
    end
    t_idx = peaks.time_idx(:);
    f_idx = peaks.freq_idx(:);
    if isfield(peaks, 'fs') && ~isempty(peaks.fs)
      fs = peaks.fs;
    end
    if isfield(peaks, 'hop_len') && ~isempty(peaks.hop_len)
      hop_len = peaks.hop_len;
    end
    if isfield(peaks, 'nfft') && ~isempty(peaks.nfft)
      nfft = peaks.nfft;
    end
    if isfield(peaks, 'freq_refined_hz') && ...
       ~isempty(peaks.freq_refined_hz)
      if numel(peaks.freq_refined_hz) ~= numel(f_idx)
        error('build_hashes:badPeaks', ...
              'freq_refined_hz must have one entry per peak.');
      end
      f_hz = peaks.freq_refined_hz(:);
    end
  elseif isnumeric(peaks) && size(peaks, 2) >= 2
    t_idx = peaks(:, 1);
    f_idx = peaks(:, 2);
    t_idx = t_idx(:);
    f_idx = f_idx(:);
  else
    error('build_hashes:badPeaks', ...
          'peaks must be an extract_peaks struct or an Nx3 matrix.');
  end

  if numel(t_idx) ~= numel(f_idx)
    error('build_hashes:badPeaks', ...
          'time_idx and freq_idx must have equal lengths.');
  end
  if any(~isfinite(t_idx)) || any(~isfinite(f_idx))
    error('build_hashes:badPeaks', 'Peak coordinates must be finite.');
  end
  if any(t_idx < 1) || any(f_idx < 1) || ...
     any(t_idx ~= round(t_idx)) || any(f_idx ~= round(f_idx))
    error('build_hashes:badPeaks', ...
          'Peak coordinates must be positive integer indices.');
  end
  if ~isempty(f_hz) && (any(~isfinite(f_hz)) || any(f_hz < 0))
    error('build_hashes:badPeaks', ...
          'Refined peak frequencies must be finite and non-negative.');
  end
  t_idx = double(t_idx);
  f_idx = double(f_idx);
  if isempty(t_idx)
    t_idx = zeros(0, 1);
    f_idx = zeros(0, 1);
    f_hz  = zeros(0, 1);
  end
end

