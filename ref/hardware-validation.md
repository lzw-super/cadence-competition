# FlashAttention 硬件 baseline 验证记录

创建时间：2026-05-30 07:31:59 PDT  
验证范围：`hardware/rtl`、`hardware/tb`、`hardware/sim`、`hardware/syn`
验证环境：本地 VCS/Verdi 仿真入口；本地 Synopsys DC O-2018.06-SP1 + Nangate45 / FreePDK45 预综合入口
当前结论：baseline 主路径验证通过。AXI4-Lite CSR、AXI4 Master DMA read/write、IRQ/W1C/back-to-back 控制路径、`fa_ip_top` 六类端到端向量、统一 `make regression` 均已通过。本地 DC/Nangate45 预综合流已建立，`SYN_SMALL_KV` 降规模配置完成 elaborate-only 和 mapped compile，生成 check/area/timing/power/qor、mapped Verilog 和 DDC；2026-06-03 fresh report 显示 10 ns setup 已 MET（slack 0.02 ns），但当前 `Macro Count=0`，`$readmemh` ROM/LUT 初始化会被 DC 忽略，full K/V resident buffer 配置也未完成 SRAM/macro flow。最终仍需 Cadence Genus 物理综合报告作为比赛提交口径。legacy `fa_top` 入口当前不可用且不作为 baseline 主入口。

状态标记：

- `PASS`：已执行脚本/仿真，且自检通过。
- `FAIL`：已执行脚本/仿真，但编译、运行或自检失败。
- `PARTIAL`：被更高层验证间接覆盖，或只验证了部分行为。
- `SKIP`：当前阶段明确跳过，例如 P2 综合环境缺失。
- `PENDING`：尚未执行。

## 1. 实时验证流水

| 时间 | 验证项 | 命令 | 状态 | 关键结果 |
| --- | --- | --- | --- | --- |
| 2026-05-30 07:31 PDT | 建立验证台账 | `ref/hardware-validation.md` | PASS | 已新建并随验证过程更新 |
| 2026-05-30 07:32 PDT | 软件/RTL 向量桥与 LUT 一致性 | `conda run -n flash-attn python software/check_exp_lut.py`; `wc -l software/test_vectors/hex/*/*.hex` | PASS | 6 类 case 的 `Q/K/V/O_ref.hex` 每类合计 65,536 行；`hardware/rtl/fa_exp_lut.hex` 与 `hardware/sim/fa_exp_lut.hex` 均为 513 entries 且和 Python LUT 一致 |
| 2026-05-30 07:33 PDT | AXI4-Lite CSR 单元测试 | `cd hardware/sim && make axi_lite` | PASS | `AXI4-Lite register test: 23 PASS, 0 FAIL` |
| 2026-05-30 07:34 PDT | AXI4 Master DMA write 单元测试 | `cd hardware/sim && make dma_write` | PASS | 4-word single burst 与 32-word chained burst 通过；`DMA write test: 36 PASS, 0 FAIL` |
| 2026-05-30 07:34 PDT | AXI4 Master DMA read 单元测试 | `cd hardware/sim && make dma_read` | PASS | 4-word、64-byte、128-byte chained burst 通过；`AXI DMA test: 55 PASS, 0 FAIL` |
| 2026-05-30 07:35 PDT | IRQ / W1C / back-to-back directed 测试 | `cd hardware/sim && make irq` | PASS | IRQ disabled/enabled、W1C 清除、back-to-back 第二次任务完成；`fa_irq directed test: 9 PASS, 0 FAIL` |
| 2026-05-30 07:39 PDT | 首次统一回归 | `cd hardware/sim && make regression` | PARTIAL | 所有子项实际 PASS，但发现 `clean` 删除 `regression.log`，最终 summary 只保留最后一项 |
| 2026-05-30 07:40 PDT | 修复回归日志保留 | `hardware/sim/Makefile` | PASS | `clean` 改为只删 `compile.log/sim.log`，`regression` 使用 `REGRESSION_LOG` |
| 2026-05-30 07:43 PDT | 修正后统一回归 | `cd hardware/sim && make regression` | PASS | 10/10 PASS：`axi_lite`、`dma_write`、`dma_read`、`irq`、6 类 IP 向量 |
| 2026-05-30 07:46 PDT | legacy local-core 入口 | `cd hardware/sim && make legacy` | FAIL | `filelist_flashattention.f` 未包含 `tb_flash_attention`，VCS 报 `Top module ... tb_flash_attention is not found`；非 baseline 阻塞 |
| 2026-06-01 | 建立本地 DC 预综合口径 | `ref/local_dc_synthesis_plan.md` | PASS | 已记录 DC `O-2018.06-SP1`、Nangate45 `/home/synopsys/syn/nangate45/db/nangate.db`、`hardware/syn` 结构和实现清单 |
| 2026-06-01 | DC elaborate-only 预检 | `cd hardware/syn && make elab` | PASS | RTL analyze/elaborate/link/check_design 完成，无 fatal error、无 unresolved module；warning 已归档 |
| 2026-06-01 | DC/Nangate45 mapped compile | `cd hardware/syn && make compile` | PARTIAL | `SYN_SMALL_KV` 降规模配置完成 mapped compile，生成 reports/outputs；full K/V 配置在 16 GB RAM 本机未完成 |
| 2026-06-01 | DC/Nangate45 初版参考报告归档 | `hardware/syn/reports/nangate45/` | PARTIAL | 初版未优化结果：cell area 1,023,445.907；setup WNS -13.34 ns、TNS -250.69 ns；已被 2026-06-03 fresh report 覆盖 |
| 2026-06-03 02:24 PDT | fresh 统一回归 | `cd hardware/sim && make regression` | PASS | 10/10 PASS；六类 IP case 均 `Cycle count: 242310`，MaxAE <= 1 LSB |
| 2026-06-03 03:24 PDT | fresh DC/Nangate45 mapped compile | `cd hardware/syn && make compile` | PARTIAL | `SYN_SMALL_KV` compile 完成；setup slack 0.02 ns、TNS 0、area 458,344.602、Levels 121、Macro Count 0；hold/ROM/SRAM/Genus 未闭环 |

