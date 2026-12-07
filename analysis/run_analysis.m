function summary = run_analysis(varargin)
%RUN_ANALYSIS Monte Carlo robustness benchmark for spectral-shazam.
%
%   summary = run_analysis()
%   summary = run_analysis('trials', 5, 'snr_db', [15 10 5 0 -3 -6 -10])
%
%   The benchmark enrolls the three built-in clean device profiles once, then
%   queries known and unknown synthetic devices under two channel conditions:
%
%     A: additive white Gaussian noise (AWGN)
%     B: multi-tap acoustic room impulse response + oscillator clock drift
%        + AWGN
%
%   Each SNR point reports Top-1 identification accuracy for enrolled profiles
%   and False Positive Rate (FPR) for unenrolled profiles.  Results are printed
%   as a table, written to out/monte-carlo-summary.csv, and rendered as a
%   high-resolution two-panel figure:
%
%     out/monte-carlo-shazam.png
%     docs/images/monte-carlo-shazam.png
%
%   The simulation is deterministic for a fixed seed and trial count.

  opts = parse_options(varargin);
  cfg  = default_cfg();
  ensure_dir(opts.out_dir);
  ensure_dir(opts.docs_dir);

  profiles = cfg.synth.profiles;
  unknown  = unknown_profiles();
  db       = enroll_reference_db(profiles, cfg, opts);

  fprintf('\nMonte Carlo robustness benchmark\n');
  fprintf('  enrolled profiles : %s\n', strjoin(profiles, ', '));
  fprintf('  unknown profiles  : %d (%s)\n', numel(unknown), ...
          strjoin(cellfun(@(p) p.name, unknown, 'UniformOutput', false), ', '));
  fprintf('  SNR grid          : %s dB\n', mat2str(opts.snr_db));
  fprintf('  trials / profile  : %d known + %d unknown per channel/SNR\n', ...
          opts.trials, opts.trials);
  fprintf('  query window      : %.2f s, shifted %.2f s\n\n', ...
          opts.query_sec, opts.shift_sec);

  rows = struct('channel', {}, 'condition', {}, 'snr_db', {}, ...
                'known_trials', {}, 'unknown_trials', {}, ...
                'top1_accuracy_pct', {}, 'false_positive_rate_pct', {}, ...
                'mean_confidence_known', {}, 'mean_confidence_unknown', {});

  for ci = 1:2
    channel = channel_name(ci);
    for si = 1:numel(opts.snr_db)
      snr_db = opts.snr_db(si);
      known_correct = 0;
      known_total   = 0;
      known_conf    = zeros(0, 1);
      unknown_fp    = 0;
      unknown_total = 0;
      unknown_conf  = zeros(0, 1);

      for pi = 1:numel(profiles)
        profile = profiles{pi};
        for ti = 1:opts.trials
          seed = trial_seed(opts.seed, ci, si, pi, ti, 0);
          x = synth_device(profile, opts.query_source_sec, cfg, ...
                           struct('snr_db', Inf, 'seed', seed, ...
                                  'hum', true, 'transients', true));
          q = make_query(x, cfg, opts, ci, snr_db, seed);
          res = fingerprint_db('query', db, q, cfg);

          known_total = known_total + 1;
          if strcmp(res.matched_id, profile)
            known_correct = known_correct + 1;
          end
          known_conf(end + 1, 1) = res.confidence; %#ok<AGROW>
        end
      end

      for ui = 1:numel(unknown)
        P = unknown{ui};
        for ti = 1:opts.trials
          seed = trial_seed(opts.seed, ci, si, ui, ti, 5000);
          x = synth_device(P, opts.query_source_sec, cfg, ...
                           struct('snr_db', Inf, 'seed', seed, ...
                                  'hum', true, 'transients', true));
          q = make_query(x, cfg, opts, ci, snr_db, seed);
          res = fingerprint_db('query', db, q, cfg);

          unknown_total = unknown_total + 1;
          if ~strcmp(res.matched_id, 'unknown')
            unknown_fp = unknown_fp + 1;
          end
          unknown_conf(end + 1, 1) = res.confidence; %#ok<AGROW>
        end
      end

      row = struct();
      row.channel = channel;
      row.condition = condition_description(ci);
      row.snr_db = snr_db;
      row.known_trials = known_total;
      row.unknown_trials = unknown_total;
      row.top1_accuracy_pct = 100 * known_correct / max(1, known_total);
      row.false_positive_rate_pct = 100 * unknown_fp / max(1, unknown_total);
      row.mean_confidence_known = safe_mean(known_conf);
      row.mean_confidence_unknown = safe_mean(unknown_conf);
      rows(end + 1) = row; %#ok<AGROW>
    end
  end

  summary = struct();
  summary.schema = 'spectral-shazam.monte-carlo/1.0';
  summary.generated_utc = utc_now();
  summary.snr_db = opts.snr_db;
  summary.trials_per_profile = opts.trials;
  summary.known_profiles = profiles;
  summary.unknown_profiles = cellfun(@(p) p.name, unknown, ...
                                     'UniformOutput', false);
  summary.conditions = {condition_description(1), condition_description(2)};
  summary.rows = rows;

  print_table(rows, opts.snr_db);
  summary.csv = write_summary_csv(rows, opts.csv_path);
  print_conclusions(rows);

  summary.report = render_plot(rows, opts);
  summary.docs_report = opts.docs_report;
  fprintf('Monte Carlo report : %s\n', summary.report);
  fprintf('Documentation copy : %s\n', summary.docs_report);
  fprintf('Summary CSV       : %s\n\n', summary.csv);
