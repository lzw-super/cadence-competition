# FlashAttention 软件 baseline 实现清单

检查日期：2026-05-30  
代码范围：`software/`  
主要入口：`software/run_verify.py`、`software/gen_test_vectors.py`、`software/tests/test_flash_attention.py`、`software/Makefile`

状态标记：

- `已实现`：代码已落地，并有脚本、报告或测试证据。
- `部分实现`：主路径可用，但工程化、覆盖或语义完整性仍有非阻塞缺口。
- `未实现`：当前仓库尚无对应实现或交付物。
- `非软件项`：需要 RTL 仿真、综合或 CI 平台闭环，不作为软件 baseline 阻塞项。

当前结论：**软件层面的赛题 baseline 已实现并通过验证**。算法 golden、Q8.8 量化、量化输入 golden、tiled online softmax、hardware-aligned 行为模型、6 case x 5 tile sweep、RTL binary/hex 测试向量、JSON 报告、pytest 回归、Q8.8 边界扫描、LUT 一致性检查和统一 Makefile 入口都已具备。剩余的 CI、RTL 周期精确性、面积/时序/功耗属于工程增强或硬件闭环，不影响“软件 baseline 已完成”的判断。

注意：Makefile 目标默认使用当前 shell 的 `python`。在未激活 conda 环境时，裸跑 `make verify-software` 会因系统 Python 缺少 `numpy` 失败；应先 `conda activate flash-attn`，或使用 `conda run -n flash-attn make ...`。

## 1. 软件 baseline 状态总览

| Baseline 项 | 状态 | 位置 | 说明 |
| --- | --- | --- | --- |
| 固定规模 `N=256, d=64` | 已实现 | `run_verify.py`, `gen_test_vectors.py`, `test_vectors.py` | 主验证和向量生成按赛题 baseline 固定尺寸运行 |
| Q/K/V 输入与 O 输出形状 `[N, d]` | 已实现 | `golden_model.py`, `tiled_model.py`, `hardware_model.py` | 单 batch、单 head 的矩阵接口 |
| 输入/输出 Q8.8 格式 | 已实现 | `fixed_point.py` | `Q8_8.from_float()` / `Q8_8.to_float()`，带饱和 |
| Q8.8 乘法工具 | 已实现 | `fixed_point.py` | `Q8_8.mul()` 带舍入和饱和 |
| Q8.8 dot/matmul 小工具 | 部分实现 | `fixed_point.py` | 可作参考工具；主 baseline 验证使用 `hardware_model.py` 的 int64 累加路径 |
| 浮点 SDPA golden | 已实现 | `golden_model.py` | 实现 `softmax(QK^T * scale + mask) V` |
| causal mask | 已实现 | `golden_model.py`, `tiled_model.py`, `hardware_model.py` | 上三角 mask 或 `j > i` 判断 |
| 量化输入 golden | 已实现 | `run_verify.py`, `gen_test_vectors.py`, `tests/test_flash_attention.py` | 先 Q8.8 量化再反量化，作为公平 RTL 对照 |
| 不保存完整 `S/P` 的 tiled online softmax | 已实现 | `tiled_model.py` | 按 `Br/Bc` 分块维护 `m/l/acc` |
| tiled model 输出 Q8.8 量化开关 | 已实现 | `tiled_model.py` | `quantize_output=True`，pytest 覆盖 roundtrip |
| hardware-aligned 行为模型 | 已实现 | `hardware_model.py` | 整数 score、LUT exp、整数 `l_acc/o_acc`、NR reciprocal、整数输出 |
| exp LUT 行为模型 | 已实现 | `hardware_model.py`, `check_exp_lut.py` | 512-entry LUT + 线性插值；已与 RTL/sim hex 一致性检查 |
| reciprocal / normalize 近似 | 已实现 | `hardware_model.py` | `_newton_raphson_reciprocal()`，保留除法路径对照 |
| refined cycle model | 部分实现 | `hardware_model.py`, `run_verify.py` | 有 dot/exp/normalize/dma 估算；不是 RTL 周期精确模型 |
| `rd_bytes/wr_bytes` 带宽统计 | 已实现 | `hardware_model.py`, `verification_report.json` | 软件报告中记录读写字节数 |
| 6 类测试输入 | 已实现 | `test_vectors.py` | `random/zeros/ones/incremental/extreme/small_values` |
| binary RTL 向量导出 | 已实现 | `gen_test_vectors.py`, `software/test_vectors/` | 6 case x Q/K/V/O，共 24 个 `.bin` 文件 |
| per-case hex RTL 向量导出 | 已实现 | `gen_test_vectors.py`, `software/test_vectors/hex/` | 6 case 子目录各含 `Q/K/V/O_ref.hex`，另保留 legacy random hex 路径 |
| 主验证脚本 | 已实现 | `run_verify.py` | 覆盖 6x5 tile sweep、hardware model、边界行断言、JSON 报告 |
| MAE/MaxAE 阈值判定 | 已实现 | `run_verify.py` | 对照 `MAE <= 0.03`、`MaxAE <= 0.10` |
| per-row / worst element 误差定位 | 已实现 | `run_verify.py`, `verification_report.json` | 保存 `per_row_max`、`worst_row`、`worst_elem` |
| 边界行 mask 断言 | 已实现 | `run_verify.py`, `tests/test_flash_attention.py` | 第 0/1 行、块边界、末尾行均检查 |
| 6 case x 5 tile 完整组合回归 | 已实现 | `run_verify.py`, `tests/test_flash_attention.py` | 30 个 `(case, Br, Bc)` 组合全部 PASS |
| JSON 验证报告 | 已实现 | `software/reports/verification_report.json` | 保存 pass、tile sweep、hardware 误差、cycle/bandwidth |
| pytest 回归 | 已实现 | `software/tests/test_flash_attention.py` | 当前 58 项测试通过 |
| Q8.8 边界扫描 | 已实现 | `tests/test_flash_attention.py` | 覆盖饱和、LSB、roundtrip、mul/dot 边界 |
| LUT 一致性检查 | 已实现 | `software/check_exp_lut.py` | Python `_EXP_LUT` 与 `hardware/rtl`、`hardware/sim` hex 均 OK |
| Conda 环境文件 | 已实现 | `software/environment.yml` | 已包含 `python=3.11`、`numpy`、`pytest` |
| 软件 README | 已实现 | `software/README.md` | 已同步验证命令、报告格式、pytest、NR、量化输入 golden、LUT 检查 |
| 统一软件回归入口 | 已实现 | `Makefile`, `software/Makefile` | 根目录转发和 `software/` 目录目标均存在；需在 `flash-attn` 环境中运行 |
| CI 自动回归 | 未实现 | 无 `.github` / CI 配置 | 非软件 baseline 阻塞项，可作为后续工程增强 |
| RTL 精确周期模型 | 非软件项 | 硬件仿真 | 软件只提供估算；正式 `CYCLES` 以 RTL 集成仿真为准 |
| 面积/时序/功耗闭环 | 非软件项 | 硬件综合 | 依赖 Genus/SDC/报告，不属于软件 baseline |

