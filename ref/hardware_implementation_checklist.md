# FlashAttention 硬件实现清单

检查日期：2026-05-28  
代码范围：`hardware/`  
仿真环境：VCS O-2018.09-SP2 + Verdi FSDB  
当前结论：已完成一个 correctness-first 的本地 SRAM-like FlashAttention RTL core，并通过 VCS 全尺寸 random hex 向量仿真，精度满足赛题阈值；但它还不是完整赛题 IP，AXI4-Lite/AXI4 Master/DMA/CSR/综合约束/面积时序报告仍未实现。

## 1. 当前代码结构

```text
hardware/
  rtl/
    fa_pkg.sv
    fa_qk_dot.sv
    fa_exp_lut.sv
    fa_exp_lut.hex
    fa_reciprocal.sv
    fa_top.sv
  tb/
    tb_flash_attention.sv
  sim/
    Makefile
    filelist_flashattention.f
    fa_exp_lut.hex
    compile.log
    sim.log
    flash_attention_wave.fsdb
```

## 2. VCS 仿真结果

执行命令：

```bash
cd hardware/sim
make clean && make
```

编译结果：

```text
VCS compile/elab/link passed
Verdi KDB elaboration done
0 error(s), 0 warning(s)
```

仿真结果：

```text
TEST=random
VEC_DIR=../../software/test_vectors/hex
checked = 16,384 elements
pass    = 8,118 exact elements
fail    = 8,266 non-exact elements
max_abs_err_lsb = 1
MAE     = 0.001971
MaxAE   = 0.003906
result  = PASS within competition tolerance
FSDB    = hardware/sim/flash_attention_wave.fsdb
```

说明：

- RTL 输出不是 bit-exact，主要是 1 LSB 差异，但远低于赛题 `MAE <= 0.03`、`MaxAE <= 0.10` 阈值。
- testbench 计数显示 DUT 在 `336,386 cycles` 后完成，已经高于赛题 `<300,000 cycles`。
- DUT 自身 `cycle_count` 输出为 `1`，与 testbench 计数不一致，说明 RTL cycle counter 当前有 bug 或采样/保持逻辑不正确。
- 当前只实际仿真了 `software/test_vectors/hex` 下的一组 random hex 向量。`TEST` plusarg 目前只打印，不会自动切换 `zeros/ones/incremental/extreme/small_values` 二进制向量。

## 3. 硬件实现状态总览

