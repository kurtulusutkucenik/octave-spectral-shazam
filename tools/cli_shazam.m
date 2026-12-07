function varargout = cli_shazam(varargin)
%CLI_SHAZAM Command-line entry point for octave-spectral-shazam.
%
%   cli_shazam('demo')
%   cli_shazam('verify', '--json')
%   cli_shazam('enroll', '--db', 'out/fingerprint_db.json', ...
%              '--id', 'fan_coil_A', '--audio', 'clip.wav')
%   cli_shazam('query', '--db', 'out/fingerprint_db.json', ...
%              '--audio', 'clip.wav')
%
%   Modes
%     enroll  Add/replace one synthetic or WAV fingerprint record.
%     query   Match an audio clip or synthetic profile against the database.
%     verify  Run device matching and ENF verification on a synthetic clip.
%     demo    End-to-end synthetic scenario, JSONL telemetry and PNG report.
%
%   Flags
%     --db PATH           fingerprint database JSON (default cfg.db.default_path)
%     --id NAME           enrollment profile id (default fan_coil_A)
%     --query-id NAME     synthetic query profile (default fan_coil_A)
%     --audio PATH        WAV/audio input (optional; otherwise synthetic audio)
%     --snr DB            synthetic query SNR in dB (default 5)
%     --seed N            deterministic synthetic seed (default 31)
%     --duration SEC      synthetic duration (default 4 s)
%     --out DIR           output directory (default out)
%     --report PATH       PNG report path (default out/shazam_report.png)
%     --docs-report PATH  documentation PNG path
%     --json              print one telemetry JSON object on stdout
%     --stream            print one telemetry JSON object per line (JSONL)
%     --rebuild           rebuild the synthetic demo database
%     --help              show this help
%
%   Telemetry schema: spectral-shazam.telemetry/1.0
%   Every emitted record contains event, matched_id, confidence, offset_sec,
%   enf_hz, grid_valid, tampered and splice_sec.

  opts = parse_opts(varargin);
  if opts.help
    print_usage();
    if nargout > 0
      varargout{1} = struct('help', true);
    end
    return;
  end

  cfg = default_cfg();
  ensure_dir(opts.out);
  ensure_dir(opts.docs_dir);
  ensure_dir(fileparts(opts.report));
  ensure_dir(fileparts(opts.docs_report));
  if isempty(opts.db)
    opts.db = cfg.db.default_path;
  end

  switch lower(opts.mode)
    case 'enroll'
      result = run_enroll(opts, cfg);
    case 'query'
      result = run_query(opts, cfg);
    case {'verify', 'demo'}
      result = run_verify_demo(opts, cfg);
    otherwise
      error('cli_shazam:badMode', ...
            'Unknown mode "%s" (expected enroll/query/verify/demo).', ...
            opts.mode);
  end

  if nargout > 0
    varargout{1} = result;
  end
end


% =======================================================================
% Modes
% =======================================================================
function result = run_enroll(opts, cfg)
  [x, fs, source] = load_input(opts, opts.id, true, cfg);
  if fs ~= cfg.fs
    error('cli_shazam:badSampleRate', ...
          'Audio fs=%g Hz does not match cfg.fs=%g Hz.', fs, cfg.fs);
  end

  if exist(opts.db, 'file') == 2
    db = fingerprint_db('load_db', opts.db, cfg);
  else
    db = fingerprint_db('new', cfg);
  end
  meta = struct('source', source, 'profile', opts.id, 'seed', opts.seed);
  db = fingerprint_db('enroll', db, opts.id, x, cfg, meta);
  fingerprint_db('save_db', db, opts.db);

  rec = make_telemetry('enroll', opts.id, 1, 0, NaN, false, false, NaN);
  rec.db = opts.db;
  rec.audio = source;
  result = rec;
  write_jsonl(opts.telemetry, {rec});
  emit_records({rec}, opts, rec);
  note(opts, 'Enrolled %s -> %s\n', opts.id, opts.db);
end


function result = run_query(opts, cfg)
  if exist(opts.db, 'file') ~= 2
    error('cli_shazam:noDb', 'Database not found: %s', opts.db);
  end
  db = fingerprint_db('load_db', opts.db, cfg);
  [x, fs, source] = load_input(opts, opts.query_id, false, cfg);
  if fs ~= cfg.fs
    error('cli_shazam:badSampleRate', ...
          'Audio fs=%g Hz does not match cfg.fs=%g Hz.', fs, cfg.fs);
  end

  peaks = extract_peaks(x, cfg.fs, cfg);
  match = fingerprint_db('query', db, peaks, cfg);
  enf = run_enf(x, cfg);
  report = render_report(opts, cfg, x, peaks, match, enf, ...
                         sprintf('Query: %s', source));

  rec = telemetry_from_match('query', match, enf);
  rec.audio = source;
  rec.db = opts.db;
  rec.report = report;
  result = rec;
  write_jsonl(opts.telemetry, {rec});
  emit_records({rec}, opts, rec);
  note(opts, 'Query %s -> %s (confidence %.3f, offset %.3f s)\n', ...
       source, match.matched_id, match.confidence, match.offset_sec);