end


% =======================================================================
% Benchmark setup
% =======================================================================
function db = enroll_reference_db(profiles, cfg, opts)
  db = fingerprint_db('new', cfg);
  enroll_seeds = [101 202 303];
  for k = 1:numel(profiles)
    p = profiles{k};
    seed = enroll_seeds(min(k, numel(enroll_seeds)));
    x = synth_device(p, opts.enroll_sec, cfg, ...
                     struct('snr_db', Inf, 'seed', seed, ...
                            'hum', true, 'transients', true));
    db = fingerprint_db('enroll', db, p, x, cfg, ...
                        struct('profile', p, 'seed', seed, ...
                               'condition', 'clean_reference'));
    fprintf('  enrolled %-14s (%d hashes)\n', p, ...
            numel(db.records{end}.hash));
  end
end


function q = make_query(x, cfg, opts, channel, snr_db, seed)
  x = x(:);
  if channel == 2
    x = apply_room_response(x, cfg.fs, seed + 31);
    ppm = clock_drift_ppm(seed + 61);
    x = apply_clock_drift(x, cfg.fs, ppm);
  end
  x = add_awgn(x, snr_db, seed + 97);

  hop = cfg.stft.hop_len;
  shift_frames = round(opts.shift_sec * cfg.fs / hop);
  s0 = shift_frames * hop + 1;
  nq = round(opts.query_sec * cfg.fs);
  if s0 + nq - 1 > numel(x)
    nq = max(1, numel(x) - s0 + 1);
  end
  q = x(s0:s0 + nq - 1);
end


function ch = channel_name(ci)
  if ci == 1
    ch = 'A';
  else
    ch = 'B';
  end
end


function s = condition_description(ci)
  if ci == 1
    s = 'AWGN only';
  else
    s = 'Room reverb + clock drift + AWGN';
  end
end


function seed = trial_seed(base, ci, si, pi, ti, offset)
  seed = base + offset + 100000 * ci + 1000 * si + 100 * pi + ti;
end


function v = safe_mean(x)
  if isempty(x)
    v = 0;
  else
    v = mean(x);
  end
end


function s = utc_now()
  s = strftime('%Y-%m-%dT%H:%M:%SZ', gmtime(time()));
end


% =======================================================================
% Channel simulation
% =======================================================================
function y = apply_room_response(x, fs, seed)
  % Sparse multi-tap room response.  A direct path plus four reflections
  % gives a small, realistic reverberant channel without requiring an audio
  % toolbox.  Tap gains are jittered deterministically per Monte Carlo trial.
  rng(seed);
  delays_sec = [0.000, 0.013, 0.027, 0.041, 0.059];
  base_gain  = [1.00, 0.42, -0.26, 0.17, -0.10];
  jitter     = 0.90 + 0.20 * rand(size(base_gain));
  gains      = base_gain .* jitter;

  max_delay = round(max(delays_sec) * fs);
  h = zeros(max_delay + 1, 1);
  for k = 1:numel(delays_sec)
    idx = round(delays_sec(k) * fs) + 1;
    h(idx) = h(idx) + gains(k);
  end

  y = filter(h, 1, x(:));
  p = mean(y.^2);
  if p > 0
    y = y / sqrt(p);
  end
end


