# FlashAttention fa_ip_top initial SDC constraints
# Conservative 10 ns clock for synthesis pre-check; sweep tighter later.

# ---------- Clock ----------
create_clock -name clk -period 10.0 [get_ports clk]
set_clock_uncertainty 0.2 [get_clocks clk]
set_clock_transition 0.1 [get_clocks clk]

# ---------- I/O delay ----------
set_input_delay  1.0 -clock clk [remove_from_collection [all_inputs] [get_ports clk]]
set_output_delay 1.0 -clock clk [all_outputs]

# ---------- Reset false path ----------
set_false_path -from [get_ports rst_n]

# ---------- Load & driving cell ----------
set_load 5 [all_outputs]
set_driving_cell -lib_cell INV_X1 [all_inputs]

# ---------- Design rules ----------
set_max_transition 0.20 [current_design]
set_max_fanout 8 [current_design]