end


function result = run_verify_demo(opts, cfg)
  [db, enrolled] = build_or_load_db(opts, cfg);
  [x, fs, source] = load_input(opts, opts.query_id, false, cfg);
  if fs ~= cfg.fs
    error('cli_shazam:badSampleRate', ...
          'Audio fs=%g Hz does not match cfg.fs=%g Hz.', fs, cfg.fs);
  end

  % Use a time-shifted query so the offset histogram demonstrates the
  % intended t_db - t_query alignment rather than an exact zero offset.
  if isempty(opts.audio)
    shift_frames = round(1.0 * cfg.fs / cfg.stft.hop_len);
    s0 = shift_frames * cfg.stft.hop_len + 1;
    nq = round(2.5 * cfg.fs);
    if s0 + nq - 1 <= numel(x)
      x = x(s0:s0 + nq - 1);
      source = sprintf('%s (shifted %.2f s)', source, ...
                       shift_frames * cfg.stft.hop_len / cfg.fs);
    end
  end

  peaks = extract_peaks(x, cfg.fs, cfg);
  match = fingerprint_db('query', db, peaks, cfg);

  % Demo/verification ENF scenario: a clean 6 s hum recording with a
  % 0.37 s cut-and-paste edit at 2.000 s.
  [xenf, enf] = demo_enf(cfg);
  report = render_report(opts, cfg, x, peaks, match, enf, ...
                         sprintf('%s: %s', opts.mode, source));

  recs = cell(1, numel(enrolled) + 2);
  for k = 1:numel(enrolled)
    recs{k} = make_telemetry('enroll', enrolled{k}, 1, 0, ...
                             NaN, false, false, NaN);
    recs{k}.db = opts.db;
    recs{k}.source = 'synthetic';
  end
  verify_rec = telemetry_from_match('verify', match, enf);
  verify_rec.audio = source;
  verify_rec.db = opts.db;
  verify_rec.report = report;
  recs{end - 1} = verify_rec;
  summary = verify_rec;
  summary.event = opts.mode;
  summary.enf_seconds = numel(xenf) / cfg.fs;
  recs{end} = summary;
  write_jsonl(opts.telemetry, recs);

  emit_records(recs, opts, summary);
  note(opts, '%s complete: matched=%s conf=%.3f tampered=%d report=%s\n', ...
       upper(opts.mode), match.matched_id, match.confidence, ...
       enf.tampered, report);
  result = summary;
end


% =======================================================================
% Input / demo helpers
% =======================================================================
function [x, fs, source] = load_input(opts, profile, for_enroll, cfg)
  if ~isempty(opts.audio)
    if exist(opts.audio, 'file') ~= 2
      error('cli_shazam:noAudio', 'Audio file not found: %s', opts.audio);
    end
    if exist('audioread', 'file') ~= 0 || exist('audioread', 'builtin') ~= 0
      [raw, fs] = audioread(opts.audio);
    else
      error('cli_shazam:noAudioread', ...
            'audioread is not available in this Octave installation.');
    end
    if size(raw, 2) > 1
      raw = mean(raw, 2);
    end
    x = raw(:);
    source = opts.audio;
    return;
  end

  if isempty(profile)
    profile = 'fan_coil_A';
  end
  if for_enroll
    snr = Inf;
  else
    snr = opts.snr;
  end
  [x, info] = synth_device(profile, opts.duration, cfg, ...
                           struct('snr_db', snr, 'seed', opts.seed, ...
                                  'hum', true, 'transients', true));
  fs = info.fs;
  source = sprintf('synthetic:%s', profile);
end


function [db, enrolled] = build_or_load_db(opts, cfg)
  enrolled = cfg.synth.profiles;
  if ~opts.rebuild && exist(opts.db, 'file') == 2
    db = fingerprint_db('load_db', opts.db, cfg);
    if numel(db.records) == numel(enrolled)
      return;
    end
  end

  db = fingerprint_db('new', cfg);
  seeds = [101 202 303];
  for k = 1:numel(enrolled)
    p = enrolled{k};
    x = synth_device(p, 4.0, cfg, ...
                     struct('snr_db', Inf, 'seed', seeds(k), ...
                            'hum', true, 'transients', true));
    db = fingerprint_db('enroll', db, p, x, cfg, ...
                        struct('profile', p, 'seed', seeds(k), ...
                               'condition', 'clean_enrollment'));
  end
  fingerprint_db('save_db', db, opts.db);
