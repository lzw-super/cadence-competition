# FlashAttention 软件 baseline 与验证

基于赛题要求 (`N=256, d=64, Q8.8, causal=True`) 的 FlashAttention 前向推理
Python 参考、定点行为模型与 RTL 验证向量生成。

本目录是硬件 RTL 的 golden/reference 侧。项目总览见 `../README.md`，硬件实现和 VCS 回归见
`../hardware/README.md`。

## 环境配置

```bash
conda env create -f environment.yml   # 或 conda env update
conda activate flash-attn
```

`environment.yml` 现在包含 `python=3.11 / numpy / pytest`，无需手动安装。

## 项目结构

```
software/
├── environment.yml              # conda 环境定义 (含 pytest)
├── Makefile                     # 统一入口: verify / test / vectors / lut-check
├── run_verify.py                # 主验证脚本 (6 case x 5 tile + hardware model + 边界行)
├── gen_test_vectors.py          # 生成 RTL 仿真用 binary + per-case hex 向量
├── check_exp_lut.py             # Python exp LUT vs hardware/{rtl,sim}/fa_exp_lut.hex 一致性
├── flash_attention/
│   ├── fixed_point.py           # Q8.8 定点工具 (from/to_float, mul, dot_product, matmul)
│   ├── golden_model.py          # 浮点 SDPA + causal mask
│   ├── tiled_model.py           # tiled online softmax (Q8.8 输入, 浮点累加)
│   ├── hardware_model.py        # 全定点行为模型: LUT exp + Newton-Raphson recip + 整数累加
│   └── test_vectors.py          # 6 类输入生成 + binary 导出
├── tests/
│   └── test_flash_attention.py  # pytest 回归 (tile sweep + hardware + 边界 + Q8.8 边界)
├── reports/
│   └── verification_report.json # run_verify 输出: tile sweep / hardware 误差 / cycles / bytes
└── test_vectors/
    ├── <case>_{Q,K,V,O}.bin     # 6 case 的 Q8.8 二进制
    └── hex/
        ├── <case>/{Q,K,V,O_ref}.hex   # 每个 case 单独子目录
        └── {Q,K,V,O_ref}.hex          # 兼容旧路径的默认 random 副本
```

## 使用方法

通过根目录或 `software/` 目录的 Makefile：

```bash
# 根目录
make verify-software      # 主验证
make test-software        # pytest 回归
make vectors-software     # 重新生成测试向量
make lut-check            # Python exp LUT 与 RTL hex 一致性

# software/ 目录
make verify | test | vectors | lut-check | all | clean
```

如果当前 shell 没有激活 conda 环境，也可以从项目根目录用：

```bash
conda run -n flash-attn make -C software all
```

或直接调用脚本：

```bash
python run_verify.py
pytest -q tests/
python gen_test_vectors.py
python check_exp_lut.py            # 仅 diff
python check_exp_lut.py --write    # 把 Python 端 LUT 写回 RTL/sim hex
```

## 当前验证结果

```text
[1] Tiled Model Tile Sweep (6 case x 5 tile = 30 组合)
    worst MAE   = 0.000060
    worst MaxAE = 0.000996   (random, Br=1 Bc=64)

[2] Hardware Model (LUT exp + Newton-Raphson reciprocal)
    cases : random / zeros / ones / incremental / extreme / small_values
    MAE   范围: 0.00000 .. 0.00377
    MaxAE 范围: 0.00000 .. 0.00564
    cycle_estimate ≈ 1.05M (软件阶段估算, 不替代 RTL CYCLES 寄存器)

[3] Boundary Row Assertions
    rows = {0, 1, 63, 64, 127, 128, 254, 255}
    全部 <= 0.00451  (远低于 MaxAE 阈值 0.10)

竞赛阈值: MAE <= 0.03, MaxAE <= 0.10  -> ALL TESTS PASSED
pytest: 58 passed
```

`reports/verification_report.json` 字段：

- `pass`：总判定
- `tile_sweep.configs[]`：每个 `(case, Br, Bc)` 的 `mae / max_ae / worst_row / worst_elem / pass`
- `tile_sweep.worst_mae` / `worst_max_ae` / `worst_combo`：30 组合中最差点
- `hardware[]`：每个 case 的 hardware model 误差、`cycle_estimate`、`cycle_breakdown`、`rd_bytes`、`wr_bytes`

## 硬件对齐行为模型

`flash_attention_hardware_model` 与 RTL 数据通路逐 bit 对齐：

- 输入按 Q8.8 量化，`scale_q = Q8.8(1/sqrt(d))`，dot 后 `>> 2*FRAC_BITS`
- `exp` 使用 512-entry LUT + 线性插值，与 `hardware/rtl/fa_exp_lut.sv` 一致；通过
  `check_exp_lut.py` 可以验证 Python `_EXP_LUT` 与 RTL `fa_exp_lut.hex` 完全一致
- 归一化默认走 **Newton-Raphson reciprocal** (`_newton_raphson_reciprocal`, 24-bit 小数,
  3 次迭代), 保留 `use_newton_reciprocal=False` 的除法路径用于对照
- 累加路径全部使用 int64 (`l_acc`, `o_acc`), 输出再饱和回 Q8.8

```python
from flash_attention import flash_attention_hardware_model
import numpy as np
N, d = 256, 64
Q = np.random.uniform(-1, 1, (N, d))
K = np.random.uniform(-1, 1, (N, d))
V = np.random.uniform(-1, 1, (N, d))
O, stats = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, causal=True)
print(stats["cycle_estimate"], stats["rd_bytes"], stats["wr_bytes"])
```

## 量化输入 golden（公平 RTL 对照）

直接拿浮点 Q/K/V 跑 SDPA 会让 RTL 误差包含「未量化」与「定点累加」两部分。
为公平比较，`run_verify.py` 与 pytest 都使用：

```python
Q_q = Q8_8.to_float(Q8_8.from_float(Q))   # 模拟 RTL 的输入量化
K_q = ...; V_q = ...
O_ref = flash_attention_float(Q_q, K_q, V_q, causal=True, scale=1/sqrt(d))
```

作为 RTL / hardware model 的对照基线。

## 赛题指标

| 指标 | 要求 | 当前结果 / 备注 |
|------|------|----------|
| MAE  | <= 0.03 | worst 0.00377 (hardware model) |
| MaxAE | <= 0.10 | worst 0.00564 (hardware model) |
| 延迟 | < 300,000 cycles | 软件估算 ~1.05M (仅作瓶颈定位); RTL 六类端到端回归实测 228,742 cycles, 以 `../hardware/README.md` 为准 |
| 面积 | <= 2M gates | 依赖综合, 软件侧不闭环 |
