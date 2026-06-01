# 赛题二：基于大模型推理的 FlashAttention 高性能硬件加速器 IP 设计赛题总结

抓取日期：2026-05-28  
页面发布时间：2026-02-23  
来源：全国大学生集成电路创新创业大赛企业杯赛题页面  
原始链接：https://cpipc.acge.org.cn//cw/detail/10/2c9080199c3b13fa019c891b72e00658

## 1. 赛题定位

该赛题由 Cadence 发布，面向大模型推理中的注意力计算加速。参赛队需要设计一个可综合的 FlashAttention 硬件加速器 IP，在给定输入规模和精度约束下完成 Scaled Dot-Product Attention（SDPA）的前向推理计算，并在性能、面积和精度之间取得较优平衡。

赛题的背景是 Transformer / LLM 中注意力计算的访存压力很大。传统实现通常会显式生成完整的注意力分数矩阵 `S = QK^T` 和概率矩阵 `P = softmax(S)`，导致片上/片外存储和带宽需求快速增长。FlashAttention 的核心思想是分块计算并使用在线 softmax，将中间矩阵流式化处理，避免存储完整 `S` / `P`，从而降低存储占用并提升硬件友好性。

核心计算目标：

```text
O = softmax((QK^T / sqrt(d)) + M) V
```

其中：

- `Q, K, V`：输入矩阵，来自大模型推理中的 query、key、value。
- `d`：head dimension，本赛题典型配置为 `64`。
- `M`：mask 矩阵，赛题要求支持 causal mask。
- `O`：输出矩阵。

## 2. 官方硬性要求

### 2.1 功能要求

| 项目 | 要求 |
| --- | --- |
| 支持算法 | FlashAttention 前向推理 |
| 输入矩阵 | `Q, K, V` |
| 输出矩阵 | `O` |
| 序列长度 | `N = 256` |
| head dimension | `d = 64` |
| batch/head | 单 batch、单 head，`Q/K/V/O` 形状为 `[S, d]` |
| 数据精度 | 输入/输出为 16-bit signed fixed-point `Q8.8` |
| 中间精度 | dot-product 累加至少 32 bit，建议 40 bit 以上；softmax 路径允许更高位宽或分段缩放 |
| mask | 支持 causal mask |
| 核心约束 | 禁止显式存储完整 `N x N` 的 score / probability 矩阵；必须使用 online softmax；必须分块处理 K/V |
| 性能指标 | 单次 causal attention 完整计算延迟 `< 300,000 cycles` |
| 精度指标 | 与浮点 golden model 对比，平均绝对误差 `<= 0.03`，最大绝对误差 `<= 0.10` |
| 面积指标 | 综合面积 `<= 2M gates` |
| 带宽指标 | 给出 `RD_BYTES/WR_BYTES` 统计与 tile 缓存、复用等优化分析 |

### 2.2 接口要求

IP 需要提供标准寄存器配置接口、数据搬运接口和状态/中断机制。

寄存器接口按官方 baseline 表实现，`S=256`、`d=64` 为固定 baseline 配置。官方表中 `0x0C` 到 `0x10` 未列为必需寄存器，可作为保留或自定义扩展空间，但不应影响 baseline 评测。

| 地址偏移 | 名称 | 位宽 | 说明 |
| --- | --- | --- | --- |
| `0x00` | `CTRL` | 32 bit | bit0: `START` 写 1 启动；bit1: `SOFT_RESET`；bit2: `IRQ_EN` |
| `0x04` | `STATUS` | 32 bit | bit0: `BUSY`；bit1: `DONE`，写 1 清除；bit2: `ERROR` |
| `0x08` | `CFG` | 32 bit | bit0: `CAUSAL_EN`，baseline 必须支持；bit1: reserved |
| `0x14` | `Q_BASE_L` | 32 bit | Q 基地址低 32 bit |
| `0x18` | `Q_BASE_H` | 32 bit | Q 基地址高 32 bit |
| `0x1C` | `K_BASE_L` | 32 bit | K 基地址低 32 bit |
| `0x20` | `K_BASE_H` | 32 bit | K 基地址高 32 bit |
| `0x24` | `V_BASE_L` | 32 bit | V 基地址低 32 bit |
| `0x28` | `V_BASE_H` | 32 bit | V 基地址高 32 bit |
| `0x2C` | `O_BASE_L` | 32 bit | O 基地址低 32 bit |
| `0x30` | `O_BASE_H` | 32 bit | O 基地址高 32 bit |
| `0x34` | `STRIDE_BYTES` | 32 bit | 行 stride，默认 `d * 2` bytes |
| `0x38` | `NEG_LARGE` | 32 bit | `-inf` 近似值，Q8.8 |
| `0x3C` | `SCALE` | 32 bit | 缩放常数，默认 `1/sqrt(d)` |
| `0x40` | `CYCLES` | 32 bit | 本次执行周期数，只读 |

