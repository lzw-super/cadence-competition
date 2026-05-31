# FlashAttention RTL VCS + Verdi Simulation Makefile
#
# 默认 target: make            -> 运行 fa_ip_top 集成测试 (random 向量)
# 其他 target:
#   make ip TEST=zeros         -> 用 zeros 向量运行集成测试 (支持 random|zeros|ones|incremental|extreme|small_values)
#   make axi_lite              -> 运行 AXI4-Lite slave 单元测试
#   make dma_write             -> 运行 AXI4 Master DMA write 单元测试
#   make dma_read              -> 运行 AXI4 Master DMA read 单元测试
#   make irq                   -> 运行 IRQ / soft_reset / W1C directed test
#   make regression            -> 串行跑通所有子测试并汇总
#   make view                  -> 打开 Verdi 查看最近一次的 FSDB 波形
#   make clean                 -> 清理仿真产物

.DEFAULT_GOAL := all

VCS     ?= vcs
VERDI   ?= verdi
CC      ?= gcc

SRC_FILES ?= filelist_fa_ip_top.f
TOP       ?= tb_fa_ip_top
TEST      ?= random
VEC_DIR   ?= ../../software/test_vectors/hex
FSDB      ?= flash_attention_wave.fsdb
REGRESSION_LOG ?= regression.log
VCS_LINK_OBJS ?= pthread_yield_shim.o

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

.PHONY: all compile simulate view clean build_shim \
        ip axi_lite dma_read dma_write irq regression legacy

# Ubuntu 22.04 / glibc 2.35 compatibility for Synopsys VCS O-2018.09.
# The VCS save/restore object references pthread_yield without a default
# exported symbol on this system, so link a tiny local wrapper.
build_shim:
	$(CC) -c pthread_yield_shim.c -o pthread_yield_shim.o

# ------------------------------------------------------------
# 默认 target: 集成测试 (random 向量)
# ------------------------------------------------------------
all: ip

# ------------------------------------------------------------
# IP 集成测试 (TEST 可切换向量子集)
# ------------------------------------------------------------
ip:
	$(MAKE) clean
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f filelist_fa_ip_top.f -top tb_fa_ip_top $(VCS_LINK_OBJS)
	./simv $(VCS_RUN_OPTS)

# ------------------------------------------------------------
# AXI4-Lite slave 单元测试
# ------------------------------------------------------------
axi_lite:
	$(MAKE) clean
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f filelist_axi_test.f -top tb_fa_axi_lite $(VCS_LINK_OBJS)
	./simv $(VCS_RUN_OPTS)

# ------------------------------------------------------------
# AXI4 Master DMA write 单元测试
# ------------------------------------------------------------
dma_write:
	$(MAKE) clean
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f filelist_fa_dma.f -top tb_fa_dma_write $(VCS_LINK_OBJS)
	./simv $(VCS_RUN_OPTS)

# ------------------------------------------------------------
# AXI4 Master DMA read 单元测试
# ------------------------------------------------------------
dma_read:
	$(MAKE) clean
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f filelist_fa_dma_read.f -top tb_fa_dma $(VCS_LINK_OBJS)
	./simv $(VCS_RUN_OPTS)

# ------------------------------------------------------------
# IRQ / soft_reset / W1C directed test
# ------------------------------------------------------------
irq:
	$(MAKE) clean
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f filelist_fa_irq.f -top tb_fa_irq $(VCS_LINK_OBJS)
	./simv $(VCS_RUN_OPTS)

# ------------------------------------------------------------
# Legacy local-core testbench (旧的 SRAM-like core)
# ------------------------------------------------------------
legacy:
	$(MAKE) clean
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f filelist_flashattention.f -top tb_flash_attention $(VCS_LINK_OBJS)
	./simv $(VCS_RUN_OPTS)

# ------------------------------------------------------------
# Regression: 串行跑通所有子测试
# ------------------------------------------------------------
regression:
	@echo "==================== REGRESSION START ===================="
	@rm -f $(REGRESSION_LOG)
	@touch $(REGRESSION_LOG)
	@for t in axi_lite dma_write dma_read irq; do \
	    echo "----- regression: $$t -----" | tee -a $(REGRESSION_LOG); \
	    $(MAKE) $$t >> $(REGRESSION_LOG) 2>&1 && \
	        echo "[REGR PASS] $$t" | tee -a $(REGRESSION_LOG) || \
	        echo "[REGR FAIL] $$t" | tee -a $(REGRESSION_LOG); \
	done
	@for v in random zeros ones incremental extreme small_values; do \
	    echo "----- regression: ip TEST=$$v -----" | tee -a $(REGRESSION_LOG); \
	    $(MAKE) ip TEST=$$v >> $(REGRESSION_LOG) 2>&1 && \
	        echo "[REGR PASS] ip TEST=$$v" | tee -a $(REGRESSION_LOG) || \
	        echo "[REGR FAIL] ip TEST=$$v" | tee -a $(REGRESSION_LOG); \
	done
	@echo "==================== REGRESSION SUMMARY ===================="
	@grep -E "^\[REGR " $(REGRESSION_LOG) || true
	@echo "============================================================"

# ------------------------------------------------------------
# 兼容旧入口
# ------------------------------------------------------------
compile:
	$(MAKE) build_shim
	$(VCS) $(VCS_COMPILE_OPTS) -f $(SRC_FILES) -top $(TOP) $(VCS_LINK_OBJS)

simulate: compile
	./simv $(VCS_RUN_OPTS)

view:
	$(VERDI) -ssf $(FSDB) &

clean:
	rm -rf simv* csrc/ vc_hdrs.h ucli.key urgReport/ compile.log sim.log pthread_yield_shim.o *.fsdb *.daidir *.vpd DVEfiles/ novas.* verdiLog/