| 模块/交付项 | 状态 | 当前证据 | 说明 |
| --- | --- | --- | --- |
| `hardware/` 目录 | 已实现 | `hardware/rtl`, `hardware/tb`, `hardware/sim` | 已形成 RTL/TB/SIM 三段结构 |
| 参数定义文件 | 已实现 | `hardware/rtl/fa_pkg.sv` | 定义 `N=256, D=64, Q8.8, ACC_FRAC, BR=1, BC=64` 等参数 |
| 顶层 RTL 模块 | 部分实现 | `hardware/rtl/fa_top.sv` | 已实现本地 SRAM-like core；未实现官方 AXI/CSR IP top |
| 本地 memory-style 输入接口 | 已实现 | `fa_top.sv` | 使用 unpacked array 端口传入 `q_mem/k_mem/v_mem` |
| 标准输出接口 | 未实现 | `fa_top.sv` | `o_mem` 是内部数组，testbench 通过层级引用读取；没有外部 O 写回接口 |
| AXI4-Lite 控制接口 | 未实现 | 无 AXI4-Lite RTL | 尚无 CSR bus |
| `CTRL` 寄存器 | 未实现 | 无寄存器文件 | `START/SOFT_RESET/IRQ_EN` 尚未按官方 map 实现 |
| `STATUS` 寄存器 | 未实现 | 无寄存器文件 | `BUSY/DONE/ERROR` 未映射到 CSR |
| `CFG` 寄存器 | 未实现 | 无寄存器文件 | `causal_en` 作为顶层端口存在，但无寄存器 |
| `Q/K/V/O_BASE_L/H` 地址寄存器 | 未实现 | 无寄存器文件 | 当前直接传数组，不使用地址 |
| `STRIDE_BYTES` 寄存器 | 未实现 | 无寄存器文件 | 当前固定 row-major `D` stride |
| `NEG_LARGE` 寄存器 | 部分实现 | `fa_top.sv` | `neg_large` 作为顶层端口传入，未映射 CSR |
| `SCALE` 寄存器 | 部分实现 | `fa_top.sv` | `scale_q` 作为顶层端口传入，未映射 CSR |
| `CYCLES` 计数器寄存器 | 部分实现 | `fa_top.sv`, `sim.log` | 有 `cycle_count` 输出，但仿真报告值为 1，明显错误 |
| AXI4 Master / DMA 读写 | 未实现 | 无 AXI4 Master RTL | 当前无 burst 读写、无 DMA |
| Q buffer | 已实现 | `fa_top.sv` | `q_row_r[0:D-1]` 缓存当前 query row |
| K buffer | 未实现 | `fa_top.sv` | 当前直接读 `k_mem`，无显式 K tile buffer 或 ping-pong |
| V buffer | 未实现 | `fa_top.sv` | 当前直接读 `v_mem`，无显式 V tile buffer 或 ping-pong |
| 输出 memory | 部分实现 | `fa_top.sv` | `o_mem` 内部数组保存输出，缺少标准写回接口 |
| 在线 softmax 状态 | 已实现 | `fa_top.sv` | `m_int_q/l_acc_q/o_acc_q` 实现 per-row 状态 |
| QK dot-product MAC | 已实现 | `hardware/rtl/fa_qk_dot.sv` | 64 维组合 dot product + scale + saturate |
| scale 单元 | 已实现 | `fa_qk_dot.sv` | `scaled = dot * scale_q >> 16` |
| causal mask 单元 | 已实现 | `fa_top.sv` | `j_tile + bj > i_row` 时写 `neg_large` |
| row max 单元 | 已实现 | `fa_top.sv` | `S_FIND_MAX` 遍历 `scores_q[0:BC-1]` |
| exp 近似单元 | 已实现 | `hardware/rtl/fa_exp_lut.sv`, `fa_exp_lut.hex` | 512-entry LUT + 线性插值，1-cycle latency |
| online softmax `m/l` 更新 | 已实现 | `fa_top.sv` | 实现 `alpha` 重缩放、`l_acc` 更新 |
| `alpha = exp(m_old - m_new)` 重缩放 | 已实现 | `fa_top.sv` | `S_ALPHA_REQ/WAIT/RESCALE` |
| PV 乘加累加器 | 已实现 | `fa_top.sv` | `S_P_WAIT` 中累加 `p * V` 到 `o_acc_q` |
| reciprocal / normalize | 已实现 | `hardware/rtl/fa_reciprocal.sv`, `fa_top.sv` | Newton-Raphson reciprocal + Q8.8 输出 |
| Q8.8 输出饱和 | 已实现 | `fa_top.sv` | `S_WRITEBACK` 中 clip 到 `Q8_8_MIN/MAX` |
| busy/done 流程 | 部分实现 | `fa_top.sv`, `tb_flash_attention.sv` | testbench 可等到 done；尚未 CSR 化，done 为脉冲 |
| error 状态 | 未实现 | `fa_top.sv` | `error_o` 复位为 0，未见错误条件置位 |
| interrupt 流程 | 未实现 | 无 IRQ RTL | 尚无 `IRQ_EN/irq` |
| cycle 统计 | 部分实现 | `fa_top.sv`, `sim.log` | testbench 统计 336,386 cycles；DUT `cycle_count` 错误 |
| bandwidth 统计 | 未实现 | 无 counter | RTL 未统计 `RD_BYTES/WR_BYTES` |
| SystemVerilog testbench | 已实现 | `hardware/tb/tb_flash_attention.sv` | 自检 testbench，读 hex，比较所有输出 |
| FSDB 波形 | 已实现 | `tb_flash_attention.sv`, `hardware/sim/flash_attention_wave.fsdb` | `+define+FSDB` 生成 FSDB |
| AXI BFM / memory model | 未实现 | 无 BFM | 当前只用数组端口，不模拟 AXI |
| RTL 与 golden 对比 | 已实现 | `tb_flash_attention.sv` | 与 `O_ref.hex` 比较 MAE/MaxAE |
| 多测试向量 RTL 回归 | 部分实现 | `tb_flash_attention.sv`, `software/test_vectors/` | 目前 VCS 实测 random hex；未自动跑 6 类向量 |
| 仿真脚本 | 已实现 | `hardware/sim/Makefile`, `filelist_flashattention.f` | 支持 `make clean && make`、`make view` |
| 综合脚本 | 未实现 | 无 `hardware/syn` | 需要 Cadence Genus 脚本 |
| SDC 约束 | 未实现 | 无 `.sdc` | 需要时钟、复位、IO 约束 |
| 面积报告 | 未实现 | 无报告 | 赛题要求 `<= 2M gates` |
| 时序报告 | 未实现 | 无报告 | 需要证明目标频率下收敛 |
| 功耗报告 | 未实现 | 无报告 | 交付建议项 |
| 设计文档 | 部分实现 | `ref/*.md` | 需求/清单文档已有；缺少 RTL 设计说明和接口说明 |

## 4. 代码分析要点

