function varargout = fingerprint_db(action, varargin)
%FINGERPRINT_DB JSON-backed device fingerprint database and time-offset matcher.
%
%   db = fingerprint_db('new', cfg)
%       Create an empty database. cfg is optional and defaults to
%       default_cfg().
%
%   db = fingerprint_db('enroll', db, id, data, cfg, metadata)
%       Add or replace the fingerprint record named id. data may be an audio
%       vector, an extract_peaks struct, or a build_hashes struct. Audio is
%       converted with extract_peaks + build_hashes. metadata is an optional
%       JSON-safe struct describing the enrolled source.
%
%   path = fingerprint_db('save_db', db, path)
%       Serialise db as JSON. When path is omitted, db.default_path is used.
%
%   db = fingerprint_db('load_db', path, cfg)
%       Read and validate a JSON database. cfg is only used as a fallback for
%       legacy records that omit sampling metadata.
%
%   result = fingerprint_db('query', db, data, cfg)
%       Match data (audio vector, peaks struct, or hash struct) against every
%       stored record using a time-offset histogram of t_db - t_query. The
%       result contains at least:
%           matched_id, confidence, aligned_hashes,
%           total_query_hashes, offset_sec
%       A query below cfg.db.confidence_threshold or with fewer than
%       cfg.db.min_aligned_hashes votes returns matched_id = 'unknown'.
%
%   The database is deliberately plain Octave data so it can be inspected with
%   jsondecode/fileread. Hash vectors are stored as parallel arrays:
%       hash, anchor_frame, anchor_sec, f1_idx, f2_idx, f1_q, f2_q, dt
%
%   Run tests with: make test

  if nargin < 1 || isempty(action)
    action = 'new';
  end
  if ~ischar(action)
    error('fingerprint_db:badAction', 'Action must be a string.');
  end
  action = lower(strtrim(action));

  switch action
    case {'new', 'empty'}
      cfg = arg_or(varargin, 1, default_cfg());
      cfg = validate_cfg(cfg);
      if nargout > 1
        error('fingerprint_db:badNargout', ...
              'The new action returns at most one output.');
      end
      varargout{1} = empty_db(cfg);

    case 'enroll'
      if numel(varargin) < 3
        error('fingerprint_db:badArgs', ...
              ['Usage: fingerprint_db(''enroll'', db, id, data, ' ...
               'cfg, metadata)']);
      end
      db   = ensure_db(varargin{1});
      id   = varargin{2};
      data = varargin{3};
      cfg  = validate_cfg(arg_or(varargin, 4, default_cfg()));
      meta = arg_or(varargin, 5, struct());
      varargout{1} = op_enroll(db, id, data, cfg, meta);

    case {'save', 'save_db'}
      if numel(varargin) < 1
        error('fingerprint_db:badArgs', ...
              'Usage: fingerprint_db(''save_db'', db, path)');
      end
      db   = ensure_db(varargin{1});
      path = arg_or(varargin, 2, db.default_path);
      varargout{1} = op_save(db, path);

    case {'load', 'load_db'}
      if numel(varargin) < 1 || isempty(varargin{1})
        error('fingerprint_db:badArgs', ...
              'Usage: fingerprint_db(''load_db'', path, cfg)');
      end
      path = varargin{1};
      cfg  = validate_cfg(arg_or(varargin, 2, default_cfg()));
      varargout{1} = op_load(path, cfg);

    case 'query'
      if numel(varargin) < 2
        error('fingerprint_db:badArgs', ...
              'Usage: fingerprint_db(''query'', db, data, cfg)');
      end
      db   = ensure_db(varargin{1});
      data = varargin{2};
      cfg  = validate_cfg(arg_or(varargin, 3, default_cfg()));
      varargout{1} = op_query(db, data, cfg);

    otherwise
      error('fingerprint_db:badAction', ...
            'Unknown action "%s" (expected new/enroll/save_db/load_db/query).', ...
            action);
  end
end

