function test_all()
%TEST_ALL Deterministic Phase 1 regression suite.
%
%   Run with:
%       octave --no-gui --quiet --eval "addpath('config','lib','tests'); test_all()"
%   or simply:
%       make test
%
%   Exits with a non-zero status (uncaught error) if any test fails.

  here = fileparts(mfilename('fullpath'));
  root = fileparts(here);
  addpath(fullfile(root, 'config'));
  addpath(fullfile(root, 'lib'));
  addpath(fullfile(root, 'tests'));

  tests = { ...
    @test_config, ...
    @test_synth_profile_determinism, ...
    @test_synth_awgn_snr, ...
    @test_extract_peaks_contract, ...
    @test_extract_peaks_spectral_accuracy, ...
    @test_build_hashes_contract, ...
    @test_noise_invariance_15db, ...
    @test_hash_separability, ...
    @test_short_signal_edge_case, ...
    @test_invalid_inputs };
  names = { ...
    'config/default_cfg', ...
    'synth_device profile determinism', ...
    'synth_device AWGN SNR accuracy', ...
    'extract_peaks contract + determinism', ...
    'extract_peaks spectral accuracy', ...
    'build_hashes contract + determinism', ...
    'noise invariance at 15 dB SNR', ...
    'hash separability across profiles', ...
    'short-signal edge case', ...
    'invalid-input error handling' };

  fprintf('\n=== octave-spectral-shazam :: Phase 1 tests ===\n');
  npass = 0;
  nfail = 0;
  for k = 1:numel(tests)
    t0 = tic();
    try
      tests{k}();
      dt = toc(t0);
      fprintf('[PASS] %-42s (%.3f s)\n', names{k}, dt);
      npass = npass + 1;
    catch err
      dt = toc(t0);
      fprintf('[FAIL] %-42s (%.3f s)\n', names{k}, dt);
      fprintf('       %s\n', err.message);
      nfail = nfail + 1;
    end
  end
  fprintf('------------------------------------------------\n');
  fprintf('%d passed, %d failed\n', npass, nfail);
  if nfail > 0
    error('test_all:failed', '%d Phase 1 test(s) failed.', nfail);
  end
  fprintf('ALL PHASE 1 TESTS PASSED\n');
end

% =======================================================================
% Tests
% =======================================================================
function test_config()
  cfg = default_cfg();
  assert_true(isstruct(cfg), 'default_cfg must return a struct');
  assert_true(cfg.fs == 44100, 'unexpected sampling rate');
  assert_true(cfg.stft.win_len > 1 && cfg.stft.hop_len >= 1, ...
              'invalid STFT geometry');
  assert_true(cfg.stft.hop_len <= cfg.stft.win_len, ...
              'hop must not exceed window length');
  assert_true(cfg.stft.nfft >= cfg.stft.win_len, ...
              'nfft must be >= win_len');
  assert_true(cfg.peaks.max_per_frame >= 1, 'max_per_frame must be >= 1');
  assert_true(cfg.peaks.floor_db < 0, 'floor_db must be negative');
  assert_true(cfg.peaks.temporal_tol_db >= cfg.peaks.local_max_tol_db, ...
              'temporal tolerance must be at least the frequency tolerance');
  assert_true(cfg.hashes.freq_quant_hz > 0, ...
              'freq_quant_hz must be positive');
  assert_true(cfg.hashes.dt_min >= 1, 'dt_min must be >= 1');
  assert_true(cfg.hashes.dt_max > cfg.hashes.dt_min, ...
              'dt_max must exceed dt_min');
  assert_true(2*cfg.hashes.freq_bits + cfg.hashes.dt_bits <= 32, ...
              'hash layout exceeds 32 bits');
  assert_true(cfg.hashes.dt_max <= 2^cfg.hashes.dt_bits - 1, ...
              'dt_bits cannot represent dt_max');
  assert_true(cfg.enf.nominal_hz == 50, 'ENF nominal must be 50 Hz');
  assert_true(numel(cfg.synth.profiles) == 3, ...
              'expected three built-in synthetic profiles');
end

