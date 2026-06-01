# FlashAttention Hardware Accelerator

本仓库实现赛题 baseline 版 FlashAttention 前向推理加速器，目标配置为
`N=256`、`d=64`、单 batch/单 head、输入输出 `Q8.8`、`causal=True`。
工程包含两条互相对齐的主线：

- `software/`：Python golden model、定点行为模型、测试向量生成和软件回归。
- `hardware/`：SystemVerilog RTL、AXI4-Lite/AXI4 Master IP 顶层、自检 testbench 和 VCS 仿真入口。

当前 baseline 主路径已经完成软件验证、硬件端到端仿真和本地 DC/Nangate45 预综合烟测。由于本机暂无 Cadence Genus 环境，DC/Nangate45 结果只作为工程参考，不替代比赛要求的 Genus 物理综合报告。

## 当前状态

| 方向 | 状态 | 说明 |
| --- | --- | --- |
| 软件 baseline | 已完成 | 浮点 golden、Q8.8 量化、tiled online softmax、hardware-aligned model、6 类测试向量、pytest 回归和 JSON 报告已具备。 |
| 硬件 baseline | 已完成主路径 | `fa_ip_top` 集成 AXI4-Lite CSR、AXI4 Master DMA、buffer controller、控制 FSM 和单行 FlashAttention core。 |
| 硬件仿真 | 已通过 | `make regression` 覆盖 AXI-Lite、DMA read/write、IRQ/W1C/back-to-back 和 6 类端到端向量，10/10 PASS。 |
| 性能/精度 | 仿真满足 baseline | 六类 RTL case 均为 `228,742 cycles`，`MaxAE <= 1 LSB`，低于赛题 `<300,000 cycles` 与 `MaxAE <= 0.10`。 |
| P2 交付 | 部分完成 | 已有 `hardware/syn`、SDC、DC/Nangate45 `SYN_SMALL_KV` 预综合报告和 mapped netlist/DDC；10 ns 时序未收敛，且尚无 Genus 官方面积/时序/功耗报告。 |

## 目录结构

```text
.
├── Makefile                         # 根目录软件目标转发
├── README.md                        # 本文件
├── hardware/
│   ├── README.md                    # RTL/IP、寄存器、仿真和验证说明
│   ├── explain/                     # 面向硬件初学者的术语解释
│   ├── rtl/                         # SystemVerilog RTL
│   ├── tb/                          # 自检 testbench 与 AXI memory model
│   └── sim/                         # VCS/Verdi Makefile 和 filelist
├── software/
│   ├── README.md                    # 软件模型、向量和验证说明
│   ├── flash_attention/             # golden/model 实现
│   ├── tests/                       # pytest 回归
│   ├── test_vectors/                # binary + hex RTL 向量
│   └── reports/                     # verification_report.json
└── ref/
    ├── flashattention_topic2_summary.md
    ├── hardware-validation.md
    ├── hardware_implementation_checklist.md
    ├── local_dc_synthesis_plan.md
    └── software_implementation_checklist.md
```

## 快速开始

先准备软件环境：

```bash
conda env create -f software/environment.yml
conda activate flash-attn
```

软件 baseline 验证：

```bash
make verify-software
make test-software
make vectors-software
make lut-check
```

也可以直接在 `software/` 下运行：

```bash
cd software
make all
```

硬件 VCS 仿真：

```bash
cd hardware/sim
make                 # 等价于 make ip TEST=random
make ip TEST=extreme # 单个端到端向量
make regression      # AXI/DMA/IRQ + 6 case IP 回归
```

可选硬件单测：

```bash
cd hardware/sim
make axi_lite
make dma_write
make dma_read
make irq
```

`TEST` 支持：

```text
random zeros ones incremental extreme small_values
```

## Baseline 规格

| 项目 | 当前实现 |
| --- | --- |
| 序列长度 | `N=256` |
| Head dimension | `d=64` |
| Batch/head | 单 batch、单 head |
| 数据格式 | 输入/输出 signed `Q8.8`，16 bit |
| Mask | causal mask |
| Scale | 默认 `1/sqrt(64)=1/8`，Q8.8 表示为 `32` |
| 硬件顶层 | `hardware/rtl/fa_ip_top.sv` |
| 控制接口 | AXI4-Lite CSR |
| 数据接口 | AXI4 Master DMA，32-bit data，INCR burst |
| 软件 golden | 量化输入后的浮点 SDPA，保证 RTL 对比公平 |

## 关键文档

- [software/README.md](software/README.md)：软件环境、模型、验证命令、报告字段和向量格式。
- [hardware/README.md](hardware/README.md)：RTL 架构、寄存器表、仿真入口、验证结果和已知限制。
- [hardware/explain/README.md](hardware/explain/README.md)：面向硬件初学者的 AXI、CSR、DMA、IRQ 等术语解释。
- [ref/hardware-validation.md](ref/hardware-validation.md)：最近一次硬件验证记录。
- [ref/local_dc_synthesis_plan.md](ref/local_dc_synthesis_plan.md)：本地 DC + Nangate45 / FreePDK45 预综合结果、命令口径、慢速原因和实现清单。
- [ref/software_implementation_checklist.md](ref/software_implementation_checklist.md)：软件 baseline 完成度清单。
- [ref/hardware_implementation_checklist.md](ref/hardware_implementation_checklist.md)：硬件实现清单。

## 注意事项

- 根目录 `Makefile` 目前只转发软件目标；硬件仿真请进入 `hardware/sim`。
- 当前交付主入口是 `fa_ip_top.sv`。`fa_top.sv` / `tb_flash_attention.sv` 是 legacy local-core 路径，不作为 baseline 主入口。
- 硬件功能/精度/周期结果来自 RTL 仿真；本地 DC/Nangate45 报告只证明可综合性和映射链路，不等价于官方 Genus 物理综合结论。
- 默认 `hardware/syn make compile` 使用 `SYN_SMALL_KV` 降规模配置，不是 full K/V 功能等价网表；最终参赛交付仍需要 Cadence Genus 物理综合报告。
