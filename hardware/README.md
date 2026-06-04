# FlashAttention Hardware Baseline

`hardware/` 保存 FlashAttention baseline 的 SystemVerilog RTL、testbench 和 VCS/Verdi 仿真入口。当前交付主入口是 `rtl/fa_ip_top.sv`，对外暴露 AXI4-Lite 控制接口、AXI4 Master 数据搬运接口和 `irq`。

如果你刚开始学硬件，建议先看 [explain/README.md](explain/README.md)。它专门解释 AXI、CSR、DMA、IRQ、testbench、VCS/Verdi 等本文件会用到的术语。

## 当前实现

| 项目 | 实现 |
| --- | --- |
| 固定规模 | `N=256`, `D=64` |
| 数据格式 | signed `Q8.8` 输入/输出，16 bit |
| 内部位宽 | dot product `DOT_W=40`，softmax accumulator 使用更宽整数路径 |
| Tile | `BR=1`, `BC=64` |
| Mask | `causal_en` 控制的 causal mask |
| Softmax | 在线维护 `m/l/acc`，不保存完整 `256 x 256` score/probability 矩阵 |
| Exp | `fa_exp_lut.sv`，512-entry LUT + 插值，hex 与 Python LUT 一致 |
| Normalize | `fa_reciprocal.sv`，Newton-Raphson reciprocal |
| 片上缓存 | 每次任务 resident 加载完整 K/V，各行 Q 单独加载，O 逐行写回 |
| 控制接口 | AXI4-Lite 32-bit addr/data CSR |
| 数据接口 | AXI4 Master，32-bit data，INCR burst |

## 目录结构

```text
hardware/
├── rtl/
│   ├── fa_pkg.sv              # 全局参数、Q8.8、寄存器偏移、AXI 参数
│   ├── fa_ip_top.sv           # baseline IP 顶层
│   ├── fa_axi_lite_slave.sv   # AXI4-Lite CSR
│   ├── fa_axi_master.sv       # AXI4 Master DMA read/write
│   ├── fa_buf_ctrl.sv         # Q/K/V/O buffer 与 DMA 编排
│   ├── fa_ctrl.sv             # 顶层任务 FSM、row loop、cycle counter
│   ├── fa_core.sv             # 单行 FlashAttention compute core
│   ├── fa_qk_dot.sv           # QK dot-product + scale
│   ├── fa_exp_lut.sv          # exp LUT
│   ├── fa_exp_lut.hex         # RTL 侧 LUT 数据
│   ├── fa_reciprocal.sv       # reciprocal / normalize
│   └── fa_top.sv              # legacy local-core 顶层，非 baseline 主入口
├── tb/
│   ├── axi_mem_model.sv       # 仿真 AXI memory model
│   ├── tb_fa_ip_top.sv        # 端到端 IP 自检 TB
│   ├── tb_fa_axi_lite.sv      # AXI4-Lite CSR 单测
│   ├── tb_fa_dma.sv           # DMA read 单测
│   ├── tb_fa_dma_write.sv     # DMA write 单测
│   ├── tb_fa_irq.sv           # IRQ/W1C/back-to-back directed TB
│   └── tb_flash_attention.sv  # legacy local-core TB
├── explain/                    # 面向硬件初学者的术语解释
└── sim/
    ├── Makefile
    ├── filelist_fa_ip_top.f
    ├── filelist_axi_test.f
    ├── filelist_fa_dma.f
    ├── filelist_fa_dma_read.f
    ├── filelist_fa_irq.f
    └── filelist_flashattention.f
```

## 数据流

一次 `START` 任务的主流程：

```text
AXI-Lite 配置 CSR
  -> LOAD_KV: DMA 读完整 K/V 到 resident buffer
  -> 对 row = 0..255:
       LOAD_Q: DMA 读当前 Q row
       CORE:   fa_core 遍历 K/V tile，执行 causal mask + online softmax + PV accumulate
       STORE_O: DMA 写回当前 O row
  -> DONE: STATUS.done 置位，可选 irq
```