% =======================================================================
% Public operations
% =======================================================================
function db = empty_db(cfg)
  now_utc = utc_now();
  db = struct();
  db.schema       = cfg.db.schema;
  db.created_utc  = now_utc;
  db.updated_utc  = now_utc;
  db.config       = config_snapshot(cfg);
  db.default_path = cfg.db.default_path;
  db.records      = {};
end

function db = op_enroll(db, id, data, cfg, meta)
  if isstring(id), id = char(id); end
  if ~ischar(id) || isempty(strtrim(id))
    error('fingerprint_db:badId', 'Profile id must be a non-empty string.');
  end
  id = strtrim(id);

  [H, auto_meta] = hashes_from_data(data, cfg);
  if isempty(H.hash)
    error('fingerprint_db:emptyEnrollment', ...
          'Enrollment for "%s" produced no hashes.', id);
  end

  rec = make_record(id, H, cfg, meta, auto_meta);
  idx = find_record(db, id);
  if idx > 0
    db.records{idx} = rec;
  else
    db.records{end + 1} = rec;
  end
  db.updated_utc = utc_now();
end

function path = op_save(db, path)
  if isstring(path), path = char(path); end
  if ~ischar(path) || isempty(strtrim(path))
    error('fingerprint_db:badPath', 'Database path must be a non-empty string.');
  end
  path = strtrim(path);

  parent = fileparts(path);
  if ~isempty(parent) && exist(parent, 'dir') ~= 7
    [ok, msg] = mkdir(parent);
    if ~ok
      error('fingerprint_db:mkdirFailed', ...
            'Could not create database directory %s: %s', parent, msg);
    end
  end

  try
    txt = jsonencode(db);
  catch err
    error('fingerprint_db:encodeFailed', ...
          'Could not encode database as JSON: %s', err.message);
  end

  tmp = [path '.tmp'];
  fid = fopen(tmp, 'w');
  if fid < 0
    error('fingerprint_db:writeFailed', ...
          'Could not open temporary database file %s for writing.', tmp);
  end
  cleaner = onCleanup(@() close_if_open(fid));
  fprintf(fid, '%s\n', txt);
  fclose(fid);
  clear cleaner;

  [ok, msg] = movefile(tmp, path, 'f');
  if ~ok
    if exist(tmp, 'file') == 2, unlink(tmp); end
    error('fingerprint_db:writeFailed', ...
          'Could not replace database file %s: %s', path, msg);
  end
end

function db = op_load(path, cfg)
  if isstring(path), path = char(path); end
  if ~ischar(path) || isempty(strtrim(path))
    error('fingerprint_db:badPath', 'Database path must be a non-empty string.');
  end
  path = strtrim(path);
  if exist(path, 'file') ~= 2
    error('fingerprint_db:fileNotFound', ...
          'Fingerprint database not found: %s', path);
  end

  try
    raw = jsondecode(fileread(path));
  catch err
    error('fingerprint_db:decodeFailed', ...
          'Could not decode JSON database %s: %s', path, err.message);
  end
  db = normalize_db(raw, cfg);
end