数据传输接口要求：

- 控制接口采用 AXI4-Lite：主机写寄存器并通过 `CTRL.START` 启动，读 `STATUS` 查询完成。
- 数据接口采用 AXI4 Master + DMA：加速器主动从内存读入 `Q/K/V`，计算完成后写回 `O`。
- 建议支持 burst 传输。
- `Q/K/V/O` 数据格式为 Q8.8，按行优先存储。

控制与状态要求：

- 主机写 `start` 后启动计算。
- 计算完成后置位 `done`。
- 支持中断或轮询方式通知完成。
- 支持错误状态上报。

### 2.3 验证与交付要求

官方页面要求提交完整设计与验证资料，建议交付包覆盖：

- RTL 设计源码。
- SystemVerilog + UVM 或 Python + cocotb 验证环境。
- AXI4-Lite 寄存器读写与启动/完成流程测试。
- 随机 `Q/K/V` 的端到端验证。
- Causal mask corner case，例如第 0 行只能关注第 0 个 token。
- Testbench、测试向量与仿真脚本。
- Python / C golden model，用于生成输入、参考输出和误差统计。
- Cadence 工具脚本和 SDC 约束文件。
- Genus 物理综合报告，覆盖面积、时序、功耗等指标。
- 设计文档、模块说明、寄存器说明、验证说明、性能分析和带宽统计报告。

页面的“提交要求”部分出现了与 PQC/Kyber/NTT 相关的内容，和 FlashAttention 赛题不完全一致，可能是网页模板或复制遗留。实际准备文档时，应优先围绕本赛题前文明确给出的 FlashAttention 功能、接口、精度、性能和面积约束组织交付物。

### 2.4 Bonus 加分方向

官方列出的可选项要求在 baseline 通过后，基于 baseline 新建独立项目/独立版本开发，单独验证、单独提交、单独评估。可选方向包括：

| 项目 | 加分项 | 主要内容 |
| --- | --- | --- |
| 1 | BF16/FP16 版本 | 在相同尺寸下实现 BF16 或 FP16 attention，硬件化 softmax/exp/倒数并给出误差与性能对比 |
| 2 | 多 head 支持 | 支持 `head = 4/8`，接口增加 head 维度与地址/stride 管理 |
| 3 | 更长序列 | 支持 `S = 512` 或可配置 `S`，仍保持不存储 `S x S` 中间矩阵 |
| 4 | Padding mask | 支持有效长度 `L <= S` 的 padding mask，对无效 token 置 `-inf` |
| 5 | 其他定点格式 | 在 Q8.8 之外支持 Q6.10/Q4.12 等格式，并给出误差与性能对比 |
| 6 | Dropout | 在 softmax 后加入 dropout，需要明确随机数产生方式与可复现种子 |
| 7 | 更低精度 | 参考 FlashAttention-3 的低精度策略，实现块量化/分块缩放并给出误差收益 |
| 8 | AXI4-Stream 接口 | 在 AXI4 Master + DMA 之外提供 AXI4-Stream 输入/输出接口，便于 IP 级联 |
| 9 | DMA/任务队列 | 支持多次 attention 连续执行，通过队列/链式配置减少主机交互 |

### 2.5 工具支持

官方页面说明 Cadence 为本次比赛提供专属云服务器，服务器预装赛事所需的 Cadence EDA 工具及对应工艺库。页面还提供云服务器申请表下载链接。

本仓库的综合验证口径：

