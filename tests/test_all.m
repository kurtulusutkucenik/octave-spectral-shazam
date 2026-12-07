function test_all()
%TEST_ALL Deterministic Phase 1 + Phase 2 + Phase 3 regression suite.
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
    @test_invalid_inputs, ...
    @test_fingerprint_db_contract, ...
    @test_fingerprint_db_top1_5db, ...
    @test_enf_clean_50hz, ...
    @test_enf_splice_detection, ...
    @test_enf_splice_low_snr_small_phase, ...
    @test_enf_grid_validation };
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
    'invalid-input error handling', ...
    'fingerprint_db enroll/save/load/query contract', ...
    'fingerprint_db Top-1 at 5 dB + unknown rejection', ...
    'ENF clean 50 Hz contour contract', ...
    'ENF cut-and-paste splice detection', ...
    'ENF 10 dB low-SNR quarter-cycle splice', ...
    'ENF 60 Hz / missing-signature rejection' };

  fprintf('\n=== octave-spectral-shazam :: Phase 1 + Phase 2 + Phase 3 tests ===\n');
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
    error('test_all:failed', '%d Phase 1/2/3 test(s) failed.', nfail);
  end
  fprintf('ALL PHASE 1 + PHASE 2 + PHASE 3 TESTS PASSED\n');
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
  assert_true(all(ismember([50 100 150], cfg.enf.harmonics_hz)), ...
              'ENF must track the 50/100/150 Hz harmonic family');
  assert_true(cfg.enf.band_hz > 0 && cfg.enf.band_hz <= 1, ...
              'ENF band must be a narrow positive band');
  assert_true(cfg.enf.decimate >= 1 && ...
              cfg.enf.decimate == round(cfg.enf.decimate), ...
              'ENF decimation must be a positive integer');
  assert_true(cfg.enf.trace_win_sec > 0 && cfg.enf.trace_hop_sec > 0, ...
              'ENF trace window and hop must be positive');
  assert_true(cfg.enf.fft_pad_factor >= 1, ...
              'ENF zero-padding factor must be >= 1');
  assert_true(cfg.enf.min_grid_amplitude_rel > 0, ...
              'ENF grid amplitude threshold must be positive');
  assert_true(cfg.enf.splice_jump_hz > 0 && ...
              cfg.enf.splice_phase_rad > 0, ...
              'ENF splice thresholds must be positive');
  assert_true(cfg.enf.splice_mad_sigma > 0 && cfg.enf.splice_score_min > 0, ...
              'ENF robust splice thresholds must be positive');
  assert_true(numel(cfg.synth.profiles) == 3, ...
              'expected three built-in synthetic profiles');
  assert_true(isfield(cfg, 'db') && isstruct(cfg.db), ...
              'Phase 2 database config missing');
  assert_true(ischar(cfg.db.schema) && ~isempty(cfg.db.schema), ...
              'database schema name missing');
  assert_true(cfg.db.offset_bin_sec > 0, ...
              'database offset bin must be positive');
  assert_true(cfg.db.offset_radius_bins >= 0, ...
              'database offset radius must be non-negative');
  assert_true(cfg.db.confidence_threshold > 0 && ...
              cfg.db.confidence_threshold < 1, ...
              'database confidence threshold must lie in (0, 1)');
  assert_true(cfg.db.min_aligned_hashes >= 1, ...
              'database minimum aligned hashes must be >= 1');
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
function test_fingerprint_db_contract()
  cfg = default_cfg();
  db = fingerprint_db('new', cfg);
  assert_true(isstruct(db) && strcmp(db.schema, cfg.db.schema), ...
              'new database has wrong schema');
  assert_true(iscell(db.records) && isempty(db.records), ...
              'new database must start with no records');
  assert_true(isfield(db, 'config') && isstruct(db.config), ...
              'new database must carry a config snapshot');

  [x, info] = synth_device('fan_coil_A', 2.0, cfg, ...
                           struct('snr_db', Inf, 'seed', 11));
  db = fingerprint_db('enroll', db, 'fan_coil_A', x, cfg, ...
                      struct('profile', 'fan_coil_A', ...
                             'note', 'contract', 'seed', 11));
  assert_true(numel(db.records) == 1, ...
              'enroll must append exactly one record');
  rec = db.records{1};
  assert_true(strcmp(rec.id, 'fan_coil_A'), 'record id mismatch');
  assert_true(~isempty(rec.hash) && numel(rec.hash) == numel(rec.anchor_sec), ...
              'record hash/anchor_sec length mismatch');
  assert_true(numel(rec.anchor_frame) == numel(rec.hash), ...
              'record anchor_frame length mismatch');
  assert_true(rec.fs == cfg.fs && rec.hop_len == cfg.stft.hop_len, ...
              'record sampling metadata mismatch');
  assert_true(isfield(rec.metadata, 'profile') && ...
              strcmp(rec.metadata.profile, 'fan_coil_A'), ...
              'record metadata was not preserved');
  assert_true(rec.metadata.n_samples == info.n_samples, ...
              'audio enrollment metadata missing n_samples');

  db = fingerprint_db('enroll', db, 'fan_coil_A', x, cfg, struct());
  assert_true(numel(db.records) == 1, ...
              're-enrolling an id must replace, not duplicate, its record');

  path = [tempname() '.json'];
  saved = fingerprint_db('save_db', db, path);
  assert_true(strcmp(saved, path) && exist(path, 'file') == 2, ...
              'save_db did not create the requested JSON file');
  raw = jsondecode(fileread(path));
  assert_true(isstruct(raw) && strcmp(raw.schema, cfg.db.schema), ...
              'saved JSON root/schema is invalid');
  assert_true(numel(raw.records) == 1, ...
              'saved JSON must contain one record');

  db2 = fingerprint_db('load_db', path, cfg);
  assert_true(numel(db2.records) == 1, ...
              'load_db lost the enrolled record');
  assert_true(isequal(db2.records{1}.hash, rec.hash), ...
              'JSON round-trip changed hash values');
  assert_true(max(abs(db2.records{1}.anchor_sec - rec.anchor_sec)) < 1e-9, ...
              'JSON round-trip changed anchor_sec values');

  peaks = extract_peaks(x, cfg.fs, cfg);
  H = build_hashes(peaks, cfg);
  res = fingerprint_db('query', db2, H, cfg);
  assert_query_result(res);
  assert_true(strcmp(res.matched_id, 'fan_coil_A'), ...
              'exact hash query did not return enrolled id');
  assert_true(res.total_query_hashes == numel(H.hash), ...
              'total_query_hashes does not match the query hash count');
  assert_true(abs(res.offset_sec) <= cfg.db.offset_bin_sec, ...
              'exact hash query offset should be near zero');

  xn = synth_device('mic_floor_B', 2.0, cfg, ...
                    struct('snr_db', 5, 'seed', 12));
  rej = fingerprint_db('query', db2, xn, cfg);
  assert_query_result(rej);
  assert_true(strcmp(rej.matched_id, 'unknown'), ...
              'un-enrolled profile must be rejected as unknown');
  assert_true(rej.confidence < cfg.db.confidence_threshold, ...
              'unknown rejection confidence must be below the threshold');

  unlink(path);
