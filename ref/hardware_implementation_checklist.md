# FlashAttention 硬件 baseline 实现清单

检查日期：2026-06-03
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

当前结论：硬件已从 legacy SRAM-like core 推进到赛题 baseline 所需的集成 IP 形态，包含 AXI4-Lite CSR、AXI4 Master DMA、buffer controller、orchestration FSM、single-row FlashAttention core 和 `fa_ip_top`。2026-06-03 fresh VCS 回归覆盖 AXI4-Lite、DMA read/write、IRQ/W1C/back-to-back 和六类端到端向量，统一 `make regression` 为 10/10 PASS；六类 case 均为 `CYCLES=242,310`、`MaxAE<=1 LSB`，满足 `<300,000 cycles` 与精度阈值。DC/Nangate45 `SYN_SMALL_KV` fresh compile 在 10 ns 下 setup slack 0.02 ns，cell area 458,344.602，Levels of Logic 从初版 483 降至 121。当前综合仍是 `Macro Count=0` 的标准单元口径，`$readmemh` ROM/LUT 初始化、full K/V SRAM 宏化、hold/CTS 和最终 Cadence Genus 物理综合报告仍未闭环。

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
    filelist_flashattention.f # legacy-compatible IP filelist copy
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
| `CYCLES` | 已实现/仿真通过 | `fa_ctrl.sv`, `tb_fa_ip_top.sv` | 三轮时序优化后集成仿真读到 `242,310` |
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
| `<300,000 cycles` | 已实现/仿真通过 | `sim.log`, `REG_CYCLES` | 三轮时序优化后 6 类 IP 向量均为 `242,310 cycles` |
| 精度阈值 `MAE<=0.03, MaxAE<=0.10` | 已实现/仿真通过 | `tb_fa_ip_top.sv`, `sim.log` | 6 类 IP 向量 MaxAE ≤ 1 LSB，远低于 `0.10` |
| 面积 `<=2M gates` | 部分实现 | `hardware/syn/reports/nangate45/fa_ip_top.area.rpt` | DC/Nangate45 `SYN_SMALL_KV` 参考面积：cell area 458,344.602，Macro Count 0；非官方 Genus gate estimate |
| 目标频率时序收敛 | 部分实现 | `hardware/syn/reports/nangate45/fa_ip_top.qor.rpt` | DC/Nangate45 10 ns setup slack 0.02 ns、TNS 0、0 setup violating paths；仍需 hold/CTS、SRAM/ROM macro 和 Genus 官方闭环 |
| 功耗报告 | 部分实现 | `hardware/syn/reports/nangate45/fa_ip_top.power.rpt` | DC/Nangate45 低活动标注参考功耗已生成，total 约 25.1 mW；非 SAIF/Genus 官方功耗 |

### 2.4 验证与交付物

| Baseline 项 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| self-checking IP testbench | 已实现 | `tb_fa_ip_top.sv` | CSR 配置、启动、轮询、读 cycles、比对 O |
| VCS + Verdi 仿真脚本 | 已实现/仿真通过 | `hardware/sim/Makefile` | 默认 `all: ip`，并提供 `axi_lite/dma_read/dma_write/irq/regression/legacy` targets |
| FSDB 波形 | 已实现 | `Makefile`, `tb_fa_ip_top.sv` | `+define+FSDB` 可生成 `flash_attention_wave.fsdb` |
| RTL 与 golden 对比 | 已实现 | `tb_fa_ip_top.sv` | 与 `software/test_vectors/hex/O_ref.hex` 比较 |
| random 端到端 RTL 验证 | 已实现/仿真通过 | `tb_fa_ip_top.sv`, `sim.log` | integrated IP random hex 通过 |
| 6 类测试向量 RTL 回归 | 已实现/仿真通过 | `software/test_vectors/`, `tb_fa_ip_top.sv` | `make regression` 已串行覆盖 random/zeros/ones/incremental/extreme/small_values |
| AXI-Lite 单元测试 | 部分实现 | `tb_fa_axi_lite.sv` | TB 存在，但最近记录为 timeout |
| DMA 单元测试 | 已实现/仿真通过 | `tb_fa_dma.sv`, `tb_fa_dma_write.sv` | read/write/chained burst 有通过记录 |
| 默认仿真入口 | 已实现/仿真通过 | `Makefile`, `filelist_fa_ip_top.f` | 默认 `make` 运行 `ip` target，即 `tb_fa_ip_top` random 向量 |
| DC/Nangate45 预综合计划 | 已实现 | `ref/local_dc_synthesis_plan.md` | 已明确本地预检口径、库路径、目录结构和实现清单 |
| DC/Nangate45 综合脚本 | 已实现 | `hardware/syn/scripts/run_dc_nangate45.tcl` | 默认 `make compile` 使用 `SYN_SMALL_KV` 降规模配置，已完成 mapped compile |
| Genus 综合脚本 | 未实现 | 无 Genus 脚本/报告 | 有 Cadence 环境后再建立官方综合脚本 |
| SDC 约束 | 已实现 | `hardware/syn/constraints/fa_ip_top.sdc` | 10 ns clock、IO delay、reset false path、load/driving cell、transition/fanout 约束已建立 |
| 面积/时序/功耗报告 | 部分实现 | `hardware/syn/reports/nangate45/` | DC/Nangate45 参考报告已生成；最终 baseline 交付仍需 Genus 报告 |
| RTL 架构/寄存器/验证文档 | 部分实现 | `ref/*.md` | 清单和赛题摘要已有，正式设计文档仍待补 |
| CI/批量回归入口 | 未实现 | 无 | 可后续建立 `make regression` 或脚本 |

