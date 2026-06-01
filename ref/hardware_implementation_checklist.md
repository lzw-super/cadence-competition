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

当前结论：硬件已从 legacy SRAM-like core 推进到赛题 baseline 所需的集成 IP 形态，包含 AXI4-Lite CSR、AXI4 Master DMA、buffer controller、orchestration FSM、single-row FlashAttention core 和 `fa_ip_top`。当前 VCS 回归已覆盖 AXI4-Lite、DMA read/write、IRQ/W1C/back-to-back 和六类端到端向量，统一 `make regression` 为 10/10 PASS；六类 case 均为 `CYCLES=228,742`、`MaxAE<=1 LSB`，满足 `<300,000 cycles` 与精度阈值。本地 DC + Nangate45 / FreePDK45 预综合流已建立并完成 `SYN_SMALL_KV` 降规模 mapped compile，生成 check/area/timing/power/qor 和 mapped netlist/DDC；该结果证明 RTL 可综合并可映射，但 10 ns 时序未收敛，且 full K/V resident buffer 配置在 16 GB RAM 本机上未完成。最终官方面积、时序、功耗交付仍需 Cadence Genus 物理综合报告。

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
| 面积 `<=2M gates` | 部分实现 | `hardware/syn/reports/nangate45/fa_ip_top.area.rpt` | DC/Nangate45 `SYN_SMALL_KV` 参考面积已生成：cell area 1,023,445.907，非官方 Genus gate estimate |
| 目标频率时序收敛 | 部分实现 | `hardware/syn/reports/nangate45/fa_ip_top.qor.rpt` | DC/Nangate45 10 ns 预检未收敛：setup WNS -13.34 ns、TNS -250.69 ns；仍需架构/约束/Genus 闭环 |
| 功耗报告 | 部分实现 | `hardware/syn/reports/nangate45/fa_ip_top.power.rpt` | DC/Nangate45 低活动标注参考功耗已生成，total 约 35.3 mW；非 SAIF/Genus 官方功耗 |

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
| P2 | 本地 DC/Nangate45 预综合脚本和 SDC | 已实现 | 已建立 `hardware/syn`、`fa_ip_top_rtl.f`、`run_dc_nangate45.tcl`、`run_dc_nangate45_full.tcl`、Makefile 和 10 ns 初始 SDC |
| P2 | DC/Nangate45 参考面积/时序/功耗报告 | 已实现 | `SYN_SMALL_KV` 降规模 mapped compile 已生成 check/area/timing/power/qor、mapped Verilog 和 DDC；用于检查可综合性和 RTL 风险，不替代比赛 Genus 报告 |
| P2 | Genus 官方综合脚本和报告 | 未实现 | 有 Cadence 环境后补 Genus 物理综合、2-input NAND 等效门数、Fmax 和功耗证据 |
| P2 | 正式 RTL 设计文档 | 部分实现 | 补架构、接口、寄存器、数据流、验证和性能分析 |

## 5. Baseline 完成度判断

| 维度 | 当前判断 |
| --- | --- |
| 算法功能 | baseline 主功能已实现 |
| 标准 IP 接口 | 主路径已实现，AXI-Lite standalone 和部分控制位验证不足 |
| 精度 | random 集成仿真已满足赛题阈值 |
| 性能 | random 集成仿真 `CYCLES=228,742`，满足 `<300,000 cycles` |
| 覆盖 | 端到端 random 已通过，多 case RTL 回归不足 |
| 面积/时序 | DC/Nangate45 `SYN_SMALL_KV` 预综合已生成参考面积/时序/功耗报告，但 10 ns 时序未收敛，不能声明满足 `<=2M gates` 或目标频率 |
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
| P1 | 处理综合阻塞项 | 部分实现 | 已绕开大型 K/V reset loop 和 full K/V compile 内存瓶颈；仍需处理 `fa_axi_master` latch warning、`$readmemh` ROM 初始化、full K/V SRAM 宏化和 10 ns timing violation |
| P2 | 准备 Genus 迁移说明 | 部分实现 | DC 的 filelist/SDC/报告字段已可迁移；仍需补 Cadence Genus 官方脚本和物理综合报告 |

### 6.1 综合慢原因

默认 `make compile` 使用 `SYN_SMALL_KV` 降规模配置，但 DC 仍用了约 `4993 s` CPU / `4906.76 s` wall。QoR 显示 resource sharing、logic optimization、mapping optimization 分别耗时约 `558 s`、`1475 s`、`2670 s`，慢点主要来自 RTL 结构本身：

| 原因 | 证据 | 处理方向 |
| --- | --- | --- |
| `fa_core` 组合 datapath 太大 | `u_core` 占总面积约 90.7%，关键路径 483 级逻辑，setup WNS -13.34 ns | 给 row max、softmax、PV accumulate、normalize 加 pipeline；减少单拍组合链 |
| 大量乘法/加法映射 | area report 中 `u_core` 有大量 `DW_mult_tc` / `DW01_add` | 限制并行展开、做多周期复用，或明确 DesignWare/流水化策略 |
| K/V resident buffer 不适合直接综合为寄存器 | `SYN_SMALL_KV` 下 K/V 各 4096 bit；full 配置会放大到 K/V 各 262,144 bit | SRAM/memory macro 化，或改 tile/ping-pong buffer |
| reciprocal 初值含除法/宽乘法 | `fa_reciprocal` 展开出 DesignWare div/mult 逻辑 | 用 LUT/分段近似或流水 NR，避免大组合除法 |
| 高扇出和严约束增加优化工作 | DC 报 `u_core/u_recip/clk` 17,718 loads；SDC 有 `set_max_fanout 8` / `set_max_transition 0.20` | 后续用 CTS/物理综合处理 clock，逻辑综合阶段放宽或分层约束 |
| 当前 full 配置不适合 16 GB RAM 本机直接跑 | `make compile_full` 未完成，默认脚本改用 `compile -map_effort medium` | full 配置转 memory macro flow 或在更大内存机器上跑 |
