# octave-spectral-shazam — Phase 1 build/test targets
#
# Usage:
#   make test    Run the deterministic Phase 1 regression suite
#   make clean   Remove generated artefacts and Octave autosave files

OCTAVE       ?= octave
OCTAVE_FLAGS ?= --no-gui --quiet

.PHONY: all test clean help

all: test

help:
	@echo "octave-spectral-shazam (Phase 1)"
	@echo "  make test   Run config/synth/peaks/hash regression tests"
	@echo "  make clean  Remove generated artefacts"

test:
	$(OCTAVE) $(OCTAVE_FLAGS) --eval "addpath('config','lib','tests'); test_all();"

clean:
	rm -f out/*.json out/*.jsonl out/*.png out/*.csv out/*.txt
	find . -name '*.asv' -type f -delete
