# FlashAttention 软件实现与验证清单

检查日期：2026-05-28  
代码范围：`software/`  
主要入口：`software/run_verify.py`

## 1. 当前验证有效性分析

当前软件验证已经从“算法级 + 硬件行为模型级”继续增强为“算法模型 + 硬件行为模型 + pytest 回归 + RTL 向量生成链路”的组合验证。新版实现已经覆盖：

- 浮点 SDPA golden model。
- Q8.8 输入量化。
- 基于“量化后再反量化输入”的 golden 参考，语义更接近 RTL。
- tiled online softmax 混合精度模型。
- tiled model 的最终 Q8.8 输出量化开关。
- 5 组 tile 配置 sweep：`1x64, 1x32, 4x64, 4x32, 8x32`。
- hardware-aligned model 主回归，包括 LUT exp、整数 score、整数累加、Newton-Raphson reciprocal、整数归一化输出。
- 6 类测试向量：`random/zeros/ones/incremental/extreme/small_values`。
- 边界行显式断言：第 0 行、块边界行、第 254 行、第 255 行。
- JSON 验证报告输出：`software/reports/verification_report.json`。
- per-row 最大误差、worst row、worst element、cycle breakdown、`rd_bytes/wr_bytes` 统计。
- pytest 回归测试：`software/tests/test_flash_attention.py`。
- RTL binary/hex 测试向量重新生成，O_ref 已改为量化输入 golden。

本地复跑结果：

```text
运行目录：software/

命令 1：conda run -n flash-attn python run_verify.py
结果：ALL TESTS PASSED

命令 2：conda run -n flash-attn pytest -q
结果：14 passed in 95.97s

命令 3：conda run -n flash-attn python gen_test_vectors.py
结果：生成 6 组 binary 向量和 1 组 hex 向量
```

核心误差结果：

```text
tiled model tile sweep：
  Br/Bc = 1/64, 1/32, 4/64, 4/32, 8/32
  最差 MAE：0.000060
  最差 MaxAE：0.000996

hardware model：
  最差 MAE：0.003769   # ones case
  最差 MaxAE：0.005636 # extreme case

赛题阈值：
  MAE <= 0.03
  MaxAE <= 0.10
```

当前性能粗估：

```text
hardware model cycle_estimate：1,048,576 cycles
cycle_breakdown：
  dot_product：524,288
  exp_lookup：196,608
  normalize：3,072
  dma：1,048,576
rd_bytes：16,809,984
wr_bytes：32,768
```

结论：

- 从精度角度看，当前软件验证非常有效，hardware model 误差仍远低于赛题阈值。
- 从 RTL 对齐角度看，当前验证进一步增强：run_verify、pytest、gen_test_vectors 都已经使用量化输入 golden。
- 从覆盖角度看，上一版提到的 tile sweep 回退已经修复；不过 tile sweep 目前主要覆盖 random case，完整 6 case x 5 tile 的组合还可以继续扩展。
- 从性能角度看，风险仍然明显： refined cycle model 的总估计为 `1,048,576 cycles`，高于赛题 `<300,000 cycles`。当前瓶颈由 DMA/访存估计主导，后续硬件必须加强 K/V 复用、片上缓存、DMA overlap 和并行度建模。
- 从工程化角度看，pytest 已经落地，但 `environment.yml` 尚未声明 pytest 依赖，CI 也未建立。

## 2. 软件实现清单