function res = op_query(db, data, cfg)
  H = hashes_from_data(data, cfg);
  total_query_hashes = numel(H.hash);

  [qh, qt] = dedupe_hashes(H.hash, H.anchor_sec, H.anchor_frame);
  nrec = numel(db.records);
  if nrec == 0 || isempty(qh) || total_query_hashes == 0
    res = unknown_result(total_query_hashes, 0, 0, 0, cfg, '');
    return;
  end

  cand = repmat(struct('matched_id', '', 'confidence', 0, ...
                       'aligned_hashes', 0, 'offset_sec', 0, ...
                       'offset_histogram', []), 0, 1);
  for k = 1:nrec
    rec = db.records{k};
    [aligned, offset_sec, hist] = score_record(rec, qh, qt, cfg);
    % Repeated stationary hashes can create several votes per query
    % occurrence in adjacent offset bins. Report coverage, not an inflated
    % vote total, so confidence is always a true fraction in [0, 1].
    aligned = min(aligned, total_query_hashes);
    confidence = min(1, max(0, aligned / max(1, total_query_hashes)));
    cand(k).matched_id       = rec.id;
    cand(k).confidence       = confidence;
    cand(k).aligned_hashes   = aligned;
    cand(k).offset_sec       = offset_sec;
    cand(k).offset_histogram = hist;
  end

  confs  = [cand.confidence];
  aligns = [cand.aligned_hashes];
  [~, order] = sortrows([-confs(:), -aligns(:)]);
  best = cand(order(1));
  if numel(order) > 1
    second_conf = cand(order(2)).confidence;
  else
    second_conf = 0;
  end

  identified = best.aligned_hashes >= cfg.db.min_aligned_hashes && ...
               best.confidence >= cfg.db.confidence_threshold;
  if identified
    matched_id = best.matched_id;
  else
    matched_id = 'unknown';
  end

  res = struct();
  res.matched_id             = matched_id;
  res.confidence             = best.confidence;
  res.aligned_hashes         = best.aligned_hashes;
  res.total_query_hashes     = total_query_hashes;
  res.offset_sec             = best.offset_sec;
  res.candidate_id           = best.matched_id;
  res.second_best_confidence = second_conf;
  res.offset_bin_sec         = cfg.db.offset_bin_sec;
  res.confidence_threshold   = cfg.db.confidence_threshold;
  res.min_aligned_hashes     = cfg.db.min_aligned_hashes;
  res.offset_histogram       = best.offset_histogram;
end

function res = unknown_result(total_query_hashes, aligned, confidence, offset, cfg, candidate)
  res = struct();
  res.matched_id             = 'unknown';
  res.confidence             = confidence;
  res.aligned_hashes         = aligned;
  res.total_query_hashes     = total_query_hashes;
  res.offset_sec             = offset;
  res.candidate_id           = candidate;
  res.second_best_confidence = 0;
  res.offset_bin_sec         = cfg.db.offset_bin_sec;
  res.confidence_threshold   = cfg.db.confidence_threshold;
  res.min_aligned_hashes     = cfg.db.min_aligned_hashes;
  res.offset_histogram       = [];
end


% =======================================================================
% Database / record normalisation
% =======================================================================
function db = ensure_db(db)
  if ~isstruct(db) || ~isfield(db, 'schema') || ~isfield(db, 'records')
    error('fingerprint_db:badDb', ...
          'Database must be a struct created by fingerprint_db(''new'').');
  end
  if ~iscell(db.records)
    if isempty(db.records)
      db.records = {};
    elseif isstruct(db.records)
      old = db.records;
      db.records = cell(1, numel(old));
      for k = 1:numel(old)
        db.records{k} = old(k);
      end
    else
      error('fingerprint_db:badDb', 'db.records must be a cell array.');
    end
  end
  if ~isfield(db, 'config') || ~isstruct(db.config)
    db.config = config_snapshot(default_cfg());
  end
  if ~isfield(db, 'default_path') || isempty(db.default_path)
    db.default_path = default_cfg().db.default_path;
  end
end

function db = normalize_db(raw, cfg)
  if ~isstruct(raw)
    error('fingerprint_db:badJson', 'JSON root must be an object.');
  end
  if ~isfield(raw, 'schema') || ~ischar(raw.schema)
    error('fingerprint_db:badSchema', 'JSON database has no schema field.');
  end
  if ~strcmp(raw.schema, cfg.db.schema)
    error('fingerprint_db:badSchema', ...
          'Unsupported database schema "%s" (expected "%s").', ...
          raw.schema, cfg.db.schema);
  end

  base_cfg = cfg;
  if isfield(raw, 'config') && isstruct(raw.config)
    base_cfg = merge_db_config(base_cfg, raw.config);
  end

  db = struct();
  db.schema       = raw.schema;
  db.created_utc  = field_string(raw, 'created_utc', utc_now());
  db.updated_utc  = field_string(raw, 'updated_utc', db.created_utc);
  db.default_path = field_string(raw, 'default_path', cfg.db.default_path);
  db.config       = config_snapshot(base_cfg);
  db.records      = {};

  if ~isfield(raw, 'records') || isempty(raw.records)
    return;
  end
  if iscell(raw.records)
    recs = raw.records;
  elseif isstruct(raw.records)
    recs = cell(1, numel(raw.records));
    for k = 1:numel(raw.records)
      recs{k} = raw.records(k);
    end
  else
    error('fingerprint_db:badJson', 'JSON records must be an array of objects.');
  end

  for k = 1:numel(recs)
    db.records{k} = normalize_record(recs{k}, base_cfg);
  end
