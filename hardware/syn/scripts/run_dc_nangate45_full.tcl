# ================================================================
# FlashAttention fa_ip_top — DC + Nangate45 FULL synthesis script
# Uses full KV_BUF_DEPTH (16384) — requires 32GB+ RAM
# ================================================================

set TOP fa_ip_top
set DC_HOME $::env(DC_HOME)
set NANGATE45_HOME /home/synopsys/syn/nangate45
set NANGATE45_DB nangate.db

set SYN_DIR [file dirname [file normalize [info script]]]/..
cd $SYN_DIR

# ---------- Library setup ----------
set_app_var search_path [list \
    ../rtl \
    $NANGATE45_HOME/db \
    $DC_HOME/libraries/syn \
]
set_app_var target_library [list $NANGATE45_DB]
set_app_var link_library [list * $NANGATE45_DB standard.sldb dw_foundation.sldb]
set_app_var synthetic_library [list dw_foundation.sldb]

# ---------- Work library ----------
file mkdir work_nangate45
define_design_lib WORK -path ./work_nangate45

# ---------- Output directories ----------
file mkdir reports/nangate45
file mkdir outputs/nangate45

# ---------- Read RTL ----------
set RTL_FILES [list \
    ../rtl/fa_pkg.sv \
    ../rtl/fa_qk_dot.sv \
    ../rtl/fa_exp_lut.sv \
    ../rtl/fa_reciprocal.sv \
    ../rtl/fa_core.sv \
    ../rtl/fa_axi_lite_slave.sv \
    ../rtl/fa_axi_master.sv \
    ../rtl/fa_buf_ctrl.sv \
    ../rtl/fa_ctrl.sv \
    ../rtl/fa_ip_top.sv \
]

# Full config: SYNTHESIS only, no SYN_SMALL_KV
analyze -format sverilog -define SYNTHESIS $RTL_FILES
elaborate $TOP
current_design $TOP
link

# ---------- Operating conditions ----------
set_operating_conditions typical -library NangateOpenCellLibrary

# ---------- Pre-compile check ----------
redirect -file reports/nangate45/${TOP}.check.pre_compile.rpt {
    echo "=== Pre-compile check_design report for $TOP ==="
    check_design
}

# ---------- Elaborate-only exit ----------
if {[info exists ELAB_ONLY] && $ELAB_ONLY == 1} {
    echo "=== ELAB_ONLY mode: skipping compile ==="
    quit
}

# ---------- Constraints ----------
source [file normalize constraints/fa_ip_top.sdc]

# ---------- Compile ----------
compile_ultra

# ---------- Post-compile check ----------
redirect -file reports/nangate45/${TOP}.check.rpt {
    echo "=== Post-compile check_design report for $TOP ==="
    check_design
}

# ---------- Reports ----------
redirect -file reports/nangate45/${TOP}.area.rpt {
    report_area -hierarchy
}
redirect -file reports/nangate45/${TOP}.timing.rpt {
    report_timing -delay_type max -max_paths 20
}
redirect -file reports/nangate45/${TOP}.power.rpt {
    report_power -hierarchy
}
redirect -file reports/nangate45/${TOP}.qor.rpt {
    report_qor
}

# ---------- Outputs ----------
write -format verilog -hierarchy -output outputs/nangate45/${TOP}_mapped.v
write -format ddc -hierarchy -output outputs/nangate45/${TOP}.ddc

quit
