# FlashAttention 软件实现与验证清单

检查日期：2026-05-28  
代码范围：`software/`  
主要入口：`software/run_verify.py`

## 1. 当前验证有效性分析

当前软件验证是“算法级 + 部分硬件对齐”的有效验证，已经能够证明以下内容：

- 浮点 SDPA golden model 已建立，可作为精度参考。
- Q8.8 输入量化路径已建立。
- tiled online softmax 路径已实现，满足“不显式存储完整 score/probability 矩阵”的算法方向。
- causal mask 已覆盖。
- 在 `N=256, d=64` 下，6 类测试向量、5 组 tile 参数全部通过赛题精度阈值。
- 已能导出二进制/hex 测试向量，为后续 RTL 仿真做准备。

本地复跑结果：

```text
运行命令：conda run -n flash-attn python software/run_verify.py
结果：ALL TESTS PASSED
测试规模：N=256, d=64, Q8.8, causal=True
tile 配置：Br/Bc = 1/64, 1/32, 4/64, 4/32, 8/32
测试向量：random, zeros, ones, incremental, extreme, small_values
最差 MAE：0.001312
最差 MaxAE：0.003880
赛题阈值：MAE <= 0.03, MaxAE <= 0.10
```

因此，从“FlashAttention 分块在线 softmax 算法是否正确、精度是否有余量”的角度看，当前验证是有效的，而且精度余量较大。

但它还不能直接证明硬件实现一定满足赛题要求，原因如下：

- `run_verify.py` 当前调用的是 `flash_attention_tiled_fixed()`，不是更接近 RTL 的 `flash_attention_hardware_model()`。
- `flash_attention_tiled_fixed()` 内部仍大量使用浮点 `np.exp`、浮点 `m/l/acc` 和浮点归一化，属于混合精度算法模型，不是完整整数数据通路模型。
- `tiled_model.py` 的 `acc_bits` 参数目前没有实际约束内部累加器饱和、截断和舍入行为。
- `flash_attention_tiled_fixed()` 的输出未在函数末尾量化回 Q8.8，而 `run_verify.py` 是拿量化后的浮点 golden output 和未最终量化的 tiled output 比较。
- `gen_test_vectors.py` 生成参考输出时使用原始浮点 `Q/K/V` 计算 golden，再把输出量化；RTL 实际读取的是 Q8.8 量化后的 `Q/K/V`，更严谨的 golden 应该基于量化后再反量化的输入计算。
- `hardware_model.py` 虽然提供了整数累加、Q0.16 softmax 权重、带宽和 cycle 估计，但没有纳入 `run_verify.py` 的主回归。
- 当前没有 RTL testbench，因此软件验证还没有和真实硬件模块闭环。
- 当前没有综合、面积、时序报告，无法证明 `< 300,000 cycles` 和 `<= 2M gates`。

对 `hardware_model.py` 做过一次 random case 抽查：

```text
配置：Br=1, Bc=64, N=256, d=64
random MAE：0.000138
random MaxAE：0.00390625
rd_bytes：16,809,984
wr_bytes：32,768
cycle_estimate：819,200
```

这个结果说明硬件对齐模型的精度也有潜力通过，但当前 cycle 估计高于赛题 `<300,000 cycles` 指标。该估计不是最终 RTL 延迟，只能说明后续硬件需要更强并行度、流水线和 K/V 复用，否则性能风险较大。

## 2. 软件实现清单

