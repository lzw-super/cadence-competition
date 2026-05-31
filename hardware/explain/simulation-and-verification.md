# 仿真与验证术语

硬件代码不像 Python 一样直接运行一次函数就得到结果。RTL 要放进 testbench 里，由仿真器模拟时钟、复位、总线握手和每一拍状态变化。

## 仿真是什么

仿真是在软件里“跑硬件”。例如 `make ip TEST=random` 会：

1. 用 VCS 编译 RTL 和 testbench。
2. testbench 产生时钟和复位。
3. testbench 把 Q/K/V 测试向量放进 AXI memory model。
4. testbench 通过 AXI4-Lite 写 CSR，启动 `fa_ip_top`。
5. RTL 自己 DMA 读数据、计算、写回 O。
6. testbench 把 O 和软件 golden 的 `O_ref.hex` 比较。
7. 打印 PASS/FAIL、周期数和误差。

## Testbench 是什么

Testbench 是测试 RTL 的外围环境。它不是最终芯片的一部分，只在仿真里存在。

本项目里的主要 testbench：

| 文件 | 验证内容 |
| --- | --- |
| `../tb/tb_fa_ip_top.sv` | 端到端集成测试：CSR 配置、DMA、core、O 对比 |
| `../tb/tb_fa_axi_lite.sv` | AXI4-Lite CSR 单元测试 |
| `../tb/tb_fa_dma.sv` | DMA read 单元测试 |
| `../tb/tb_fa_dma_write.sv` | DMA write 单元测试 |
| `../tb/tb_fa_irq.sv` | IRQ、W1C、连续任务 directed test |

## Self-checking 是什么

Self-checking 表示 testbench 会自己判断正确与否。它不只是把波形跑出来给人看，而是会在日志中打印：

```text
[PASS] All integration tests passed
```

或在出错时打印 `[FAIL]`。这对回归测试很重要，因为 `make regression` 可以自动跑很多 case。

## Golden 是什么

Golden 是参考正确结果。本项目中，软件侧生成 Q/K/V 输入和 O 参考输出：

```text
software/test_vectors/hex/<case>/
  Q.hex
  K.hex
  V.hex
  O_ref.hex
```

RTL 仿真读 Q/K/V，算出 O，再和 `O_ref.hex` 比较。

## Regression 是什么

Regression 是“批量回归测试”。它会把关键测试串起来跑，防止改了一个模块后另一个模块坏掉。

本项目硬件回归命令：

```bash
cd hardware/sim
make regression
```

当前覆盖：

- `make axi_lite`
- `make dma_write`
- `make dma_read`
- `make irq`
- `make ip TEST=random`
- `make ip TEST=zeros`
- `make ip TEST=ones`
- `make ip TEST=incremental`
- `make ip TEST=extreme`
- `make ip TEST=small_values`

## VCS / Verdi / FSDB

| 术语 | 解释 |
| --- | --- |
| VCS | Synopsys 的 RTL 仿真器，用来编译并运行 SystemVerilog。 |
| Verdi | 波形和调试工具，用来查看信号随时间变化。 |
| FSDB | Verdi 常用的波形文件格式。 |

`hardware/sim/Makefile` 里预留了 `make view`，但当前已验证的 IP/IRQ testbench 没有实际写 `$fsdbDumpfile/$fsdbDumpvars`，所以波形入口还不是完整闭环。

## PASS 不等于综合通过

RTL 仿真 PASS 说明功能在仿真环境里对了，但还不能说明：

- 面积一定小于 `2M gates`
- 目标频率一定能跑到
- 时序一定收敛
- 功耗一定满足要求

这些需要综合和时序分析，也就是 `hardware/README.md` 里说的 P2 交付：

- `hardware/syn`
- SDC 约束
- Genus 综合脚本
- 面积/时序/功耗报告
