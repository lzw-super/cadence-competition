# fa_core Timing Optimization Summary

Date: 2026-06-02
Branch: worktree-fa-core-timing-optimization → master

Fresh re-run note (2026-06-03): current `hardware/syn/reports/nangate45/fa_ip_top.qor.rpt` confirms the final RTL at `SYN_SMALL_KV` has Levels of Logic 121, setup slack 0.02 ns, cell area 458,344.601815, Macro Count 0, and compile wall time 3,079.60 s. The mapped netlist no longer contains `DW_div`, but DC reports `VER-281` for `$readmemh` in `fa_exp_lut.sv` and `fa_reciprocal.sv`; formal ASIC closure still needs ROM/memory macro or synthesizable constant-ROM modeling.

## Problem

DC/Nangate45 synthesis with SYN_SMALL_KV configuration:
- Setup WNS: **-13.34 ns** (timing NOT met at 10 ns clock)
- Levels of Logic: 483
- Cell Area: 1,023,445.9
- Compile Wall Time: 4,906.76 s

Root causes: 64-lane single-cycle combinational operations (row max, rescale, normalize) and a 64-bit DW_divider in fa_reciprocal.

## Optimization Rounds

### Round 1: 8-lane Grouped Multi-cycle Operations

Commit: `bd31e20 perf(rtl): fa_core 8-lane grouped timing optimization`

Changes:
- Row max: 64-lane combinational → 8-lane grouped multi-cycle (8 groups)
- Alpha rescale: 64-element single-cycle → 8-lane grouped multi-cycle (8 groups)
- Normalize: 64-element single-cycle → 8-lane grouped with cached output (o_norm_q)

Results:
| Metric | Before | After |
|--------|-------:|------:|
| Levels of Logic | 483 | 221 |
| Setup WNS | -13.34 ns | 0.00 ns (MET) |
| Cell Area | 1,023,445.9 | 467,505.4 |
| Compile Wall Time | 4,906.76 s | 3,329.63 s |
| Cycle Count | 228,742 | 239,750 |

Top critical paths after R1: normalize 96-bit multiply (19/20), DW_divider (1/20).

### Round 2: Normalize Multiply + Reciprocal Init Pipelining

Commits:
- `8a0716d perf(rtl): pipeline normalize multiply into two cycles`
- `086c220 perf(rtl): pipeline reciprocal init to break DW_divider critical path`

Changes:
- S_NORM_APPLY split into S_NORM_APPLY (96-bit multiply) + S_NORM_SHIFT (shift/saturate)
- fa_reciprocal init split: normalize + divide into two separate cycles

Results:
| Metric | R1 | R2 |
|--------|---:|---:|
| Levels of Logic | 221 | 209 |
| Setup WNS | 0.00 ns | 0.00 ns |
| Cell Area | 467,505.4 | 470,278.2 |
| Compile Wall Time | 3,329.63 s | 3,309.46 s |
| Cycle Count | 239,750 | 242,054 |

Top critical paths after R2: DW_divider (2/20, slack 0.00 ns), normalize multiply (18/20, slack 0.01 ns).

### Round 3: LUT Replaces DW_divider + NR Iteration Pipelining

Commit: `1592d2c perf(rtl): replace DW_divider with LUT + pipeline NR iterations`

Changes:
- DW_divider (64-bit integer division) replaced by 256×18-bit ROM LUT (fa_recip_init_lut.hex)
  - Index: normalized tmp[14:7] (8 bits)
  - Entry: precomputed x0 = ACC_SCALE^2 / tmp
  - Eliminates DW_divider entirely from synthesized netlist
- Each NR iteration split into two sub-cycles:
  - Sub-A: product = (tmp * x) >> ACC_FRAC
  - Sub-B: correction = 2*ACC_SCALE - product; x = (x * correction) >> ACC_FRAC

Results:
| Metric | R2 | R3 |
|--------|---:|---:|
| Levels of Logic | 209 | 121 |
| Critical Path Slack | 0.00 ns | **0.02 ns** |
| Cell Area | 470,278.2 | 458,344.6 |
| Compile Wall Time | 3,309.46 s | 3,615.29 s |
| Cycle Count | 242,054 | 242,310 |

DW_divider completely eliminated from top 20 critical paths. First positive slack margin achieved.

## Final Comparison

| Metric | Baseline | Final | Delta |
|--------|--------:|------:|------:|
| Levels of Logic | 483 | 121 | -75% |
| Critical Path Slack | -13.34 ns | 0.02 ns | MET (+13.36 ns) |
| Cell Area | 1,023,445.9 | 458,344.6 | -55% |
| Compile Wall Time | 4,906.76 s | 3,079.60 s fresh run | -37% |
| Cycle Count | 228,742 | 242,310 | +5.9% |

## Verification

- VCS regression: **10/10 PASS** (axi_lite, dma_write, dma_read, irq + 6 IP vectors)
- MaxAE: **≤ 1 LSB** across all vectors (tolerance: ±2 LSB)
- Cycle count: 242,310 < 300,000 (meets requirement)
- DC/Nangate45: 10 ns setup MET in `SYN_SMALL_KV`; SRAM/ROM macro flow and Genus official report remain pending.

## Files Modified

- `hardware/rtl/fa_core.sv` — 8-lane grouping, normalize pipeline, new states
- `hardware/rtl/fa_reciprocal.sv` — LUT-based init, NR iteration pipelining
- `hardware/rtl/fa_recip_init_lut.hex` — new: 256-entry ROM for x0 approximation
- `hardware/sim/fa_recip_init_lut.hex` — new: copy for simulation
- `ref/hardware_implementation_checklist.md` — updated metrics throughout