| 项目 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| Conda 环境定义 | 已实现 | `software/environment.yml` | 定义 `python=3.11` 和 `numpy` |
| 软件说明文档 | 已实现 | `software/README.md` | 说明结构、运行方法和指标 |
| Q8.8 浮点转定点 | 已实现 | `software/flash_attention/fixed_point.py` | `Q8_8.from_float()` |
| Q8.8 定点转浮点 | 已实现 | `software/flash_attention/fixed_point.py` | `Q8_8.to_float()` |
| Q8.8 乘法工具 | 已实现 | `software/flash_attention/fixed_point.py` | 有舍入和饱和 |
| Q8.8 矩阵乘工具 | 已实现 | `software/flash_attention/fixed_point.py` | 可用于小规模参考，但不是主验证路径 |
| dot-product 扩展累加接口 | 部分实现 | `software/flash_attention/fixed_point.py` | 有 `acc_bits` 入参，但当前实现最终仍裁回 int16 |
| 浮点 SDPA golden model | 已实现 | `software/flash_attention/golden_model.py` | 支持 scale 和 causal mask |
| causal mask | 已实现 | `software/flash_attention/golden_model.py`, `tiled_model.py`, `hardware_model.py` | 使用上三角 mask 或索引判断 |
| tiled online softmax 算法模型 | 已实现 | `software/flash_attention/tiled_model.py` | 支持 `Br/Bc`，不保存完整 `S/P` |
| Q8.8 输入量化 | 已实现 | `software/flash_attention/tiled_model.py` | `Q/K/V` 进入 tiled model 时会量化 |
| Q8.8 scale 量化 | 已实现 | `software/flash_attention/tiled_model.py` | `scale=1/sqrt(d)` 被转成 Q8.8 |
| 混合精度 softmax | 已实现 | `software/flash_attention/tiled_model.py` | 使用浮点 `exp/m/l/acc` |
| tiled model 最终 Q8.8 输出量化 | 未实现 | `software/flash_attention/tiled_model.py` | 当前返回浮点 `O_row`，建议增加可选量化输出 |
| 完整整数硬件对齐模型 | 部分实现 | `software/flash_attention/hardware_model.py` | 有整数 score、Q0.16 exp 权重、整数累加，但 exp/除法仍用软件近似辅助 |
| exp LUT 行为模型 | 部分实现 | `software/flash_attention/hardware_model.py` | 函数名是 LUT，但当前仍直接调用 `np.exp` 生成近似值 |
| reciprocal / normalize 硬件近似 | 部分实现 | `software/flash_attention/hardware_model.py` | 有 `_reciprocal_approx()`，但主路径归一化仍用除法 |
| 带宽统计 | 部分实现 | `software/flash_attention/hardware_model.py` | 统计 `rd_bytes/wr_bytes`，未进入主验证报告 |
| cycle 粗估 | 部分实现 | `software/flash_attention/hardware_model.py` | 有 `cycle_estimate`，但不是 RTL 周期精确模型 |
| 测试向量生成 | 已实现 | `software/flash_attention/test_vectors.py` | 覆盖 random/zeros/ones/incremental/extreme/small_values |
| binary 向量导出 | 已实现 | `software/gen_test_vectors.py`, `software/test_vectors/` | 每个 Q/K/V/O 文件 32768 bytes |
| hex 向量导出 | 已实现 | `software/gen_test_vectors.py`, `software/test_vectors/hex/` | 提供 Q/K/V/O_ref hex |
| 主验证脚本 | 已实现 | `software/run_verify.py` | 跑 5 组 tile 配置和 6 类向量 |
| MAE/MaxAE 统计 | 已实现 | `software/run_verify.py` | 对照赛题阈值判定 PASS/FAIL |
| 硬件模型纳入主回归 | 未实现 | `software/run_verify.py` | 建议增加 `--model tiled/hardware/both` |
| 基于量化输入的 golden 输出 | 未实现 | `software/gen_test_vectors.py`, `run_verify.py` | 建议 golden 使用 `Q8_8.to_float(Q8_8.from_float(x))` 后再计算 |
| pytest/CI 自动回归 | 未实现 | 软件目录 | 当前是脚本式验证，没有测试框架 |
| 误差报告保存到文件 | 未实现 | 软件目录 | 当前只打印到 stdout |
| per-row/per-token 误差分析 | 未实现 | 软件目录 | 当前只有全局 MAE/MaxAE |
| 饱和/舍入策略专项验证 | 部分实现 | 测试向量 | 有 extreme/small_values，但未覆盖接近 Q8.8 全范围的系统性边界 |
| 性能指标闭环 | 未实现 | 软件目录 | 还不能证明 `<300,000 cycles` |
| 面积指标闭环 | 未实现 | 软件目录 | 需要 RTL 综合 |

## 3. 建议补强顺序

1. 把 `flash_attention_hardware_model()` 加入 `run_verify.py` 主回归，至少输出精度、`rd_bytes/wr_bytes` 和 `cycle_estimate`。
2. 生成 RTL 参考输出时，先量化 `Q/K/V`，再用反量化后的输入计算 golden。
3. 给 tiled model 增加最终 Q8.8 量化输出模式，避免低估 RTL 输出误差。
4. 把 `hardware_model.py` 中的 exp 和 reciprocal 改成真正的 LUT/分段近似行为模型。
5. 增加 per-row 最大误差、mask 边界行、第 0 行/第 255 行专项检查。
6. 保存验证报告到 `reports/` 或 `software/results/`，方便后续和 RTL 回归对齐。
