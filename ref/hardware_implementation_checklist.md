# FlashAttention 硬件实现清单

检查日期：2026-05-28  
代码范围：`hardware/`  
当前结论：`hardware/` 目录存在，但没有 RTL、testbench、综合脚本或约束文件。硬件实现本体尚未开始；目前只有软件侧的硬件对齐模型和测试向量可作为后续硬件开发输入。

## 1. 硬件实现状态总览

| 模块/交付项 | 状态 | 当前证据 | 说明 |
| --- | --- | --- | --- |
| `hardware/` 目录 | 已创建 | `hardware/` | 目前为空目录 |
| 顶层 RTL 模块 | 未实现 | 无 `.v/.sv` 文件 | 需要定义 FlashAttention IP top |
| 参数定义文件 | 未实现 | 无 RTL 文件 | 需要固定/参数化 `S=256, d=64, Q8.8` |
| AXI4-Lite 控制接口 | 未实现 | 无 RTL 文件 | 需要实现寄存器读写 |
| `CTRL` 寄存器 | 未实现 | 无 RTL 文件 | `START/SOFT_RESET/IRQ_EN` |
| `STATUS` 寄存器 | 未实现 | 无 RTL 文件 | `BUSY/DONE/ERROR` |
| `CFG` 寄存器 | 未实现 | 无 RTL 文件 | baseline 至少支持 `CAUSAL_EN` |
| `Q/K/V/O_BASE_L/H` 地址寄存器 | 未实现 | 无 RTL 文件 | 64 bit 基地址 |
| `STRIDE_BYTES` 寄存器 | 未实现 | 无 RTL 文件 | 默认 `d * 2` bytes |
| `NEG_LARGE` 寄存器 | 未实现 | 无 RTL 文件 | Q8.8 的 `-inf` 近似 |
| `SCALE` 寄存器 | 未实现 | 无 RTL 文件 | 默认 `1/sqrt(64)=1/8` |
| `CYCLES` 计数器寄存器 | 未实现 | 无 RTL 文件 | 用于性能报告 |
| AXI4 Master / DMA 读写 | 未实现 | 无 RTL 文件 | 需要 burst 读取 Q/K/V，写回 O |
| Q buffer | 未实现 | 无 RTL 文件 | 需要缓存当前 query row/block |
| K buffer | 未实现 | 无 RTL 文件 | 建议 ping-pong 缓冲 |
| V buffer | 未实现 | 无 RTL 文件 | 建议 ping-pong 缓冲 |
| 输出/累加 buffer | 未实现 | 无 RTL 文件 | 需要保存 `acc/m/l` 或对应定点状态 |
| QK dot-product MAC 阵列 | 未实现 | 无 RTL 文件 | 需要支持 `d=64` 的内积 |
| scale 单元 | 未实现 | 无 RTL 文件 | baseline 可利用 `1/8` 移位优化 |
| causal mask 单元 | 未实现 | 无 RTL 文件 | 需要屏蔽 `j > i` |
| row max 单元 | 未实现 | 无 RTL 文件 | online softmax 所需 |
| exp 近似单元 | 未实现 | 无 RTL 文件 | 需要 LUT/分段近似/其他硬件方案 |
| online softmax `m/l` 更新 | 未实现 | 无 RTL 文件 | FlashAttention 核心 |
| `alpha = exp(m_old - m_new)` 重缩放 | 未实现 | 无 RTL 文件 | 跨 K/V tile 累计所需 |
| PV 乘加累加器 | 未实现 | 无 RTL 文件 | 需要计算 `p * V` |
| normalize / reciprocal 单元 | 未实现 | 无 RTL 文件 | 需要实现 `acc / l` |
| Q8.8 输出量化 | 未实现 | 无 RTL 文件 | 需要舍入、饱和并写回 |
| done/error/interrupt 流程 | 未实现 | 无 RTL 文件 | 需要和寄存器接口联动 |
| cycle 统计 | 未实现 | 无 RTL 文件 | 用于证明 `<300,000 cycles` |
| bandwidth 统计 | 未实现 | 无 RTL 文件 | 可选但赛题要求报告 `RD_BYTES/WR_BYTES` |
| SystemVerilog testbench | 未实现 | 无 testbench 文件 | 后续需要读入 software/test_vectors |
| AXI BFM / memory model | 未实现 | 无 testbench 文件 | 需要模拟外部存储 |
| RTL 与 golden 对比脚本 | 未实现 | 无脚本 | 可复用 `software/test_vectors/*.bin` |
| 仿真脚本 | 未实现 | 无 `sim/` 或 Makefile | 需要支持一键回归 |
| 综合脚本 | 未实现 | 无 `syn/` 或 `.tcl` | 需要 Cadence Genus 脚本 |
| SDC 约束 | 未实现 | 无 `.sdc` | 需要时钟、复位、IO 约束 |
| 面积报告 | 未实现 | 无报告 | 赛题要求 `<= 2M gates` |
| 时序报告 | 未实现 | 无报告 | 需要证明目标频率下可收敛 |
| 功耗报告 | 未实现 | 无报告 | 交付建议项 |
| 设计文档 | 部分实现 | `ref/flashattention_topic2_summary.md` | 已有赛题和实现路径总结，但不是 RTL 设计说明 |