- 当前 RTL 已经实现完整 causal attention 的核心数据流：QK score、causal mask、online softmax、PV accumulate、normalize/writeback。
- 设计选择是 correctness-first：`fa_qk_dot` 使用 64 维组合 dot product，`fa_top` 串行遍历 row/tile/token，便于对齐软件模型，但离高性能 IP 还有距离。
- 目前没有显式保存完整 `256 x 256` score/probability 矩阵，符合 FlashAttention 核心约束。
- `fa_exp_lut.sv` 依赖 `$readmemh("fa_exp_lut.hex")`，仿真可用；综合时需要明确 ROM 初始化/综合策略。
- `fa_top.sv` 使用 unpacked array 端口和内部 `o_mem`，适合当前 testbench，不适合作为最终 AXI IP 顶层。
- `tb_flash_attention.sv` 的 `TEST` plusarg 当前没有切换向量文件名；它始终读 `Q.hex/K.hex/V.hex/O_ref.hex`。
- 仿真通过容差但非 bit-exact，差异最大 1 LSB，符合当前 NR reciprocal / rounding 路径的预期。
- DUT `cycle_count` 输出异常，需要优先修复，否则不能作为赛题 `CYCLES` 寄存器依据。

## 5. 里程碑状态

### M0：最小可仿真闭环

| 任务 | 状态 | 结果 |
| --- | --- | --- |
| 建立 RTL 目录结构 | 已实现 | `hardware/rtl`, `hardware/tb`, `hardware/sim` |
| 定义 package/参数 | 已实现 | `fa_pkg.sv` |
| 实现无 AXI 的核心计算 top | 已实现 | `fa_top.sv` |
| 写最小 self-checking testbench | 已实现 | `tb_flash_attention.sv` |
| VCS + Verdi 仿真 | 已实现 | `make clean && make` 通过，生成 FSDB |

### M1：算法核心

| 任务 | 状态 | 结果 |
| --- | --- | --- |
| QK MAC 阵列 | 已实现 | 组合 64 维 dot product |
| causal mask | 已实现 | `j > i` 屏蔽 |
| row max / online softmax | 已实现 | `m/l/acc` 更新 |
| exp LUT | 已实现 | 512-entry LUT + interpolation |
| PV accumulate | 已实现 | 串行 token loop，D 维向量累加 |
| reciprocal / normalize | 已实现 | NR reciprocal + Q8.8 输出 |
| 精度验证 | 已实现 | random hex: `MAE=0.001971`, `MaxAE=0.003906` |

### M2：IP 化接口

| 任务 | 状态 | 目标 |
| --- | --- | --- |
| AXI4-Lite 寄存器 | 未实现 | 实现官方 baseline register map |
| AXI4 Master DMA | 未实现 | burst 读 Q/K/V，burst 写 O |
| 地址/stride 配置 | 未实现 | 支持 `Q/K/V/O_BASE` 和 `STRIDE_BYTES` |
| 控制 FSM IP 化 | 部分实现 | 现有核心 FSM 需封装成 start/busy/done/error/irq + CSR |
| cycle counter | 部分实现 | 先修复 `cycle_count` 错误，再映射 CSR |
| bandwidth counter | 未实现 | 统计 `RD_BYTES/WR_BYTES` |

### M3：性能与综合

| 任务 | 状态 | 目标 |
| --- | --- | --- |
| 达成 `<300,000 cycles` | 未实现 | 当前 testbench 统计 `336,386 cycles` |
| 双缓冲 K/V tile | 未实现 | 重叠读取和计算 |
| K/V 片上复用 | 未实现 | 降低访存压力 |
| MAC 并行度优化 | 部分实现 | 当前 QK 组合 64 维并行，但整体控制仍串行 |
| Genus 综合脚本 | 未实现 | 输出面积/时序/功耗报告 |
| 面积优化 | 未实现 | 目标 `<= 2M gates` |

## 6. 当前主要风险与下一步

1. **cycle counter bug**：DUT `cycle_count` 报 1，必须修复，否则不能作为官方 `CYCLES` 寄存器。
2. **性能略超标**：testbench 统计 `336,386 cycles`，高于 `<300,000 cycles`，需要减少状态开销、并行化 P/V 累加或优化 tile/loop 调度。
3. **接口未 IP 化**：当前是数组端口 + 内部 `o_mem`，需要增加 AXI4-Lite CSR 和 AXI4 Master/DMA，或者至少先抽象出标准 memory request/writeback 接口。
4. **回归覆盖不足**：VCS 当前只跑 random hex。建议生成每个 case 的 hex 子目录，或让 TB 读取 named binary 文件并支持 `TEST=zeros/ones/...`。
5. **综合准备不足**：`$readmemh` ROM、unpacked array 端口、while loop/automatic 变量等需要经过 Genus 语法和综合可行性检查。
6. **无面积/时序证据**：还不能证明 `<=2M gates`、目标频率下时序收敛或功耗指标。
