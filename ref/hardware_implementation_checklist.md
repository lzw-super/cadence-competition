# FlashAttention 硬件 baseline 实现清单

检查日期：2026-05-30  
代码范围：`hardware/`  
仿真环境：VCS O-2018.09-SP2 + Verdi FSDB  
当前主入口：`hardware/rtl/fa_ip_top.sv`、`hardware/tb/tb_fa_ip_top.sv`、`hardware/sim/Makefile`

最近相关提交：

```text
41cfe92 feat(rtl): 完成 Phase 0-3 RTL 集成 (CSR+DMA+FSM+core) — 待修精度问题
70f4231 fix(rtl): 修复 scale_q/DMA W 通道/KV 缓冲使集成测试 MAE=0 通过
```

状态标记：

- `已实现`：RTL/TB/脚本已落地，并有仿真或代码证据。
- `已实现/仿真通过`：已有 VCS 自检通过记录。
- `部分实现`：baseline 主路径可用，但接口、覆盖、脚本或 directed test 仍有缺口。
- `未实现`：当前仓库尚无对应实现或报告。

当前结论：硬件已从 legacy SRAM-like core 推进到赛题 baseline 所需的集成 IP 形态，包含 AXI4-Lite CSR、AXI4 Master DMA、buffer controller、orchestration FSM、single-row FlashAttention core 和 `fa_ip_top`。`tb_fa_ip_top` 集成仿真已通过 random hex 向量，输出最大误差 1 LSB，`CYCLES=228,742`，满足 `<300,000 cycles`。仍未闭环的是默认 `make` 入口、standalone AXI-Lite 单元测试、多测试向量 RTL 回归、IRQ/error/soft_reset directed tests、bandwidth CSR、综合脚本、SDC 和面积/时序/功耗报告。

## 1. 当前代码结构

```text
hardware/
  rtl/
    fa_pkg.sv
    fa_qk_dot.sv
    fa_exp_lut.sv
    fa_exp_lut.hex
    fa_reciprocal.sv
    fa_core.sv
    fa_axi_lite_slave.sv
    fa_axi_master.sv
    fa_buf_ctrl.sv
    fa_ctrl.sv
    fa_ip_top.sv
    fa_top.sv                 # legacy local SRAM-like core, not current IP top
  tb/
    axi_mem_model.sv
    tb_fa_axi_lite.sv
    tb_fa_dma.sv
    tb_fa_dma_write.sv
    tb_fa_ip_top.sv
    tb_flash_attention.sv     # legacy local core TB
  sim/
    Makefile
    filelist_flashattention.f # integrated IP filelist, but default TOP mismatch
    filelist_fa_ip_top.f
    filelist_axi_test.f
    filelist_fa_dma.f
    compile.log
    sim.log
    flash_attention_wave.fsdb
```

## 2. 赛题 baseline 硬件状态总览

### 2.1 算法与数据格式

| Baseline 项 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| 固定规模 `N=256, d=64` | 已实现 | `fa_pkg.sv` | baseline 参数固定定义 |
| 单 batch、单 head | 已实现 | `fa_pkg.sv`, `fa_core.sv` | 当前只实现单组 attention |
| Q/K/V 输入、O 输出 | 已实现 | `fa_ip_top.sv`, `fa_buf_ctrl.sv` | 通过 AXI Master 从内存读 Q/K/V，写回 O |
| Q8.8 输入/输出 | 已实现 | `fa_pkg.sv`, `fa_core.sv`, `fa_qk_dot.sv` | `DATA_W=16`, `FRAC_W=8` |
| Q8.8 输出饱和 | 已实现 | `fa_core.sv` | `S_WRITEBACK` 前裁剪到 `Q8_8_MIN/MAX` |
| dot-product 扩展累加 | 已实现 | `fa_qk_dot.sv` | 64 维组合 dot，内部 `DOT_W=40` |
| scale 单元 | 已实现 | `fa_qk_dot.sv` | `dot * scale_q >>> 16`，`SCALE` CSR 可配置 |
| causal mask | 已实现 | `fa_core.sv` | `j > i` 使用 `neg_large` 屏蔽 |
| 不显式存完整 `256 x 256` score/probability | 已实现 | `fa_core.sv` | 仅保留 `scores_q[0:BC-1]` 和每行 `m/l/acc` |
| K/V 分块计算 | 部分实现 | `fa_core.sv`, `fa_buf_ctrl.sv` | core 按 `BC=64` tile 遍历；K/V 先整段 resident buffer，不是 DMA tile ping-pong |
| online softmax `m/l/acc` | 已实现 | `fa_core.sv` | 包含 row max、alpha rescale、`l_acc/o_acc` 更新 |
| exp 近似 | 已实现 | `fa_exp_lut.sv`, `fa_exp_lut.hex` | 512-entry LUT + interpolation，1-cycle output register |
| PV accumulate | 已实现 | `fa_core.sv` | `p * V` 累加到 64 维 `o_acc_q` |
| reciprocal / normalize | 已实现 | `fa_reciprocal.sv`, `fa_core.sv` | Newton-Raphson reciprocal，输出 Q8.8 |
| error 条件 | 部分实现 | `fa_core.sv`, `fa_ctrl.sv` | `l_acc==0`、core error 可传播，但缺少异常 directed tests |
| bandwidth counter | 部分实现 | `fa_core.sv`, `fa_ip_top.sv` | core 有 `rd_bytes/wr_bytes` 端口，IP top 未接出/未映射 CSR |

