# octave-spectral-shazam — Phase 1 + Phase 2 + Phase 3 build/test targets
#
# Usage:
#   make test    Run deterministic Phase 1/2/3 regression tests
#   make clean   Remove generated artefacts and Octave autosave files

OCTAVE       ?= octave
OCTAVE_FLAGS ?= --no-gui --quiet

.PHONY: all test clean help

all: test

help:
	@echo "octave-spectral-shazam (Phase 1 + Phase 2 + Phase 3)"
	@echo "  make test   Run config/synth/peaks/hash/database/ENF regression tests"
	@echo "  make clean  Remove generated artefacts"

test:
	$(OCTAVE) $(OCTAVE_FLAGS) --eval "addpath('config','lib','tests'); test_all();"

clean:
	rm -f out/*.json out/*.jsonl out/*.png out/*.csv out/*.txt
	find . -name '*.asv' -type f -delete
