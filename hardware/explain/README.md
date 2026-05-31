# 硬件术语导览

这个目录给硬件初学者准备，用来解释 `hardware/README.md` 里出现的常见名词。这里不会假设你已经熟悉总线、寄存器或仿真；每个概念都会尽量落回本项目的具体文件和数据流。

建议阅读顺序：

1. [axi-csr-dma-irq.md](axi-csr-dma-irq.md)：先搞懂 AXI、CSR、DMA、IRQ 这条主控制链路。
2. [glossary.md](glossary.md)：查硬件 README 里的零散术语。
3. [simulation-and-verification.md](simulation-and-verification.md)：看 `make regression`、testbench、golden、VCS/Verdi 这些验证相关词。

## 一句话看懂这个硬件 IP

这个 FlashAttention IP 是一个“会自己去内存搬 Q/K/V、算完再把 O 写回去”的硬件模块。CPU 只负责通过寄存器告诉它地址和配置，然后写 `START` 启动，最后读 `DONE` 或等 `irq` 通知完成。

```text
Host CPU
  |
  | AXI4-Lite: 写寄存器、读状态
  v
CSR register file
  |
  v
Control FSM
  |
  | 发 DMA 命令
  v
AXI4 Master DMA <----> External memory: Q/K/V/O
  |
  v
On-chip buffers
  |
  v
FlashAttention core
  |
  v
O writeback + STATUS.done + optional irq
```

## 对照 `hardware/README.md` 的主线

当 README 说“AXI4-Lite 控制接口”时，它指的是 CPU 用很小的读写操作访问 CSR，例如写入 `Q_BASE_L`、`SCALE`、`CFG`，最后写 `CTRL.START`。

当 README 说“AXI4 Master 数据搬运接口”时，它指的是加速器自己成为总线请求方，主动从外部 memory 读 Q/K/V，计算完成后写 O。

当 README 说“DMA”时，它指的是硬件自动搬数据的机制。CPU 不需要一个元素一个元素复制矩阵，只需要配置基地址。

当 README 说“IRQ”时，它指的是加速器完成后拉高的一根通知线。CPU 可以轮询 `STATUS.DONE`，也可以开 `IRQ_EN` 后等中断。

当 README 说“CSR”或“寄存器映射”时，它指的是一张 CPU 可访问的小表，表里每个地址偏移对应一个控制/状态寄存器。

## 本目录不解决什么

这里主要解释概念和阅读路径，不替代 RTL 设计文档。如果你要确认某个信号真实如何连线，还是以这些文件为准：

- `../rtl/fa_ip_top.sv`
- `../rtl/fa_axi_lite_slave.sv`
- `../rtl/fa_axi_master.sv`
- `../rtl/fa_buf_ctrl.sv`
- `../rtl/fa_ctrl.sv`
- `../rtl/fa_core.sv`
