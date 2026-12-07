# octave-spectral-shazam — Architecture & Phase Plan

Pure GNU Octave (`8.4+`, `octave-signal`) acoustic side-channel fingerprinting, hardware/environment verification, and ENF (Electrical Network Frequency) digital forensics engine. Zero external ML/binary dependencies.

## Directory Structure

```text
octave-spectral-shazam/
├── config/
│   └── default_cfg.m          # Sampling rate, STFT window/hop, ENF nominal Hz (50 Hz), thresholds
├── lib/
│   ├── synth_device.m         # Synthetic hardware harmonics, keystroke transients, ENF & AWGN generator
│   ├── extract_peaks.m        # STFT spectrogram & 2D local-maximum constellation peak picker
│   ├── build_hashes.m         # Anchor-target pair (f1, f2, dt) deterministic hash generator
│   ├── fingerprint_db.m       # JSON-backed enroll/query database & time-offset histogram matcher
│   └── enf_forensics.m        # 50/100/150 Hz zoom-FFT ENF tracker & splice/tamper detector
├── tools/
│   └── cli_shazam.m           # CLI entry point (enroll, query, verify, stream) + JSONL telemetry
├── analysis/
│   └── run_analysis.m         # Monte Carlo SNR vs Top-1 Match Accuracy & False-Positive analysis
├── tests/
│   └── test_all.m             # Deterministic regression test suite
├── docs/
│   └── images/                # Exported PNG figures for documentation
├── Makefile                   # test, verify, run, analysis, clean targets
└── PLAN.md
```

## Execution Phases

### Phase 1: Skeleton, Synthetic Generator & Constellation Hasher
- **Goal:** Create repo skeleton, `config/default_cfg.m`, deterministic synthetic audio generator (`lib/synth_device.m`), STFT 2D peak picker (`lib/extract_peaks.m`), and constellation hash builder (`lib/build_hashes.m`).
- **Contract:**
  - `extract_peaks(x, fs, cfg)` returns `[time_idx, freq_idx, mag_db]`.
  - `build_hashes(peaks, cfg)` pairs anchor points with target points in a `(dt_min, dt_max)` fan-out window and outputs deterministic 32-bit integer hashes + anchor timestamps.
- **Done Criteria:** `make test` verifies deterministic hash repeatability on identical signals and noise invariance at 15 dB SNR.

### Phase 2: Fingerprint Database & Time-Offset Histogram Matcher
- **Goal:** Implement `lib/fingerprint_db.m` supporting `enroll` (save device/transient profile to JSON) and `query` (match incoming audio against stored profiles).
- **Contract:**
  - Matching uses time-offset difference histogram (`t_db - t_query`) so cropped or time-shifted recordings still align with a sharp histogram peak.
  - Output includes `matched_id`, `confidence` (`0.0–1.0`), `aligned_hashes`, and `offset_sec`.
- **Done Criteria:** Enrolling 3 distinct synthetic device profiles (e.g., `fan_coil_A`, `mech_key_enter`, `mic_floor_B`) and querying time-shifted noisy clips (`SNR = 5 dB`) achieves 100% Top-1 identification in `tests/test_all.m`.

### Phase 3: ENF (50 Hz) Tracking & Audio Splice Forensics
- **Goal:** Implement `lib/enf_forensics.m` for 50 Hz (and 100/150 Hz harmonic) Electrical Network Frequency extraction and tampering detection.
- **Contract:**
  - Band-pass filter around nominal grid frequency (`50 Hz ± 1 Hz`), decimate, and compute high-resolution instantaneous frequency contour via parabolic-interpolated FFT / zero-crossings.
  - Detect phase/frequency discontinuities (cut-and-splice tampering) and missing/mismatched grid hum (`50 Hz` vs `60 Hz` or synthetic silence).
- **Done Criteria:** Unit tests pass on clean ENF continuity (`tampered = false`) and synthetic cut-and-paste splice injection (`tampered = true`, localized `splice_sec`).

### Phase 4: CLI, JSONL Telemetry & Visual Reports
- **Goal:** Build `tools/cli_shazam.m` and visual plotting scripts (`out/` PNG reports).
- **Contract:**
  - JSON telemetry schema `spectral-shazam.telemetry/1.0` compatible with `acoustic-dfa-engine`.
  - Generate multi-panel PNG report: (1) Spectrogram with constellation peaks overlaid, (2) Time-offset match histogram, (3) 50 Hz ENF contour trace.
- **Done Criteria:** `make verify` runs full test suite + generates PNG/JSON reports cleanly with `EXIT:0`.

### Phase 5: Monte Carlo Robustness Benchmark & CI
- **Goal:** Implement `analysis/run_analysis.m` (SNR sweep from `15 dB` down to `-10 dB` across AWGN and reverberant/clock-drift channels) and GitHub Actions CI workflow (`.github/workflows/ci.yml`).
- **Done Criteria:** `make analysis` exports `docs/images/monte-carlo-shazam.png` and summary metrics; GitHub Actions CI passes green.