end

function rec = normalize_record(raw, cfg)
  if ~isstruct(raw)
    error('fingerprint_db:badRecord', 'Each database record must be an object.');
  end
  if ~isfield(raw, 'id') || ~ischar(raw.id) || isempty(strtrim(raw.id))
    error('fingerprint_db:badRecord', 'A record has a missing or invalid id.');
  end

  fs   = field_number(raw, 'fs', cfg.fs);
  hop  = field_number(raw, 'hop_len', cfg.stft.hop_len);
  nfft = field_number(raw, 'nfft', cfg.stft.nfft);
  if ~(isfinite(fs) && fs > 0 && isfinite(hop) && hop > 0)
    error('fingerprint_db:badRecord', ...
          'Record "%s" has invalid sampling metadata.', raw.id);
  end

  if ~isfield(raw, 'hash')
    error('fingerprint_db:badRecord', ...
          'Record "%s" has no hash field.', raw.id);
  end
  hash = validate_hash_vector(raw.hash, raw.id);
  n = numel(hash);

  has_sec = isfield(raw, 'anchor_sec') && ~isempty(raw.anchor_sec);
  has_frm = isfield(raw, 'anchor_frame') && ~isempty(raw.anchor_frame);
  if ~has_sec && ~has_frm
    error('fingerprint_db:badRecord', ...
          'Record "%s" has neither anchor_sec nor anchor_frame.', raw.id);
  end
  if has_sec
    anchor_sec = raw.anchor_sec(:);
    if ~isnumeric(anchor_sec) || any(~isfinite(anchor_sec)) || any(anchor_sec < 0)
      error('fingerprint_db:badRecord', ...
            'Record "%s" has invalid anchor_sec values.', raw.id);
    end
    anchor_sec = double(anchor_sec);
  end
  if has_frm
    anchor_frame = raw.anchor_frame(:);
    if ~isnumeric(anchor_frame) || any(~isfinite(anchor_frame)) || ...
       any(anchor_frame < 1) || any(anchor_frame ~= round(anchor_frame))
      error('fingerprint_db:badRecord', ...
            'Record "%s" has invalid anchor_frame values.', raw.id);
    end
    anchor_frame = double(anchor_frame);
  end

  if has_sec && numel(anchor_sec) ~= n
    error('fingerprint_db:badRecord', ...
          'Record "%s" hash and anchor_sec lengths differ.', raw.id);
  end
  if has_frm && numel(anchor_frame) ~= n
    error('fingerprint_db:badRecord', ...
          'Record "%s" hash and anchor_frame lengths differ.', raw.id);
  end
  if ~has_sec
    anchor_sec = (anchor_frame - 1) * hop / fs;
  end
  if ~has_frm
    anchor_frame = round(anchor_sec * fs / hop) + 1;
  end

  meta = struct();
  if isfield(raw, 'metadata') && isstruct(raw.metadata) && ~isempty(raw.metadata)
    meta = raw.metadata;
  end

  rec = struct();
  rec.id           = strtrim(raw.id);
  rec.hash         = hash;
  rec.anchor_frame = anchor_frame;
  rec.anchor_sec   = anchor_sec;
  rec.f1_idx       = optional_vector(raw, 'f1_idx', n);
  rec.f2_idx       = optional_vector(raw, 'f2_idx', n);
  rec.f1_q         = optional_vector(raw, 'f1_q', n);
  rec.f2_q         = optional_vector(raw, 'f2_q', n);
  rec.dt           = optional_vector(raw, 'dt', n);
  rec.freq_mode    = field_string(raw, 'freq_mode', '');
  rec.freq_quant_hz = field_number(raw, 'freq_quant_hz', 0);
  rec.fs           = fs;
  rec.hop_len      = hop;
  rec.nfft         = nfft;
  rec.duration_sec = field_number(raw, 'duration_sec', ...
                                  max([anchor_sec; 0]) + hop / fs);
  rec.enrolled_utc = field_string(raw, 'enrolled_utc', '');
  rec.metadata     = meta;