## 2. 模块验证矩阵

| 模块/文件 | 职责 | 验证方式 | 当前状态 | 备注 |
| --- | --- | --- | --- | --- |
| `fa_pkg.sv` | 全局参数、寄存器偏移、Q8.8/AXI 参数 | 所有 RTL 仿真编译共同覆盖 | PASS | 已被所有单元/集成回归编译覆盖 |
| `fa_axi_lite_slave.sv` | AXI4-Lite CSR、start/status/done/error/irq_en 配置 | `make axi_lite`，并由 IP/IRQ TB 间接覆盖 | PASS | 独立 CSR TB：23 PASS / 0 FAIL |
| `fa_axi_master.sv` | AXI4 Master DMA read/write burst | `make dma_read`、`make dma_write` | PASS | read: 55 PASS / 0 FAIL；write: 36 PASS / 0 FAIL |
| `axi_mem_model.sv` | 仿真 AXI memory model | DMA/IP/IRQ TB | PASS | 已被 DMA read/write TB 覆盖，后续还会由 IP/IRQ 覆盖 |
| `fa_qk_dot.sv` | QK dot-product、scale | IP 六类向量端到端覆盖 | PASS | 六类向量 MaxAE 均 <= 1 LSB，间接覆盖 dot/scale 主路径 |
| `fa_exp_lut.sv` / `fa_exp_lut.hex` | exp LUT 与插值 | IP 六类向量端到端覆盖，LUT 文件一致性检查 | PASS | LUT 文件和 Python 参考一致；六类向量间接覆盖 exp 主路径 |
| `fa_reciprocal.sv` | reciprocal/normalize | IP 六类向量端到端覆盖 | PASS | 六类向量 MaxAE 均 <= 1 LSB，间接覆盖 normalize 主路径 |
| `fa_core.sv` | 单行 tiled online softmax、causal mask、PV accumulate、normalize | `make ip TEST=<case>` 六类向量 | PASS | random/zeros/ones/incremental/extreme/small_values 全部通过 |
| `fa_buf_ctrl.sv` | Q/K/V/O buffer 与 DMA 搬运编排接口 | IP/IRQ 集成测试 | PASS | 六类 IP 集成测试 + IRQ back-to-back 通过 |
| `fa_ctrl.sv` | 顶层任务 FSM、row loop、cycle counter | IP/IRQ 集成测试 | PASS | 六类 IP cycle 均为 242,310；IRQ back-to-back 通过 |
| `fa_ip_top.sv` | AXI-Lite + DMA + buffer + ctrl + core 集成 IP | `make ip`、`make regression` | PASS | baseline 主入口 6/6 case 通过，统一回归 10/10 通过 |
| `tb_fa_ip_top.sv` | self-checking 端到端集成 TB | `make ip TEST=<case>` | PASS | 六类向量各 `3 PASS, 0 FAIL` |
| `tb_fa_axi_lite.sv` | CSR 单元 TB | `make axi_lite` | PASS | 23 PASS / 0 FAIL |
| `tb_fa_dma.sv` | DMA read 单元 TB | `make dma_read` | PASS | 55 PASS / 0 FAIL |
| `tb_fa_dma_write.sv` | DMA write 单元 TB | `make dma_write` | PASS | 36 PASS / 0 FAIL |
| `tb_fa_irq.sv` | IRQ/W1C/重复启动 directed TB | `make irq` | PASS | 9 PASS / 0 FAIL |
| `fa_top.sv` / `tb_flash_attention.sv` | legacy SRAM-like local core | `make legacy` | FAIL | `filelist_flashattention.f` 当前是 IP top filelist，不含 legacy top/TB；非 baseline 阻塞 |

