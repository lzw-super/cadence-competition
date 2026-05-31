# AXI / CSR / DMA / IRQ 是什么

这一页解释硬件 README 里最容易卡住的四个词。先别急着背定义，先看一次完整任务怎么跑：

```text
1. CPU 通过 AXI4-Lite 写 CSR:
   Q_BASE/K_BASE/V_BASE/O_BASE/STRIDE/SCALE/CFG

2. CPU 写 CTRL.START = 1:
   加速器开始一次 FlashAttention 任务

3. 控制 FSM 指挥 DMA:
   读 K/V -> 读每一行 Q -> 写每一行 O

4. Core 计算:
   QK dot -> scale/mask -> online softmax -> PV -> normalize

5. 任务结束:
   STATUS.DONE = 1，若 CTRL.IRQ_EN = 1，则 irq 拉高
```

## AXI 是什么

AXI 是一种硬件模块之间通信的总线协议。你可以把它理解成硬件世界里的“标准插头和对话规则”：谁发地址、谁给数据、什么时候算一次传输成功，都有固定信号约定。

本项目里出现两类 AXI：

| 名称 | 用途 | 本项目文件 |
| --- | --- | --- |
| AXI4-Lite | CPU 访问少量控制/状态寄存器 | `../rtl/fa_axi_lite_slave.sv` |
| AXI4 Master | 加速器主动读写外部内存里的矩阵数据 | `../rtl/fa_axi_master.sv` |

## AXI4-Lite 是什么

AXI4-Lite 是简化版 AXI，适合读写少量寄存器。它通常不是用来搬大块矩阵数据的。

在本项目中，CPU 通过 AXI4-Lite 做这些事：

- 写 `Q_BASE_L/H`：告诉硬件 Q 矩阵在内存哪里。
- 写 `K_BASE_L/H`、`V_BASE_L/H`、`O_BASE_L/H`：配置其他矩阵地址。
- 写 `STRIDE_BYTES`：告诉硬件一行数据多少字节。
- 写 `SCALE` 和 `CFG.CAUSAL_EN`：配置算法参数。
- 写 `CTRL.START`：启动计算。
- 读 `STATUS`：看硬件是否 busy/done/error。
- 读 `CYCLES`、`RD_BYTES`、`WR_BYTES`：看这次任务的性能统计。

## AXI4 Master 是什么

Master 表示“主动发起请求的一方”。在 AXI4 Master 数据接口上，加速器不是等 CPU 喂数据，而是自己发出读写请求：

```text
读 Q/K/V:
  加速器 -> 外部内存: 我要从这个地址开始读这么多字节
  外部内存 -> 加速器: 返回数据

写 O:
  加速器 -> 外部内存: 我要把这些输出数据写到这个地址
  外部内存 -> 加速器: 写入完成
```

本项目的 `fa_axi_master.sv` 使用 32-bit 数据总线，所以每个 beat 搬 4 bytes，也就是两个 Q8.8 元素。

## CSR 是什么

CSR 是 Control and Status Register，控制与状态寄存器。它是一组 CPU 能读写的小寄存器，用来控制硬件和查看状态。

本项目 CSR 的例子：

| 寄存器 | CPU 做什么 | 硬件看到什么 |
| --- | --- | --- |
| `CTRL` | 写 `START=1` | 产生一个启动脉冲 |
| `STATUS` | 读 `BUSY/DONE/ERROR` | 返回当前任务状态 |
| `CFG` | 写 `CAUSAL_EN=1` | core 开启 causal mask |
| `Q_BASE_L/H` | 写 Q 的内存地址 | DMA 从这个地址读 Q |
| `CYCLES` | 读周期数 | 返回本次任务 latency |

CSR 的地址表就叫 register map。比如 `REG_CTRL = 0x00`，意思是 CPU 访问偏移 `0x00` 时就是访问 `CTRL`。

## DMA 是什么

DMA 是 Direct Memory Access，意思是硬件模块直接访问内存搬数据，不需要 CPU 逐字节复制。

如果没有 DMA，CPU 可能要这样忙活：

```text
for 每个 Q/K/V 元素:
    CPU 读内存
    CPU 写给加速器
```

有 DMA 后，CPU 只需要告诉硬件矩阵基地址：

```text
CPU: Q 在 0x10000，K 在 0x20000，V 在 0x30000，O 写到 0x40000
硬件: 好，我自己去读 Q/K/V，算完自己写 O
```

本项目里 DMA 的控制流程由 `fa_buf_ctrl.sv` 发命令，实际 AXI 读写由 `fa_axi_master.sv` 执行。

## IRQ 是什么

IRQ 是 interrupt request，中断请求。它是一根通知 CPU 的信号线。

本项目支持两种完成检测方式：

| 方式 | 怎么做 | 特点 |
| --- | --- | --- |
| 轮询 | CPU 不停读 `STATUS.DONE` | 简单，但 CPU 要一直查 |
| 中断 | CPU 设置 `CTRL.IRQ_EN=1`，完成后等 `irq` | CPU 可以先做别的事 |

当前实现中，任务 done 且 `IRQ_EN=1` 时，`irq` 拉高；CPU 对 `STATUS.DONE` 写 1 清除后，`irq` 也会清掉。

## ready/valid 是什么

AXI 里常见 `valid` 和 `ready`。它们是一种握手：

```text
valid = 1: 我这边有有效请求或数据
ready = 1: 我这边准备好接收
valid && ready: 这一拍传输成功
```

这个规则很重要，因为硬件两边速度可能不同。ready/valid 让发送方和接收方可以互相等待，不会把数据弄丢。

## burst 是什么

burst 是一次发地址后连续传很多拍数据。搬矩阵时，连续读写比一个元素发一次地址更高效。

本项目里 Q/K/V/O 都按行优先存放，DMA 可以用 INCR burst 连续搬数据。`RD_BYTES` 和 `WR_BYTES` 就是在统计这些搬运量。
