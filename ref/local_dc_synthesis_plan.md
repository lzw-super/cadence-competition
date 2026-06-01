# 本地 DC / Nangate45 预综合计划

创建日期：2026-06-01  
目标：在没有 Cadence Genus 物理综合环境时，先用本机 Synopsys Design Compiler + Nangate45 / FreePDK45 标准单元库检查 `hardware/rtl` 的可综合性，并生成参考性的面积、时序、功耗报告。

## 1. 使用口径

官方 baseline 仍要求基于 Cadence Genus 的物理综合报告，面积口径为 Genus 报告中的 2-input NAND 等效门数，并要求面积、时序、功耗等交付报告。本地 DC / Nangate45 流程只作为工程预检：

- 检查 SystemVerilog RTL 是否能被综合工具 `analyze/elaborate/link/compile`。
- 提前暴露不可综合语法、未连接端口、未解析模块、过宽组合路径、未约束路径等问题。
- 生成 Nangate45 下的参考 `area/timing/power/qor` 报告，辅助定位 RTL 风险。
- 不替代最终比赛提交所需的 Cadence Genus 物理综合报告，也不能直接声明满足 `<= 2M gates` 官方面积约束。

## 2. 本机环境

本机 DC 与开源工艺库记录在 `/home/synopsys/syn`：

| 项目 | 路径 / 说明 |
| --- | --- |
| DC 版本 | Synopsys Design Compiler `O-2018.06-SP1` |
| DC 安装目录 | `/home/synopsys/syn/O-2018.06-SP1` |
| 环境说明 | `/home/synopsys/syn/DC_ENV_SETUP.md` |
| Nangate45 说明 | `/home/synopsys/syn/NANGATE45_DC_SETUP.md` |
| 开源 PDK 说明 | `/home/synopsys/syn/OPEN_SOURCE_PDKS_FOR_DC.md` |
| Nangate45 根目录 | `/home/synopsys/syn/nangate45` |
| DC target library | `/home/synopsys/syn/nangate45/db/nangate.db` |
| Liberty 来源 | `/home/synopsys/syn/nangate45/lib/NangateOpenCellLibrary_typical.lib` |
| 工艺性质 | Nangate45 / FreePDK45 为学术预测库，non-manufacturable |

环境检查命令：

```bash
source ~/.bashrc
lzw_synopsys
dc_shell -version
lmutil lmstat -c 27000@ubuntu
```

## 3. 建议工程结构

后续实现本地综合流时，建议新增：

```text
hardware/syn/
  Makefile
  filelists/
    fa_ip_top_rtl.f
  constraints/
    fa_ip_top.sdc
  scripts/
    run_dc_nangate45.tcl
  reports/
    nangate45/
  outputs/
    nangate45/
  work/
```

建议只把可综合 RTL 放入 `fa_ip_top_rtl.f`，不要包含 `hardware/tb`、仿真 memory model、FSDB、plusarg 或 testbench 代码。当前主入口应为：

```text
TOP = fa_ip_top
RTL = hardware/rtl/fa_pkg.sv
      hardware/rtl/fa_qk_dot.sv
      hardware/rtl/fa_exp_lut.sv
      hardware/rtl/fa_reciprocal.sv
      hardware/rtl/fa_core.sv
      hardware/rtl/fa_axi_lite_slave.sv
      hardware/rtl/fa_axi_master.sv
      hardware/rtl/fa_buf_ctrl.sv
      hardware/rtl/fa_ctrl.sv
      hardware/rtl/fa_ip_top.sv
```

## 4. DC 脚本要点

推荐 `run_dc_nangate45.tcl` 至少包含以下阶段：

```tcl
set TOP fa_ip_top
set NANGATE45_HOME /home/synopsys/syn/nangate45
set NANGATE45_DB nangate.db
set RTL_FILES [list \
    ../rtl/fa_pkg.sv \
    ../rtl/fa_qk_dot.sv \
    ../rtl/fa_exp_lut.sv \
    ../rtl/fa_reciprocal.sv \
    ../rtl/fa_core.sv \
    ../rtl/fa_axi_lite_slave.sv \
    ../rtl/fa_axi_master.sv \
    ../rtl/fa_buf_ctrl.sv \
    ../rtl/fa_ctrl.sv \
    ../rtl/fa_ip_top.sv \
]

set_app_var search_path [list \
    ../rtl \
    $NANGATE45_HOME/db \
    $::env(DC_HOME)/libraries/syn \
]
set_app_var target_library [list $NANGATE45_DB]
set_app_var link_library [list * $NANGATE45_DB standard.sldb dw_foundation.sldb]
set_app_var synthetic_library [list dw_foundation.sldb]
set_operating_conditions typical -library NangateOpenCellLibrary

analyze -format sverilog $RTL_FILES
elaborate $TOP
current_design $TOP
link
check_design

source constraints/fa_ip_top.sdc
compile_ultra

report_area   -hierarchy > reports/nangate45/fa_ip_top.area.rpt
report_timing -max_paths 20 > reports/nangate45/fa_ip_top.timing.rpt
report_power  -hierarchy > reports/nangate45/fa_ip_top.power.rpt
report_qor    > reports/nangate45/fa_ip_top.qor.rpt
write -format verilog -hierarchy -output outputs/nangate45/fa_ip_top_mapped.v
write -format ddc -hierarchy -output outputs/nangate45/fa_ip_top.ddc
```

