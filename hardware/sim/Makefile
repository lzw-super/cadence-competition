# FlashAttention RTL VCS + Verdi Simulation Makefile

VCS     ?= vcs
VERDI   ?= verdi

SRC_FILES ?= filelist_flashattention.f
TOP       ?= tb_flash_attention
TEST      ?= random
VEC_DIR   ?= ../../software/test_vectors/hex
FSDB      ?= flash_attention_wave.fsdb

VCS_COMPILE_OPTS = \
	-full64 \
	-sverilog \
	-timescale=1ns/1ps \
	-LDFLAGS -Wl,--no-as-needed \
	+define+FSDB \
	+define+SIM \
	-debug_acc+all \
	-kdb \
	-fsdb \
	-l compile.log

VCS_RUN_OPTS = \
	+TEST=$(TEST) \
	+VEC_DIR=$(VEC_DIR) \
	+FSDB=$(FSDB) \
	-l sim.log

.PHONY: all compile simulate view clean

all: compile simulate

compile:
	$(VCS) $(VCS_COMPILE_OPTS) -f $(SRC_FILES) -top $(TOP)

simulate: compile
	./simv $(VCS_RUN_OPTS)

view:
	$(VERDI) -ssf $(FSDB) &

clean:
	rm -rf simv* csrc/ vc_hdrs.h ucli.key urgReport/ *.log *.fsdb *.daidir *.vpd DVEfiles/ novas.* verdiLog/
