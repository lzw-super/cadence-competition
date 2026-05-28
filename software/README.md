# FlashAttention 软件算法验证

基于比赛要求的 FlashAttention 前向推理 Python golden model 和定点验证实现。

## 环境配置

```bash
conda activate flash-attn
```

## 项目结构

```
software/
├── environment.yml              # conda 环境定义
├── run_verify.py                # 主验证脚本 (分块 tiled model vs 浮点参考)
├── gen_test_vectors.py          # 生成 RTL 仿真用二进制测试向量
├── flash_attention/
│   ├── __init__.py
│   ├── fixed_point.py           # Q8.8 定点运算工具
│   ├── golden_model.py          # 浮点参考实现
│   ├── tiled_model.py           # 分块在线 softmax (混合精度)
│   ├── hardware_model.py        # 全定点硬件对齐模型
│   └── test_vectors.py          # 测试向量生成与导出
└── test_vectors/                # 生成的二进制/hex 测试数据
    ├── random_Q.bin, ...
    └── hex/Q.hex, K.hex, V.hex, O_ref.hex
```

## 使用方法

### 运行精度验证

```bash
python run_verify.py
```

### 生成硬件仿真测试向量

```bash
python gen_test_vectors.py
```

### 使用硬件对齐模型

```python
from flash_attention import flash_attention_hardware_model
import numpy as np

N, d = 256, 64
Q = np.random.uniform(-1, 1, (N, d))
K = np.random.uniform(-1, 1, (N, d))
V = np.random.uniform(-1, 1, (N, d))

O, stats = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, causal=True)
print(f"RD: {stats['rd_bytes']} bytes, WR: {stats['wr_bytes']} bytes")
```

## 比赛指标

| 指标 | 要求 | 实测 |
|------|------|------|
| MAE  | <= 0.03 | ~0.001 |
| MaxAE | <= 0.10 | ~0.004 |
| 延迟 | < 300,000 cycles | 需 RTL 验证 |
| 面积 | <= 2M gates | 需综合验证 |