初始 SDC 建议从保守约束开始，例如 10 ns 时钟，只用于可综合性预检；后续再扫 8 ns、6 ns、5 ns 等目标：

```tcl
create_clock -name clk -period 10.0 [get_ports clk]
set_input_delay  1.0 -clock clk [remove_from_collection [all_inputs] [get_ports clk]]
set_output_delay 1.0 -clock clk [all_outputs]
set_clock_uncertainty 0.2 [get_clocks clk]
set_false_path -from [get_ports rst_n]
```

## 5. 预期通过标准

| 阶段 | 通过标准 |
| --- | --- |
| 环境 | `dc_shell -version` 正常，license 可 checkout `Design-Compiler` / `HDL-Compiler` / `DesignWare` |
| 读库 | `list_libs` 能看到 `NangateOpenCellLibrary`，没有 `No target library` |
| 读 RTL | `analyze -format sverilog` 无 fatal error |
| Elaborate/link | `current_design fa_ip_top` 成功，无 unresolved module |
| 设计检查 | `check_design` 无必须修复的 error；warning 逐条归档 |
| 综合 | `compile_ultra` 完成，mapped netlist 含 Nangate 标准单元 |
| 报告 | 生成 `check/area/timing/power/qor` 报告，并记录是否有 unconstrained path、negative slack、DRC violation |
| 文档 | 将报告路径、关键数字、warning/error 摘要回填到 `ref/hardware-validation.md` |

## 6. 当前实现清单

| 优先级 | 项目 | 状态 | 说明 |
| --- | --- | --- | --- |
| P0 | 明确官方 Genus 与本地 DC 的口径边界 | 已完成 | 本文档和相关 README 已标明 DC/Nangate45 仅为预检，不替代 Genus 物理综合报告 |
| P0 | 确认本机 DC 环境说明 | 已完成 | 已记录 `/home/synopsys/syn/DC_ENV_SETUP.md`，DC 版本为 `O-2018.06-SP1` |
| P0 | 确认 Nangate45 / FreePDK45 逻辑库路径 | 已完成 | 已记录 `/home/synopsys/syn/nangate45/db/nangate.db` |
| P0 | 建立 `hardware/syn` 目录结构 | 未实现 | 需新增 Makefile、filelist、constraints、scripts、reports、outputs |
| P0 | 编写 `fa_ip_top_rtl.f` | 未实现 | 只收敛可综合 RTL，排除 TB 与仿真专用代码 |
| P0 | 编写 `run_dc_nangate45.tcl` | 未实现 | 按 `analyze/elaborate/link/check_design/compile_ultra/report` 流程实现 |
| P0 | 编写初始 `fa_ip_top.sdc` | 未实现 | 起步 10 ns 时钟约束，后续扫频 |
| P1 | 跑 DC elaborate-only 可综合性检查 | 未实现 | 先定位 SystemVerilog 支持、unpacked array port、ROM 初始化等问题 |
| P1 | 跑 DC Nangate45 映射综合 | 未实现 | 生成 mapped netlist、area、timing、power、qor |
| P1 | 归档综合 warning/error | 未实现 | 特别关注 inferred memory、`$readmemh` ROM、unmapped logic、unconstrained path |
| P2 | 根据 DC 结果修 RTL 可综合性问题 | 未实现 | 只修真实综合阻塞，避免为了 DC 报告牺牲已通过仿真的 baseline 行为 |
| P2 | 迁移到 Cadence Genus 官方综合流 | 未实现 | 有 Genus 环境后补官方脚本、SDC、物理综合报告和提交材料 |

## 7. 已知风险

- `fa_buf_ctrl.sv` 当前用整段 K/V resident buffer。若 DC 推断为大量带复位触发器，面积会非常悲观；这适合暴露风险，但不等同于 SRAM/macro 口径。
- `fa_exp_lut.sv` 通过 `$readmemh("fa_exp_lut.hex", lut_rom)` 初始化 ROM。DC 可能要求调整 ROM 建模或把 LUT 展开为 `case` / 组合常量表。
- RTL 使用 SystemVerilog package、unpacked array ports、`always_ff/always_comb` 等语法。若 DC O-2018.06-SP1 对部分写法支持有限，需要在不改变接口行为的前提下做综合适配。
- Nangate45 标准单元报告不能直接换算成官方 Genus 物理综合、SRAM 折算和 2-input NAND 等效门数口径。