end

function assert_query_result(res)
  required = {'matched_id', 'confidence', 'aligned_hashes', ...
              'total_query_hashes', 'offset_sec'};
  for k = 1:numel(required)
    assert_true(isfield(res, required{k}), ...
                sprintf('query result is missing field "%s"', required{k}));
  end
  assert_true(ischar(res.matched_id) && ~isempty(res.matched_id), ...
              'matched_id must be a non-empty string');
  assert_true(isnumeric(res.confidence) && isscalar(res.confidence) && ...
              isfinite(res.confidence) && res.confidence >= 0 && ...
              res.confidence <= 1, ...
              'confidence must be a finite scalar in [0, 1]');
  assert_true(isnumeric(res.aligned_hashes) && isscalar(res.aligned_hashes) && ...
              res.aligned_hashes >= 0 && ...
              res.aligned_hashes <= res.total_query_hashes, ...
              'aligned_hashes must lie in [0, total_query_hashes]');
  assert_true(isnumeric(res.total_query_hashes) && ...
              isscalar(res.total_query_hashes) && res.total_query_hashes >= 0, ...
              'total_query_hashes must be a non-negative scalar');
  assert_true(isnumeric(res.offset_sec) && isscalar(res.offset_sec) && ...
              isfinite(res.offset_sec), ...
              'offset_sec must be a finite scalar');
end