### 2.2 Baseline 接口与寄存器

| Baseline 项 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| 集成 IP 顶层 | 已实现 | `fa_ip_top.sv` | 对外暴露 AXI4-Lite、AXI4 Master、`irq` |
| legacy local top | 已实现/保留 | `fa_top.sv` | 旧 SRAM-like core 仍存在，不是当前交付主入口 |
| AXI4-Lite slave | 部分实现 | `fa_axi_lite_slave.sv` | integrated TB 可用；standalone `tb_fa_axi_lite` timeout |
| `CTRL.START` | 已实现 | `fa_axi_lite_slave.sv`, `fa_ctrl.sv` | 写 1 产生 `start_pulse` |
| `CTRL.SOFT_RESET` | 部分实现 | `fa_axi_lite_slave.sv`, `fa_ip_top.sv` | CSR 存储存在，但未联动顶层内部复位 |
| `CTRL.IRQ_EN` | 部分实现 | `fa_axi_lite_slave.sv`, `fa_ip_top.sv` | `done && irq_en` 可置 `irq`，缺少专门 IRQ TB |
| `STATUS.BUSY/DONE/ERROR` | 已实现 | `fa_axi_lite_slave.sv`, `fa_ctrl.sv` | integrated TB 轮询 done，可 W1C 清除 done |
| `CFG.CAUSAL_EN` | 已实现 | `fa_axi_lite_slave.sv`, `fa_core.sv` | 集成测试写入并读回 |
| `Q/K/V/O_BASE_L/H` | 已实现 | `fa_axi_lite_slave.sv`, `fa_buf_ctrl.sv` | 支持 64-bit base address |
| `STRIDE_BYTES` | 已实现 | `fa_axi_lite_slave.sv`, `fa_buf_ctrl.sv` | 默认 `D*2=128`，集成测试配置 |
| `NEG_LARGE` | 已实现 | `fa_axi_lite_slave.sv`, `fa_core.sv` | 传入 mask 路径 |
| `SCALE` | 已实现 | `fa_axi_lite_slave.sv`, `fa_qk_dot.sv` | baseline `1/sqrt(64)=1/8` 对应 Q8.8 `32` |
| `CYCLES` | 已实现/仿真通过 | `fa_ctrl.sv`, `tb_fa_ip_top.sv` | 集成仿真读到 `228,742` |
| AXI4 Master DMA | 已实现 | `fa_axi_master.sv` | 支持 32-bit data、INCR burst、chained burst |
| AXI4 Master read path | 已实现/仿真通过 | `tb_fa_dma.sv` | read/chained burst TB 通过；仓库缺独立 read filelist |
| AXI4 Master write path | 已实现/仿真通过 | `tb_fa_dma_write.sv` | write/chained burst TB 通过 |
| AXI memory model | 已实现 | `axi_mem_model.sv` | TB 用 1MB byte memory，支持 burst read/write |

### 2.3 Buffer、控制与性能