## 3. 当前仿真证据

### 3.1 默认 Makefile 入口

```bash
cd hardware/sim
make clean && make
```

当前状态：

```text
PASS-equivalent
Makefile 默认 all: ip，使用 filelist_fa_ip_top.f + tb_fa_ip_top。
本轮 fresh regression 已覆盖同一路径的 ip TEST=random，并且 10/10 回归 PASS。
```

结论：默认入口已修复；legacy local-core 仍保留为单独 `make legacy`，不作为 baseline 阻塞。

### 3.2 Integrated IP Top

```bash
cd hardware/sim
make clean && make TOP=tb_fa_ip_top
```

最近 `hardware/sim/regression.log` 记录：

```text
[REGR PASS] axi_lite
[REGR PASS] dma_write
[REGR PASS] dma_read
[REGR PASS] irq
[REGR PASS] ip TEST=random
[REGR PASS] ip TEST=zeros
[REGR PASS] ip TEST=ones
[REGR PASS] ip TEST=incremental
[REGR PASS] ip TEST=extreme
[REGR PASS] ip TEST=small_values
Cycle count: 242310
MaxAE = 1 LSB
```

说明：

- 覆盖 AXI4-Lite CSR 配置、AXI4 Master 读 Q/K/V、内部计算、AXI4 Master 写 O、CSR 轮询 done、读 `CYCLES`、回读 O 与 golden 比对。
- 保守时序优化后 6 类 IP 向量均为 `242,310 cycles`，仍低于赛题 `<300,000 cycles`。
- 6 类 IP 向量 MaxAE ≤ 1 LSB，低于赛题 `MaxAE <= 0.10`。
- testbench 已用 real 格式打印 MAE，便于直接检查 LSB 级误差。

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
| P2 | 本地 DC/Nangate45 预综合脚本和 SDC | 已实现 | 已建立 `hardware/syn`、`fa_ip_top_rtl.f`、`run_dc_nangate45.tcl`、`run_dc_nangate45_full.tcl`、Makefile 和 10 ns 初始 SDC |
| P2 | DC/Nangate45 参考面积/时序/功耗报告 | 已实现 | `SYN_SMALL_KV` 降规模 mapped compile 已生成 check/area/timing/power/qor、mapped Verilog 和 DDC；用于检查可综合性和 RTL 风险，不替代比赛 Genus 报告 |
| P2 | Genus 官方综合脚本和报告 | 未实现 | 有 Cadence 环境后补 Genus 物理综合、2-input NAND 等效门数、Fmax 和功耗证据 |
| P2 | 正式 RTL 设计文档 | 部分实现 | 补架构、接口、寄存器、数据流、验证和性能分析 |

## 5. Baseline 完成度判断