function ppm = clock_drift_ppm(seed)
  % Uniform oscillator error in [-200, +200] parts per million.  This is a
  % deliberately harsher clock model than consumer audio hardware while
  % remaining far below the 24 Hz hash frequency quantisation.
  rng(seed + 7);
  ppm = -200 + 400 * rand();
end


function y = apply_clock_drift(x, fs, ppm)
  % Resample with a linear clock model: t_out = t_in * (1 + ppm * 1e-6).
  % The resulting duration change is preserved/truncated to the input length.
  x = x(:);
  n = numel(x);
  factor = 1 + ppm * 1e-6;
  t_in = (0:n-1)' / fs;
  t_out = t_in * factor;
  valid = t_out <= t_in(end);
  y = zeros(n, 1);
  if any(valid)
    y(valid) = interp1(t_in, x, t_out(valid), 'linear');
  end
  if any(~valid)
    y(~valid) = x(end);
  end
end


function y = add_awgn(x, snr_db, seed)
  x = x(:);
  if ~isfinite(snr_db)
    y = x;
    return;
  end
  rng(seed);
  n = numel(x);
  w = randn(n, 1);
  p_sig = mean(x.^2);
  p_w = mean(w.^2);
  if p_sig > 0 && p_w > 0
    w = w * sqrt(p_sig / (p_w * 10^(snr_db / 10)));
  end
  y = x + w;
end


% =======================================================================
% Unknown (unenrolled) profiles
% =======================================================================
function U = unknown_profiles()
  U = { ...
    struct('name', 'unknown_315', ...
           'tones_hz', [315 745 1315 1885 2410], ...
           'tones_amp', [1.0 0.85 0.65 0.50 0.35], ...
           'tones_phase', [0.2 1.1 2.0 2.8 3.4], ...
           'click_rate', 2.2, 'click_amp', 0.35, ...
           'click_freq_hz', [2100 3300], ...
           'click_amp_ratio', [1.0 0.55], ...
           'click_decay_sec', 0.018, 'click_len_sec', 0.08, ...
           'hum_scale', 0.35), ...
    struct('name', 'unknown_95', ...
           'tones_hz', [95 285 570 1140 1710], ...
           'tones_amp', [0.9 0.65 0.45 0.25 0.15], ...
           'tones_phase', [0.7 1.9 2.7 0.4 1.5], ...
           'click_rate', 3.5, 'click_amp', 0.20, ...
           'click_freq_hz', [1700 2900 4100], ...
           'click_amp_ratio', [1.0 0.6 0.3], ...
           'click_decay_sec', 0.025, 'click_len_sec', 0.09, ...
           'hum_scale', 0.40), ...
    struct('name', 'unknown_70', ...
           'tones_hz', [70 140 210 430 870 1740], ...
           'tones_amp', [0.8 0.55 0.40 0.24 0.14 0.08], ...
           'tones_phase', [0.3 1.2 2.4 3.0 0.9 1.8], ...
           'click_rate', 0.8, 'click_amp', 0.10, ...
           'click_freq_hz', [1200 2400], ...
           'click_amp_ratio', [1.0 0.5], ...
           'click_decay_sec', 0.035, 'click_len_sec', 0.10, ...
           'hum_scale', 0.45) ...
  };
end


% =======================================================================
% Tabular / CSV output
% =======================================================================
function print_table(rows, snr_grid)
  fprintf('Monte Carlo summary (percentages / confidence in [0,1])\n');
  fprintf('%-5s %-2s %8s %9s %9s %8s %13s %13s\n', ...
          'SNR', 'Ch', 'KnownN', 'UnknownN', 'Top-1%', 'FPR%', ...
          'MeanConf', 'UnknownConf');
  fprintf('%s\n', repmat('-', 1, 76));
  for k = 1:numel(rows)
    r = rows(k);
    fprintf('%-5.0f %-2s %8d %9d %9.1f %8.1f %13.3f %13.3f\n', ...
            r.snr_db, r.channel, r.known_trials, r.unknown_trials, ...
            r.top1_accuracy_pct, r.false_positive_rate_pct, ...
            r.mean_confidence_known, r.mean_confidence_unknown);
  end
  fprintf('%s\n', repmat('-', 1, 76));

  % Compact two-channel matrix for quick scanning.
  fprintf('\nTop-1 accuracy [%%] / false-positive rate [%%]\n');
  fprintf('%-5s %-18s %-25s\n', 'SNR', 'A: AWGN', 'B: reverb+drift+AWGN');
  for si = 1:numel(snr_grid)
    a = find_row(rows, 'A', snr_grid(si));
    b = find_row(rows, 'B', snr_grid(si));
    fprintf('%-5.0f %6.1f / %6.1f     %6.1f / %6.1f\n', snr_grid(si), ...
            a.top1_accuracy_pct, a.false_positive_rate_pct, ...
            b.top1_accuracy_pct, b.false_positive_rate_pct);
  end
  fprintf('\n');