## 3. 六类 IP 端到端结果

统一回归命令：

```bash
cd hardware/sim
make regression
```

每个 IP case 都执行 CSR 配置、AXI4 Master 读 Q/K/V、core 计算、AXI4 Master 写 O、读 `CYCLES/RD_BYTES/WR_BYTES`，并把 O 与 `software/test_vectors/hex/<case>/O_ref.hex` 比对。RTL TB 容差为 `<= 2 LSB`；本轮所有 case 的 MaxAE 均为 `<= 1 LSB`。

| Case | 状态 | Cycle count | RD_BYTES | WR_BYTES | MAE LSB | MaxAE LSB |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `random` | PASS | 242,310 | 21,004,288 | 32,768 | 0.504517 | 1 |
| `zeros` | PASS | 242,310 | 21,004,288 | 32,768 | 0.000000 | 0 |
| `ones` | PASS | 242,310 | 21,004,288 | 32,768 | 0.964844 | 1 |
| `incremental` | PASS | 242,310 | 21,004,288 | 32,768 | 0.585938 | 1 |
| `extreme` | PASS | 242,310 | 21,004,288 | 32,768 | 0.504211 | 1 |
| `small_values` | PASS | 242,310 | 21,004,288 | 32,768 | 0.556274 | 1 |

换算成 Q8.8 浮点误差时，`1 LSB = 1/256 = 0.00390625`，因此本轮六类 case 的最大绝对误差低于赛题 `MaxAE <= 0.10`。cycle count `242,310` 低于 baseline 目标 `<300,000 cycles`。

## 4. 关键验证命令

从工程根目录执行：

```bash
cd hardware/sim
make axi_lite
make dma_write
make dma_read
make irq
make ip TEST=random
make ip TEST=zeros
make ip TEST=ones
make ip TEST=incremental
make ip TEST=extreme
make ip TEST=small_values
make regression
```

关键模块单独验证：

| 目标 | 命令 | 期望通过标志 |
| --- | --- | --- |
| AXI4-Lite CSR | `cd hardware/sim && make axi_lite` | `AXI4-Lite register test: 23 PASS, 0 FAIL` |
| AXI4 Master write | `cd hardware/sim && make dma_write` | `DMA write test: 36 PASS, 0 FAIL` |
| AXI4 Master read | `cd hardware/sim && make dma_read` | `AXI DMA test: 55 PASS, 0 FAIL` |
| IRQ/W1C/back-to-back | `cd hardware/sim && make irq` | `fa_irq directed test: 9 PASS, 0 FAIL` |
| 端到端 IP 单 case | `cd hardware/sim && make ip TEST=random` | `[PASS] All integration tests passed` |
| 全量硬件回归 | `cd hardware/sim && make regression` | 10 条 `[REGR PASS]` |

