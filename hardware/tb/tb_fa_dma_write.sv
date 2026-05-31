// Minimal DMA write test — single burst then chained burst.

`timescale 1ns/1ps

module tb_fa_dma_write;

    import fa_pkg::*;

    localparam int CLK_PERIOD = 10;

    logic clk, rst_n;
    initial begin clk = 1'b0; forever #(CLK_PERIOD/2) clk = ~clk; end

`ifdef FSDB
    string fsdb_file;
    initial begin
        if (!$value$plusargs("FSDB=%s", fsdb_file))
            fsdb_file = "flash_attention_wave.fsdb";
        #1;
        $fsdbDumpfile(fsdb_file);
        $fsdbDumpvars(0, tb_fa_dma_write);
    end
`endif

    // AXI bus
    logic [63:0] m_axi_araddr;  logic [7:0] m_axi_arlen;  logic [2:0] m_axi_arsize;
    logic [1:0]  m_axi_arburst; logic        m_axi_arvalid, m_axi_arready;
    logic [31:0] m_axi_rdata;   logic [1:0]  m_axi_rresp;
    logic        m_axi_rlast, m_axi_rvalid, m_axi_rready;
    logic [63:0] m_axi_awaddr;  logic [7:0]  m_axi_awlen;  logic [2:0] m_axi_awsize;
    logic [1:0]  m_axi_awburst; logic        m_axi_awvalid, m_axi_awready;
    logic [31:0] m_axi_wdata;   logic [3:0]  m_axi_wstrb;
    logic        m_axi_wlast, m_axi_wvalid, m_axi_wready;
    logic [1:0]  m_axi_bresp;   logic        m_axi_bvalid, m_axi_bready;

    logic        cmd_valid, cmd_ready;
    logic [63:0] cmd_addr;
    logic [15:0] cmd_bytes;
    logic        cmd_is_write;
    logic        rd_data_valid;  logic [31:0] rd_data;  logic rd_last;
    logic        wr_data_valid;  logic [31:0] wr_data;  logic wr_last, wr_data_ready;
    logic        dma_done;

    fa_axi_master dut (.*);

    axi_mem_model u_mem (
        .clk(clk), .rst_n(rst_n),
        .s_axi_araddr(m_axi_araddr), .s_axi_arlen(m_axi_arlen),
        .s_axi_arsize(m_axi_arsize), .s_axi_arburst(m_axi_arburst),
        .s_axi_arvalid(m_axi_arvalid), .s_axi_arready(m_axi_arready),
        .s_axi_rdata(m_axi_rdata), .s_axi_rresp(m_axi_rresp),
        .s_axi_rlast(m_axi_rlast), .s_axi_rvalid(m_axi_rvalid),
        .s_axi_rready(m_axi_rready),
        .s_axi_awaddr(m_axi_awaddr), .s_axi_awlen(m_axi_awlen),
        .s_axi_awsize(m_axi_awsize), .s_axi_awburst(m_axi_awburst),
        .s_axi_awvalid(m_axi_awvalid), .s_axi_awready(m_axi_awready),
        .s_axi_wdata(m_axi_wdata), .s_axi_wstrb(m_axi_wstrb),
        .s_axi_wlast(m_axi_wlast), .s_axi_wvalid(m_axi_wvalid),
        .s_axi_wready(m_axi_wready),
        .s_axi_bresp(m_axi_bresp), .s_axi_bvalid(m_axi_bvalid),
        .s_axi_bready(m_axi_bready)
    );

    // Track which word the test expects DMA to accept next
    int send_idx;
    logic [31:0] send_buf [0:31];

    // Continuously present the current word on wr_data
    assign wr_data = send_buf[send_idx];
    assign wr_last = (send_idx >= 16); // 32 words total, last at index 31

    int pass_count, fail_count;

    task automatic check(input string name, input logic [31:0] actual, input logic [31:0] expected);
        if (actual === expected) pass_count++;
        else begin fail_count++; $display("[FAIL] %s: got 0x%0h, expected 0x%0h", name, actual, expected); end
    endtask

    initial begin
        pass_count = 0; fail_count = 0;
        cmd_valid = 0; cmd_addr = '0; cmd_bytes = '0; cmd_is_write = 0;
        wr_data_valid = 0; send_idx = 0;

        rst_n = 0; repeat(5) @(posedge clk); rst_n = 1; repeat(3) @(posedge clk);

        // ---- Test A: Single burst write 4 words ----
        $display("[INFO] Test A: Write 4 words (single burst)");
        send_buf[0] = 32'hDEADBEEF;
        send_buf[1] = 32'h12345678;
        send_buf[2] = 32'hAABBCCDD;
        send_buf[3] = 32'h55AA55AA;

        @(posedge clk);
        cmd_addr = 64'h100; cmd_bytes = 16'd16; cmd_is_write = 1; cmd_valid = 1;
        @(posedge clk);
        cmd_valid = 0;
        wr_data_valid = 1;
        send_idx = 0;

        // Wait for all 4 words accepted
        for (int i = 0; i < 4; i++) begin
            while (!wr_data_ready) @(posedge clk);
            $display("[DBG] Test A: word %0d accepted at t=%0t", i, $time);
            send_idx++;
            @(posedge clk);
        end
        wr_data_valid = 0;

        // Wait for dma_done (B response)
        while (!dma_done) @(posedge clk);
        $display("[INFO] Test A: dma_done at t=%0t", $time);
        @(posedge clk);

        // Read back to verify
        $display("[INFO] Test A: Read back verification");
        @(posedge clk);
        cmd_addr = 64'h100; cmd_bytes = 16'd16; cmd_is_write = 0; cmd_valid = 1;
        @(posedge clk); cmd_valid = 0;

        for (int i = 0; i < 4; i++) begin
            @(posedge clk);
            while (!rd_data_valid) @(posedge clk);
            $display("[TB-R] beat %0d: rd_data=0x%0h rd_last=%b", i, rd_data, rd_last);
            check($sformatf("w%0d", i), rd_data, send_buf[i]);
        end
        while (!dma_done) @(posedge clk);
        @(posedge clk);

        // ---- Test B: Chained burst write 32 words (128 bytes) ----
        $display("[INFO] Test B: Write 32 words (chained burst 128 bytes)");
        for (int i = 0; i < 32; i++) send_buf[i] = 32'(i) * 32'h01010101 + 32'hCAFE0000;

        @(posedge clk);
        cmd_addr = 64'h400; cmd_bytes = 16'd128; cmd_is_write = 1; cmd_valid = 1;
        @(posedge clk); cmd_valid = 0;

        // Present all 32 words, advancing on each wr_data_ready
        wr_data_valid = 1;
        send_idx = 0;
        for (int i = 0; i < 32; i++) begin
            // Hold until DMA accepts
            @(posedge clk);
            while (!wr_data_ready) begin
                @(posedge clk);
            end
            if (i < 31) send_idx++;
        end
        wr_data_valid = 0;

        // Wait for dma_done
        while (!dma_done) @(posedge clk);
        $display("[INFO] Test B: dma_done at t=%0t", $time);
        @(posedge clk);

        // Read back
        $display("[INFO] Test B: Read back verification");
        @(posedge clk);
        cmd_addr = 64'h400; cmd_bytes = 16'd128; cmd_is_write = 0; cmd_valid = 1;
        @(posedge clk); cmd_valid = 0;

        for (int i = 0; i < 32; i++) begin
            @(posedge clk);
            while (!rd_data_valid) @(posedge clk);
            check($sformatf("w%0d", i), rd_data, send_buf[i]);
        end
        while (!dma_done) @(posedge clk);

        // Summary
        $display("========================================");
        $display("DMA write test: %0d PASS, %0d FAIL", pass_count, fail_count);
        if (fail_count == 0) $display("[PASS] All DMA write tests passed");
        else $display("[FAIL] Some DMA write tests failed");
        $display("========================================");
        #100; $finish;
    end

    initial begin #(50_000 * CLK_PERIOD); $display("[FAIL] Timeout"); $finish; end

endmodule