function test_synth_profile_determinism()
  cfg = default_cfg();
  opts = struct('snr_db', Inf, 'seed', 31415);
  for k = 1:numel(cfg.synth.profiles)
    pname = cfg.synth.profiles{k};
    [x1, i1] = synth_device(pname, 2.0, cfg, opts);
    [x2, i2] = synth_device(pname, 2.0, cfg, opts);

    assert_true(iscolumn(x1), 'synth output must be a column vector');
    assert_true(numel(x1) == round(2.0*cfg.fs), 'wrong sample count');
    assert_true(all(isfinite(x1)), 'synth output contains non-finite values');
    assert_true(isequal(x1, x2), ...
                sprintf('non-deterministic output for %s', pname));
    assert_true(isequal(i1.event_sec, i2.event_sec), ...
                sprintf('non-deterministic events for %s', pname));
    assert_true(i1.fs == cfg.fs && strcmp(i1.profile, pname), ...
                'bad synth metadata');
  end

  opts2 = opts;
  opts2.seed = 27182;
  [xa] = synth_device('mech_key_enter', 2.0, cfg, opts);
  [xb] = synth_device('mech_key_enter', 2.0, cfg, opts2);
  assert_true(max(abs(xa - xb)) > 0, ...
              'different seeds must change transient scheduling');
end

function test_synth_awgn_snr()
  cfg = default_cfg();
  clean = struct('snr_db', Inf, 'seed', 4242);
  noisy = struct('snr_db', 15, 'seed', 4242);
  [xc] = synth_device('fan_coil_A', 3.0, cfg, clean);
  [xn] = synth_device('fan_coil_A', 3.0, cfg, noisy);

  w = xn - xc;
  measured = 10*log10(mean(xc.^2) / mean(w.^2));
  assert_true(abs(measured - 15) < 0.1, ...
              sprintf('AWGN SNR mismatch: measured %.3f dB', measured));
  assert_true(abs(mean(xc.^2) - 1) < 1e-9, ...
              'clean signal must be unit RMS');
end

function test_extract_peaks_contract()
  cfg = default_cfg();
  [x] = synth_device('fan_coil_A', 3.0, cfg, ...
                     struct('snr_db', 20, 'seed', 7));

  p  = extract_peaks(x, cfg.fs, cfg);
  [t, f, m] = extract_peaks(x, cfg.fs, cfg);
  assert_true(isstruct(p), 'peaks output must be a struct');
  assert_true(isfield(p, 'time_idx') && isfield(p, 'freq_idx') && ...
              isfield(p, 'mag_db'), 'peaks struct missing contract fields');
  assert_true(isfield(p, 'freq_refined_hz') && ...
              numel(p.freq_refined_hz) == numel(p.freq_idx), ...
              'peaks struct missing refined frequencies');
  assert_true(all(isfinite(p.freq_refined_hz) & p.freq_refined_hz >= 0), ...
              'refined frequencies must be finite and non-negative');
  assert_true(isequal(p.time_idx, t) && isequal(p.freq_idx, f) && ...
              isequal(p.mag_db, m), 'struct and multi-output mismatch');

  assert_true(numel(t) > 0, 'no peaks detected');
  assert_true(iscolumn(t) && iscolumn(f) && iscolumn(m), ...
              'peak vectors must be columns');
  assert_true(all(t >= 1 & t <= p.n_frames), 'time_idx out of range');
  assert_true(all(f >= 1 & f <= p.n_bins), 'freq_idx out of range');
  assert_true(all(isfinite(m)), 'non-finite peak magnitude');
  assert_true(all(diff(t) >= 0), 'peaks must be time-ordered');

  counts = accumarray(t, 1, [p.n_frames, 1]);
  assert_true(all(counts <= cfg.peaks.max_per_frame), ...
              'per-frame peak cap violated');

  expect_sec = (t - 1) * cfg.stft.hop_len / cfg.fs;
  expect_hz  = (f - 1) * cfg.fs / p.nfft;
  assert_true(max(abs(p.time_sec - expect_sec)) < 1e-12, ...
              'time_sec coordinate mismatch');
  assert_true(max(abs(p.freq_hz - expect_hz)) < 1e-9, ...
              'freq_hz coordinate mismatch');

  p2 = extract_peaks(x, cfg.fs, cfg);
  assert_true(isequal(p.time_idx, p2.time_idx) && ...
              isequal(p.freq_idx, p2.freq_idx) && ...
              isequal(p.mag_db, p2.mag_db), ...
              'extract_peaks is not deterministic');
end