end


% =======================================================================
% Hash construction / record helpers
% =======================================================================
function [H, auto_meta] = hashes_from_data(data, cfg)
  auto_meta = struct();
  if isstruct(data)
    if isfield(data, 'hash')
      H = canonical_hash_struct(data, cfg);
      auto_meta = struct('source', 'hash_struct', 'n_hashes', numel(H.hash));
    elseif isfield(data, 'time_idx') && isfield(data, 'freq_idx')
      H = build_hashes(data, cfg);
      auto_meta = struct('source', 'peaks_struct', ...
                         'n_peaks', numel(data.time_idx), ...
                         'n_hashes', numel(H.hash));
    else
      error('fingerprint_db:badData', ...
            ['data struct must contain hash/anchor_sec or ' ...
             'time_idx/freq_idx.']);
    end
  elseif isnumeric(data) && isvector(data)
    x = data(:);
    if numel(x) < 2
      error('fingerprint_db:badData', ...
            'Audio input must contain at least two samples.');
    end
    peaks = extract_peaks(x, cfg.fs, cfg);
    H = build_hashes(peaks, cfg);
    auto_meta = struct('source', 'audio', 'n_samples', numel(x), ...
                       'duration_sec', numel(x) / cfg.fs, 'fs', cfg.fs);
  else
    error('fingerprint_db:badData', ...
          'data must be an audio vector, peaks struct, or hash struct.');
  end
end

function H = canonical_hash_struct(H, cfg)
  if ~isfield(H, 'hash') || ~isfield(H, 'anchor_sec')
    error('fingerprint_db:badHashStruct', ...
          'Hash struct must contain hash and anchor_sec.');
  end
  hash = validate_hash_vector(H.hash, 'hash struct');
  n = numel(hash);
  anchor_sec = H.anchor_sec(:);
  if ~isnumeric(anchor_sec) || numel(anchor_sec) ~= n || ...
     any(~isfinite(anchor_sec)) || any(anchor_sec < 0)
    error('fingerprint_db:badHashStruct', ...
          'anchor_sec must be a finite non-negative vector matching hash.');
  end
  anchor_sec = double(anchor_sec);

  fs   = field_number(H, 'fs', cfg.fs);
  hop  = field_number(H, 'hop_len', cfg.stft.hop_len);
  nfft = field_number(H, 'nfft', cfg.stft.nfft);
  if isfield(H, 'anchor_frame') && ~isempty(H.anchor_frame)
    anchor_frame = H.anchor_frame(:);
    if numel(anchor_frame) ~= n || any(~isfinite(anchor_frame)) || ...
       any(anchor_frame < 1) || any(anchor_frame ~= round(anchor_frame))
      error('fingerprint_db:badHashStruct', ...
            'anchor_frame must be a positive integer vector matching hash.');
    end
    anchor_frame = double(anchor_frame);
  else
    anchor_frame = round(anchor_sec * fs / hop) + 1;
  end

  Hout = struct();
  Hout.hash         = hash;
  Hout.anchor_frame = anchor_frame;
  Hout.anchor_sec   = anchor_sec;
  Hout.f1_idx       = optional_vector(H, 'f1_idx', n);
  Hout.f2_idx       = optional_vector(H, 'f2_idx', n);
  Hout.f1_q         = optional_vector(H, 'f1_q', n);
  Hout.f2_q         = optional_vector(H, 'f2_q', n);
  Hout.dt           = optional_vector(H, 'dt', n);
  Hout.freq_mode    = field_string(H, 'freq_mode', '');
  Hout.freq_quant_hz = field_number(H, 'freq_quant_hz', 0);
  Hout.fs           = fs;
  Hout.hop_len      = hop;
  Hout.nfft         = nfft;
  H = Hout;
