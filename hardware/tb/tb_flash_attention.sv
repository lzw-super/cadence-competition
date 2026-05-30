// Self-checking testbench for FlashAttention fa_core.
// Loads Q/K/V/O_ref from hex files, drives DUT, compares output.
// Supports FSDB waveform dumping via +define+FSDB.

`timescale 1ns/1ps

module tb_flash_attention;

    import fa_pkg::*;

    // ---- Parameters ----
    localparam int CLK_PERIOD = 10;
    localparam int ELEM_NUM   = N * D;
    localparam int TIMEOUT    = 10_000_000;

    // ---- Clock / reset ----
    logic clk;
    logic rst_n;

    initial begin
        clk = 1'b0;
        forever #(CLK_PERIOD/2) clk = ~clk;
    end

    // ---- Plusargs ----
    string test_name;
    string vec_dir;
    string fsdb_file;

    initial begin
        if (!$value$plusargs("TEST=%s", test_name)) test_name = "random";
        if (!$value$plusargs("VEC_DIR=%s", vec_dir)) vec_dir = "../../software/test_vectors/hex";
        if (!$value$plusargs("FSDB=%s", fsdb_file)) fsdb_file = "flash_attention_wave.fsdb";
    end

    // ---- FSDB dump ----
`ifdef FSDB
    initial begin
        #1;
        $fsdbDumpfile(fsdb_file);
        $fsdbDumpvars(0, tb_flash_attention);
    end