end


function [x, enf] = demo_enf(cfg)
  x = synth_device('fan_coil_A', 6.0, cfg, ...
                   struct('snr_db', Inf, 'seed', 31, ...
                          'hum', true, 'transients', false));
  cut_start = round(2.00 * cfg.fs);
  cut_end   = round(2.37 * cfg.fs);
  x = [x(1:cut_start); x(cut_end+1:end)];
  enf = run_enf(x, cfg);
end


% =======================================================================
% Telemetry / JSON / ENF helpers
% =======================================================================
function s = telemetry_schema()
  s = 'spectral-shazam.telemetry/1.0';
end


function rec = make_telemetry(event, matched_id, confidence, offset_sec, ...
                               enf_hz, grid_valid, tampered, splice_sec)
  rec = struct();
  rec.schema      = telemetry_schema();
  rec.event       = event;
  rec.matched_id  = matched_id;
  rec.confidence  = double(confidence);
  rec.offset_sec  = double(offset_sec);
  rec.enf_hz      = double(enf_hz);
  rec.grid_valid  = logical(grid_valid);
  rec.tampered    = logical(tampered);
  rec.splice_sec  = double(splice_sec);
  rec.ts_utc      = strftime('%Y-%m-%dT%H:%M:%SZ', gmtime(time()));
end


function rec = telemetry_from_match(event, match, enf)
  if isfield(enf, 'grid_valid') && enf.grid_valid && ...
     isfield(enf, 'grid_hz') && isfinite(enf.grid_hz)
    ehz = enf.grid_hz;
  else
    ehz = NaN;
  end
  if ~isfield(enf, 'tampered'), enf.tampered = false; end
  if ~isfield(enf, 'splice_sec'), enf.splice_sec = NaN; end
  rec = make_telemetry(event, match.matched_id, match.confidence, ...
                       match.offset_sec, ehz, enf.grid_valid, ...
                       enf.tampered, enf.splice_sec);
  rec.aligned_hashes = match.aligned_hashes;
  rec.total_query_hashes = match.total_query_hashes;
  rec.grid_reason = enf.reason;
end


function enf = run_enf(x, cfg)
  try
    enf = enf_forensics(x, cfg.fs, cfg);
  catch err
    enf = struct('grid_valid', false, 'grid_hz', NaN, ...
                 'reason', err.message, 'time_sec', zeros(0, 1), ...
                 'enf_hz_trace', zeros(0, 1), ...
                 'splice_sec', NaN, 'tampered', false, ...
                 'splice_score', 0);
  end
end


function emit_records(records, opts, summary)
  if opts.stream
    for k = 1:numel(records)
      fprintf('%s\n', jsonencode(records{k}));
    end
  elseif opts.json
    fprintf('%s\n', jsonencode(summary));
  end
end


function write_jsonl(path, records)
  ensure_dir(fileparts(path));
  fid = fopen(path, 'w');
  if fid < 0
    error('cli_shazam:writeFailed', 'Could not write telemetry: %s', path);
  end
  cleaner = onCleanup(@() close_if_open(fid));
  for k = 1:numel(records)
    fprintf(fid, '%s\n', jsonencode(records{k}));
  end
  fclose(fid);
  clear cleaner;
end


function note(opts, fmt, varargin)
  if ~opts.json && ~opts.stream
    fprintf(fmt, varargin{:});
  end
end


