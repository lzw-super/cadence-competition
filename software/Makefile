# FlashAttention software baseline regression entrypoint.
#
# Common usage:
#   make verify    -- run full software verification (run_verify.py)
#   make test      -- run pytest regression
#   make vectors   -- regenerate binary + hex test vectors
#   make lut-check -- diff Python exp LUT vs hardware/{rtl,sim}/fa_exp_lut.hex
#   make all       -- vectors + verify + test + lut-check
#   make clean     -- remove generated reports / vectors

PY     ?= python
PYTEST ?= pytest

.PHONY: all verify test vectors lut-check clean help

help:
	@echo "Targets: verify | test | vectors | lut-check | all | clean"

verify:
	$(PY) run_verify.py

test:
	$(PYTEST) -q tests/

vectors:
	$(PY) gen_test_vectors.py

lut-check:
	$(PY) check_exp_lut.py

all: vectors verify test lut-check

clean:
	rm -rf reports/verification_report.json
	rm -rf test_vectors/*.bin
	rm -rf test_vectors/hex
	rm -f  fa_exp_lut.hex.py