end

function rec = make_record(id, H, cfg, meta, auto_meta)
  [hash, anchor_sec, anchor_frame, ia] = dedupe_hashes( ...
      H.hash, H.anchor_sec, H.anchor_frame);
  n = numel(hash);

  rec = struct();
  rec.id           = id;
  rec.hash         = hash;
  rec.anchor_frame = anchor_frame;
  rec.anchor_sec   = anchor_sec;
  rec.f1_idx       = H.f1_idx(ia);
  rec.f2_idx       = H.f2_idx(ia);
  rec.f1_q         = H.f1_q(ia);
  rec.f2_q         = H.f2_q(ia);
  rec.dt           = H.dt(ia);
  rec.freq_mode    = H.freq_mode;
  rec.freq_quant_hz = H.freq_quant_hz;
  rec.fs           = H.fs;
  rec.hop_len      = H.hop_len;
  rec.nfft         = H.nfft;

  merged_meta = merge_struct(auto_meta, meta);
  rec.metadata = merged_meta;
  rec.enrolled_utc = utc_now();
  if isfield(merged_meta, 'duration_sec') && ...
     isnumeric(merged_meta.duration_sec) && ...
     isscalar(merged_meta.duration_sec) && isfinite(merged_meta.duration_sec)
    rec.duration_sec = double(merged_meta.duration_sec);
  else
    rec.duration_sec = max([anchor_sec; 0]) + H.hop_len / H.fs;
  end
end

function idx = find_record(db, id)
  idx = 0;
  for k = 1:numel(db.records)
    if isfield(db.records{k}, 'id') && strcmp(db.records{k}.id, id)
      idx = k;
      return;
    end
  end
end

function [hash, anchor_sec, anchor_frame, keep] = dedupe_hashes(hash, anchor_sec, anchor_frame)
  hash = hash(:);
  anchor_sec = anchor_sec(:);
  anchor_frame = anchor_frame(:);
  n = numel(hash);
  if n == 0
    keep = zeros(0, 1);
    return;
  end
  if numel(anchor_sec) ~= n || numel(anchor_frame) ~= n
    error('fingerprint_db:badHashStruct', ...
          'hash, anchor_sec, and anchor_frame lengths differ.');
  end
  key = [double(hash), double(anchor_frame)];
  [~, keep] = unique(key, 'rows');
  keep = sort(keep(:));
  hash = hash(keep);
  anchor_sec = anchor_sec(keep);
  anchor_frame = anchor_frame(keep);
end

function h = validate_hash_vector(h, label)
  if ~isnumeric(h)
    error('fingerprint_db:badHash', '%s hashes must be numeric.', label);
  end
  h = double(h(:));
  if any(~isfinite(h)) || any(h < 0) || any(h > 2^32 - 1) || ...
     any(h ~= round(h))
    error('fingerprint_db:badHash', ...
          '%s hashes must be integers in [0, 2^32-1].', label);
  end
  h = uint32(h);
end