| 维度 | 当前判断 |
| --- | --- |
| 算法功能 | baseline 主功能已实现 |
| 标准 IP 接口 | 主路径已实现，AXI-Lite standalone 和部分控制位验证不足 |
| 精度 | 6 类 IP 向量 RTL 回归均满足赛题阈值 |
| 性能 | 三轮时序优化后 6 类 IP 向量 `CYCLES=242,310`，满足 `<300,000 cycles` |
| 覆盖 | `make regression` 覆盖 axi_lite/dma_write/dma_read/irq + 6 类 IP TEST，10/10 PASS |
| 面积/时序 | DC/Nangate45 `SYN_SMALL_KV` fresh compile cell area 458,344.602，10 ns setup slack 0.02 ns（MET）；Macro Count 0，仍需 SRAM/ROM macro、hold/CTS 和 Genus 官方报告确认 |
| 交付完整性 | RTL/TB/SIM 和本地 DC 预综合流基本齐备，官方 Genus 综合报告、正式设计文档仍缺 |

## 6. 本地 DC / Nangate45 预综合实现清单

官方 baseline 要求 Cadence Genus 物理综合报告。由于当前本机没有 Genus 环境，先建立 DC/Nangate45 预检流，用于判断 RTL 可综合性和提前定位面积/时序风险。详细命令口径见 `ref/local_dc_synthesis_plan.md`。

| 优先级 | 项目 | 状态 | 验收标准 |
| --- | --- | --- | --- |
| P0 | 记录 DC 与 Nangate45 环境 | 已实现 | 已记录 `/home/synopsys/syn/DC_ENV_SETUP.md`、`/home/synopsys/syn/NANGATE45_DC_SETUP.md`、`/home/synopsys/syn/nangate45/db/nangate.db` |
| P0 | 标明 DC 与 Genus 口径边界 | 已实现 | README、赛题摘要和本清单均说明 DC 只做预检，不替代 Genus 官方报告 |
| P0 | 新增 `hardware/syn` 目录 | 已实现 | 已包含 `Makefile`、`filelists/`、`constraints/`、`scripts/`、`reports/`、`outputs/` |
| P0 | 新增 RTL 综合 filelist | 已实现 | `hardware/syn/filelists/fa_ip_top_rtl.f` 只包含 `hardware/rtl` 可综合模块，top 为 `fa_ip_top`，不包含 TB/仿真模型 |
| P0 | 新增初始 SDC | 已实现 | `hardware/syn/constraints/fa_ip_top.sdc` 包含 `create_clock`、输入/输出 delay、reset false path；起步 10 ns |
| P0 | 新增 DC Nangate45 TCL | 已实现 | `run_dc_nangate45.tcl` 完成 `analyze -format sverilog`、`elaborate`、`link`、`check_design`、`compile`、`report_*`；另有 full 配置脚本保留 `compile_ultra` |
| P1 | 跑 elaborate-only 检查 | 已实现 | `make elab` 通过，无 fatal error、无 unresolved module；warning 已归档到 DC log/check report |
| P1 | 跑 mapped compile | 部分实现 | `make compile` 在 `SYN_SMALL_KV` 降规模配置通过，生成 Nangate mapped `.ddc` 和 `.v`；full K/V 配置在 16 GB RAM 本机未完成 |
| P1 | 生成参考报告 | 已实现 | `check/area/timing/power/qor` 报告已落盘，并回填 `ref/hardware-validation.md` |
| P1 | 处理综合阻塞项 | 部分实现 | 已绕开大型 K/V reset loop 和 full K/V compile 内存瓶颈，10 ns setup 已 MET；仍需处理 `fa_axi_master` latch warning、`$readmemh` ROM 初始化、full K/V SRAM 宏化和 hold/CTS |
| P2 | 准备 Genus 迁移说明 | 部分实现 | DC 的 filelist/SDC/报告字段已可迁移；仍需补 Cadence Genus 官方脚本和物理综合报告 |

### 6.1 综合慢原因

更新：2026-06-03 fresh 验证确认，`fa_core` 已将 row max、alpha rescale 和 normalize 从 64 路单拍组合改为 8-lane 分组多拍执行；normalize 乘法拆为乘法/移位两拍流水线；DW_divider 替换为 256×18-bit reciprocal init LUT；NR 迭代每轮拆为 product/correction 两拍。VCS 回归保持通过，6 类 IP 向量 cycle 均为 `242,310`，仍低于 `<300,000`。DC/Nangate45 `SYN_SMALL_KV` 三轮综合结果如下：