`endif

    // ---- Memory arrays (flat Q/K/V for loading) ----
    logic signed [DATA_W-1:0] q_mem_flat [0:ELEM_NUM-1];
    logic signed [DATA_W-1:0] k_mem_flat [0:ELEM_NUM-1];
    logic signed [DATA_W-1:0] v_mem_flat [0:ELEM_NUM-1];
    logic signed [DATA_W-1:0] o_ref_mem  [0:ELEM_NUM-1];

    // ---- Output capture ----
    logic signed [DATA_W-1:0] o_mem [0:ELEM_NUM-1];

    // ---- DUT wires ----
    logic         start_w;
    logic         causal_en_w;
    logic         busy_w;
    logic         done_w;
    logic         error_w;
    logic [31:0]  cycle_count_w;
    logic signed [DATA_W-1:0] scale_q_w;
    logic signed [DATA_W-1:0] neg_large_w;

    // fa_core interface wires
    logic signed [DATA_W-1:0] q_buf_w     [0:D-1];
    logic [7:0]  k_row_addr_w;
    logic signed [DATA_W-1:0] k_rdata_w   [0:D-1];
    logic [7:0]  v_row_addr_w;
    logic signed [DATA_W-1:0] v_rdata_w   [0:D-1];
    logic         o_row_wr_en_w;
    logic [7:0]   o_row_addr_w;
    logic signed [DATA_W-1:0] o_row_data_w [0:D-1];
    logic [31:0]  rd_bytes_w, wr_bytes_w;

    // ---- K/V read mux (row-based) ----
    always_comb begin
        for (int k = 0; k < D; k++) begin
            k_rdata_w[k] = k_mem_flat[k_row_addr_w * D + k];
            v_rdata_w[k] = v_mem_flat[v_row_addr_w * D + k];
        end
    end

    // ---- Q buffer mux ----
    // fa_core reads q_buf once per row in SETUP_Q
    logic [7:0] q_row_idx;
    always_ff @(posedge clk) begin
        if (start_w) q_row_idx <= '0;
        else if (o_row_wr_en_w) q_row_idx <= o_row_addr_w + 8'd1;
    end
    always_comb begin
        for (int k = 0; k < D; k++) begin
            q_buf_w[k] = q_mem_flat[q_row_idx * D + k];
        end
    end

    // ---- O write capture ----
    always_ff @(posedge clk) begin
        if (o_row_wr_en_w) begin
            for (int k = 0; k < D; k++) begin
                o_mem[o_row_addr_w * D + k] <= o_row_data_w[k];
            end
        end
    end

    // ---- DUT instance ----
    fa_core dut (
        .clk         (clk),
        .rst_n       (rst_n),
        .start       (start_w),
        .causal_en   (causal_en_w),
        .busy        (busy_w),
        .done_o      (done_w),
        .error_o     (error_w),
        .cycle_count (cycle_count_w),
        .q_buf       (q_buf_w),
        .k_row_addr  (k_row_addr_w),
        .k_rdata     (k_rdata_w),
        .v_row_addr  (v_row_addr_w),
        .v_rdata     (v_rdata_w),
        .o_row_wr_en (o_row_wr_en_w),
        .o_row_addr  (o_row_addr_w),
        .o_row_data  (o_row_data_w),
        .scale_q     (scale_q_w),
        .neg_large   (neg_large_w),
        .rd_bytes    (rd_bytes_w),
        .wr_bytes    (wr_bytes_w)
    );

    // ---- Tasks ----
    task automatic load_vectors;
        string q_file, k_file, v_file, o_file;
        begin
            q_file = {vec_dir, "/Q.hex"};
            k_file = {vec_dir, "/K.hex"};
            v_file = {vec_dir, "/V.hex"};
            o_file = {vec_dir, "/O_ref.hex"};

            $display("[INFO] Loading vectors from %s", vec_dir);
            $readmemh(q_file, q_mem_flat);
            $readmemh(k_file, k_mem_flat);
            $readmemh(v_file, v_mem_flat);
            $readmemh(o_file, o_ref_mem);
            $display("[INFO] Loaded %0d elements each", ELEM_NUM);
        end
    endtask

    task automatic apply_reset;
        begin
            start_w     = 1'b0;
            causal_en_w = 1'b1;
            scale_q_w   = 16'sh0020;
            neg_large_w = 16'sh8000;

            rst_n = 1'b0;
            repeat (5) @(posedge clk);
            rst_n = 1'b1;
            repeat (2) @(posedge clk);
        end
    endtask

    task automatic run_dut;
        int timeout_count;
        begin
            $display("[INFO] Starting DUT...");
            @(posedge clk);
            start_w = 1'b1;
            @(posedge clk);
            start_w = 1'b0;

            timeout_count = 0;
            while (!done_w && timeout_count < TIMEOUT) begin
                @(posedge clk);
                timeout_count++;
            end

            if (done_w) begin
                $display("[INFO] DUT done after %0d cycles (reported: %0d)",
                         timeout_count, cycle_count_w);
            end else begin
                $display("[FAIL] DUT timed out after %0d cycles", TIMEOUT);
            end

            if (error_w) begin
                $display("[FAIL] DUT reported error");
            end

            repeat (5) @(posedge clk);
        end
    endtask

    task automatic compare_outputs;
        int pass_count, fail_count, max_abs_err_lsb;
        longint sum_abs_err;
        int diff, abs_diff;
        real mae_float, maxae_float;
        begin
            pass_count = 0;
            fail_count = 0;
            max_abs_err_lsb = 0;
            sum_abs_err = 0;

            for (int i = 0; i < ELEM_NUM; i++) begin
                diff = int'(o_mem[i]) - int'(o_ref_mem[i]);
                abs_diff = (diff < 0) ? -diff : diff;
                sum_abs_err += abs_diff;
                if (abs_diff > max_abs_err_lsb) max_abs_err_lsb = abs_diff;
                if (abs_diff == 0) begin
                    pass_count++;
                end else begin
                    fail_count++;
                    if (fail_count <= 32) begin
                        $display("[FAIL] idx=%0d row=%0d col=%0d dut=%0d ref=%0d diff_lsb=%0d",
                                 i, i/D, i%D, o_mem[i], o_ref_mem[i], diff);
                    end
                end
            end

            mae_float  = real'(sum_abs_err) / real'(ELEM_NUM) / 256.0;
            maxae_float = real'(max_abs_err_lsb) / 256.0;
            $display("[INFO] checked=%0d pass=%0d fail=%0d", ELEM_NUM, pass_count, fail_count);
            $display("[INFO] max_abs_err_lsb=%0d  mae=%.6f  maxae=%.6f",
                     max_abs_err_lsb, mae_float, maxae_float);
            $display("[INFO] rd_bytes=%0d  wr_bytes=%0d", rd_bytes_w, wr_bytes_w);

            if (fail_count == 0) begin
                $display("[PASS] FlashAttention RTL output matches reference exactly");
            end else if (mae_float <= 0.03 && maxae_float <= 0.10) begin
                $display("[PASS] FlashAttention RTL within competition tolerance (MAE=%.6f <= 0.03, MaxAE=%.6f <= 0.10)",
                         mae_float, maxae_float);
            end else begin
                $display("[FAIL] FlashAttention RTL exceeds tolerance (MAE=%.6f, MaxAE=%.6f)",
                         mae_float, maxae_float);
            end
        end
    endtask

    // ---- Main ----
    initial begin
        $display("========================================");
        $display("FlashAttention RTL Test (fa_core)");
        $display("TEST=%s  VEC_DIR=%s", test_name, vec_dir);
        $display("========================================");

        load_vectors();
        apply_reset();
        run_dut();
        compare_outputs();

        #100;
        $finish;
    end

    // ---- Timeout watchdog ----
    initial begin
        #(TIMEOUT * CLK_PERIOD);
        $display("[FAIL] Simulation timeout");
        $finish;
    end

endmodule