- 官方交付口径保持不变：最终 baseline 仍需要 Cadence Genus 物理综合报告，覆盖 Fmax、面积、功耗等指标。
- 当前本机暂无 Genus 环境，先使用 `/home/synopsys/syn` 下已安装的 Synopsys Design Compiler `O-2018.06-SP1` 与 Nangate45 / FreePDK45 (`/home/synopsys/syn/nangate45/db/nangate.db`) 做 RTL 可综合性预检。
- DC/Nangate45 预综合报告只用于工程自查和定位 RTL 风险，不替代 Genus 官方报告，也不能直接作为 `<= 2M gates` 的比赛面积结论。
- 本地预综合计划、命令口径和实现清单见 `ref/local_dc_synthesis_plan.md`。

## 3. 推荐功能实现路径

### 3.1 先建立可验证的算法模型

第一步建议实现 Python golden model：

1. 生成 `N=256, d=64` 的 Q8.8 输入。
2. 使用浮点计算参考输出：
   `O = softmax(QK^T / sqrt(d) + causal_mask) V`。
3. 实现定点版 tiled online softmax，与未来硬件结构保持一致。
4. 输出平均绝对误差、最大绝对误差和逐行误差分布。

这样可以尽早确定定点位宽、指数近似、除法/倒数近似是否能满足 `MAE <= 0.03` 和 `MaxAE <= 0.10`。

### 3.2 采用分块 + 在线 softmax 数据流

不存完整 `S/P` 的推荐计算方式如下：

```text
for each query row block Qi:
    m = -inf
    l = 0
    acc = 0

    for each key/value block Kj, Vj:
        score = Qi * Kj^T * scale + causal_mask
        m_new = max(m, row_max(score))
        p = exp(score - m_new)
        alpha = exp(m - m_new)
        l_new = l * alpha + row_sum(p)
        acc_new = acc * alpha + p * Vj

        m = m_new
        l = l_new
        acc = acc_new

    Oi = acc / l
```

这一路径只需要保存每个 query 行或 query block 的 `m/l/acc` 状态，不需要存储完整注意力矩阵。对于本赛题 `d=64`，`scale = 1/8`，硬件上可以先用移位实现默认缩放，同时保留 `SCALE` 寄存器以兼容扩展。

### 3.3 建议的硬件模块划分

| 模块 | 职责 |
| --- | --- |
| Register File | 实现 `CTRL/STATUS/CFG/*_BASE_L/H/STRIDE_BYTES/NEG_LARGE/SCALE/CYCLES` 等寄存器 |
| Control FSM | 管理 start、reset、DMA 请求、分块循环、done/error 状态 |
| AXI/DMA Engine | 从外部内存 burst 读取 Q/K/V，写回 O |
| On-chip Buffer | 缓存当前 Q block、K block、V block，以及输出/中间状态 |
| QK Matmul Engine | 计算 `QK^T`，输出 score |
| Mask/Scale Unit | 执行 causal mask 和缩放 |
| Online Softmax Unit | 维护 `m/l`，完成 `exp`、求和和重标定 |
| PV Matmul / Acc Unit | 完成 `p * V` 并累加到 `acc` |
| Normalize/Writeback | 计算 `acc / l`，量化为 Q8.8 并写回 O |

### 3.4 推荐开发顺序

1. Python 浮点 golden model。
2. Python 定点 tiled online softmax model。
3. 单 query row 的 RTL 数据通路。
4. 支持 causal mask 的 score 计算与 online softmax。
5. 扩展到 query block / key block 双层循环。
6. 接入片上 SRAM buffer 和 AXI/DMA。
7. 增加寄存器接口、状态机和异常处理。
8. 跑随机向量、边界向量和误差统计。
9. 先用本地 DC + Nangate45 / FreePDK45 做可综合性预检，再在具备 Cadence 环境后用 Genus 物理综合报告闭环面积、时序和功耗。

## 4. 可优化方向

### 4.1 分块参数优化

核心可调参数是 query block 大小 `Br` 和 key/value block 大小 `Bc`。选择时需要平衡：

- 片上 SRAM 容量：需要同时容纳 `Q_block/K_block/V_block` 和 `acc/m/l`。
- MAC 阵列利用率：block 太小会降低矩阵乘利用率。
- softmax 流水效率：block 太大则 `exp/sum/rescale` 压力变高。
- AXI burst 效率：尽量让行数据连续搬运，减少碎片访问。