| Baseline 项 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| Q row buffer | 已实现 | `fa_buf_ctrl.sv` | 每行加载 `D` 个 Q8.8 元素 |
| K/V resident buffer | 已实现 | `fa_buf_ctrl.sv` | 单 bank，整段 `N*D` K/V resident |
| O writeback buffer | 已实现 | `fa_buf_ctrl.sv` | 捕获 core 输出行后经 DMA 写回 |
| Orchestration FSM | 已实现 | `fa_ctrl.sv` | `LOAD_KV -> LOAD_Q -> CORE -> STORE_O` 逐行执行 |
| 端到端写回 O | 已实现/仿真通过 | `tb_fa_ip_top.sv` | 从 memory model 回读 O，与 `O_ref.hex` 比对 |
| `<300,000 cycles` | 已实现/仿真通过 | `sim.log`, `REG_CYCLES` | random hex 集成仿真 `228,742 cycles` |
| 精度阈值 `MAE<=0.03, MaxAE<=0.10` | 已实现/仿真通过 | `tb_fa_ip_top.sv`, `sim.log` | 最大 1 LSB，远低于 `0.10` |
| 面积 `<=2M gates` | 未实现 | 无综合报告 | 需要 Genus 综合和 gate estimate |
| 目标频率时序收敛 | 未实现 | 无 STA/时序报告 | 组合 dot、vector accumulate、large SRAM 是重点风险 |
| 功耗报告 | 未实现 | 无报告 | 交付建议项 |

### 2.4 验证与交付物

| Baseline 项 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| self-checking IP testbench | 已实现 | `tb_fa_ip_top.sv` | CSR 配置、启动、轮询、读 cycles、比对 O |
| VCS + Verdi 仿真脚本 | 部分实现 | `hardware/sim/Makefile` | override `TOP=tb_fa_ip_top` 可跑通；默认 `TOP` 仍不匹配 |
| FSDB 波形 | 已实现 | `Makefile`, `tb_fa_ip_top.sv` | `+define+FSDB` 可生成 `flash_attention_wave.fsdb` |
| RTL 与 golden 对比 | 已实现 | `tb_fa_ip_top.sv` | 与 `software/test_vectors/hex/O_ref.hex` 比较 |
| random 端到端 RTL 验证 | 已实现/仿真通过 | `tb_fa_ip_top.sv`, `sim.log` | integrated IP random hex 通过 |
| 6 类测试向量 RTL 回归 | 部分实现 | `software/test_vectors/`, `tb_fa_ip_top.sv` | binary 有 6 类；RTL integrated 目前只直接使用 random hex |
| AXI-Lite 单元测试 | 部分实现 | `tb_fa_axi_lite.sv` | TB 存在，但最近记录为 timeout |
| DMA 单元测试 | 已实现/仿真通过 | `tb_fa_dma.sv`, `tb_fa_dma_write.sv` | read/write/chained burst 有通过记录 |
| 默认仿真入口 | 部分实现 | `Makefile`, `filelist_flashattention.f` | `make` 默认 `TOP=tb_flash_attention`，当前 filelist 只有 IP TB |
| Genus 综合脚本 | 未实现 | 无 `hardware/syn` | 尚未建立 |
| SDC 约束 | 未实现 | 无 `.sdc` | 尚未建立 |
| 面积/时序/功耗报告 | 未实现 | 无报告 | baseline 交付仍缺 |
| RTL 架构/寄存器/验证文档 | 部分实现 | `ref/*.md` | 清单和赛题摘要已有，正式设计文档仍待补 |
| CI/批量回归入口 | 未实现 | 无 | 可后续建立 `make regression` 或脚本 |

## 3. 当前仿真证据

### 3.1 默认 Makefile 入口

```bash
cd hardware/sim
make clean && make
```

当前问题：

```text
FAIL
原因：Makefile 默认 TOP=tb_flash_attention，但 filelist_flashattention.f 当前只包含 tb_fa_ip_top。
典型 VCS 报错：Top module/entity/config "tb_flash_attention" is not found.
```

结论：默认入口需要修复。建议将默认 `TOP` 改成 `tb_fa_ip_top`，或拆成 `make ip`、`make legacy`、`make axi`、`make dma` 等 target。

### 3.2 Integrated IP Top

```bash
cd hardware/sim
make clean && make TOP=tb_fa_ip_top
```

最近 `hardware/sim/sim.log` 记录：

```text
VCS compile/elab/link passed
STATUS=0x2 (done)
Cycle count: 228742
MAE = 0/256 LSB
MaxAE = 1 LSB
All O elements within +/-2 LSB tolerance
fa_ip_top integration test: 3 PASS, 0 FAIL
[PASS] All integration tests passed
FSDB: hardware/sim/flash_attention_wave.fsdb
```

说明：

