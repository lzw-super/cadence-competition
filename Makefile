# Top-level forwarding Makefile for the flash-attention-hardware project.
#
#   make verify-software   -- software baseline verification
#   make test-software     -- software pytest regression
#   make vectors-software  -- regenerate test vectors
#   make lut-check         -- diff Python exp LUT vs RTL fa_exp_lut.hex

.PHONY: verify-software test-software vectors-software lut-check help

help:
	@echo "Software baseline targets:"
	@echo "  make verify-software   -- run software/run_verify.py"
	@echo "  make test-software     -- run pytest under software/tests"
	@echo "  make vectors-software  -- regenerate software/test_vectors/"
	@echo "  make lut-check         -- diff Python exp LUT vs RTL hex"

verify-software:
	$(MAKE) -C software verify

test-software:
	$(MAKE) -C software test

vectors-software:
	$(MAKE) -C software vectors

lut-check:
	$(MAKE) -C software lut-check