% =======================================================================
% Time-offset histogram matcher
% =======================================================================
function [aligned, offset_sec, hist] = score_record(rec, qh, qt, cfg)
  aligned = 0;
  offset_sec = 0;
  hist = [];
  db_t = double(rec.anchor_sec(:));
  db_h = double(rec.hash(:));
  q_t  = double(qt(:));
  q_h  = double(qh(:));
  if isempty(db_h) || isempty(q_h) || ...
     numel(db_t) ~= numel(db_h) || numel(q_t) ~= numel(q_h)
    return;
  end

  bin = cfg.db.offset_bin_sec;
  if ~isfinite(bin) || bin <= 0
    error('fingerprint_db:badCfg', ...
          'cfg.db.offset_bin_sec must be positive.');
  end
  radius = max(0, round(cfg.db.offset_radius_bins));

  % Group both sides by hash. Sorting the group ids makes each group's
  % anchor times contiguous without repeated find() calls per hash.
  [db_u, ~, db_g] = unique(db_h);
  [~, db_order] = sort(db_g);
  db_t_sorted = db_t(db_order);
  db_counts = accumarray(db_g, 1);
  db_starts = cumsum([1; db_counts(1:end - 1)]);

  [q_u, ~, q_g] = unique(q_h);
  [~, q_order] = sort(q_g);
  q_t_sorted = q_t(q_order);
  q_counts = accumarray(q_g, 1);
  q_starts = cumsum([1; q_counts(1:end - 1)]);

  [~, idb, iq] = intersect(db_u, q_u);
  idb = idb(:);
  iq  = iq(:);
  if isempty(idb)
    return;
  end

  offset_min = min(db_t) - max(q_t);
  offset_max = max(db_t) - min(q_t);
  if ~(isfinite(offset_min) && isfinite(offset_max))
    return;
  end
  lo_bin = floor(offset_min / bin) - radius - 2;
  hi_bin = ceil(offset_max / bin) + radius + 2;
  n_bins = hi_bin - lo_bin + 1;
  if n_bins < 1 || n_bins > 1e7
    error('fingerprint_db:badCfg', ...
          'Time-offset histogram is unreasonably large.');
  end

  count_hist = zeros(n_bins, 1);
  sum_hist   = zeros(n_bins, 1);

  for k = 1:numel(idb)
    gd = idb(k);
    gq = iq(k);
    dbi = db_starts(gd):(db_starts(gd) + db_counts(gd) - 1);
    qii = q_starts(gq):(q_starts(gq) + q_counts(gq) - 1);
    dbt = db_t_sorted(dbi);
    qtt = q_t_sorted(qii);

    D = dbt(:) - qtt(:)';
    vote_bin = round(D / bin) - lo_bin + 1;
    votes = vote_bin(:);
    offs = D(:);
    valid = votes >= 1 & votes <= n_bins & isfinite(offs);
    if any(valid)
      count_hist = count_hist + ...
                   accumarray(votes(valid), 1, [n_bins, 1]);
      sum_hist = sum_hist + ...
                 accumarray(votes(valid), offs(valid), [n_bins, 1]);
    end
  end

  if radius > 0
    smoothed = conv(count_hist, ones(2*radius + 1, 1), 'same');
  else
    smoothed = count_hist;
  end
  [~, best_bin] = max(smoothed);
  lo = max(1, best_bin - radius);
  hi = min(n_bins, best_bin + radius);
  aligned = sum(count_hist(lo:hi));
  if aligned > 0
    offset_sec = sum(sum_hist(lo:hi)) / aligned;
  else
    offset_sec = 0;
  end
  hist = count_hist;
end


% =======================================================================
% Config / small helpers
% =======================================================================
function cfg = validate_cfg(cfg)
  if ~isstruct(cfg)
    error('fingerprint_db:badCfg', 'cfg must be a struct.');
  end
  def = default_cfg();
  if ~isfield(cfg, 'fs') || isempty(cfg.fs), cfg.fs = def.fs; end
  if ~isfield(cfg, 'stft') || ~isstruct(cfg.stft), cfg.stft = def.stft; end
  if ~isfield(cfg, 'hashes') || ~isstruct(cfg.hashes)
    cfg.hashes = def.hashes;
  end
  if ~isfield(cfg, 'db') || ~isstruct(cfg.db), cfg.db = def.db; end

  db_fields = {'schema', 'default_path', 'offset_bin_sec', ...
               'offset_radius_bins', 'confidence_threshold', ...
               'min_aligned_hashes'};
  for k = 1:numel(db_fields)
    f = db_fields{k};
    if ~isfield(cfg.db, f), cfg.db.(f) = def.db.(f); end
  end
  stft_fields = {'win_len', 'hop_len', 'nfft'};
  for k = 1:numel(stft_fields)
    f = stft_fields{k};
    if ~isfield(cfg.stft, f), cfg.stft.(f) = def.stft.(f); end
  end
  hash_fields = {'freq_bits', 'dt_bits', 'freq_quant_hz'};
  for k = 1:numel(hash_fields)
    f = hash_fields{k};
    if ~isfield(cfg.hashes, f), cfg.hashes.(f) = def.hashes.(f); end
  end