function test_extract_peaks_spectral_accuracy()
  cfg = default_cfg();
  clean = struct('snr_db', Inf, 'seed', 99, 'hum', false, 'transients', false);
  [x] = synth_device('fan_coil_A', 2.0, cfg, clean);
  p = extract_peaks(x, cfg.fs, cfg);

  % First frame is stationary: the strongest five fan tones must appear.
  first = p.time_idx == 1;
  assert_true(any(first), 'no peaks in first STFT frame');
  fhz = p.freq_hz(first);
  fref = p.freq_refined_hz(first);
  expected_hz = [125 250 375 500 625];
  bin_hz = cfg.fs / p.nfft;
  for k = 1:numel(expected_hz)
    nearest = min(abs(fhz - expected_hz(k)));
    assert_true(nearest <= 1.5*bin_hz, ...
                sprintf('tone %.1f Hz not resolved (err %.2f Hz)', ...
                        expected_hz(k), nearest));
    nearest_ref = min(abs(fref - expected_hz(k)));
    assert_true(nearest_ref <= 1.0*bin_hz, ...
                sprintf('refined tone %.1f Hz inaccurate (err %.2f Hz)', ...
                        expected_hz(k), nearest_ref));
  end
end

function test_build_hashes_contract()
  cfg = default_cfg();
  [x] = synth_device('fan_coil_A', 3.0, cfg, ...
                     struct('snr_db', 15, 'seed', 11));
  p = extract_peaks(x, cfg.fs, cfg);
  H = build_hashes(p, cfg);

  assert_true(isstruct(H), 'hash output must be a struct');
  assert_true(isa(H.hash, 'uint32'), 'hashes must be uint32');
  assert_true(iscolumn(H.hash) && iscolumn(H.anchor_frame), ...
              'hash vectors must be columns');
  assert_true(numel(H.hash) > 0, 'no hashes generated');
  assert_true(numel(unique(double(H.hash))) > 1, ...
              'hash set is degenerate');
  assert_true(all(H.dt >= cfg.hashes.dt_min & ...
                  H.dt <= cfg.hashes.dt_max), 'dt outside fan-out window');
  assert_true(all(H.anchor_frame >= 1 & ...
                  H.anchor_frame <= p.n_frames), 'anchor frame out of range');
  assert_true(all(H.f1_idx >= 1 & H.f1_idx <= p.n_bins), ...
              'f1_idx out of range');
  assert_true(all(H.f2_idx >= 1 & H.f2_idx <= p.n_bins), ...
              'f2_idx out of range');
  assert_true(all(isfinite(H.anchor_sec) & H.anchor_sec >= 0), ...
              'bad anchor timestamps');
  assert_true(all(double(H.hash) <= 2^32 - 1), 'hash exceeds 32 bits');
  if cfg.hashes.require_distinct_freq
    assert_true(all(H.f1_q ~= H.f2_q), ...
                'distinct-frequency constraint violated');
  end
  assert_true(all(H.f1_q >= 0 & H.f1_q <= 2^cfg.hashes.freq_bits - 1) && ...
              all(H.f2_q >= 0 & H.f2_q <= 2^cfg.hashes.freq_bits - 1), ...
              'quantised frequency exceeds hash field width');

  [h2, a2, s2] = build_hashes(p, cfg);
  assert_true(isequal(h2, H.hash), 'two-output hash mismatch');
  assert_true(isequal(a2, H.anchor_frame), 'two-output anchor mismatch');
  assert_true(isequal(s2, H.anchor_sec), 'three-output time mismatch');

  Hagain = build_hashes(p, cfg);
  assert_true(isequal(H.hash, Hagain.hash) && ...
              isequal(H.anchor_frame, Hagain.anchor_frame) && ...
              isequal(H.dt, Hagain.dt), ...
              'build_hashes is not deterministic');

  % Matrix input lacks the refined frequency field, so it must still produce
  % a valid deterministic set (using bin-grid quantisation) but need not match
  % the refined-frequency hash values exactly.
  Hmat = build_hashes([p.time_idx, p.freq_idx, p.mag_db], cfg);
  Hmat2 = build_hashes([p.time_idx, p.freq_idx, p.mag_db], cfg);
  assert_true(isa(Hmat.hash, 'uint32') && numel(Hmat.hash) > 0, ...
              'matrix peak input did not produce hashes');
  assert_true(isequal(Hmat.hash, Hmat2.hash) && ...
              isequal(Hmat.anchor_frame, Hmat2.anchor_frame), ...
              'matrix peak input is not deterministic');
  assert_true(strcmp(Hmat.freq_mode, 'bin_stride'), ...
              'matrix input must use bin-stride frequency mode');
