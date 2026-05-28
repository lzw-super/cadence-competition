# FlashAttention 软件实现与验证清单

检查日期：2026-05-28  
代码范围：`software/`  
主要入口：`software/run_verify.py`

## 1. 当前验证有效性分析

当前软件验证已从最初的“算法级 + 部分硬件对齐”升级为“算法级 + 硬件行为模型级”的验证。新版 `run_verify.py` 已经覆盖：

- 浮点 SDPA golden model。
- Q8.8 输入量化。
- 基于“量化后再反量化输入”的 golden 参考，语义更接近 RTL。
- tiled online softmax 混合精度模型。
- hardware-aligned model 主回归，包括 LUT exp、整数 score、整数累加、整数归一化输出。
- 6 类测试向量：`random/zeros/ones/incremental/extreme/small_values`。
- hardware model 的边界行分析：第 0 行、第 1 行、中间行、第 254 行、第 255 行。
- JSON 验证报告输出：`software/reports/verification_report.json`。
- hardware model 的 `cycle_estimate/rd_bytes/wr_bytes` 统计。

本地复跑结果：

```text
运行目录：software/
运行命令：conda run -n flash-attn python run_verify.py
结果：ALL TESTS PASSED
测试规模：N=256, d=64, Q8.8, causal=True
主回归 tile 配置：Br=1, Bc=64
测试向量：random, zeros, ones, incremental, extreme, small_values

tiled model 最差 MAE：0.000060
tiled model 最差 MaxAE：0.000996
hardware model 最差 MAE：0.002231
hardware model 最差 MaxAE：0.005636
hardware model cycle_estimate：819,200 cycles
hardware model rd_bytes：16,809,984
hardware model wr_bytes：32,768

赛题阈值：MAE <= 0.03, MaxAE <= 0.10
```

结论：

- 从精度角度看，当前软件验证非常有效，尤其 hardware model 最差误差仍远低于赛题阈值。
- 从 RTL 对齐角度看，当前验证比上一版明显更强，因为主回归已经包含 hardware model 和量化输入 golden。
- 从性能角度看，风险仍然存在：当前 cycle 粗估为 `819,200 cycles`，高于赛题 `<300,000 cycles`。这不是最终 RTL 延迟，但提示后续硬件需要更高 MAC 并行度、流水化和 K/V 复用。
- 从覆盖角度看，当前版本有一个回退：旧版 `run_verify.py` 会跑 5 组 tile 配置，现在主回归只跑 `Br=1, Bc=64`。建议后续恢复 tile sweep 或加命令行参数。
- 从 RTL 向量链路看，`run_verify.py` 已经使用量化输入 golden；但 `gen_test_vectors.py` 仍用原始浮点输入生成 `*_O.bin` 和 `O_ref.hex`，该链路还需要同步修正。

## 2. 软件实现清单

