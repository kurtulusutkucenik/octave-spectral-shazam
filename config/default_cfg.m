function cfg = default_cfg()
%DEFAULT_CFG Central configuration for octave-spectral-shazam.
%
%   cfg = default_cfg() returns a struct with every tunable parameter used by
%   the Phase 1 pipeline (synthetic generator, STFT peak picker, constellation
%   hasher), the Phase 2 fingerprint database, and the Phase 3 ENF forensic
%   tracker.
%
%   The struct is intentionally plain (no objects/classes) so it can be saved
%   and loaded with dedicated JSON code in later phases.

  cfg = struct();
  cfg.name    = 'octave-spectral-shazam';
  cfg.version = '1.0.0';

  % ---------------------------------------------------------------------
  % Acquisition
  % ---------------------------------------------------------------------
  cfg.fs = 44100;                 % [Hz] audio sampling rate

  % ---------------------------------------------------------------------
  % STFT / spectrogram
  % ---------------------------------------------------------------------
  cfg.stft.win_len   = 2048;      % analysis window length [samples]
  cfg.stft.hop_len   = 512;       % hop between frames [samples]
  cfg.stft.nfft      = 2048;      % FFT length (>= win_len)
  cfg.stft.window    = 'hann';    % 'hann' | 'rect' | explicit column vector
  cfg.stft.remove_dc = true;      % subtract frame mean before windowing

  % ---------------------------------------------------------------------
  % Constellation peak picker (2D local maxima)
  % ---------------------------------------------------------------------
  % A bin is a peak when it is at least as large (within the relevant
  % tolerance) as every neighbour inside +/- neighborhood_time frames and
  % +/- neighborhood_freq bins, and strictly improves on at least one
  % neighbour. Frequency competition uses the tight local_max_tol_db;
  % frame-to-frame repeats use the looser temporal_tol_db.
  cfg.peaks.neighborhood_time = 3;
  cfg.peaks.neighborhood_freq = 3;
  cfg.peaks.local_max_tol_db = 0.25;
  cfg.peaks.temporal_tol_db  = 2.0;

  % Reject peaks more than floor_db below the global spectrogram maximum.
  cfg.peaks.floor_db = -60;

  % Reject peaks whose prominence over their strongest neighbour is lower
  % than this value. 0 disables the test (required for stationary tones,
  % whose equal magnitude repeats in adjacent frames); raise it to suppress
  % noise ripples on the skirt of real peaks.
  cfg.peaks.min_prominence_db = 0;

  % Maximum number of surviving peaks per STFT frame (keeps hashes sparse).
  cfg.peaks.max_per_frame = 5;

  % Optional hard cap on total peaks (0 = unlimited). When > 0 the globally
  % strongest peaks are retained before the final time/frequency ordering.
  cfg.peaks.max_total = 0;

  % ---------------------------------------------------------------------
  % Constellation hashing
  % ---------------------------------------------------------------------
  cfg.hashes.dt_min   = 1;        % minimum anchor->target frame gap
  cfg.hashes.dt_max   = 64;       % maximum anchor->target frame gap
  cfg.hashes.fan_out  = 12;       % max target points paired per anchor

  % Hash layout (uint32): [f2 : 11 bits][f1 : 11 bits][dt : 8 bits]
  cfg.hashes.freq_bits = 11;
  cfg.hashes.dt_bits   = 8;
  cfg.hashes.freq_quant_hz = 24;  % Hz grid for refined peak frequencies
  cfg.hashes.freq_bin_stride = 1; % fallback quantisation of freq_idx

  % Skip anchor/target pairs that land in the same quantised frequency bin.
  cfg.hashes.require_distinct_freq = true;

  % ---------------------------------------------------------------------
  % Fingerprint database / time-offset matcher (Phase 2)
  % ---------------------------------------------------------------------
  cfg.db.schema = 'spectral-shazam.fingerprint_db/1.0';
  cfg.db.default_path = fullfile('out', 'fingerprint_db.json');

  % Offset votes are quantised to this grid. The STFT hop is about 11.6 ms,
  % so 50 ms tolerates sub-frame crop alignment while keeping the peak sharp.
  cfg.db.offset_bin_sec = 0.05;

  % Number of neighbouring offset bins summed when scoring a peak. This
  % absorbs frame quantisation without merging unrelated time shifts.
  cfg.db.offset_radius_bins = 1;

  % A query is identified only when it has enough aligned hash votes and the
  % winning record covers at least this fraction of all query hashes.
  cfg.db.confidence_threshold = 0.03;
  cfg.db.min_aligned_hashes = 8;

  % ---------------------------------------------------------------------
  % Synthetic device generator
  % ---------------------------------------------------------------------
  cfg.synth.duration_sec = 6.0;   % default clip length
  cfg.synth.snr_db       = Inf;   % default: clean signal (no AWGN)
  cfg.synth.seed         = 1;     % deterministic RNG seed
  cfg.synth.profiles = {'fan_coil_A', 'mech_key_enter', 'mic_floor_B'};

  cfg.synth.hum.enabled     = true;
  cfg.synth.hum.nominal_hz  = 50;        % ENF fundamental
  cfg.synth.hum.harmonics   = [1 2 3];   % 50/100/150 Hz
  cfg.synth.hum.amp         = 0.018;     % relative to unit-RMS device signal

  % ---------------------------------------------------------------------
  % ENF forensics (Phase 3)
  % ---------------------------------------------------------------------
  % Turkey/Europe nominal grid frequency and the usable harmonic family.
  cfg.enf.nominal_hz     = 50;
  cfg.enf.harmonics_hz   = [50 100 150];

  % Narrow band around each harmonic.  50 +/- 1 Hz is the primary ENF band.
  cfg.enf.band_hz        = 1.0;

  % Anti-alias-safe decimation after the narrow band-pass.  With fs = 44100
  % this yields a 4410 Hz forensic analysis stream while retaining the ENF.
  cfg.enf.decimate       = 10;

  % Zoom-FFT trace geometry and zero padding.  A 450 ms window gives a
  % stable phase estimate; 100 ms hops localise discontinuities to a few
  % tenths of a second while four-fold padding enables parabolic refinement.
  cfg.enf.trace_win_sec  = 0.45;
  cfg.enf.trace_hop_sec  = 0.10;
  cfg.enf.fft_pad_factor = 4;

  % Grid-presence decision.  Amplitudes are normalised by the recording RMS;
  % 1e-3 (-60 dB) separates the deliberately small synthetic ENF hum from
  % numerical/spectral leakage without requiring absolute signal levels.
  cfg.enf.min_grid_amplitude_rel = 1e-3;
  cfg.enf.grid_mismatch_ratio    = 2.0;
  cfg.enf.grid_candidates_hz     = [50 60];
  cfg.enf.silence_rms            = 1e-12;

  % Splice/tamper thresholds.  An abrupt cut produces a visible step in the
  % phase contour and a corresponding frequency jump; robust median/MAD
  % thresholds adapt to noisy recordings while retaining these hard limits.
  cfg.enf.splice_jump_hz    = 0.05;
  cfg.enf.splice_phase_rad  = 0.35;
  cfg.enf.splice_mad_sigma  = 3.0;
  cfg.enf.splice_score_min  = 1.0;
end