## 2. 可复用的软件侧准备项

| 资产 | 状态 | 位置 | 可用于硬件开发的方式 |
| --- | --- | --- | --- |
| 浮点 golden model | 已实现 | `software/flash_attention/golden_model.py` | 生成参考输出 |
| tiled online softmax model | 已实现 | `software/flash_attention/tiled_model.py` | 指导硬件数据流 |
| 硬件对齐模型 | 部分实现 | `software/flash_attention/hardware_model.py` | 指导定点位宽、带宽和 cycle 粗估 |
| 二进制测试向量 | 已实现 | `software/test_vectors/*.bin` | RTL testbench 可直接加载 |
| hex 测试向量 | 已实现 | `software/test_vectors/hex/*.hex` | `$readmemh` 可直接加载 |
| 赛题需求总结 | 已实现 | `ref/flashattention_topic2_summary.md` | 作为需求基线 |
| 软件实现清单 | 已实现 | `ref/software_implementation_checklist.md` | 作为算法/验证基线 |

## 3. 建议硬件开发里程碑

### M0：最小可仿真闭环

| 任务 | 状态 | 目标 |
| --- | --- | --- |
| 建立 RTL 目录结构 | 未实现 | `hardware/rtl`, `hardware/tb`, `hardware/sim`, `hardware/syn` |
| 定义 package/参数 | 未实现 | `N=256, D=64, DATA_W=16, FRAC=8` |
| 实现无 AXI 的核心计算 top | 未实现 | 先用 SRAM/数组接口喂数据 |
| 写最小 testbench | 未实现 | 读 hex/bin，比较 O |

### M1：算法核心

| 任务 | 状态 | 目标 |
| --- | --- | --- |
| QK MAC 阵列 | 未实现 | 支持可配置并行度，例如 8/16/32 lane |
| causal mask | 未实现 | 正确处理 `j > i` |
| row max / online softmax | 未实现 | 不保存完整 `S/P` |
| PV accumulate | 未实现 | 保留足够内部位宽 |
| normalize / quantize | 未实现 | 输出 Q8.8 |

### M2：IP 化接口

| 任务 | 状态 | 目标 |
| --- | --- | --- |
| AXI4-Lite 寄存器 | 未实现 | 实现官方 baseline 寄存器表 |
| AXI4 Master DMA | 未实现 | burst 读 Q/K/V，burst 写 O |
| 控制 FSM | 未实现 | start/busy/done/error |
| cycle counter | 未实现 | 性能统计 |
| bandwidth counter | 未实现 | `RD_BYTES/WR_BYTES` 报告 |

### M3：性能与综合

| 任务 | 状态 | 目标 |
| --- | --- | --- |
| 双缓冲 K/V tile | 未实现 | 重叠 DMA 和计算 |
| 提高 MAC 并行度 | 未实现 | 目标总延迟 `<300,000 cycles` |
| exp/reciprocal 近似优化 | 未实现 | 满足误差阈值并降低面积 |
| Genus 综合脚本 | 未实现 | 输出面积/时序/功耗报告 |
| 面积优化 | 未实现 | 目标 `<= 2M gates` |

## 4. 当前主要风险

- 硬件目录为空，距离可提交 RTL 还有完整实现、仿真和综合工作。
- 软件 `hardware_model.py` 的 random 抽查 cycle estimate 为 `819,200`，高于赛题 `<300,000 cycles`，后续 RTL 必须通过并行化和流水线降低延迟。
- softmax 的 exp、rescale、reciprocal 是硬件难点，当前尚无真实 RTL 近似方案。
- 后续 testbench 应使用“量化输入后的 golden output”，否则可能出现软件参考和 RTL 输入语义不完全一致的问题。