对 `N=256, d=64`，可以优先尝试 `Br=1/4/8`、`Bc=16/32/64` 的组合，用仿真统计 cycle、buffer 占用和误差。

### 4.2 定点位宽优化

输入是 Q8.8，但中间结果不宜只保留 16 bit：

- `Q*K` 乘法结果至少进入更高位宽累加器。
- `d=64` 的 dot product 需要预留累加增长位。
- score 经 scale 后再进入 softmax，可在此处做饱和和截断。
- `m/l/acc` 建议使用比输入更宽的内部格式，最后再量化回 Q8.8。

优化目标是找到满足误差指标的最小内部位宽，降低面积和功耗。

### 4.3 指数函数和倒数近似

softmax 是硬件实现重点。可选方案：

- LUT + 分段线性插值实现 `exp(x)`。
- base-2 近似：将 `exp(x)` 转换为 `2^(x/log(2))`，便于硬件实现。
- 对极小输入做截断，低于阈值直接置 0，减少无效计算。
- `1/l` 可用 LUT、Newton-Raphson 或分段近似，再与 `acc` 相乘。

优化重点是让近似误差不破坏最终 `O` 的误差指标，而不是单独追求 `exp` 的高精度。

### 4.4 流水线与并行度优化

建议将数据通路划分为可重叠阶段：

```text
DMA read -> QK matmul -> scale/mask -> online softmax -> PV accumulate -> normalize/writeback
```

可优化方法：

- 双缓冲 K/V block，使 DMA 读取与计算重叠。
- Q block 常驻片上，遍历所有 K/V block 后再换下一组 Q。
- 对 `d=64` 做 8、16 或 32 路并行 MAC，按面积预算选择展开度。
- 将 QK 与 PV 分阶段流水，避免 softmax 成为全局停顿点。
- 对 causal mask 跳过 `j > i` 的无效 score，减少后半矩阵计算。

### 4.5 访存优化

FlashAttention 的优势主要来自减少中间矩阵访存，硬件实现仍需控制 Q/K/V/O 的外部带宽：

- K/V block 可以被多个 Q row/block 复用。
- 输出 O 只在最终 normalize 后写回一次。
- 使用行优先连续 burst，提高 AXI 利用率。
- 对 buffer bank 做交错，减少 QK/PV 并行访问冲突。

### 4.6 验证优化

建议验证用例覆盖：

- 全零、常数、递增、随机、极值输入。
- causal mask 边界：第一行、最后一行、块边界行。
- baseline 固定 `S=256, d=64`；如果扩展可配置长度/维度，需要增加对应寄存器和回归用例。
- Q8.8 饱和、舍入、截断策略。
- 与 Python golden model 的逐元素误差统计。
- 性能计数器或仿真日志，用于证明 `<300,000 cycles`。

## 5. 风险点与建议

- 最大风险是 softmax 近似误差和定点截断累计误差，需要先用软件模型锁定位宽。
- 第二大风险是 cycle 指标，必须尽早建立 cycle model，避免 RTL 完成后才发现并行度不足。
- 不要显式写出 `256 x 256` 的 score/probability SRAM，否则会直接违背赛题核心约束。
- `STATUS.error` 建议至少覆盖非法参数、DMA 错误、busy 状态重复 start 等情况。
- 官方页面的 PQC 交付文字疑似不匹配本题，最终文档应以 FlashAttention 设计资料为主，同时保留完整工程脚本和报告。

## 6. 一页式实现蓝图

```text
Host
  |
  | register config: Q/K/V/O addr, seq_len, head_dim, scale, start
  v
FlashAttention IP
  |
  +-- Register File / Control FSM
  +-- AXI Master DMA
  +-- Q Buffer
  +-- Ping-pong K Buffer
  +-- Ping-pong V Buffer
  +-- QK MAC Array
  +-- Scale + Causal Mask
  +-- Online Softmax: row max m, row sum l, exp approximation
  +-- PV Accumulator
  +-- Normalize + Quantize
  |
  v
Output O in external memory
```

建议先以正确性闭环为第一目标，再逐步增加并行度和流水深度。只要保持 tiled online softmax 的数据流，后续优化基本都可以围绕 block size、MAC 展开度、buffer 复用、`exp/reciprocal` 近似和 DMA overlap 展开。