- 覆盖 AXI4-Lite CSR 配置、AXI4 Master 读 Q/K/V、内部计算、AXI4 Master 写 O、CSR 轮询 done、读 `CYCLES`、回读 O 与 golden 比对。
- `Cycle count = 228,742` 已低于赛题 `<300,000 cycles`。
- `MaxAE = 1 LSB = 0.00390625`，低于赛题 `MaxAE <= 0.10`。
- `MAE = 0/256 LSB` 是整数除法打印，建议后续改成 real 格式，避免误读为 bit-exact。

### 3.3 AXI4-Lite CSR 单元测试

```bash
cd hardware/sim
make clean && make SRC_FILES=filelist_axi_test.f TOP=tb_fa_axi_lite
```

最近记录：

```text
FAIL
[FAIL] Simulation timeout
```

说明：集成测试中的 CSR 主路径可用，但 standalone TB 或 slave 对 AXI-Lite AW/W 握手时序的处理仍需单独修复。

### 3.4 AXI4 Master DMA

```bash
cd hardware/sim
make clean && make SRC_FILES=filelist_fa_dma.f TOP=tb_fa_dma_write
```

最近记录：

```text
DMA write test: 36 PASS, 0 FAIL
[PASS] All DMA write tests passed
```

DMA read/chained burst 也有通过记录，但当前仓库缺独立 read filelist：

```text
AXI DMA test: 55 PASS, 0 FAIL
[PASS] All AXI DMA tests passed
```

## 4. 当前主要未完成事项

| 优先级 | 项目 | 状态 | 建议动作 |
| --- | --- | --- | --- |
| P0 | 修复默认仿真入口 | 已实现/仿真通过 | `Makefile` 默认 `all: ip`，并新增 `ip / axi_lite / dma_read / dma_write / irq / regression / legacy` 多 target |
| P0 | 修复 AXI-Lite standalone TB | 已实现/仿真通过 | `fa_axi_lite_slave` 中 `awready/wready/arready` 改为组合输出，`tb_fa_axi_lite` 全部 PASS |
| P0 | 补 DMA read filelist | 已实现/仿真通过 | 新增 `hardware/sim/filelist_fa_dma_read.f`，`make dma_read` PASS |
| P1 | 多测试向量 RTL 回归 | 已实现/仿真通过 | `tb_fa_ip_top` 支持 `+TEST=` plusarg，6 类向量 `make ip TEST=<name>` 全部 PASS（MaxAE≤1 LSB） |
| P1 | IRQ/error/soft_reset directed tests | 已实现/仿真通过 | 新增 `tb_fa_irq.sv` + `filelist_fa_irq.f`，`make irq` 9/9 PASS（IRQ_EN gating、W1C 清 done/irq、back-to-back 第二次任务、error bit 检查） |
| P1 | bandwidth 统计交付 | 已实现/仿真通过 | `fa_pkg` 新增 `REG_RD_BYTES=0x44 / REG_WR_BYTES=0x48`，`fa_ip_top` 在 `start_pulse` 复位、`core_done` 边沿累计 task-level rd/wr bytes，集成 TB 读到 rd=20512 KB / wr=32 KB |
| P1 | MAE real 格式打印 | 已实现/仿真通过 | `tb_fa_ip_top` 改用 `real'(sum_abs_err)/real'(N*D)` 打印 `MAE = 0.556274 LSB`，并报 MaxAE |
| P1 | 回归入口 | 已实现/仿真通过 | `make regression` 串行跑 axi_lite/dma_write/dma_read/irq + 6 类 IP TEST，10/10 PASS（见 `regression.log`） |
| P2 | 综合脚本和 SDC | 未实现 | 建立 `hardware/syn`、Genus TCL、时钟/复位/IO 约束 |
| P2 | 面积/时序/功耗报告 | 未实现 | 跑 Genus/STA 后补 `<=2M gates` 和频率收敛证据 |
| P2 | 正式 RTL 设计文档 | 部分实现 | 补架构、接口、寄存器、数据流、验证和性能分析 |

## 5. Baseline 完成度判断

| 维度 | 当前判断 |
| --- | --- |
| 算法功能 | baseline 主功能已实现 |
| 标准 IP 接口 | 主路径已实现，AXI-Lite standalone 和部分控制位验证不足 |
| 精度 | random 集成仿真已满足赛题阈值 |
| 性能 | random 集成仿真 `CYCLES=228,742`，满足 `<300,000 cycles` |
| 覆盖 | 端到端 random 已通过，多 case RTL 回归不足 |
| 面积/时序 | 未闭环，不能声明满足 `<=2M gates` 或目标频率 |
| 交付完整性 | RTL/TB/SIM 基本齐备，综合、约束、报告、正式文档仍缺 |