| 项目 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| Conda 环境定义 | 部分实现 | `software/environment.yml` | 定义了 `python=3.11` 和 `numpy`，但 pytest 回归已引入后应补充 `pytest` 依赖 |
| 软件说明文档 | 部分实现 | `software/README.md` | 结构和基本用法仍可用，但未同步新版 tile sweep、pytest、NR reciprocal、JSON 报告和量化输入 golden |
| Q8.8 浮点转定点 | 已实现 | `software/flash_attention/fixed_point.py` | `Q8_8.from_float()` |
| Q8.8 定点转浮点 | 已实现 | `software/flash_attention/fixed_point.py` | `Q8_8.to_float()` |
| Q8.8 乘法工具 | 已实现 | `software/flash_attention/fixed_point.py` | 有舍入和饱和 |
| Q8.8 矩阵乘工具 | 已实现 | `software/flash_attention/fixed_point.py` | 可用于小规模参考，但不是主验证路径 |
| dot-product 扩展累加接口 | 部分实现 | `software/flash_attention/fixed_point.py` | 有 `acc_bits` 入参，但工具函数最终仍裁回 int16；主 hardware model 内部另用 int64 累加 |
| 浮点 SDPA golden model | 已实现 | `software/flash_attention/golden_model.py` | 支持 scale 和 causal mask |
| 量化输入 golden | 已实现 | `software/run_verify.py`, `software/gen_test_vectors.py`, `software/tests/test_flash_attention.py` | 主验证、测试向量和 pytest 均使用量化后反量化输入作为 golden 输入 |
| causal mask | 已实现 | `golden_model.py`, `tiled_model.py`, `hardware_model.py` | 使用上三角 mask 或 `j > i` 索引判断 |
| tiled online softmax 算法模型 | 已实现 | `software/flash_attention/tiled_model.py` | 支持 `Br/Bc`，不保存完整 `S/P` |
| Q8.8 输入量化 | 已实现 | `software/flash_attention/tiled_model.py`, `hardware_model.py` | 两类模型都会量化 `Q/K/V` |
| Q8.8 scale 量化 | 已实现 | `software/flash_attention/tiled_model.py`, `hardware_model.py` | `scale=1/sqrt(d)` 转成 Q8.8 |
| 混合精度 softmax | 已实现 | `software/flash_attention/tiled_model.py` | 使用浮点 `exp/m/l/acc`，适合作为算法模型 |
| tiled model 最终 Q8.8 输出量化 | 已实现 | `software/flash_attention/tiled_model.py` | 新增 `quantize_output` 开关，pytest 已检查 roundtrip |
| hardware-aligned model 主回归 | 已实现 | `software/run_verify.py` | 已调用 `flash_attention_hardware_model()` 并纳入 PASS/FAIL |
| 完整整数硬件行为模型 | 部分实现 | `software/flash_attention/hardware_model.py` | 已有整数 score、LUT exp、整数 `l/o_acc`、NR reciprocal、整数输出；仍不是周期精确 RTL 模型 |
| exp LUT 行为模型 | 已实现 | `software/flash_attention/hardware_model.py` | 使用 512-entry LUT + 线性插值 |
| reciprocal / normalize 硬件近似 | 已实现 | `software/flash_attention/hardware_model.py` | 新增 `_newton_raphson_reciprocal()`，保留除法路径作对照 |
| 带宽统计 | 已实现 | `software/flash_attention/hardware_model.py`, `software/reports/verification_report.json` | `rd_bytes/wr_bytes` 已写入 JSON 报告 |
| refined cycle model | 已实现 | `software/flash_attention/hardware_model.py`, `run_verify.py` | 统计 dot/exp/normalize/dma breakdown；仍是估算模型，不是 RTL 周期精确模型 |
| 测试向量生成 | 已实现 | `software/flash_attention/test_vectors.py` | 覆盖 random/zeros/ones/incremental/extreme/small_values |
| binary 向量导出 | 已实现 | `software/gen_test_vectors.py`, `software/test_vectors/` | 每个 Q/K/V/O 文件 32768 bytes，O 已基于量化输入 golden 重新生成 |
| hex 向量导出 | 已实现 | `software/gen_test_vectors.py`, `software/test_vectors/hex/` | 提供 Q/K/V/O_ref hex，O_ref 已基于量化输入 golden |
| RTL 向量 golden 与量化输入一致性 | 已实现 | `software/gen_test_vectors.py` | 之前的缺口已修复 |
| 主验证脚本 | 已实现 | `software/run_verify.py` | 覆盖 tile sweep、hardware model、边界断言和 JSON 报告 |
| MAE/MaxAE 统计 | 已实现 | `software/run_verify.py` | 对照赛题阈值判定 PASS/FAIL |
| per-row/per-token 误差分析 | 已实现 | `software/run_verify.py`, `software/reports/verification_report.json` | 保存 `per_row_max`、`worst_row`、`worst_elem`；未保存完整 2D error map，但当前足够定位最坏行/列 |
| 边界行 mask 验证 | 已实现 | `software/run_verify.py`, `software/tests/test_flash_attention.py` | 第 0 行、块边界行、末尾行已有显式断言 |
| 多 tile 配置回归 | 已实现 | `software/run_verify.py`, `software/tests/test_flash_attention.py` | 覆盖 5 组 `Br/Bc` 配置，当前主要针对 random case |
| JSON 验证报告 | 已实现 | `software/reports/verification_report.json` | 保存 pass、tile sweep、hardware 误差、per-row、cycle breakdown、带宽统计 |
| pytest 回归 | 已实现 | `software/tests/test_flash_attention.py` | 14 项测试已通过，覆盖 tile configs、quantize output、hardware accuracy、NR vs division、cycle breakdown、boundary rows、fixed-point |
| CI 自动回归 | 未实现 | 工程根目录/CI 配置 | 暂无 GitHub Actions 或本地统一 CI 入口 |
| 饱和/舍入策略专项验证 | 部分实现 | `software/tests/test_flash_attention.py`, 测试向量 | 有 Q8.8 saturation 单测、extreme/small_values 和整数路径；仍可增加更系统的全范围边界扫描 |
| 性能指标闭环 | 部分实现 | `software/flash_attention/hardware_model.py` | 有 refined cycle model 并暴露 DMA 主导风险；还不能证明 `<300,000 cycles` |
| 面积指标闭环 | 未实现 | 软件目录 | 需要 RTL 综合 |