当前实现选择简单可靠的 resident K/V buffer：`fa_buf_ctrl` 在任务开始时将 K/V 各 `N*D` 个 Q8.8 元素读入片上数组，`fa_core` 之后按绝对 row index 读取。它满足 baseline 功能与仿真目标，但不是最终面积最优结构。

## 寄存器映射

寄存器偏移定义在 `rtl/fa_pkg.sv`。

| Offset | 名称 | 方向 | 说明 |
| --- | --- | --- | --- |
| `0x00` | `CTRL` | R/W | bit0 `START` 写 1 产生启动脉冲；bit1 `SOFT_RESET` 当前为 CSR 保存位；bit2 `IRQ_EN` |
| `0x04` | `STATUS` | R/W1C | bit0 `BUSY`；bit1 `DONE`，写 1 清除；bit2 `ERROR` |
| `0x08` | `CFG` | R/W | bit0 `CAUSAL_EN` |
| `0x14` | `Q_BASE_L` | R/W | Q 基地址低 32 bit |
| `0x18` | `Q_BASE_H` | R/W | Q 基地址高 32 bit |
| `0x1C` | `K_BASE_L` | R/W | K 基地址低 32 bit |
| `0x20` | `K_BASE_H` | R/W | K 基地址高 32 bit |
| `0x24` | `V_BASE_L` | R/W | V 基地址低 32 bit |
| `0x28` | `V_BASE_H` | R/W | V 基地址高 32 bit |
| `0x2C` | `O_BASE_L` | R/W | O 基地址低 32 bit |
| `0x30` | `O_BASE_H` | R/W | O 基地址高 32 bit |
| `0x34` | `STRIDE_BYTES` | R/W | 行 stride，默认 `D*2=128` bytes |
| `0x38` | `NEG_LARGE` | R/W | causal mask 的负大值，默认 `Q8_8_MIN` |
| `0x3C` | `SCALE` | R/W | 默认 `1/sqrt(64)`，Q8.8 值 `32` |
| `0x40` | `CYCLES` | R | 本次任务周期数 |
| `0x44` | `RD_BYTES` | R | 本次任务 DMA 读字节数 |
| `0x48` | `WR_BYTES` | R | 本次任务 DMA 写字节数 |

## 仿真命令

从 `hardware/sim` 执行：

```bash
make                 # 默认: make ip TEST=random
make ip TEST=random
make ip TEST=zeros
make ip TEST=ones
make ip TEST=incremental
make ip TEST=extreme
make ip TEST=small_values
make regression
```

单元/控制路径测试：

```bash
make axi_lite        # AXI4-Lite CSR
make dma_write       # AXI4 Master write
make dma_read        # AXI4 Master read
make irq             # IRQ_EN、W1C、back-to-back task
```

可选参数：

```bash
make ip TEST=extreme VEC_DIR=../../software/test_vectors/hex
```

`TEST` 从 `software/test_vectors/hex/<case>/Q.hex`、`K.hex`、`V.hex` 和 `O_ref.hex` 读取向量。重新生成向量时先运行：

```bash
cd ../../software
make vectors
```

## 当前验证结果

最近记录见 `../ref/hardware-validation.md`。本轮硬件验证覆盖：

| 项目 | 命令 | 结果 |
| --- | --- | --- |
| AXI4-Lite CSR | `make axi_lite` | `23 PASS, 0 FAIL` |
| DMA write | `make dma_write` | `36 PASS, 0 FAIL` |
| DMA read | `make dma_read` | `55 PASS, 0 FAIL` |
| IRQ/W1C/back-to-back | `make irq` | `9 PASS, 0 FAIL` |
| 全量回归 | `make regression` | 10/10 PASS |

六类端到端 IP case 均通过：

| Case | Cycle count | RD_BYTES | WR_BYTES | MAE LSB | MaxAE LSB |
| --- | ---: | ---: | ---: | ---: | ---: |
| `random` | 242,310 | 21,004,288 | 32,768 | 0.504517 | 1 |
| `zeros` | 242,310 | 21,004,288 | 32,768 | 0.000000 | 0 |
| `ones` | 242,310 | 21,004,288 | 32,768 | 0.964844 | 1 |
| `incremental` | 242,310 | 21,004,288 | 32,768 | 0.585938 | 1 |
| `extreme` | 242,310 | 21,004,288 | 32,768 | 0.504211 | 1 |
| `small_values` | 242,310 | 21,004,288 | 32,768 | 0.556274 | 1 |