end


function test_noise_invariance_15db()
  cfg = default_cfg();
  clean = struct('snr_db', Inf, 'seed', 2024);
  noisy = struct('snr_db', 15,  'seed', 2024);

  [xc] = synth_device('fan_coil_A', 4.0, cfg, clean);
  [xn] = synth_device('fan_coil_A', 4.0, cfg, noisy);

  pc = extract_peaks(xc, cfg.fs, cfg);
  pn = extract_peaks(xn, cfg.fs, cfg);
  Hc = build_hashes(pc, cfg);
  Hn = build_hashes(pn, cfg);

  % Hash values alone repeat across frames for stationary sources, so the
  % invariance test matches the full fingerprint (hash + anchor frame).
  kc = double(Hc.hash) * 2^20 + Hc.anchor_frame;
  kn = double(Hn.hash) * 2^20 + Hn.anchor_frame;
  uc = unique(kc);
  un = unique(kn);
  common = numel(intersect(uc, un));
  recall = common / max(1, numel(uc));
  precision = common / max(1, numel(un));

  fprintf('       [info] 15 dB hash recall=%.3f precision=%.3f (n=%d/%d)\n', ...
          recall, precision, numel(uc), numel(un));

  assert_true(recall >= 0.50, ...
              sprintf('noise invariance too low: recall=%.3f', recall));
  assert_true(precision >= 0.50, ...
              sprintf('noise invariance too low: precision=%.3f', precision));
end

function test_hash_separability()
  cfg = default_cfg();
  opts = struct('snr_db', Inf, 'seed', 5);

  [xf] = synth_device('fan_coil_A', 3.0, cfg, opts);
  [xm] = synth_device('mic_floor_B', 3.0, cfg, opts);

  Hf = build_hashes(extract_peaks(xf, cfg.fs, cfg), cfg);
  Hm = build_hashes(extract_peaks(xm, cfg.fs, cfg), cfg);

  uf = unique(double(Hf.hash));
  um = unique(double(Hm.hash));
  overlap = numel(intersect(uf, um)) / max(1, min(numel(uf), numel(um)));

  fprintf('       [info] cross-profile unique-hash overlap=%.4f\n', overlap);
  assert_true(overlap < 0.20, ...
              sprintf('profiles are not separable: overlap=%.3f', overlap));
end

function test_short_signal_edge_case()
  cfg = default_cfg();
  x = sin(2*pi*300*(0:99)'/cfg.fs);

  p = extract_peaks(x, cfg.fs, cfg);
  assert_true(isstruct(p) && p.n_frames == 1, ...
              'short signal must yield one padded frame');
  assert_true(all(p.time_idx == 1), 'padded-frame peak index mismatch');

  H = build_hashes(p, cfg);
  assert_true(isa(H.hash, 'uint32') && isempty(H.hash), ...
              'one-frame signal must yield an empty uint32 hash set');
end

function test_invalid_inputs()
  cfg = default_cfg();

  ok = false;
  try
    synth_device('does_not_exist', 1.0, cfg);
  catch
    ok = true;
  end
  assert_true(ok, 'unknown profile must raise an error');

  ok = false;
  try
    extract_peaks([1 2 NaN 4], cfg.fs, cfg);
  catch
    ok = true;
  end
  assert_true(ok, 'non-finite samples must raise an error');

  bad = struct('time_idx', 0, 'freq_idx', 1);
  ok = false;
  try
    build_hashes(bad, cfg);
  catch
    ok = true;
  end
  assert_true(ok, 'non-positive peak indices must raise an error');

  bad2 = struct('time_idx', [1; 2], 'freq_idx', [1; 2], ...
                'freq_refined_hz', 100);
  ok = false;
  try
    build_hashes(bad2, cfg);
  catch
    ok = true;
  end
  assert_true(ok, 'refined-frequency length mismatch must raise an error');
end

% =======================================================================
% Assertion helper
% =======================================================================
function assert_true(cond, msg)
  if ~(isscalar(cond) && logical(cond))
    error('test_all:assertion', '%s', msg);
  end
end