% =======================================================================
% PNG report
% =======================================================================
function report = render_report(opts, cfg, x, peaks, match, enf, title_txt)
  report = opts.report;
  [S_db, t_sec, f_hz] = stft_plot_matrix(x, cfg);
  [hist_counts, hist_sec] = histogram_axis(match);

  configure_headless_graphics();
  fig = figure('visible', 'off');
  set(fig, 'Position', [80 80 1800 1400], 'Name', title_txt);

  % Panel 1: spectrogram + constellation peaks.
  subplot(3, 1, 1);
  if ~isempty(S_db)
    imagesc(t_sec, f_hz, S_db);
    axis xy;
    colormap('jet');
    colorbar;
    ymax = min(8000, cfg.fs / 2);
    ylim([0 ymax]);
    title(sprintf('Constellation fingerprint - %s', title_txt));
    xlabel('Time [s]');
    ylabel('Frequency [Hz]');
    hold on;
    if isfield(peaks, 'time_sec') && ~isempty(peaks.time_sec)
      plot(peaks.time_sec, peaks.freq_refined_hz, 'wo', ...
           'MarkerSize', 2.5, 'MarkerFaceColor', 'w');
    end
    hold off;
  else
    text(0.1, 0.5, 'Spectrogram unavailable', 'Units', 'normalized');
    axis off;
  end

  % Panel 2: t_db - t_query offset histogram.
  subplot(3, 1, 2);
  if ~isempty(hist_counts)
    bar(hist_sec, hist_counts, 1.0, 'FaceColor', [0.15 0.45 0.75]);
    grid on;
    [~, pk] = max(hist_counts);
    hold on;
    plot(hist_sec(pk), hist_counts(pk), 'rv', 'MarkerSize', 10, ...
         'MarkerFaceColor', 'r');
    hold off;
    title(sprintf(['Time-offset histogram (t_db - t_query) - ' ...
                   'matched %s, conf %.3f'], match.matched_id, ...
                  match.confidence));
    xlabel('Offset [s]');
    ylabel('Aligned hash votes');
    xlim([match.offset_sec - 1.0, match.offset_sec + 1.0]);
  else
    text(0.1, 0.5, 'No offset votes available', 'Units', 'normalized');
    axis off;
  end

  % Panel 3: 50 Hz ENF contour and anomaly thresholds.
  subplot(3, 1, 3);
  plot_enf_panel(enf, cfg, match);

  try
    print(fig, report, '-dpng', '-r160');
  catch err
    close(fig);
    error('cli_shazam:reportFailed', ...
          'Could not render PNG report %s: %s', report, err.message);
  end
  close(fig);

  if ~isempty(opts.docs_report)
    ensure_dir(fileparts(opts.docs_report));
    [ok, msg] = copyfile(report, opts.docs_report);
    if ~ok
      warning('cli_shazam:docsCopy', ...
              'Could not copy report to %s: %s', opts.docs_report, msg);
    end
  end
end


function [S_db, t_sec, f_hz] = stft_plot_matrix(x, cfg)
  x = x(:);
  wlen = cfg.stft.win_len;
  hop  = cfg.stft.hop_len;
  nfft = max(cfg.stft.nfft, wlen);
  if numel(x) < wlen
    x = [x; zeros(wlen - numel(x), 1)];
  end
  nf = floor((numel(x) - wlen) / hop) + 1;
  nb = floor(nfft / 2) + 1;
  S_db = zeros(nb, nf);
  w = hanning(wlen);
  for k = 1:nf
    a = (k - 1) * hop + 1;
    seg = x(a:a + wlen - 1);
    if cfg.stft.remove_dc
      seg = seg - mean(seg);
    end
    X = fft(w .* seg, nfft);
    S_db(:, k) = 20 * log10(abs(X(1:nb)) + eps);
  end
  t_sec = ((0:nf-1) * hop + (wlen - 1) / 2) / cfg.fs;
  f_hz  = (0:nb-1)' * cfg.fs / nfft;
end


