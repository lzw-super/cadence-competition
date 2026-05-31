# 硬件 README 术语表

这个表按 `hardware/README.md` 里出现的词来解释。每条都尽量回答三个问题：它是什么、在本项目哪里、你读代码时该看什么。

| 术语 | 简单解释 | 在本项目里 |
| --- | --- | --- |
| IP | 可复用的硬件模块。这里就是一个 FlashAttention 加速器模块。 | 主入口是 `../rtl/fa_ip_top.sv`。 |
| RTL | Register Transfer Level，用寄存器和组合逻辑描述硬件行为的代码层级。 | `../rtl/*.sv` 都是 RTL。 |
| SystemVerilog | 写 RTL/testbench 的硬件描述语言。 | 文件扩展名是 `.sv`。 |
| Top / 顶层 | 最外层模块，负责把内部子模块连起来并暴露对外端口。 | `fa_ip_top.sv` 是 baseline 顶层。 |
| Module | SystemVerilog 的模块，类似硬件里的一个组件。 | 例如 `fa_core`、`fa_axi_master`。 |
| Port | 模块的输入输出信号。 | `clk`、`rst_n`、`irq`、AXI 信号都是端口。 |
| Signal | 硬件连线或寄存器信号。 | 例如 `start_pulse`、`core_done`。 |
| Clock / `clk` | 时钟，硬件状态通常在时钟边沿更新。 | 本项目 testbench 用 10 ns 周期。 |
| Reset / `rst_n` | 复位，让硬件回到初始状态。`rst_n` 里的 `n` 表示低电平有效。 | 大多数 RTL 模块都有 `rst_n`。 |
| FSM | Finite State Machine，有限状态机。用状态跳转控制流程。 | `fa_ctrl.sv`、`fa_core.sv`、`fa_buf_ctrl.sv` 都有 FSM。 |
| Datapath | 真正搬数据、算数据的路径。 | dot、exp、accumulate、normalize 属于 datapath。 |
| Control path | 决定什么时候开始、等待、跳转、完成的控制逻辑。 | `fa_ctrl.sv` 是主控制。 |
| AXI | AMBA AXI 总线协议，硬件模块间通信规则。 | 控制走 AXI4-Lite，数据走 AXI4 Master。 |
| AXI4-Lite | 简化 AXI，常用于读写寄存器。 | `fa_axi_lite_slave.sv`。 |
| AXI4 Master | 可以主动发起内存读写请求的 AXI 接口。 | `fa_axi_master.sv`。 |
| CSR | Control and Status Register，控制/状态寄存器。 | `CTRL`、`STATUS`、`CFG` 等。 |
| Register map | 寄存器地址表。 | `fa_pkg.sv` 里 `REG_*` 定义。 |
| `CTRL` | 控制寄存器。 | bit0 `START`，bit1 `SOFT_RESET`，bit2 `IRQ_EN`。 |
| `STATUS` | 状态寄存器。 | bit0 `BUSY`，bit1 `DONE`，bit2 `ERROR`。 |
| `CFG` | 配置寄存器。 | bit0 是 `CAUSAL_EN`。 |
| W1C | Write 1 to Clear，写 1 清除某个状态位。 | 对 `STATUS.DONE` 写 1 会清 done。 |
| DMA | Direct Memory Access，硬件自己读写内存搬数据。 | `fa_buf_ctrl` 发命令，`fa_axi_master` 执行。 |
| IRQ | Interrupt Request，中断请求信号。 | `fa_ip_top` 的 `irq` 输出。 |
| Buffer | 片上临时存储。 | Q buffer、K/V resident buffer、O buffer。 |
| SRAM | 片上存储器，常用于硬件内部缓存。 | 当前 RTL 用数组建模 K/V buffer。 |
| Resident buffer | 数据读进来后常驻片上，后面重复使用。 | 当前 K/V 在任务开始时完整加载一次。 |
| Tile | 把大矩阵分块处理的一块。 | 当前 RTL 参数 `BR=1`、`BC=64`。 |
| Q8.8 | 16-bit 有符号定点格式，8 位整数含符号、8 位小数。 | 输入/输出都是 Q8.8。 |
| LSB | Least Significant Bit，最低有效位。Q8.8 里 1 LSB = `1/256`。 | RTL 误差表里的 `MaxAE LSB`。 |
| Dot product | 点积。FlashAttention 里用于计算 Q 和 K 的相似度。 | `fa_qk_dot.sv`。 |
| Accumulator | 累加器，用更宽位宽保存中间和，避免溢出。 | dot、softmax sum、O accumulate 都有。 |
| Scale | 缩放因子。SDPA 里是 `1/sqrt(d)`。 | `SCALE` 默认 Q8.8 值 `32`。 |
| Causal mask | 自回归 mask，让第 i 行不能看未来 token。 | `fa_core.sv` 中 `j > i` 时屏蔽。 |
| Online softmax | 一边遍历 tile 一边维护 `m/l/acc`，不保存完整分数矩阵。 | `fa_core.sv` 主算法。 |
| `m/l/acc` | online softmax 的行最大值、归一化分母、输出累加器。 | `m_int_q`、`l_acc_q`、`o_acc_q`。 |
| LUT | Look-Up Table，查找表。用表近似复杂函数。 | `fa_exp_lut.sv` / `fa_exp_lut.hex`。 |
| Interpolation | 插值。查表点之间用近似计算补齐。 | exp LUT 使用插值提升精度。 |
| Newton-Raphson | 一种迭代求倒数/根的数值方法。 | `fa_reciprocal.sv` 用来近似 `1/l`。 |
| Normalize | 归一化。这里指 `O = acc / l` 后输出 Q8.8。 | `fa_core.sv` 写回前完成。 |
| Cycle | 时钟周期。硬件 latency 常用周期数描述。 | `CYCLES=228742`。 |
| Bandwidth | 数据搬运量或搬运速度。 | `RD_BYTES` / `WR_BYTES` 统计搬运字节。 |
| Testbench / TB | 测试平台，用来驱动 DUT 并检查结果。 | `../tb/*.sv`。 |
| DUT | Design Under Test，被测试的设计。 | 在 TB 里通常是 `fa_ip_top dut`。 |
| Self-checking | 测试自己判断 PASS/FAIL，不靠人工看波形。 | `tb_fa_ip_top.sv` 会比较 O 与 golden。 |
| Golden | 参考答案。 | 软件生成的 `O_ref.hex`。 |
| Hex vector | 十六进制测试向量文件。 | `../../software/test_vectors/hex/<case>/*.hex`。 |
| VCS | Synopsys Verilog/SystemVerilog 仿真器。 | `../sim/Makefile` 调用 `vcs`。 |
| Verdi | 波形/调试工具。 | `make view` 预留给 Verdi。 |
| FSDB | Verdi 常用波形文件格式。 | 当前 IP/IRQ TB 尚未实际 dump FSDB。 |
| Synthesis / 综合 | 把 RTL 转成门级电路的过程。 | 尚未建立 `hardware/syn`。 |
| SDC | 时钟、IO、时序约束文件。 | 当前未完成。 |
| Timing | 时序，检查电路在目标时钟下是否来得及。 | 当前未闭环。 |
| Area | 面积，综合后门数/单元面积等指标。 | 当前未闭环。 |
| Power | 功耗。 | 当前未闭环。 |
| Legacy | 旧路径或旧版本。 | `fa_top.sv` / `tb_flash_attention.sv` 不是当前 baseline 主入口。 |
