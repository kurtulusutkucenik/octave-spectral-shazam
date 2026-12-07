# octave-spectral-shazam — Phase 1 + Phase 2 + Phase 3 + Phase 4 + Phase 5
#
# Usage:
#   make test      Run deterministic Phase 1/2/3 regression tests
#   make verify    Run the full test suite + CLI verification + PNG/JSON reports
#   make demo      Run the end-to-end synthetic demo + JSONL telemetry + PNG
#   make analysis  Run the Monte Carlo SNR robustness benchmark
#   make clean     Remove generated artefacts and Octave autosave files

OCTAVE       ?= octave
OCTAVE_FLAGS ?= --no-gui --quiet

.PHONY: all test verify demo analysis clean help

all: test

help:
	@echo "octave-spectral-shazam (Phase 1 + Phase 2 + Phase 3 + Phase 4 + Phase 5)"
	@echo "  make test      Run config/synth/peaks/hash/database/ENF regression tests"
	@echo "  make verify    Run tests, verify device/ENF, write PNG + JSON telemetry"
	@echo "  make demo      Run synthetic demo, JSONL telemetry and PNG report"
	@echo "  make analysis  Run Monte Carlo SNR robustness benchmark and plots"
	@echo "  make clean     Remove generated artefacts"

test:
	$(OCTAVE) $(OCTAVE_FLAGS) --eval "addpath('config','lib','tests'); test_all();"

verify:
	$(OCTAVE) $(OCTAVE_FLAGS) --eval "addpath('config','lib','tests','tools'); test_all(); cli_shazam('verify', '--json');"

demo:
	$(OCTAVE) $(OCTAVE_FLAGS) --eval "addpath('config','lib','tools'); cli_shazam('demo', '--stream');"

analysis:
	$(OCTAVE) $(OCTAVE_FLAGS) --eval "addpath('config','lib','analysis'); run_analysis();"

clean:
	mkdir -p out docs/images
	rm -f out/*.json out/*.jsonl out/*.png out/*.csv out/*.txt
	rm -f docs/images/shazam_report.png docs/images/monte-carlo-shazam.png
	find . -name '*.asv' -type f -delete