`1 LSB = 1/256 = 0.00390625`，因此当前 RTL 端到端 `MaxAE <= 1 LSB` 低于赛题 `MaxAE <= 0.10`。`242,310 cycles` 低于 baseline 目标 `<300,000 cycles`。

## 本地 DC 预综合结果

赛题 baseline 官方口径要求 Cadence Genus 物理综合报告。当前本机没有 Genus 环境，因此综合闭环分两步处理：

1. 先用本地 Synopsys Design Compiler `O-2018.06-SP1` + Nangate45 / FreePDK45 (`/home/synopsys/syn/nangate45/db/nangate.db`) 做可综合性预检。当前这一步已完成 `SYN_SMALL_KV` 降规模 mapped compile。
2. 有 Cadence 环境后，再迁移到 Genus 物理综合流，生成最终提交所需的面积、时序、功耗报告。

本地 DC 预检目标是确认 `fa_ip_top` 及其 RTL 子模块可以 `analyze/elaborate/link/compile`，并提前暴露不可综合语法、未解析模块、未约束路径、过长组合路径和 inferred memory 风险。DC/Nangate45 报告只能作为工程参考，不能替代官方 Genus 报告，也不能直接声明满足 `<= 2M gates`。

当前综合入口：

```bash
cd hardware/syn
make elab         # analyze/elaborate/link/check_design
make compile      # SYN_SMALL_KV mapped compile
make compile_full # full K/V 配置，当前本机未完成
```

已生成 `reports/nangate45/fa_ip_top.{check,area,timing,power,qor}.rpt`、`outputs/nangate45/fa_ip_top_mapped.v` 和 `outputs/nangate45/fa_ip_top.ddc`。2026-06-03 fresh `make compile` 无 fatal error、无 unresolved module/black box，mapped netlist 中已出现 Nangate 标准单元；10 ns setup 已 MET，QoR 报告显示 critical path slack `0.02 ns`、TNS `0.00 ns`、cell area `458,344.602`、Levels of Logic `121`、Macro Count `0`。该结果仍是 DC/Nangate45 预检口径，不代表 full K/V SRAM/ROM macro 或官方 Genus 闭环。详细结果和实现清单见 `../ref/local_dc_synthesis_plan.md` 与 `../ref/hardware-validation.md`。

## 已知限制

- `hardware/syn` 已建立，但默认 `make compile` 使用 `SYN_SMALL_KV` 降规模配置，不是完整 `N=256` resident K/V 功能等价网表。
- 10 ns DC/Nangate45 setup 已 MET，但 hold/CTS、SRAM/ROM macro 和官方 Genus 物理综合仍未闭环，不能声明最终目标频率闭合。
- 尚无 Cadence Genus 官方面积/时序/功耗报告，不能声明官方 `<=2M gates`。
- `CTRL.SOFT_RESET` 目前作为 CSR 位保存，未联动为全局内部软复位。
- `fa_exp_lut.sv` 和 `fa_reciprocal.sv` 中的 `$readmemh` initial block 会被 DC 忽略，后续正式综合应改成综合友好的 ROM/LUT 建模或 macro/init flow。
- `fa_axi_master.sv` 当前有 DC latch warning，需要在后续 lint/综合清理中处理。
- `make view` 入口存在，但当前已验证的 IP/IRQ testbench 没有实际 `$fsdbDumpfile/$fsdbDumpvars` 调用；需要波形时应先补受 plusarg 控制的 FSDB dump。
- `fa_top.sv` / `tb_flash_attention.sv` 是 legacy local-core 路径；当前 baseline 主入口是 `fa_ip_top.sv`。
- K/V resident buffer 简化了控制和验证，但 full 配置 K/V 各 `262,144 bit` 不应映射成标准单元；后续应使用 SRAM/register-file macro，或改 tile/ping-pong buffer 和 DMA/compute overlap。