function test_fingerprint_db_top1_5db()
  cfg  = default_cfg();
  dur  = 4.0;
  seeds = [101 202 303];
  profiles = cfg.synth.profiles;
  db = fingerprint_db('new', cfg);

  for k = 1:numel(profiles)
    p = profiles{k};
    x = synth_device(p, dur, cfg, struct('snr_db', Inf, 'seed', seeds(k)));
    db = fingerprint_db('enroll', db, p, x, cfg, ...
                        struct('profile', p, 'seed', seeds(k), ...
                               'condition', 'clean_enrollment'));
  end
  assert_true(numel(db.records) == 3, ...
              'three synthetic profiles must be enrolled');

  path = [tempname() '.json'];
  fingerprint_db('save_db', db, path);
  db = fingerprint_db('load_db', path, cfg);
  unlink(path);
  assert_true(numel(db.records) == 3, ...
              'JSON round-trip must retain all three profiles');

  hop_sec = cfg.stft.hop_len / cfg.fs;
  shift_sec = 1.0;
  shift_frames = round(shift_sec * cfg.fs / cfg.stft.hop_len);
  start_sec = shift_frames * hop_sec;
  s0 = shift_frames * cfg.stft.hop_len + 1;
  nq = round(2.5 * cfg.fs);

  ncorrect = 0;
  for k = 1:numel(profiles)
    p = profiles{k};
    xn = synth_device(p, dur, cfg, struct('snr_db', 5, 'seed', seeds(k)));
    q = xn(s0:s0 + nq - 1);
    res = fingerprint_db('query', db, q, cfg);
    assert_query_result(res);
    assert_true(res.total_query_hashes > 0, ...
                '5 dB query must produce at least one hash');
    assert_true(res.aligned_hashes >= cfg.db.min_aligned_hashes, ...
                sprintf('%s: too few aligned hashes at 5 dB', p));
    assert_true(res.confidence >= cfg.db.confidence_threshold, ...
                sprintf('%s: confidence below threshold at 5 dB', p));
    if strcmp(res.matched_id, p)
      ncorrect = ncorrect + 1;
    end
    if strcmp(p, 'mech_key_enter')
      % This transient-dominated profile has a sharp time-offset peak.
      assert_true(abs(res.offset_sec - start_sec) <= ...
                  cfg.db.offset_bin_sec + hop_sec, ...
                  'mech_key_enter offset estimate is outside tolerance');
    end
    fprintf('    [5 dB] %-14s -> %-14s conf=%.3f aligned=%d/%d off=%.3f s\n', ...
            p, res.matched_id, res.confidence, res.aligned_hashes, ...
            res.total_query_hashes, res.offset_sec);
  end
  assert_true(ncorrect == numel(profiles), ...
              sprintf('5 dB Top-1 accuracy was %d/%d, expected 100%%', ...
                      ncorrect, numel(profiles)));

  P = struct( ...
    'name', 'unknown_device', ...
    'tones_hz', [315 745 1315 1885 2410], ...
    'tones_amp', [1.0 0.85 0.65 0.50 0.35], ...
    'tones_phase', [0.2 1.1 2.0 2.8 3.4], ...
    'click_rate', 2.2, 'click_amp', 0.35, ...
    'click_freq_hz', [2100 3300], ...
    'click_amp_ratio', [1.0 0.55], ...
    'click_decay_sec', 0.018, 'click_len_sec', 0.08, ...
    'hum_scale', 0.15);
  xu = synth_device(P, dur, cfg, ...
                    struct('snr_db', 5, 'seed', 909, 'hum', false));
  qu = xu(s0:s0 + nq - 1);
  rej = fingerprint_db('query', db, qu, cfg);
  assert_query_result(rej);
  assert_true(strcmp(rej.matched_id, 'unknown'), ...
              'unknown synthetic profile was not rejected');
  assert_true(rej.confidence < cfg.db.confidence_threshold, ...
              'unknown profile confidence must be below threshold');
  fprintf('    [5 dB] %-14s -> %-14s conf=%.3f aligned=%d/%d\n', ...
          'unknown_device', rej.matched_id, rej.confidence, ...
          rej.aligned_hashes, rej.total_query_hashes);
end