## 2. 本次验证证据

### 2.1 主验证

执行：

```bash
cd software
conda run -n flash-attn make verify
```

结果：

```text
RESULT: ALL TESTS PASSED

Tiled Model Tile Sweep:
  cases = random / zeros / ones / incremental / extreme / small_values
  tile configs = 1x64, 1x32, 4x64, 4x32, 8x32
  total combos = 30
  worst MAE   = 0.000060
  worst MaxAE = 0.000996  # random, Br=1, Bc=64

Hardware Model:
  all 6 cases PASS
  worst MAE   = 0.00377   # ones
  worst MaxAE = 0.00564   # extreme

Boundary rows:
  rows = 0, 1, 63, 64, 127, 128, 254, 255
  all PASS
```

### 2.2 pytest 回归

执行：

```bash
cd software
conda run -n flash-attn make test
```

结果：

```text
58 passed in 135.05s
```

覆盖范围：

- random-only 旧 tile sweep。
- 6 case x 5 tile 全组合 sweep。
- hardware model 精度、NR reciprocal 对照、cycle breakdown。
- causal boundary rows。
- Q8.8 roundtrip、saturation、LSB、mul/dot 边界扫描。

### 2.3 RTL 向量生成

执行：

```bash
cd software
conda run -n flash-attn make vectors
```

结果：

```text
Cases: 6
binary files: 24
hex files total: 28
each tensor file: 16,384 entries or 32,768 bytes
```

生成结构：

```text
software/test_vectors/
  random_Q.bin ... small_values_O.bin
  hex/
    Q.hex K.hex V.hex O_ref.hex              # legacy random path
    random/Q.hex K.hex V.hex O_ref.hex
    zeros/Q.hex K.hex V.hex O_ref.hex
    ones/Q.hex K.hex V.hex O_ref.hex
    incremental/Q.hex K.hex V.hex O_ref.hex
    extreme/Q.hex K.hex V.hex O_ref.hex
    small_values/Q.hex K.hex V.hex O_ref.hex
```

### 2.4 LUT 一致性

执行：

```bash
cd software
conda run -n flash-attn make lut-check
```

结果：

```text
hardware/rtl/fa_exp_lut.hex: OK (513 entries)
hardware/sim/fa_exp_lut.hex: OK (513 entries)
LUT consistency OK.
```

## 3. 软件 baseline 完成度判断

| 维度 | 当前判断 |
| --- | --- |
| 算法功能 | 已完成 |
| Q8.8 输入/输出与量化 golden | 已完成 |
| tiled online softmax | 已完成 |
| hardware-aligned 行为模型 | 已完成 |
| 精度验证 | 已完成，误差远低于赛题阈值 |
| 多 case / 多 tile 覆盖 | 已完成，30 组合 PASS |
| RTL 测试向量桥接 | 已完成，binary + per-case hex 均生成 |
| 自动化回归 | 已完成本地 Makefile + pytest；CI 尚未接入 |
| 软件层面 baseline | 已完成 |
| 赛题完整交付 | 仍需硬件侧综合、面积/时序/功耗和最终文档闭环 |

## 4. 后续非阻塞事项

| 优先级 | 项目 | 状态 | 建议动作 |
| --- | --- | --- | --- |
| P1 | Makefile 环境鲁棒性 | 部分实现 | 当前需激活 conda；可后续改成可配置 `PY="conda run -n flash-attn python"` 的推荐命令或 wrapper |
| P2 | CI 自动回归 | 未实现 | 接入 `conda run -n flash-attn make -C software all` 或等价流程 |
| P2 | RTL 多 case 回归消费 hex 子目录 | 非软件项 | 软件向量已生成；需要硬件 TB/Makefile 使用 `hex/<case>` |
| P3 | 面积/时序/功耗 | 非软件项 | 转到硬件综合流程闭环 |
