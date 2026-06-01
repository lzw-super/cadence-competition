# ================================================================
# FlashAttention hardware/syn Makefile
# DC + Nangate45 synthesis flow
# ================================================================

DC = dc_shell
SCRIPT = scripts/run_dc_nangate45.tcl
LOG    = dc_nangate45.log

.PHONY: all elab compile compile_full clean

all: compile

# Elaborate-only: check readability and hierarchy without compile
elab:
	$(DC) -f $(SCRIPT) -x "set ELAB_ONLY 1" | tee elab_$(LOG)

# Compile with reduced KV buffer (SYN_SMALL_KV) — map-only smoke flow for 16GB RAM
compile:
	$(DC) -f $(SCRIPT) | tee $(LOG)

# Compile with full KV buffer — functionally representative, needs 32GB+ RAM
compile_full:
	$(DC) -f scripts/run_dc_nangate45_full.tcl | tee dc_nangate45_full.log

clean:
	rm -rf work_nangate45 alib-* command.log default.svf *.pvl *.svf
	rm -f elab_$(LOG) $(LOG) dc_nangate45_full.log
	rm -rf reports/nangate45/*.rpt outputs/nangate45/*