% =======================================================================
% Phase 3: ENF forensics
% =======================================================================
function test_enf_clean_50hz()
  cfg = default_cfg();
  [x, info] = synth_device('fan_coil_A', 4.0, cfg, ...
                           struct('snr_db', Inf, 'seed', 23, ...
                                  'hum', true, 'transients', false));
  assert_true(info.hum_nominal_hz == 50, ...
              'synthetic 50 Hz grid metadata mismatch');

  r = enf_forensics(x, cfg.fs, cfg);
  required = {'grid_valid', 'reason', 'grid_hz', 'time_sec', ...
              'enf_hz_trace', 'phase_rad_trace', 'trace_amplitude', ...
              'tampered', 'splice_sec', 'harmonic_traces'};
  for k = 1:numel(required)
    assert_true(isfield(r, required{k}), ...
                sprintf('ENF result is missing field "%s"', required{k}));
  end

  assert_true(r.grid_valid, 'clean 50 Hz recording must have a valid grid');
  assert_true(strcmp(r.reason, 'ok'), 'clean grid reason must be ok');
  assert_true(abs(r.grid_hz - 50) < 1e-9, 'clean grid_hz must be 50 Hz');
  assert_true(r.grid_amp_50 > r.grid_amp_60, ...
              '50 Hz ENF amplitude must dominate the 60 Hz candidate');

  n = numel(r.time_sec);
  assert_true(n >= 5, 'ENF contour is too short');
  assert_true(iscolumn(r.time_sec) && iscolumn(r.enf_hz_trace) && ...
              iscolumn(r.phase_rad_trace), ...
              'ENF trace vectors must be columns');
  assert_true(numel(r.enf_hz_trace) == n && ...
              numel(r.phase_rad_trace) == n, ...
              'ENF trace length mismatch');
  assert_true(all(diff(r.time_sec) > 0), ...
              'ENF trace timestamps must be strictly increasing');
  assert_true(all(isfinite(r.enf_hz_trace)) && ...
              all(r.enf_hz_trace >= 49 & r.enf_hz_trace <= 51), ...
              'ENF frequencies must stay inside the 50 +/- 1 Hz band');
  assert_true(max(abs(r.enf_hz_trace - 50)) < 0.05, ...
              'clean ENF frequency contour must be stable around 50 Hz');
  assert_true(all(isfinite(r.phase_rad_trace)), ...
              'ENF phase contour contains non-finite values');

  assert_true(~r.tampered, 'clean ENF recording must not be flagged');
  assert_true(isnan(r.splice_sec), ...
              'clean ENF recording must not report a splice time');

  assert_true(iscell(r.harmonic_traces) && ...
              numel(r.harmonic_traces) >= 3, ...
              '50/100/150 Hz harmonic traces are missing');
  for k = 1:numel(r.harmonic_traces)
    h = r.harmonic_traces{k};
    assert_true(isfield(h, 'hz') && isfield(h, 'enf_hz_trace'), ...
                'harmonic trace contract is incomplete');
    assert_true(max(abs(h.enf_hz_trace - h.hz)) < 0.05, ...
                sprintf('harmonic %.0f Hz trace is inaccurate', h.hz));
  end

  fprintf('    [ENF] clean 50 Hz: %d frames, f=%.4f Hz, tampered=%d\n', ...
          n, mean(r.enf_hz_trace), r.tampered);
end



function test_enf_splice_detection()
  cfg = default_cfg();
  x = synth_device('fan_coil_A', 6.0, cfg, ...
                   struct('snr_db', Inf, 'seed', 31, ...
                          'hum', true, 'transients', false));

  % Remove 0.37 s from the middle.  The removed span is deliberately not an
  % integer number of 50 Hz cycles, so the pasted ENF phase is discontinuous.
  cut_start = round(2.00 * cfg.fs);
  cut_end   = round(2.37 * cfg.fs);
  xs = [x(1:cut_start); x(cut_end+1:end)];
  expected_sec = cut_start / cfg.fs;

  r = enf_forensics(xs, cfg.fs, cfg);
  assert_true(r.grid_valid, 'spliced recording still has a valid 50 Hz grid');
  assert_true(r.tampered, 'cut-and-paste splice was not detected');
  assert_true(isfinite(r.splice_sec), ...
              'detected splice must have a finite timestamp');
  assert_true(abs(r.splice_sec - expected_sec) <= 0.10, ...
              sprintf('splice timestamp %.3f s is too far from %.3f s', ...
                      r.splice_sec, expected_sec));
  assert_true(r.splice_score >= cfg.enf.splice_score_min, ...
              'splice score is below the configured minimum');
  assert_true(abs(r.splice_jump_rad) >= cfg.enf.splice_phase_rad, ...
              'splice phase jump is below the configured minimum');
  assert_true(abs(r.splice_jump_hz) >= cfg.enf.splice_jump_hz, ...
              'splice frequency jump is below the configured minimum');

  fprintf('    [ENF] splice at %.3f s detected at %.3f s (score %.2f)\n', ...
          expected_sec, r.splice_sec, r.splice_score);