end

function snap = config_snapshot(cfg)
  snap = struct();
  snap.fs             = cfg.fs;
  snap.hop_len        = cfg.stft.hop_len;
  snap.nfft           = cfg.stft.nfft;
  snap.freq_bits      = cfg.hashes.freq_bits;
  snap.dt_bits        = cfg.hashes.dt_bits;
  snap.freq_quant_hz  = cfg.hashes.freq_quant_hz;
  snap.offset_bin_sec = cfg.db.offset_bin_sec;
  snap.offset_radius_bins = cfg.db.offset_radius_bins;
  snap.confidence_threshold = cfg.db.confidence_threshold;
  snap.min_aligned_hashes = cfg.db.min_aligned_hashes;
end

function cfg = merge_db_config(cfg, raw)
  if isfield(raw, 'fs') && isfinite(raw.fs) && raw.fs > 0
    cfg.fs = raw.fs;
  end
  if isfield(raw, 'hop_len') && isfinite(raw.hop_len) && raw.hop_len > 0
    cfg.stft.hop_len = raw.hop_len;
  end
  if isfield(raw, 'nfft') && isfinite(raw.nfft) && raw.nfft > 0
    cfg.stft.nfft = raw.nfft;
  end
  if isfield(raw, 'freq_bits'), cfg.hashes.freq_bits = raw.freq_bits; end
  if isfield(raw, 'dt_bits'), cfg.hashes.dt_bits = raw.dt_bits; end
  if isfield(raw, 'freq_quant_hz')
    cfg.hashes.freq_quant_hz = raw.freq_quant_hz;
  end
  if isfield(raw, 'offset_bin_sec')
    cfg.db.offset_bin_sec = raw.offset_bin_sec;
  end
  if isfield(raw, 'offset_radius_bins')
    cfg.db.offset_radius_bins = raw.offset_radius_bins;
  end
  if isfield(raw, 'confidence_threshold')
    cfg.db.confidence_threshold = raw.confidence_threshold;
  end
  if isfield(raw, 'min_aligned_hashes')
    cfg.db.min_aligned_hashes = raw.min_aligned_hashes;
  end
end

function v = optional_vector(s, name, n)
  if isfield(s, name) && ~isempty(s.(name))
    v = s.(name)(:);
    if ~isnumeric(v) || numel(v) ~= n
      error('fingerprint_db:badRecord', ...
            'Field "%s" must have one numeric value per hash.', name);
    end
    v = double(v);
  else
    v = zeros(n, 1);
  end
end

function v = field_number(s, name, default)
  if isfield(s, name) && isnumeric(s.(name)) && isscalar(s.(name)) && ...
     isfinite(s.(name))
    v = double(s.(name));
  else
    v = default;
  end
end

function v = field_string(s, name, default)
  if isfield(s, name) && ischar(s.(name))
    v = s.(name);
  else
    v = default;
  end
end

function out = merge_struct(a, b)
  if ~isstruct(a) || isempty(a)
    out = struct();
  else
    out = a;
  end
  if ~isstruct(b) || isempty(b)
    return;
  end
  fields = fieldnames(b);
  for k = 1:numel(fields)
    out.(fields{k}) = b.(fields{k});
  end
end

function v = arg_or(args, idx, default)
  if numel(args) >= idx && ~isempty(args{idx})
    v = args{idx};
  else
    v = default;
  end
end

function s = utc_now()
  s = strftime('%Y-%m-%dT%H:%M:%SZ', gmtime(time()));
end

function close_if_open(fid)
  try
    fclose(fid);
  catch
  end
end