function [counts, centers] = histogram_axis(match)
  counts = [];
  centers = [];
  if ~isfield(match, 'offset_histogram') || isempty(match.offset_histogram)
    return;
  end
  counts = match.offset_histogram(:);
  n = numel(counts);
  [~, pk] = max(counts);
  bin = match.offset_bin_sec;
  centers = match.offset_sec + ((1:n)' - pk) * bin;
end


function plot_enf_panel(enf, cfg, match)
  if isfield(enf, 'time_sec') && ~isempty(enf.time_sec) && ...
     isfield(enf, 'enf_hz_trace') && ~isempty(enf.enf_hz_trace)
    t = enf.time_sec(:);
    f = enf.enf_hz_trace(:);
    plot(t, f, 'b-', 'LineWidth', 1.5);
    hold on;
    f0 = cfg.enf.nominal_hz;
    th = cfg.enf.splice_jump_hz;
    plot([t(1) t(end)], [f0 + th, f0 + th], 'r--', 'LineWidth', 1.0);
    plot([t(1) t(end)], [f0 - th, f0 - th], 'r--', 'LineWidth', 1.0);
    if isfield(enf, 'splice_sec') && isfinite(enf.splice_sec)
      yl = [min(f) - 0.1, max(f) + 0.1];
      plot([enf.splice_sec enf.splice_sec], yl, 'm-.', 'LineWidth', 1.3);
    end
    hold off;
    grid on;
    title(sprintf(['ENF %s contour - tampered=%d, splice=%.3f s, ' ...
                   'score=%.2f'], ...
                  enf.reason, enf.tampered, enf.splice_sec, ...
                  enf.splice_score));
    xlabel('Time [s]');
    ylabel('Instantaneous frequency [Hz]');
  else
    text(0.1, 0.5, 'ENF contour unavailable for this clip', ...
         'Units', 'normalized');
    axis off;
  end
end


% =======================================================================
% Option parsing / small utilities
% =======================================================================
function opts = parse_opts(args)
  opts = struct();
  opts.mode         = 'demo';
  opts.db           = '';
  opts.id           = 'fan_coil_A';
  opts.query_id     = 'fan_coil_A';
  opts.audio        = '';
  opts.snr          = 5;
  opts.seed         = 31;
  opts.duration     = 4.0;
  opts.out          = 'out';
  opts.report       = fullfile('out', 'shazam_report.png');
  opts.report_given = false;
  opts.docs_report  = fullfile('docs', 'images', 'shazam_report.png');
  opts.docs_dir     = fullfile('docs', 'images');
  opts.telemetry    = fullfile('out', 'telemetry.jsonl');
  opts.json         = false;
  opts.stream       = false;
  opts.rebuild      = false;
  opts.help         = false;

  k = 1;
  if ~isempty(args) && ischar(args{1}) && ~strncmp(args{1}, '--', 2)
    opts.mode = args{1};
    k = 2;
  end

  while k <= numel(args)
    a = args{k};
    if ~ischar(a)
      error('cli_shazam:badArg', 'Arguments must be strings.');
    end
    switch lower(a)
      case {'-h', '--help'}
        opts.help = true;
        k = k + 1;
      case '--db'
        opts.db = next_arg(args, k);
        k = k + 2;
      case {'--id', '--profile'}
        opts.id = next_arg(args, k);
        k = k + 2;
      case '--query-id'
        opts.query_id = next_arg(args, k);
        k = k + 2;
      case '--audio'
        opts.audio = next_arg(args, k);
        k = k + 2;
      case '--snr'
        opts.snr = str2double(next_arg(args, k));
        k = k + 2;
      case '--seed'
        opts.seed = round(str2double(next_arg(args, k)));
        k = k + 2;
      case '--duration'
        opts.duration = str2double(next_arg(args, k));
        k = k + 2;
      case '--out'
        opts.out = next_arg(args, k);
        k = k + 2;
      case '--report'
        opts.report = next_arg(args, k);
        opts.report_given = true;
        k = k + 2;
      case '--docs-report'
        opts.docs_report = next_arg(args, k);
        k = k + 2;
      case '--json'
        opts.json = true;
        k = k + 1;
      case '--stream'
        opts.stream = true;
        k = k + 1;
      case '--rebuild'
        opts.rebuild = true;
        k = k + 1;
      otherwise
        error('cli_shazam:badArg', 'Unknown option: %s', a);
    end
  end

  if opts.snr ~= opts.snr || ~isfinite(opts.snr)
    error('cli_shazam:badArg', '--snr must be finite.');
  end
  if opts.duration <= 0
    error('cli_shazam:badArg', '--duration must be positive.');
  end
  if ~opts.report_given
    opts.report = fullfile(opts.out, 'shazam_report.png');
  end
  if isempty(opts.report)
    opts.report = fullfile(opts.out, 'shazam_report.png');
  end
  if isempty(opts.docs_report)
    opts.docs_report = fullfile('docs', 'images', 'shazam_report.png');
  end
  opts.telemetry = fullfile(opts.out, 'telemetry.jsonl');
end


function v = next_arg(args, k)
  if k >= numel(args)
    error('cli_shazam:badArg', 'Option %s requires a value.', args{k});
  end
  v = args{k + 1};
end


function print_usage()
  fprintf(['octave-spectral-shazam CLI\n\n' ...
           'Usage: cli_shazam(<mode>, [options])\n\n' ...
           'Modes: enroll, query, verify, demo\n' ...
           'Options: --db PATH --id NAME --query-id NAME --audio PATH\n' ...
           '         --snr DB --seed N --duration SEC --out DIR\n' ...
           '         --report PATH --docs-report PATH --json --stream\n' ...
           '         --rebuild --help\n\n' ...
           'Telemetry schema: spectral-shazam.telemetry/1.0\n']);
end


function ensure_dir(path)
  if isempty(path), return; end
  if exist(path, 'dir') ~= 7
    [ok, msg] = mkdir(path);
    if ~ok
      error('cli_shazam:mkdirFailed', ...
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