end


function test_enf_splice_low_snr_small_phase()
  % A 0.365 s cut is exactly 18.25 cycles at 50 Hz, i.e. a quarter-cycle
  % (pi/2 rad) phase step.  Raising the synthetic ENF level keeps the hum
  % observable in 10 dB AWGN without changing the detector thresholds.
  cfg = default_cfg();
  cfg.synth.hum.amp = 0.08;
  x = synth_device('fan_coil_A', 6.0, cfg, ...
                   struct('snr_db', 10, 'seed', 57, ...
                          'hum', true, 'transients', false));

  cut_start = round(2.00 * cfg.fs);
  cut_end   = round(2.365 * cfg.fs);
  xs = [x(1:cut_start); x(cut_end+1:end)];
  expected_sec = cut_start / cfg.fs;

  r = enf_forensics(xs, cfg.fs, cfg);
  assert_true(r.grid_valid, '10 dB spliced recording must retain its grid');
  assert_true(r.tampered, '10 dB quarter-cycle splice was not detected');
  assert_true(isfinite(r.splice_sec), ...
              '10 dB splice must have a finite timestamp');
  assert_true(abs(r.splice_sec - expected_sec) <= 0.20, ...
              sprintf(['10 dB splice timestamp %.3f s is too far from ' ...
                       '%.3f s'], r.splice_sec, expected_sec));
  assert_true(r.splice_score >= cfg.enf.splice_score_min, ...
              '10 dB splice score is below the configured minimum');

  fprintf(['    [ENF] 10 dB pi/2 splice at %.3f s -> %.3f s ' ...
           '(score %.2f, jump %.3f Hz / %.3f rad)\n'], ...
          expected_sec, r.splice_sec, r.splice_score, ...
          r.splice_jump_hz, r.splice_jump_rad);
end


function test_enf_grid_validation()
  cfg = default_cfg();

  [x60, info60] = synth_device('fan_coil_A', 4.0, cfg, ...
                               struct('snr_db', Inf, 'seed', 41, ...
                                      'hum', true, 'hum_hz', 60, ...
                                      'transients', false));
  assert_true(info60.hum_nominal_hz == 60, ...
              'synthetic 60 Hz grid metadata mismatch');
  r60 = enf_forensics(x60, cfg.fs, cfg);
  assert_true(~r60.grid_valid, '60 Hz recording must not pass as 50 Hz');
  assert_true(strcmp(r60.reason, 'grid_60hz_detected'), ...
              '60 Hz recording must report a grid mismatch');
  assert_true(r60.grid_hz == 60, '60 Hz grid frequency was not identified');
  assert_true(~r60.tampered && isnan(r60.splice_sec), ...
              'grid mismatch must not be reported as a splice');

  xno = synth_device('fan_coil_A', 4.0, cfg, ...
                     struct('snr_db', Inf, 'seed', 42, ...
                            'hum', false, 'transients', false));
  rno = enf_forensics(xno, cfg.fs, cfg);
  assert_true(~rno.grid_valid, 'recording without ENF must be rejected');
  assert_true(strcmp(rno.reason, 'missing_enf'), ...
              'missing ENF must report reason=missing_enf');
  assert_true(isnan(rno.grid_hz), ...
              'missing ENF must not report a grid frequency');

  rsilence = enf_forensics(zeros(4*cfg.fs, 1), cfg.fs, cfg);
  assert_true(~rsilence.grid_valid, 'synthetic silence must be rejected');
  assert_true(strcmp(rsilence.reason, 'missing_enf'), ...
              'synthetic silence must report reason=missing_enf');
  assert_true(numel(rsilence.time_sec) == 0, ...
              'invalid grid must not expose a bogus ENF contour');
end


% Assertion helper
% =======================================================================
function assert_true(cond, msg)
  if ~(isscalar(cond) && logical(cond))
    error('test_all:assertion', '%s', msg);
  end
end

