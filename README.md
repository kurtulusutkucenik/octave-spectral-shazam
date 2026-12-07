# octave-spectral-shazam

[![Octave CI](https://github.com/kurtulusutkucenik/octave-spectral-shazam/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/kurtulusutkucenik/octave-spectral-shazam/actions/workflows/ci.yml)

**Acoustic side-channel fingerprinting, device identification, and 50 Hz ENF digital forensics — implemented from scratch in pure GNU Octave.**

`octave-spectral-shazam` is a deterministic, dependency-light research and portfolio
project that combines two complementary forensic signals:

1. **Device/environment fingerprinting** using a Shazam-style STFT constellation
   hash and a time-offset voting matcher.
2. **Electrical Network Frequency (ENF) forensics** using a narrow-band 50 Hz
   phase/frequency tracker to validate grid continuity and localize audio edits.

The repository deliberately avoids Python/ML runtimes, external fingerprint
services, audio toolboxes, and compiled binaries. Signal processing, JSON
persistence, matching, telemetry, reports, the CLI, the regression suite, and
the Monte Carlo benchmark are all implemented with GNU Octave primitives.

---

## Table of Contents

- [Why This Project Exists](#why-this-project-exists)
- [Feature Matrix](#feature-matrix)
- [Architecture](#architecture)
- [Mathematical Foundations](#mathematical-foundations)
- [Repository Layout](#repository-layout)
- [Installation](#installation)
- [Quick Start](#quick-start)
- [CLI Reference](#cli-reference)
- [Visual Reports](#visual-reports)
- [JSONL Telemetry](#jsonl-telemetry)
- [Monte Carlo Robustness Benchmark](#monte-carlo-robustness-benchmark)
- [Regression Tests](#regression-tests)
- [CI](#ci)
- [Reproducibility and Design Notes](#reproducibility-and-design-notes)
- [Limitations](#limitations)

---

## Why This Project Exists

Audio recordings leak information that is not part of their semantic content.
A fan, keyboard, microphone preamp, room response, and clock oscillator leave
stable spectral and temporal signatures. Those signatures can support:

- device or environment verification;
- detection of replayed or re-recorded material;
- linkage of clips captured by the same physical source;
- forensic triage of whether a clip contains a plausible live power-grid hum.

The project treats those questions as measurable signal-processing problems:

- **Identification** is evaluated as Top-1 retrieval over a JSON fingerprint
  database.
- **Open-set rejection** is evaluated separately as False Positive Rate (FPR)
  on profiles that were never enrolled.
- **ENF continuity** is evaluated as a grid-presence decision plus phase and
  frequency jump detection.
- **Robustness** is evaluated with a Monte Carlo SNR sweep under AWGN and a
  reverberant, clock-drifting channel.

The synthetic generator is intentionally deterministic. Identical profiles,
seeds, and configuration always produce identical audio, which makes every
number in the test suite and benchmark reproducible.

---

## Feature Matrix

| Capability | Implementation | Primary artifact |
|---|---|---|
| Deterministic audio corpus | Harmonic combs, click transients, 50/100/150 Hz hum, AWGN | `lib/synth_device.m` |
| STFT constellation extraction | 2048-sample Hann STFT, 512-sample hop, 2D local maxima | `lib/extract_peaks.m` |
| Constellation hashing | Anchor/target pairing, 24 Hz quantization, 30-bit packed payload | `lib/build_hashes.m` |
| Fingerprint database | JSON records, enroll/query, time-offset histogram | `lib/fingerprint_db.m` |
| ENF tracking | 50 ± 1 Hz band-pass, decimation, zoom FFT, phase unwrap | `lib/enf_forensics.m` |
| Splice localization | Robust phase/frequency jumps + adjacent-window refinement | `lib/enf_forensics.m` |
| CLI and telemetry | `enroll`, `query`, `verify`, `demo`, JSONL | `tools/cli_shazam.m` |
| Visual reports | Constellation/histogram/ENF + Monte Carlo figures | `cli_shazam`, `analysis/run_analysis.m` |
| Regression suite | 16 deterministic tests | `tests/test_all.m` |
| CI | Ubuntu + octave + octave-signal | `.github/workflows/ci.yml` |

---

## Architecture

### End-to-end data flow

```mermaid
flowchart LR
    A[Audio / synthetic device] --> B[STFT magnitude]
    B --> C[2D constellation peaks]
    C --> D[Anchor-target hash pairs]
    D --> E[(JSON fingerprint DB)]

    Q[Query audio] --> QP[STFT + peaks + hashes]
    QP --> M[Time-offset voting matcher]
    E --> M
    M --> R[matched_id, confidence, offset_sec]

    Q --> ENF[50 Hz ENF tracker]
    ENF --> G[Grid validation]
    ENF --> S[Splice detector]
    ENF --> F[Frequency / phase contours]

    R --> T[Telemetry: spectral-shazam.telemetry/1.0]
    G --> T
    S --> T
    T --> J[JSONL]
    T --> P[3-panel PNG report]
```

### Processing stages

```text
                         clean enrollment
 audio ──► STFT ──► peaks ──► hash pairs ──► JSON database
                                                │
 query ──► STFT ──► peaks ──► hash lookup ──► time-offset histogram
                                                │
                                                ├──► Top-1 identity
                                                └──► confidence + offset

 query ──► 50 ± 1 Hz band-pass ──► decimate ──► zoom FFT
                                                │
                                                ├──► ENF frequency contour
                                                ├──► unwrapped phase contour
                                                ├──► 50 vs 60 Hz validation
                                                └──► splice score + timestamp
```

The device matcher and the ENF tracker are deliberately independent. A clip can
match a known device but fail grid validation, or contain a valid 50 Hz grid but
not match any enrolled device. Telemetry records both dimensions rather than
collapsing them into a single score.

---

## Mathematical Foundations

### 1. STFT and constellation extraction

For a mono signal $x[n]$, window $w[n]$, frame hop $H$, FFT size $N$,
and frame index $m$, the short-time spectrum is

$$
X[m,k] = \sum_{n=0}^{N-1} w[n]\,x[n+mH]\,e^{-j2\pi kn/N}.
$$

The implementation uses:

- $f_s = 44{,}100$ Hz;
- $N = 2048$ samples (46.4 ms);
- $H = 512$ samples (11.61 ms);
- a Hann window and DC removal per frame.

The magnitude spectrogram is converted to dB:

$$
S[m,k] = 20\log_{10}\left(|X[m,k]| + \epsilon\right).
$$

A constellation point must be a plateau-aware 2D local maximum over
$\pm 3$ frames and $\pm 3$ frequency bins, must lie above a $-60$ dB
relative floor, and is limited to five peaks per frame. The selected points

$$
\mathcal{P} = \{(m_i,k_i)\}_{i=1}^{P}
$$

are the sparse acoustic landmarks used by the hasher.

### 2. Constellation hashing

For every anchor peak $i$, the hasher scans targets $j$ satisfying

$$
1 \leq \Delta t = m_j-m_i \leq 64,\qquad
f_{q,i} \neq f_{q,j},
$$

where the quantized frequency bucket is

$$
f_q = \left\lfloor \frac{f_{\text{refined}}}{24\ \text{Hz}} \right\rfloor.
$$

Up to 12 targets are sampled deterministically across the candidate list. The
packed hash is

$$
h = f_{q,1} + \left(f_{q,2} \ll 11\right) + \left(\Delta t \ll 22\right),
$$

which uses 11 + 11 + 8 = 30 payload bits inside a `uint32`. The 24 Hz grid makes
the hash stable under modest noise and clock drift while retaining enough
frequency resolution to separate the synthetic profiles.

Each database entry is therefore an **anchor time plus hash**:

$$
\mathcal{F} = \{(\tau_i, h_i)\}_{i=1}^{M}.
$$

### 3. Time-offset voting and confidence

For a query fingerprint $\mathcal{Q}$ and database record $\mathcal{D}$,
every hash collision produces a candidate time offset

$$
\Delta_i = \tau_i^{\mathcal{D}} - \tau_i^{\mathcal{Q}}.
$$

Votes are accumulated in 50 ms bins. Scoring sums the winning bin and its
immediate neighbour:

$$
\text{aligned} = \sum_{b \in \{b^* - 1,\, b^*,\, b^* + 1\}} \text{count}[b].
$$

The reported confidence is coverage, not an unbounded vote total:

$$
\text{confidence} =
\min\left(1,\frac{\text{aligned hashes}}{\text{total query hashes}}\right).
$$

A record is accepted only when

$$
\text{aligned} \geq 8
\quad\text{and}\quad
\text{confidence} \geq 0.03.
$$

Otherwise the matcher returns `unknown`. This explicit open-set threshold is
what makes False Positive Rate a meaningful benchmark metric.

### 4. 50 Hz ENF extraction

The ENF chain first isolates the nominal grid band and its harmonics:

$$
\text{band} = [f_0 - 1,\ f_0 + 1]\ \text{Hz},\qquad f_0 = 50\ \text{Hz}.
$$

After an ideal FFT band-pass, the signal is decimated by 10, yielding a
$4{,}410$ Hz forensic stream. The tracker uses 450 ms Hann windows with
100 ms hops and four-fold zero padding.

For each frame, the peak magnitude is refined by a parabolic fit in the
log-magnitude domain:

$$
\hat{f}[m] =
\left(k^* + \delta\right)\frac{f_{s,d}}{N_{\text{fft}}},
\qquad
\delta = \frac{1}{2}\frac{a-c}{a-2b+c},
$$

where $a,b,c$ are log magnitudes at bins $k^*-1,k^*,k^*+1$.

The complex demodulator at the nominal frequency produces a phase sample:

$$
z[m] = \sum_n w[n]\,x_d[n+mH]\,e^{-j2\pi f_0 n/f_{s,d}},
\qquad
\phi[m] = \operatorname{unwrap}\left(\arg z[m]\right).
$$

A splice creates a discontinuity in $\phi[m]$. The detector computes

$$
\Delta f[m] = f[m+1]-f[m],\qquad
\Delta \phi[m] = \phi[m+1]-\phi[m].
$$

Robust median/MAD thresholds are used:

$$
\theta_f = \max\left(0.05\ \text{Hz},\ 3\hat{\sigma}_{\text{MAD}}(\Delta f)\right),
$$

$$
\theta_\phi = \max\left(0.35\ \text{rad},\ 3\hat{\sigma}_{\text{MAD}}(\Delta \phi)\right),
$$

with $\hat{\sigma}_{\text{MAD}} = 1.4826\,\text{median}(|v-\text{median}(v)|)$.
The maximum normalized jump

$$
\text{score} = \max_m
\max\left(
\frac{|\Delta f[m]|}{\theta_f},
\frac{|\Delta \phi[m]|}{\theta_\phi}
\right)
$$

must be at least 1.0 to flag a tamper.

Because the 450 ms trace window cannot localize an edit precisely, a second
stage searches around the coarse boundary with adjacent 150 ms Hann windows.
The analytic signal removes the negative-frequency image, and the boundary is
refined by maximizing

$$
\left|\arg\left(z_R\,z_L^*\right)\right|,
$$

where $z_L$ and $z_R$ are complex demodulations on either side of the
candidate boundary. A phase step of at least 0.20 rad is required to accept the
refined estimate. On the regression corpus this reduces localization from
hundreds of milliseconds to tens of milliseconds.

### 5. Grid presence and mismatch

The 50 Hz and 60 Hz amplitudes are estimated with both whole-file and local
DFT probes. A recording is accepted as a 50 Hz grid recording when

$$
a_{50} \geq 10^{-3}\,\text{RMS}(x)
\quad\text{and}\quad
a_{50} \geq 2\,a_{60}.
$$

A dominant 60 Hz signature returns `grid_60hz_detected`; silence or a signal
without a usable fundamental returns `missing_enf`. A grid failure is not
reported as a splice.

---

## Repository Layout

```text
octave-spectral-shazam/
├── analysis/
│   └── run_analysis.m          # Monte Carlo SNR sweep, table, CSV and figure
├── config/
│   └── default_cfg.m           # all tunable STFT/peak/hash/DB/ENF parameters
├── docs/
│   └── images/
│       ├── shazam_report.png
│       └── monte-carlo-shazam.png
├── lib/
│   ├── synth_device.m          # deterministic synthetic corpus
│   ├── extract_peaks.m         # STFT + 2D constellation picker
│   ├── build_hashes.m          # anchor/target hash generator
│   ├── fingerprint_db.m        # JSON database + offset matcher
│   ├── enf_forensics.m         # 50 Hz tracker + splice detector
│   └── configure_headless_graphics.m # headless gnuplot/font setup
├── tools/
│   └── cli_shazam.m            # enroll/query/verify/demo, telemetry, PNG
├── tests/
│   └── test_all.m              # deterministic regression suite
├── out/                        # generated JSON, JSONL, CSV and PNG artefacts
├── .github/workflows/ci.yml    # Ubuntu Octave CI
├── Makefile
├── PLAN.md
└── README.md
```

All paths are resolved relative to the repository root. The `out/` directory and
documentation images are created automatically by the relevant targets.

---

## Installation

### Requirements

- GNU Octave **8.4+** (tested with Octave 9.4.0);
- `octave-signal` (used by the end-to-end audio/WAV path);
- GNU `make`;
- a headless-capable plotting backend such as `gnuplot-nox` for PNG export;
- `ghostscript` for Octave's gnuplot-to-PNG conversion;
- `fonts-freefont-otf` and `fonts-dejavu-core` for headless PNG text rendering.

The core matching and ENF algorithms use Octave built-ins. The CI image
installs the signal package explicitly so the same commands run in a clean
Ubuntu environment.

### Debian / Ubuntu

```bash
sudo apt-get update
sudo apt-get install -y octave octave-signal gnuplot-nox make ghostscript \
  fonts-freefont-otf fonts-dejavu-core
```

### Verify the installation

```bash
octave --version
octave --no-gui --quiet --eval "pkg load signal; disp(version())"
```

---

## Quick Start

```bash
# 1. Run the deterministic regression suite
make test

# 2. Run the full verification path and generate the 3-panel report,
#    fingerprint database and JSONL telemetry
make clean && make verify

# 3. Run the synthetic end-to-end demo
make demo

# 4. Run the Monte Carlo SNR robustness benchmark
make analysis
```

Expected artefacts:

| Command | Outputs |
|---|---|
| `make verify` | `out/fingerprint_db.json`, `out/telemetry.jsonl`, `out/shazam_report.png`, `docs/images/shazam_report.png` |
| `make demo` | `out/telemetry.jsonl`, `out/shazam_report.png` |
| `make analysis` | `out/monte-carlo-shazam.png`, `docs/images/monte-carlo-shazam.png`, `out/monte-carlo-summary.csv` |

`make verify` is the CI gate: it runs all 16 regression tests and then exercises
the CLI verification path, including the PNG and JSON side effects.

### Make targets

```text
make test      # config/synth/peaks/hash/database/ENF regression tests
make verify    # tests + CLI verification + PNG + JSON/JSONL telemetry
make demo      # synthetic demo + JSONL telemetry + PNG
make analysis  # Monte Carlo SNR robustness benchmark and reports
make clean     # remove generated artefacts and *.asv files
make help      # list targets
```

---

## CLI Reference

The CLI is a single Octave function, `tools/cli_shazam.m`. Its first argument is
the mode; the remaining arguments are name/value flags.

### `enroll` — add or replace a fingerprint

```bash
octave --no-gui --quiet --eval "addpath('config','lib','tools'); \
  cli_shazam('enroll', '--db', 'out/fingerprint_db.json', \
             '--id', 'fan_coil_A', '--duration', '6', '--seed', '11')"
```

Enroll from a WAV file instead of the synthetic generator:

```bash
octave --no-gui --quiet --eval "addpath('config','lib','tools'); \
  cli_shazam('enroll', '--db', 'out/fingerprint_db.json', \
             '--id', 'lab_mic_01', '--audio', 'recordings/lab_mic_01.wav')"
```

The database is loaded when it already exists and replaced atomically on save.
Re-enrolling the same `--id` replaces that record rather than creating a
duplicate.

### `query` — match a clip against the database

```bash
octave --no-gui --quiet --eval "addpath('config','lib','tools'); \
  cli_shazam('query', '--db', 'out/fingerprint_db.json', \
             '--query-id', 'fan_coil_A', '--snr', '5', '--seed', '31')"
```

The query path prints a summary and writes one telemetry record. The result
contains the winning identity, confidence, aligned hash count, total query hash
count, time offset, and the complete offset histogram used by the report.

### `verify` — full device + ENF verification

```bash
octave --no-gui --quiet --eval "addpath('config','lib','tools'); \
  cli_shazam('verify', '--json')"
```

`verify`:

1. rebuilds/loads the synthetic reference database;
2. creates a time-shifted 2.5 s query;
3. runs the fingerprint matcher;
4. runs the demo ENF scenario with a 0.37 s cut-and-paste splice;
5. writes JSONL telemetry and the 3-panel PNG report.

### `demo` — end-to-end showcase

```bash
make demo
```

Equivalent to:

```bash
octave --no-gui --quiet --eval "addpath('config','lib','tools'); \
  cli_shazam('demo', '--stream')"
```

`--stream` emits one JSON object per line for every generated telemetry record.

### Complete flag list

| Flag | Meaning | Default |
|---|---|---|
| `--db PATH` | Fingerprint JSON database | `out/fingerprint_db.json` |
| `--id NAME` | Enrollment record id | `fan_coil_A` |
| `--query-id NAME` | Synthetic query profile | `fan_coil_A` |
| `--audio PATH` | WAV input instead of synthetic audio | synthetic |
| `--snr DB` | Query SNR | `5` dB |
| `--seed N` | Deterministic generator seed | `31` |
| `--duration SEC` | Synthetic source duration | `4.0` s |
| `--out DIR` | Output directory | `out` |
| `--report PATH` | PNG report path | `out/shazam_report.png` |
| `--docs-report PATH` | Documentation copy | `docs/images/shazam_report.png` |
| `--json` | Print one telemetry object on stdout | off |
| `--stream` | Print one JSON object per telemetry record | off |
| `--rebuild` | Rebuild the synthetic demo database | off |
| `--help` | Print usage | off |

---

## Visual Reports

### 3-panel query/verification report

![Shazam report](docs/images/shazam_report.png)

The `cli_shazam` report combines:

1. **STFT spectrogram + constellation** — candidate landmarks overlaid on the
   magnitude spectrogram.
2. **Time-offset histogram** — `t_db - t_query` votes; the sharp peak is the
   alignment and the marker identifies the winning bin. The x-axis is centered
   on the estimated offset so the 1 s synthetic query shift is legible.
3. **50 Hz ENF contour** — instantaneous frequency, nominal 50 Hz ± tolerance
   guides, and an optional splice marker.

### Monte Carlo robustness report

![Monte Carlo report](docs/images/monte-carlo-shazam.png)

The two-panel benchmark figure is described in the next section.

---

## JSONL Telemetry

Every CLI run writes `out/telemetry.jsonl`. Each line is an independent JSON
object using the schema

```text
spectral-shazam.telemetry/1.0
```

The required telemetry fields are:

| Field | Type | Meaning |
|---|---|---|
| `schema` | string | `spectral-shazam.telemetry/1.0` |
| `event` | string | `enroll`, `query`, `verify`, or `demo` |
| `matched_id` | string | Winning profile or `unknown` |
| `confidence` | number | Evidence coverage in `[0, 1]` |
| `offset_sec` | number | Estimated `t_db - t_query` offset |
| `enf_hz` | number | Detected grid frequency, or `null`/`NaN` |
| `grid_valid` | boolean | Whether the 50 Hz grid passed validation |
| `tampered` | boolean | ENF splice decision |
| `splice_sec` | number | Localized splice time; `null`/`NaN` when absent |
| `ts_utc` | string | UTC emission timestamp |

Enrollment events use `matched_id` equal to the enrolled id and neutral ENF
values. `verify`/`demo` also emit an enrollment record per reference profile and
a summary record containing the report path and ENF duration.

Representative lines (values depend on the seed and current synthetic run):

```json
{"schema":"spectral-shazam.telemetry/1.0","event":"enroll","matched_id":"fan_coil_A","confidence":1,"offset_sec":0,"enf_hz":null,"grid_valid":false,"tampered":false,"splice_sec":null,"ts_utc":"2026-12-07T21:24:14Z","db":"out/fingerprint_db.json","source":"synthetic"}
{"schema":"spectral-shazam.telemetry/1.0","event":"verify","matched_id":"fan_coil_A","confidence":1,"offset_sec":1.4526,"enf_hz":50,"grid_valid":true,"tampered":true,"splice_sec":1.9999,"ts_utc":"2026-12-07T21:24:14Z","audio":"synthetic:fan_coil_A (shifted 1.00 s)","db":"out/fingerprint_db.json","report":"out/shazam_report.png"}
```

Because the output is line-delimited, it can be streamed directly into log
pipelines or ingested by the companion `acoustic-dfa-engine` telemetry schema.

---

## Monte Carlo Robustness Benchmark

`make analysis` runs a deterministic Monte Carlo experiment over seven SNR
points and two channel models. It enrolls the three clean built-in profiles
once, then generates independent queries from **known** and **unknown** devices.

### Experimental design

| Parameter | Value |
|---|---|
| SNR grid | `15, 10, 5, 0, -3, -6, -10` dB |
| Enrolled profiles | `fan_coil_A`, `mech_key_enter`, `mic_floor_B` |
| Unknown profiles | `unknown_315`, `unknown_95`, `unknown_70` |
| Trials | 5 per profile per condition per SNR |
| Queries per point | 15 known + 15 unknown |
| Enrollment clip | clean, 4.0 s |
| Query source | 6.0 s, first 2.5 s starting at a hop-aligned 1.0 s offset |
| Hash grid | 24 Hz frequency buckets, 50 ms offset bins |

### Channel models

**Channel A — AWGN only.** The clean device recording is normalized to unit RMS
and white Gaussian noise is added to attain the requested SNR:

$$
\mathrm{SNR}_{\mathrm{dB}} =
10\log_{10}\left(\frac{\mathbb{E}[x^2]}{\mathbb{E}[w^2]}\right).
$$

**Channel B — reverberant + clock drift + AWGN.** The clean source passes
through a sparse five-tap room impulse response, then a linear oscillator clock
model, then AWGN at the same requested SNR:

$$
h[n] = \sum_{k=0}^{4} g_k\,\delta[n - \tau_k],
\qquad \tau_k \in \{0, 13, 27, 41, 59\}\ \text{ms},
$$

with per-trial gain jitter and reflection signs. The clock drift is sampled
uniformly from $[-200, +200]$ ppm and applied as

$$
t_{\text{out}} = t_{\text{in}}\,(1 + \varepsilon),
\qquad \varepsilon = \text{ppm}\times 10^{-6}.
$$

This tests whether the coarse 24 Hz hash grid tolerates realistic playback-rate
differences while the offset histogram remains aligned.

### Metrics

For $N$ known queries:

$$
\text{Top-1} =
\frac{100}{N}\sum_{i=1}^{N}
\mathbf{1}\left[\hat{y}_i = y_i\right].
$$

For $M$ unknown queries:

$$
\text{FPR} =
\frac{100}{M}\sum_{i=1}^{M}
\mathbf{1}\left[\hat{y}_i \neq \texttt{unknown}\right].
$$

The reported confidence is the mean winning-record coverage. A high FPR at low
SNR would mean that noise alone produced enough aligned hashes to cross the
open-set gate.

### Measured results

These values are the output of the committed deterministic run
(`out/monte-carlo-summary.csv`):

| SNR (dB) | A: Top-1 | A: FPR | A: mean conf. | B: Top-1 | B: FPR | B: mean conf. |
|---:|---:|---:|---:|---:|---:|---:|
| 15 | 100.0% | 0.0% | 0.705 | 100.0% | 0.0% | 0.690 |
| 10 | 100.0% | 0.0% | 0.695 | 100.0% | 0.0% | 0.684 |
| 5 | 100.0% | 0.0% | 0.686 | 93.3% | 0.0% | 0.680 |
| 0 | 100.0% | 0.0% | 0.678 | 66.7% | 0.0% | 0.675 |
| -3 | 73.3% | 0.0% | 0.674 | 66.7% | 0.0% | 0.671 |
| -6 | 66.7% | 0.0% | 0.671 | 66.7% | 0.0% | 0.670 |
| -10 | 66.7% | 0.0% | 0.491 | 66.7% | 0.0% | 0.415 |

**Reading the table.** Clean and moderately noisy AWGN conditions preserve
100% Top-1 accuracy down to 0 dB. The reverberant/drifting channel begins to
lose the transient-dominated profile at 5 dB and reaches a 66.7% floor at 0 dB.
The floor is structural rather than random: two of the three enrolled profiles
retain enough stable constellation structure to survive even at -10 dB, while
the third profile's click-driven hash family falls below the acceptance gate.
All unknown profiles remain rejected at every operating point: the measured FPR
is 0/15 at each row, and mean unknown confidence stays below 0.001. The
confidence curves therefore expose the useful distinction between *matching
evidence* and *identity correctness*: at -10 dB the matcher is still confident
about the surviving two profiles, but its coverage drops sharply relative to
the 0 dB condition.

The benchmark is intentionally synthetic and uses three unknown profiles, so the
FPR should be interpreted as a controlled open-set stress test rather than a
field-calibrated probability. The CSV and PNG are regenerated deterministically
by `make analysis`.

### Benchmark outputs

```text
out/monte-carlo-summary.csv       # per-channel, per-SNR metrics
out/monte-carlo-shazam.png        # 2-panel benchmark figure
docs/images/monte-carlo-shazam.png
```

The figure contains:

1. **SNR vs Top-1 identification accuracy** for both channel models;
2. **SNR vs FPR and mean known-device confidence** on a common percentage axis.

---

## Regression Tests

`tests/test_all.m` contains 16 deterministic tests. They are intentionally
small, fast enough for every commit, and do not require a display or a GPU.

| # | Test | What it proves |
|---:|---|---|
| 1 | `config/default_cfg` | Parameter contract and hash layout bounds |
| 2 | `synth_device profile determinism` | Bit-identical output for a fixed seed |
| 3 | `synth_device AWGN SNR accuracy` | Empirical noise power matches target SNR |
| 4 | `extract_peaks contract + determinism` | Shape, ordering and repeatability |
| 5 | `extract_peaks spectral accuracy` | Refined peaks land on known tones |
| 6 | `build_hashes contract + determinism` | Hash ranges, pairing, packed fields |
| 7 | `noise invariance at 15 dB SNR` | Hash recall/precision under noise |
| 8 | `hash separability across profiles` | Cross-profile overlap stays low |
| 9 | `short-signal edge case` | One-frame input is padded safely |
| 10 | `invalid-input error handling` | NaN/Inf, bad indices, bad profiles |
| 11 | `fingerprint_db enroll/save/load/query` | JSON round-trip and matcher contract |
| 12 | `fingerprint_db Top-1 at 5 dB` | 3/3 identification + unknown rejection |
| 13 | `ENF clean 50 Hz contour contract` | Grid validity, trace geometry, stability |
| 14 | `ENF cut-and-paste splice detection` | Flag + timestamp within 100 ms |
| 15 | `ENF 10 dB low-SNR quarter-cycle splice` | Sub-cycle phase jump survives noise |
| 16 | `ENF 60 Hz / missing-signature rejection` | Grid mismatch is not a splice |

Run them with:

```bash
make test
```

The suite exits non-zero on the first failed assertion through an uncaught
Octave error. `make verify` wraps the same suite and then checks the CLI report
pipeline.

---

## CI

GitHub Actions runs on every push and pull request:

```yaml
- install: octave, octave-signal, gnuplot-nox, make, ghostscript, fonts-freefont-otf, fonts-dejavu-core
- make clean && make verify
- make analysis
- upload out/docs PNG, JSONL and CSV artefacts
```

Configuration: [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

The workflow uses `ubuntu-latest`, runs headless (`--no-gui --quiet`), and uses
`if: always()` on artifact upload so a failing verification still exposes the
generated reports for diagnosis. A green run proves both the deterministic
regression suite and the Monte Carlo figure can be reproduced from a clean
checkout.

---

## Reproducibility and Design Notes

### Determinism

- `synth_device` calls `rng(seed)` before scheduling transients, click gains and
  AWGN.
- The Monte Carlo benchmark derives every trial seed from channel, SNR, profile
  and trial indices.
- Room tap gains and clock drift use separate deterministic seeds.
- Hash pairing samples the target fan-out with `linspace`, not random choice.
- JSON records are sorted by insertion order; offset votes use deterministic
  binning.

Running `make analysis` twice on the same checkout produces the same CSV values
and the same curve shape. Minor PNG byte differences can occur between Octave
graphics backends, but the plotted data are identical.

### Why the offset histogram?

A query may be cropped, delayed, or re-recorded. Hashing alone returns matching
pairs, but not a trustworthy alignment score: unrelated audio can share a few
noise hashes. The histogram turns pair collisions into a consensus:

- true matches pile into a narrow offset bin;
- unrelated matches spread across many bins;
- the 50 ms bin and ±1-bin smoothing tolerate STFT hop and crop quantization.

### Why 24 Hz hash quantization?

The physical source tones are stationary but the FFT bin centre moves with
window and drift. A 24 Hz bucket is coarse enough to keep a tone in the same
bucket under ±200 ppm drift and modest noise, yet fine enough that the synthetic
combs (125/250/375 Hz vs 315/745/1315 Hz, etc.) remain separable.

### Why both ENF and fingerprints?

They answer different forensic questions:

- **Fingerprint:** *which enrolled source produced this clip?*
- **ENF:** *is the electrical-grid timeline continuous, or was the clip edited?*

A device fingerprint can survive a splice because the same device recorded both
halves. Conversely, a valid 50 Hz hum does not identify a device. Keeping the
evidence channels separate avoids false confidence and makes the telemetry
auditable.

### Numerical engineering

- The offset histogram is sparse: only colliding hash groups contribute votes.
- `aligned_hashes` is capped at `total_query_hashes`, so confidence is a true
  coverage fraction rather than an inflated vote count.
- ENF thresholds combine hard physical limits with MAD-adaptive limits, avoiding
  both zero-variance false positives and noise-triggered alarms.
- Splice localization uses the analytic signal to suppress negative-frequency
  leakage in short adjacent windows.
- Plot code avoids `sgtitle` and `Interpreter` options that are not portable
  across headless gnuplot builds.

---

## Limitations

- The corpus is synthetic. The results demonstrate algorithmic behavior and
  reproducibility, not field performance on arbitrary consumer recordings.
- The benchmark's FPR uses three unknown profiles and 5 trials per point; it is
  a controlled stress test, not a calibrated operational ROC.
- Clock drift is modeled as a fixed linear resampling factor, not a
  time-varying oscillator Allan deviation.
- The room model is a sparse five-tap FIR, not a measured impulse response or a
  full image-source simulation.
- The ENF detector assumes a 44.1 kHz mono signal and a 50 Hz nominal grid.
  Resampling and sample-rate conversion should be handled before forensic
  analysis in a production chain.
- Fingerprint matching is designed for short clips; extremely long recordings
  should be chunked and indexed rather than loaded into one JSON record.

These limitations are deliberate scope boundaries for a transparent,
reproducible Phase 5 reference implementation.

---

## License / Attribution

This is an educational and portfolio implementation. The synthetic profiles,
hash layout, ENF tracker and benchmark are original code in this repository.
Shazam is referenced only as the well-known constellation-hashing design
pattern; this project is not affiliated with Apple or Shazam Entertainment.