## 3. 本轮优化带来的提升

| 优化点 | 影响 |
| --- | --- |
| 恢复 tile sweep | 修复上一版主回归只覆盖 `Br=1, Bc=64` 的问题 |
| 修正 `gen_test_vectors.py` | RTL binary/hex O_ref 现在与量化输入语义一致 |
| tiled model `quantize_output` | 可直接观察最终 Q8.8 输出量化影响 |
| Newton-Raphson reciprocal | normalize 路径更接近硬件可实现结构 |
| refined cycle model | cycle 估算拆分为 dot/exp/normalize/dma，更容易定位性能瓶颈 |
| 边界行断言 | 从“打印观察”升级为失败会中断的验证项 |
| pytest 回归 | 软件验证开始具备可维护的自动化测试形态 |
| 完整 per-row 报告 | JSON 中保留 per-row 最大误差和 worst row/element，便于后续 RTL mismatch 定位 |

## 4. 仍需补强的事项

1. 将 `pytest` 加入 `software/environment.yml`，保证新环境可复现测试。
2. 更新 `software/README.md`，同步新版验证命令、报告格式、pytest、NR reciprocal 和量化输入 golden。
3. 扩展 tile sweep 覆盖范围，从 random-only 扩展到 6 类测试向量 x 5 组 tile。
4. 细化 performance model：建模 K/V tile 复用、DMA burst 宽度、片上 buffer 容量、双缓冲 overlap 和不同 `mac_lanes` 配置。
5. 针对 `<300,000 cycles` 建立参数扫描脚本，输出推荐 MAC 并行度、Bc/Br、buffer 复用策略。
6. 增加更系统的 Q8.8 饱和/舍入边界扫描，例如接近 `[-128, 127.996]` 的输入分布。
7. 若后续 RTL 采用近似 reciprocal/exp 的具体 LUT 表，需把软件 LUT 表导出为 RTL 可读格式并纳入一致性测试。
8. 建立统一回归入口，例如 `software/Makefile` 或根目录 `make verify-software`，再考虑 CI。