验证某个端到端向量时可以替换 `TEST`：

```bash
cd hardware/sim
make ip TEST=extreme
```

可选 `TEST`：

```text
random zeros ones incremental extreme small_values
```

当前注意事项：`tb_fa_ip_top.sv` 和 `tb_fa_irq.sv` 没有实际 `$fsdbDumpfile/$fsdbDumpvars` 调用，所以本轮未验证 `make view`。如果后续需要 Verdi 波形，应先给对应 TB 增加受 plusarg 控制的 FSDB dump。

如果已有 FSDB 文件，需要看最近一次波形：

```bash
cd hardware/sim
make view
```

本地 DC/Nangate45 预综合已执行：

```bash
cd hardware/syn
make elab
make compile
```

```text
PASS: `make elab` 完成 analyze/elaborate/link/check_design，无 fatal error、无 unresolved module。
PARTIAL: `make compile` 在 `SYN_SMALL_KV` 降规模配置完成 mapped compile，生成 reports/outputs；full K/V 配置受本机 16 GB RAM 限制未完成。
LIMITATION: DC/Nangate45 只作为本地可综合性预检，不能替代 Cadence Genus 官方面积/时序/功耗报告。
```

## 5. 本地 DC/Nangate45 预综合结果

当前本机可用 DC 与 Nangate45 / FreePDK45 资料位于 `/home/synopsys/syn`。本仓库已建立 `hardware/syn`，用于证明 RTL 可被 DC 读入、展开、链接并映射到 Nangate45 标准单元，同时生成参考报告。该流程只作为可综合性预检，不替代官方 Genus 物理综合报告。

| 项目 | 状态 | 说明 |
| --- | --- | --- |
| DC 环境路径记录 | PASS | `/home/synopsys/syn/DC_ENV_SETUP.md`，DC `O-2018.06-SP1` |
| Nangate45 逻辑库路径记录 | PASS | `/home/synopsys/syn/nangate45/db/nangate.db`，库名 `NangateOpenCellLibrary` |
| 预综合计划文档 | PASS | `ref/local_dc_synthesis_plan.md` 已列出命令口径、目录结构、TCL 要点和实现清单 |
| `hardware/syn` 目录 | PASS | 已包含 Makefile、filelist、SDC、DC TCL、reports/outputs |
| `analyze/elaborate/link/check_design` | PASS | `make elab` 通过，无 fatal error、无 unresolved module |
| mapped compile + report | PARTIAL | `make compile` 在 `SYN_SMALL_KV` 降规模配置通过；full K/V 配置受本机内存限制未完成 |
| mapped netlist/DDC | PASS | `outputs/nangate45/fa_ip_top_mapped.v`、`outputs/nangate45/fa_ip_top.ddc` 已生成 |
| Genus 官方报告 | PENDING | 有 Cadence 环境后补最终比赛口径报告 |

`SYN_SMALL_KV` mapped compile 参考指标：

| 报告 | 文件 | 关键结果 |
| --- | --- | --- |
| area | `hardware/syn/reports/nangate45/fa_ip_top.area.rpt` | cell area 458,344.602；cells 232,606；sequential cells 19,838；`u_core` 约 79.1% area，`u_buf` 约 19.1% area；Macro/Black Box area 0 |
| QoR | `hardware/syn/reports/nangate45/fa_ip_top.qor.rpt` | 10 ns setup slack 0.02 ns、TNS 0、0 条 setup violating paths；hold worst -0.10 ns、19,383 条 hold violations；Levels of Logic 121；Macro Count 0 |
| timing | `hardware/syn/reports/nangate45/fa_ip_top.timing.rpt` | 关键路径从 `u_core/norm_group_q_reg[1]` 到 `u_core/norm_mul_q_reg[4][95]`，normalize 乘法仍是最紧路径 |
| power | `hardware/syn/reports/nangate45/fa_ip_top.power.rpt` | 低活动标注估计 total 约 25.1 mW，`u_core` 约 56.3%，`u_buf` 约 40.0%；非 SAIF/Genus 官方功耗 |
| check | `hardware/syn/reports/nangate45/fa_ip_top.check.rpt` | 无 fatal error，但仍有 LINT warnings，需要后续清理 |