| 项目 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| Conda 环境定义 | 已实现 | `software/environment.yml` | 定义 `python=3.11` 和 `numpy` |
| 软件说明文档 | 部分实现 | `software/README.md` | 结构和基本用法仍可用，但未同步新版增强验证、JSON 报告和量化输入 golden |
| Q8.8 浮点转定点 | 已实现 | `software/flash_attention/fixed_point.py` | `Q8_8.from_float()` |
| Q8.8 定点转浮点 | 已实现 | `software/flash_attention/fixed_point.py` | `Q8_8.to_float()` |
| Q8.8 乘法工具 | 已实现 | `software/flash_attention/fixed_point.py` | 有舍入和饱和 |
| Q8.8 矩阵乘工具 | 已实现 | `software/flash_attention/fixed_point.py` | 可用于小规模参考，但不是主验证路径 |
| dot-product 扩展累加接口 | 部分实现 | `software/flash_attention/fixed_point.py` | 有 `acc_bits` 入参，但当前工具函数最终仍裁回 int16；主 hardware model 内部另用 int64 累加 |
| 浮点 SDPA golden model | 已实现 | `software/flash_attention/golden_model.py` | 支持 scale 和 causal mask |
| 量化输入 golden | 已实现 | `software/run_verify.py` | `golden_from_quantized_input()` 已用于主验证，更公平地对齐 RTL 输入语义 |
| causal mask | 已实现 | `golden_model.py`, `tiled_model.py`, `hardware_model.py` | 使用上三角 mask 或 `j > i` 索引判断 |
| tiled online softmax 算法模型 | 已实现 | `software/flash_attention/tiled_model.py` | 支持 `Br/Bc`，不保存完整 `S/P` |
| Q8.8 输入量化 | 已实现 | `software/flash_attention/tiled_model.py`, `hardware_model.py` | 两类模型都会量化 `Q/K/V` |
| Q8.8 scale 量化 | 已实现 | `software/flash_attention/tiled_model.py`, `hardware_model.py` | `scale=1/sqrt(d)` 转成 Q8.8 |
| 混合精度 softmax | 已实现 | `software/flash_attention/tiled_model.py` | 使用浮点 `exp/m/l/acc`，适合作为算法模型 |
| tiled model 最终 Q8.8 输出量化 | 未实现 | `software/flash_attention/tiled_model.py` | 当前返回浮点 `O_row`，仍建议增加可选量化输出 |
| hardware-aligned model 主回归 | 已实现 | `software/run_verify.py` | 已调用 `flash_attention_hardware_model()` 并纳入 PASS/FAIL |
| 完整整数硬件行为模型 | 部分实现 | `software/flash_attention/hardware_model.py` | 已有整数 score、LUT exp、整数 `l/o_acc`、整数归一化；仍不是周期精确 RTL 模型 |
| exp LUT 行为模型 | 已实现 | `software/flash_attention/hardware_model.py` | 使用 512-entry LUT + 线性插值，运行路径不再直接对每个输入调用 `np.exp` |
| reciprocal / normalize 硬件近似 | 部分实现 | `software/flash_attention/hardware_model.py` | 当前用整数除法完成归一化，尚未建模 LUT/Newton-Raphson reciprocal |
| 带宽统计 | 已实现 | `software/flash_attention/hardware_model.py`, `software/reports/verification_report.json` | `rd_bytes/wr_bytes` 已写入 JSON 报告 |
| cycle 粗估 | 已实现 | `software/flash_attention/hardware_model.py`, `run_verify.py` | stdout 和 JSON 均包含 `cycle_estimate`，但不是 RTL 周期精确模型 |
| 测试向量生成 | 已实现 | `software/flash_attention/test_vectors.py` | 覆盖 random/zeros/ones/incremental/extreme/small_values |
| binary 向量导出 | 已实现 | `software/gen_test_vectors.py`, `software/test_vectors/` | 每个 Q/K/V/O 文件 32768 bytes |
| hex 向量导出 | 已实现 | `software/gen_test_vectors.py`, `software/test_vectors/hex/` | 提供 Q/K/V/O_ref hex |
| RTL 向量 golden 与量化输入一致性 | 部分实现 | `run_verify.py`, `gen_test_vectors.py` | 主验证已一致；`gen_test_vectors.py` 仍需改为量化输入 golden 并重新生成文件 |
| 主验证脚本 | 已实现 | `software/run_verify.py` | 增强版覆盖 tiled model、hardware model、边界行分析和 JSON 报告 |
| MAE/MaxAE 统计 | 已实现 | `software/run_verify.py` | 对照赛题阈值判定 PASS/FAIL |
| per-row 误差分析 | 部分实现 | `software/run_verify.py` | 已计算并打印 random hardware 边界行；尚未保存完整 per-row/per-token 误差 |
| 边界行 mask 验证 | 部分实现 | `software/run_verify.py` | 第 0 行和最后一行已打印分析；尚未做专门断言/独立用例 |
| 多 tile 配置回归 | 部分实现 | `software/run_verify.py` | 模型函数支持 `Br/Bc`，但主回归当前只跑 `Br=1, Bc=64` |
| JSON 验证报告 | 已实现 | `software/reports/verification_report.json` | 保存 pass、各 case 误差、cycle 和带宽统计 |
| pytest/CI 自动回归 | 未实现 | 软件目录 | 当前仍是脚本式验证，没有测试框架或 CI |
| 饱和/舍入策略专项验证 | 部分实现 | 测试向量 + hardware model | 有 extreme/small_values 和整数路径，但未覆盖接近 Q8.8 全范围的系统性边界 |
| 性能指标闭环 | 部分实现 | `software/flash_attention/hardware_model.py` | 有粗估并暴露性能风险；还不能证明 `<300,000 cycles` |
| 面积指标闭环 | 未实现 | 软件目录 | 需要 RTL 综合 |

## 3. 本轮优化带来的提升

| 优化点 | 影响 |
| --- | --- |
| hardware model 纳入主回归 | 从只验证混合精度算法，升级为同时验证更接近 RTL 的整数行为 |
| 量化输入 golden | 避免 RTL 输入已量化、golden 却用原始浮点输入的语义偏差 |
| LUT exp 行为模型 | 比直接 `np.exp` 更接近硬件实现路径 |
| JSON 报告 | 方便后续自动化比较、RTL 回归和结果归档 |
| 边界行分析 | 对 causal mask 的关键行有了更直观的可见性 |
| cycle/带宽进入报告 | 可以更早暴露性能与访存风险 |

## 4. 仍需补强的事项

1. 恢复或参数化 tile sweep，例如重新覆盖 `Br/Bc = 1/64, 1/32, 4/64, 4/32, 8/32`。
2. 修改 `gen_test_vectors.py`，让二进制/hex 的 O_ref 也来自量化输入 golden，并重新生成 `software/test_vectors/`。
3. 给 `tiled_model.py` 增加可选最终 Q8.8 量化输出，便于和 hardware model 对齐。
4. 将完整 per-row/per-token 误差保存进 JSON，至少保存最差行、最差元素索引和误差值。
5. 对第 0 行、块边界行、最后一行加入显式断言，而不只是打印。
6. 为 hardware model 增加 reciprocal LUT/Newton-Raphson 近似，而不是直接整数除法。
7. 细化 cycle model，把 MAC lane 数、exp/normalize 延迟、DMA overlap、K/V buffer 复用建模出来。
8. 增加 pytest 或 Makefile 回归入口，为后续 RTL 联合回归做准备。
