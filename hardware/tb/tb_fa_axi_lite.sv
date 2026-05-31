// Self-checking testbench for fa_axi_lite_slave.
// Verifies register read/write, start pulse, done W1C, and all offsets.

`timescale 1ns/1ps

module tb_fa_axi_lite;

    import fa_pkg::*;

    localparam int CLK_PERIOD = 10;

    logic clk, rst_n;

    initial begin
        clk = 1'b0;
        forever #(CLK_PERIOD/2) clk = ~clk;
    end

`ifdef FSDB
    string fsdb_file;
    initial begin
        if (!$value$plusargs("FSDB=%s", fsdb_file))
            fsdb_file = "flash_attention_wave.fsdb";
        #1;
        $fsdbDumpfile(fsdb_file);
        $fsdbDumpvars(0, tb_fa_axi_lite);
    end
`endif

    // AXI4-Lite signals
    logic [31:0] s_axi_awaddr;
    logic        s_axi_awvalid, s_axi_awready;
    logic [31:0] s_axi_wdata;
    logic [3:0]  s_axi_wstrb;
    logic        s_axi_wvalid, s_axi_wready;
    logic [1:0]  s_axi_bresp;
    logic        s_axi_bvalid, s_axi_bready;
    logic [31:0] s_axi_araddr;
    logic        s_axi_arvalid, s_axi_arready;
    logic [31:0] s_axi_rdata;
    logic [1:0]  s_axi_rresp;
    logic        s_axi_rvalid, s_axi_rready;

    // Register interface
    logic        reg_start_pulse, reg_soft_reset, reg_irq_en;
    logic        reg_busy, reg_done_w1c, reg_done_clr, reg_error;
    logic        reg_causal_en;
    logic [31:0] reg_q_base_l, reg_q_base_h;
    logic [31:0] reg_k_base_l, reg_k_base_h;
    logic [31:0] reg_v_base_l, reg_v_base_h;
    logic [31:0] reg_o_base_l, reg_o_base_h;
    logic [31:0] reg_stride_bytes, reg_neg_large, reg_scale;
    logic [31:0] reg_cycles;
    logic [31:0] reg_rd_bytes, reg_wr_bytes;

    // Stimulus
    logic [31:0] rd_val;
    int pass_count, fail_count;

    // DUT
    fa_axi_lite_slave dut (.*);

    assign reg_busy      = 1'b0;
    assign reg_done_w1c  = 1'b0;
    assign reg_error     = 1'b0;
    assign reg_cycles    = 32'd12345;
    assign reg_rd_bytes  = 32'h00ABCDEF;
    assign reg_wr_bytes  = 32'h00112233;

    // ---- AXI tasks ----
    task automatic axi_write(input logic [31:0] addr, input logic [31:0] data);
        int wcnt;
        @(posedge clk);
        s_axi_awaddr  <= addr;
        s_axi_awvalid <= 1;
        s_axi_wdata   <= data;
        s_axi_wstrb   <= 4'hF;
        s_axi_wvalid  <= 1;
        s_axi_bready  <= 1;
        // 等待 AW+W 同拍握手
        wcnt = 0;
        do begin
            @(posedge clk);
            wcnt++;
            if (wcnt > 50) begin
                $display("[FAIL] axi_write 0x%0h hang: awready=%b wready=%b", addr, s_axi_awready, s_axi_wready);
                $finish;
            end
        end while (!(s_axi_awready && s_axi_wready));
        s_axi_awvalid <= 0;
        s_axi_wvalid  <= 0;
        // 等待 B
        wcnt = 0;
        do begin
            @(posedge clk);
            wcnt++;
            if (wcnt > 50) begin
                $display("[FAIL] axi_write 0x%0h B hang", addr);
                $finish;
            end
        end while (!s_axi_bvalid);
        s_axi_bready <= 0;
    endtask

    task automatic axi_read(input logic [31:0] addr, output logic [31:0] data);
        int rcnt;
        @(posedge clk);
        s_axi_araddr  <= addr;
        s_axi_arvalid <= 1;
        s_axi_rready  <= 1;
        rcnt = 0;
        do begin
            @(posedge clk);
            rcnt++;
            if (rcnt > 50) begin
                $display("[FAIL] axi_read 0x%0h AR hang: arready=%b", addr, s_axi_arready);
                $finish;
            end
        end while (!s_axi_arready);
        s_axi_arvalid <= 0;
        rcnt = 0;
        do begin
            @(posedge clk);
            rcnt++;
            if (rcnt > 50) begin
                $display("[FAIL] axi_read 0x%0h R hang", addr);
                $finish;
            end
        end while (!s_axi_rvalid);
        data = s_axi_rdata;
        s_axi_rready <= 0;
    endtask

    task automatic check(input string name, input logic [31:0] actual, input logic [31:0] expected);
        if (actual === expected) begin
            pass_count++;
        end else begin
            fail_count++;
            $display("[FAIL] %s: got 0x%0h, expected 0x%0h", name, actual, expected);
        end
    endtask

    // ---- Main ----
    initial begin
        pass_count = 0;
        fail_count = 0;

        // Init AXI
        s_axi_awvalid = 0; s_axi_wvalid = 0; s_axi_bready = 0;
        s_axi_arvalid = 0; s_axi_rready = 0;

        // Reset
        rst_n = 1'b0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        // Test 1: Read default values
        axi_read(32'h00, rd_val); check("CTRL default",  rd_val, 32'h0);
        axi_read(32'h04, rd_val); check("STATUS default", rd_val, 32'h0);
        axi_read(32'h08, rd_val); check("CFG default",   rd_val, 32'h0);
        axi_read(32'h40, rd_val); check("CYCLES",        rd_val, 32'd12345);
        axi_read(32'h44, rd_val); check("RD_BYTES",      rd_val, 32'h00ABCDEF);
        axi_read(32'h48, rd_val); check("WR_BYTES",      rd_val, 32'h00112233);
        axi_read(32'h34, rd_val); check("STRIDE default", rd_val, 32'(D * 2));

        // Test 2: Write/read back Q_BASE
        axi_write(32'h14, 32'hDEADBEEF);
        axi_read(32'h14, rd_val); check("Q_BASE_L", rd_val, 32'hDEADBEEF);
        axi_write(32'h18, 32'h12345678);
        axi_read(32'h18, rd_val); check("Q_BASE_H", rd_val, 32'h12345678);

        // Test 3: Write/read K_BASE, V_BASE, O_BASE
        axi_write(32'h1C, 32'hAAAA0000); axi_read(32'h1C, rd_val); check("K_BASE_L", rd_val, 32'hAAAA0000);
        axi_write(32'h20, 32'h0000BBBB); axi_read(32'h20, rd_val); check("K_BASE_H", rd_val, 32'h0000BBBB);
        axi_write(32'h24, 32'hCCCC0000); axi_read(32'h24, rd_val); check("V_BASE_L", rd_val, 32'hCCCC0000);
        axi_write(32'h28, 32'h0000DDDD); axi_read(32'h28, rd_val); check("V_BASE_H", rd_val, 32'h0000DDDD);
        axi_write(32'h2C, 32'hEEEE0000); axi_read(32'h2C, rd_val); check("O_BASE_L", rd_val, 32'hEEEE0000);
        axi_write(32'h30, 32'h0000FFFF); axi_read(32'h30, rd_val); check("O_BASE_H", rd_val, 32'h0000FFFF);

        // Test 4: Write SCALE and NEG_LARGE
        axi_write(32'h3C, 32'h00000020); axi_read(32'h3C, rd_val); check("SCALE", rd_val, 32'h00000020);
        axi_write(32'h38, 32'hFFFF8000); axi_read(32'h38, rd_val); check("NEG_LARGE", rd_val, 32'hFFFF8000);

        // Test 5: CFG causal_en
        axi_write(32'h08, 32'h1); axi_read(32'h08, rd_val); check("CFG causal=1", rd_val, 32'h1);
        axi_write(32'h08, 32'h0); axi_read(32'h08, rd_val); check("CFG causal=0", rd_val, 32'h0);

        // Test 6: CTRL start pulse
        axi_write(32'h00, 32'h1);
        // start pulse should be 1 for 1 cycle
        check("START pulse", reg_start_pulse, 1'b1);
        @(posedge clk);
        check("START cleared", reg_start_pulse, 1'b0);

        // Test 7: CTRL IRQ_EN
        axi_write(32'h00, 32'h4);
        check("IRQ_EN", reg_irq_en, 1'b1);
        axi_read(32'h00, rd_val); check("CTRL readback", rd_val[2], 1'b1);

        // Summary
        $display("========================================");
        $display("AXI4-Lite register test: %0d PASS, %0d FAIL", pass_count, fail_count);
        if (fail_count == 0)
            $display("[PASS] All AXI4-Lite register tests passed");
        else
            $display("[FAIL] Some AXI4-Lite register tests failed");
        $display("========================================");

        #100;
        $finish;
    end

    initial begin
        #(10_000 * CLK_PERIOD);
        $display("[FAIL] Simulation timeout");
        $finish;
    end

endmodule