日志检查摘要：

| 文件 | `Error:` | `Warning:` | 备注 |
| --- | ---: | ---: | --- |
| `hardware/syn/elab_dc_nangate45.log` | 0 | 59 | `make elab`，无 unresolved module/black box |
| `hardware/syn/dc_nangate45.log` | 0 | 217 | `make compile`，完成 `Optimization Complete` 并写出 Verilog/DDC |
| `hardware/syn/reports/nangate45/fa_ip_top.check.pre_compile.rpt` | 0 | 474 | 预综合 lint，主要为无负载/常量连接/位宽符号类 warning |
| `hardware/syn/reports/nangate45/fa_ip_top.check.rpt` | 0 | 4,757 | 综合后无负载/优化遗留 warning，需要后续清理 |

综合耗时分析：`make compile` 在 `SYN_SMALL_KV` 下仍耗费 `2807.84 s` CPU / `3079.60 s` wall。主要原因是 `fa_core` 占总面积约 79.1%，日志中有大量 `DW_mult_tc`、`DW01_add` 与宽 mux；QoR 显示 `Mapping Optimization = 1770.15 s`，是最大耗时阶段。K/V resident buffer 若用 full 配置会从当前 smoke flow 的 K/V 各 4096 bit 放大到各 262,144 bit，若不使用 SRAM macro 会进一步拖慢并放大面积。`Macro Count=0` 表明当前 K/V、exp LUT、reciprocal LUT 均未宏化；高扇出估计 `u_core/u_recip/clk` 有 19,410 loads，也会增加 max_fanout/hold cleanup 成本。

已知综合风险：`fa_axi_master.sv` 仍有 DC latch warning，`fa_exp_lut.sv` 与 `fa_reciprocal.sv` 的 `$readmemh` initial block 会被 DC 忽略，full K/V resident buffer 应改为 SRAM macro 或等效 memory macro flow；10 ns setup 已 MET，但 hold/CTS 和官方 Genus 物理综合仍未闭环。

## 6. 本轮完成清单

| 顺序 | 验证项 | 目标 |
| --- | --- | --- |
| 1 | 软件/向量桥检查 | PASS：hex 测试向量与 LUT 文件可用 |
| 2 | `make axi_lite` | PASS：独立验证 CSR 寄存器读写、W1C、start pulse |
| 3 | `make dma_write` | PASS：独立验证 DMA 写 burst |
| 4 | `make dma_read` | PASS：独立验证 DMA 读 burst |
| 5 | `make irq` | PASS：验证 IRQ_EN gating、done 清除、重复启动等控制路径 |
| 6 | `make ip TEST=<6 cases>` | PASS：主 IP 在六类向量上的精度、周期、带宽统计均通过 |
| 7 | `make regression` | PASS：统一回归入口 10/10 PASS，日志保留问题已修复 |
| 8 | `make legacy` | FAIL：legacy filelist/top 不匹配；不作为 baseline 阻塞 |
| 9 | `cd hardware/syn && make elab` | PASS：DC 可读入、展开并链接 `fa_ip_top` |
| 10 | `cd hardware/syn && make compile` | PARTIAL：`SYN_SMALL_KV` 降规模 mapped compile 通过并生成报告；full K/V 配置未完成 |

## 7. 未验证或无效项

| 项目 | 状态 | 原因/处理 |
| --- | --- | --- |
| DC/Nangate45 预综合 | PARTIAL | `SYN_SMALL_KV` 降规模配置已完成且 10 ns setup MET；full K/V SRAM/ROM macro flow、hold/CTS 和 Genus 官方报告未完成 |
| Genus 物理综合、面积、时序、功耗 | SKIP | 当前未安装/未配置 Cadence Genus 环境，不能声明官方 `<=2M gates` 或目标频率收敛 |
| `make legacy` | FAIL | 旧 `fa_top`/`tb_flash_attention` 入口未被当前 filelist 覆盖；baseline 主入口是 `fa_ip_top` |
| `make view` | PARTIAL | Makefile 有入口，但当前已验证的 IP/IRQ TB 未生成 FSDB；需要补 dump 后再验证波形 |