| 指标 | 优化前 | 第一轮 | 第二轮 | 第三轮 | 结论 |
| --- | ---:| ---:| ---:| ---:| --- |
| Levels of Logic | 483 | 221 | 209 | 121 | 大幅改善 |
| Critical Path Slack | -13.34 ns | 0.00 ns | 0.00 ns | 0.02 ns | 首次正余量 |
| Cell Area | 1,023,446 | 467,505 | 470,278 | 458,345 | LUT 比 DW_divider 更小 |
| Compile Wall Time | 4,907 s | 3,330 s | 3,309 s | 3,080 s | fresh run 更快 |

剩余需要关注的综合风险：

| 原因 | 当前证据 | 后续处理方向 |
| --- | --- | --- |
| normalize 乘法为当前最紧路径 | `norm_group_q → norm_mul_q`，slack 0.02 ns | 已有正余量，可接受 |
| DW_divider 已消除 | fresh mapped netlist 未检出 `DW_div`，旧 divider 不再出现 | 保持 |
| NR 迭代已流水线化 | 拆为 product/correction 两拍后不再出现在 top 20 | — |
| PV accumulate 仍保留 64 路单拍累加 | area report 中 `u_core` 仍有大量 `DW_mult_tc` / `DW01_add` | 下一轮可将 `S_P_WAIT` 也改为分组多拍或复用乘法器 |
| K/V resident buffer 不适合 full 配置寄存器综合 | `SYN_SMALL_KV` 下已降规模；full 配置会放大到 K/V 各 262,144 bit | SRAM/memory macro 化，或改 tile/ping-pong buffer |
| exp/recip LUT 仍未综合等价闭环 | DC 报 `VER-281`，`$readmemh` initial block 被忽略；当前 `Macro Count=0` | 改 ROM macro、case ROM 或 foundry 支持的 initialized ROM flow |
| `fa_axi_master` 存在 latch warning | DC elaboration 报 `fa_axi_master.sv:100` always_ff block contains latch | 单独修复 AXI master 常量输出/寄存器保持逻辑 |
| 当前结果仍是 DC/Nangate45 预检口径 | 本机无 Cadence Genus 官方报告 | 后续在 Genus 环境补官方面积、时序、功耗闭环 |

### 6.2 SRAM / ROM 宏化实现清单

当前 fresh DC report 的 `Macro Count = 0`，因此所有存储和 LUT 都仍被标准单元口径污染。正式综合前建议按以下优先级处理：

| 优先级 | 对象 | 当前规模 | 状态 | 建议 |
| --- | --- | ---: | --- | --- |
| P0 | `fa_buf_ctrl.k_mem` | full `16,384 x 16` = `262,144 bit` | 未宏化 | 改 SRAM/register-file macro 或 tile SRAM |
| P0 | `fa_buf_ctrl.v_mem` | full `16,384 x 16` = `262,144 bit` | 未宏化 | 改 SRAM/register-file macro 或 tile SRAM |
| P0 | `fa_exp_lut.lut_rom` | `513 x 17` = `8,721 bit` | 未宏化；`$readmemh` 综合被忽略 | 改 ROM macro、case ROM 或 initialized ROM flow |
| P0 | `fa_reciprocal.recip_lut` | `256 x 18` = `4,608 bit` | 未宏化；`$readmemh` 综合被忽略 | 改 ROM macro、case ROM 或 initialized ROM flow |
| P1 | `fa_core.o_acc_q` | `64 x 64` = `4,096 bit` | 暂保留寄存器 | 若面积紧张，再评估多 bank RF/SRAM；需处理同步读延迟 |
| P2 | `q_buf_r/o_buf_r/q_row_r/scores_q/o_norm_q` | 单个约 `1,024 bit` | 暂保留寄存器 | 容量小且并行访问宽，宏化优先级低 |

SRAM 接入约束：

- 现有 `fa_core` 希望一次读取完整 `D=64` K/V row。若继续一拍给齐，需要 64 lane bank；若改成 `CORE_LANES=8` streaming，则需调整 core 状态机和读延迟。
- 大多数 SRAM macro 是同步读，不能直接替换当前组合数组读口。
- AXI CSR、FSM、握手寄存器、reciprocal/normalize pipeline 寄存器不建议 SRAM 化。