end


function r = find_row(rows, channel, snr_db)
  r = [];
  for k = 1:numel(rows)
    if strcmp(rows(k).channel, channel) && ...
       abs(rows(k).snr_db - snr_db) < 1e-9
      r = rows(k);
      return;
    end
  end
  error('run_analysis:missingRow', ...
        'Missing row for channel %s and SNR %g dB.', channel, snr_db);
end


function path = write_summary_csv(rows, path)
  ensure_dir(fileparts(path));
  fid = fopen(path, 'w');
  if fid < 0
    error('run_analysis:csvWrite', 'Could not open %s for writing.', path);
  end
  cleaner = onCleanup(@() close_if_open(fid));
  fprintf(fid, ['channel,snr_db,known_trials,unknown_trials,' ...
                'top1_accuracy_pct,false_positive_rate_pct,' ...
                'mean_confidence_known,mean_confidence_unknown\n']);
  for k = 1:numel(rows)
    r = rows(k);
    fprintf(fid, '%s,%.0f,%d,%d,%.4f,%.4f,%.6f,%.6f\n', ...
            r.channel, r.snr_db, r.known_trials, r.unknown_trials, ...
            r.top1_accuracy_pct, r.false_positive_rate_pct, ...
            r.mean_confidence_known, r.mean_confidence_unknown);
  end
  fclose(fid);
  clear cleaner;
end


function print_conclusions(rows)
  last = numel(rows) / 2;
  a = rows(last);
  b = rows(end);
  fprintf('At %.0f dB: channel A Top-1=%.1f%%, FPR=%.1f%%; ', ...
          a.snr_db, a.top1_accuracy_pct, a.false_positive_rate_pct);
  fprintf('channel B Top-1=%.1f%%, FPR=%.1f%%.\n', ...
          b.top1_accuracy_pct, b.false_positive_rate_pct);
end


% =======================================================================
% Plotting
% =======================================================================
function report = render_plot(rows, opts)
  snr = opts.snr_db;
  top_a = metric_vector(rows, 'A', 'top1_accuracy_pct', snr);
  top_b = metric_vector(rows, 'B', 'top1_accuracy_pct', snr);
  fpr_a = metric_vector(rows, 'A', 'false_positive_rate_pct', snr);
  fpr_b = metric_vector(rows, 'B', 'false_positive_rate_pct', snr);
  conf_a = 100 * metric_vector(rows, 'A', 'mean_confidence_known', snr);
  conf_b = 100 * metric_vector(rows, 'B', 'mean_confidence_known', snr);

  configure_headless_graphics();
  fig = figure('Visible', 'off', 'Position', [100 100 1600 1000]);
  set(fig, 'Name', 'Spectral Shazam Monte Carlo Benchmark');
  set(fig, 'PaperPositionMode', 'auto');

  % ---- Panel 1: Top-1 identification accuracy -------------------------
  ax1 = subplot(2, 1, 1);
  plot(snr, top_a, '-o', 'LineWidth', 2.2, 'MarkerSize', 6, ...
       'Color', [0.00 0.45 0.74]);
  hold on;
  plot(snr, top_b, '--s', 'LineWidth', 2.2, 'MarkerSize', 6, ...
       'Color', [0.85 0.33 0.10]);
  grid on;
  box on;
  ylim([0 105]);
  xlim([min(snr) - 1, max(snr) + 1]);
  xlabel('SNR [dB]');
  ylabel('Top-1 identification accuracy [%]');
  title(sprintf(['Top-1 identification accuracy vs SNR ' ...
                 '(%d trials/profile/SNR)'], opts.trials));
  legend({'A: AWGN only', 'B: reverb + clock drift + AWGN'}, ...
         'Location', 'southwest');
  set(ax1, 'FontSize', 11);

  % ---- Panel 2: False positives and confidence ------------------------
  ax2 = subplot(2, 1, 2);
  plot(snr, fpr_a, '-s', 'LineWidth', 2.0, 'MarkerSize', 6, ...
       'Color', [0.49 0.18 0.56]);
  hold on;
  plot(snr, fpr_b, '--s', 'LineWidth', 2.0, 'MarkerSize', 6, ...
       'Color', [0.93 0.69 0.13]);
  plot(snr, conf_a, '-o', 'LineWidth', 2.0, 'MarkerSize', 5, ...
       'Color', [0.00 0.45 0.74]);
  plot(snr, conf_b, '--o', 'LineWidth', 2.0, 'MarkerSize', 5, ...
       'Color', [0.85 0.33 0.10]);
  grid on;
  box on;
  ylim([0 105]);
  xlim([min(snr) - 1, max(snr) + 1]);
  xlabel('SNR [dB]');
  ylabel('Rate / mean confidence [%]');
  title('False-positive rate and mean known-device confidence');
  legend({'FPR - channel A', 'FPR - channel B', ...
          'Mean confidence - channel A', 'Mean confidence - channel B'}, ...
         'Location', 'northeast');
  set(ax2, 'FontSize', 11);

  report = opts.report;
  ensure_dir(fileparts(report));
  print(fig, report, '-dpng', '-r200');
  close(fig);

  ensure_dir(fileparts(opts.docs_report));
  copyfile(report, opts.docs_report, 'f');
end


function y = metric_vector(rows, channel, field, snr_grid)
  y = zeros(size(snr_grid));
  for k = 1:numel(snr_grid)
    r = find_row(rows, channel, snr_grid(k));
    y(k) = r.(field);
  end
end


% =======================================================================
% Options / small helpers
% =======================================================================
function opts = parse_options(args)
  opts = struct();
  opts.snr_db = [15 10 5 0 -3 -6 -10];
  opts.trials = 5;
  opts.seed = 2026;
  opts.enroll_sec = 4.0;
  opts.query_source_sec = 6.0;
  opts.query_sec = 2.5;
  opts.shift_sec = 1.0;
  opts.out_dir = 'out';
  opts.docs_dir = fullfile('docs', 'images');
  opts.report = fullfile(opts.out_dir, 'monte-carlo-shazam.png');
  opts.docs_report = fullfile(opts.docs_dir, 'monte-carlo-shazam.png');
  opts.csv_path = fullfile(opts.out_dir, 'monte-carlo-summary.csv');

  if mod(numel(args), 2) ~= 0
    error('run_analysis:badOptions', ...
          'Options must be name/value pairs.');
  end
  for k = 1:2:numel(args)
    name = lower(char(args{k}));
    value = args{k + 1};
    switch name
      case 'trials'
        opts.trials = value;
      case 'snr_db'
        opts.snr_db = value;
      case 'seed'
        opts.seed = value;
      case 'out'
        opts.out_dir = char(value);
        opts.report = fullfile(opts.out_dir, 'monte-carlo-shazam.png');
        opts.csv_path = fullfile(opts.out_dir, ...
                                 'monte-carlo-summary.csv');
      case 'report'
        opts.report = char(value);
      case 'docs_report'
        opts.docs_report = char(value);
      otherwise
        error('run_analysis:badOption', 'Unknown option \"%s\".', name);
    end
  end

  if ~isnumeric(opts.snr_db) || isempty(opts.snr_db) || ...
     any(~isfinite(opts.snr_db))
    error('run_analysis:badSnr', 'snr_db must be a finite numeric vector.');
  end
  opts.snr_db = opts.snr_db(:)';
  if ~isnumeric(opts.trials) || ~isscalar(opts.trials) || ...
     opts.trials < 1 || opts.trials ~= round(opts.trials)
    error('run_analysis:badTrials', 'trials must be a positive integer.');
  end
  if ~isnumeric(opts.enroll_sec) || opts.enroll_sec <= 0 || ...
     opts.enroll_sec <= opts.shift_sec + opts.query_sec
    error('run_analysis:badDuration', ...
          'enroll_sec/query durations are inconsistent.');
  end
  if ~isnumeric(opts.query_source_sec) || ...
     opts.query_source_sec <= opts.shift_sec + opts.query_sec
    error('run_analysis:badDuration', ...
          'query_source_sec must exceed shift_sec + query_sec.');
  end
end


function ensure_dir(path)
  if isempty(path), return; end
  if exist(path, 'dir') ~= 7
    [ok, msg] = mkdir(path);
    if ~ok
      error('run_analysis:mkdirFailed', ...
            'Could not create directory %s: %s', path, msg);
    end
  end
end


function close_if_open(fid)
  try
    fclose(fid);
  catch
  end
end
