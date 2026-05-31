// Self-checking testbench for fa_axi_master + axi_mem_model.
// Tests DMA read and write bursts with the behavioral AXI memory slave.

`timescale 1ns/1ps

module tb_fa_dma;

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
        $fsdbDumpvars(0, tb_fa_dma);
    end
`endif

    // ---- AXI4 bus wires ----
    logic [63:0] m_axi_araddr;
    logic [7:0]  m_axi_arlen;
    logic [2:0]  m_axi_arsize;
    logic [1:0]  m_axi_arburst;
    logic        m_axi_arvalid, m_axi_arready;
    logic [31:0] m_axi_rdata;
    logic [1:0]  m_axi_rresp;
    logic        m_axi_rlast, m_axi_rvalid, m_axi_rready;

    logic [63:0] m_axi_awaddr;
    logic [7:0]  m_axi_awlen;
    logic [2:0]  m_axi_awsize;
    logic [1:0]  m_axi_awburst;
    logic        m_axi_awvalid, m_axi_awready;
    logic [31:0] m_axi_wdata;
    logic [3:0]  m_axi_wstrb;
    logic        m_axi_wlast, m_axi_wvalid, m_axi_wready;
    logic [1:0]  m_axi_bresp;
    logic        m_axi_bvalid, m_axi_bready;

    // ---- Command interface ----
    logic        cmd_valid, cmd_ready;
    logic [63:0] cmd_addr;
    logic [15:0] cmd_bytes;
    logic        cmd_is_write;

    // ---- Read data ----
    logic        rd_data_valid;
    logic [31:0] rd_data;
    logic        rd_last;

    // ---- Write data ----
    logic        wr_data_valid;
    logic [31:0] wr_data;
    logic        wr_last;
    logic        wr_data_ready;

    logic        dma_done;

    // ---- Test storage ----
    logic [31:0] read_buf [0:255];
    logic [31:0] write_buf [0:255];
    int pass_count, fail_count;

    // ---- DUT: AXI Master ----
    fa_axi_master dut (.*);

    // ---- AXI Memory Model ----
    axi_mem_model u_mem (
        .clk           (clk),
        .rst_n         (rst_n),
        .s_axi_araddr  (m_axi_araddr),
        .s_axi_arlen   (m_axi_arlen),
        .s_axi_arsize  (m_axi_arsize),
        .s_axi_arburst (m_axi_arburst),
        .s_axi_arvalid (m_axi_arvalid),
        .s_axi_arready (m_axi_arready),
        .s_axi_rdata   (m_axi_rdata),
        .s_axi_rresp   (m_axi_rresp),
        .s_axi_rlast   (m_axi_rlast),
        .s_axi_rvalid  (m_axi_rvalid),
        .s_axi_rready  (m_axi_rready),
        .s_axi_awaddr  (m_axi_awaddr),
        .s_axi_awlen   (m_axi_awlen),
        .s_axi_awsize  (m_axi_awsize),
        .s_axi_awburst (m_axi_awburst),
        .s_axi_awvalid (m_axi_awvalid),
        .s_axi_awready (m_axi_awready),
        .s_axi_wdata   (m_axi_wdata),
        .s_axi_wstrb   (m_axi_wstrb),
        .s_axi_wlast   (m_axi_wlast),
        .s_axi_wvalid  (m_axi_wvalid),
        .s_axi_wready  (m_axi_wready),
        .s_axi_bresp   (m_axi_bresp),
        .s_axi_bvalid  (m_axi_bvalid),
        .s_axi_bready  (m_axi_bready)
    );

    // ---- Tasks ----
    task automatic issue_read(input logic [63:0] addr, input logic [15:0] bytes);
        @(posedge clk);
        cmd_addr     = addr;
        cmd_bytes    = bytes;
        cmd_is_write = 1'b0;
        cmd_valid    = 1'b1;
        @(posedge clk);
        cmd_valid = 1'b0;
    endtask

    task automatic capture_read(output int count);
        count = 0;
        forever begin
            @(posedge clk);
            if (rd_data_valid) begin
                read_buf[count] = rd_data;
                count++;
                if (rd_last) return;
            end
        end
    endtask

    task automatic do_dma_write(input logic [63:0] addr, input logic [15:0] bytes, input int n_words);
        // Issue command
        @(posedge clk);
        cmd_addr     = addr;
        cmd_bytes    = bytes;
        cmd_is_write = 1'b1;
        cmd_valid    = 1'b1;
        @(posedge clk);
        cmd_valid = 1'b0;

        // Feed write data — keep presenting until DMA accepts each word
        for (int i = 0; i < n_words; i++) begin
            wr_data       = write_buf[i];
            wr_last       = (i == n_words - 1);
            wr_data_valid = 1'b1;
            // Hold until DMA accepts this beat
            @(posedge clk);
            while (!wr_data_ready) @(posedge clk);
        end
        // Deassert after all words accepted
        wr_data_valid = 1'b0;
        wr_last       = 1'b0;
    endtask

    task automatic wait_dma_done;
        while (!dma_done) @(posedge clk);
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

        cmd_valid = 1'b0;
        cmd_addr  = '0;
        cmd_bytes = '0;
        cmd_is_write = 1'b0;
        wr_data_valid = 1'b0;
        wr_data = '0;
        wr_last = 1'b0;

        rst_n = 1'b0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (3) @(posedge clk);

        // ---- Test 1: Write 4 words (16 bytes) at addr 0x100 ----
        $display("[INFO] Test 1: Write 4 words at 0x100");
        write_buf[0] = 32'hAABBCCDD;
        write_buf[1] = 32'h11223344;
        write_buf[2] = 32'h55667788;
        write_buf[3] = 32'h99AABBCC;
        do_dma_write(64'h100, 16'd16, 4);
        wait_dma_done();
        @(posedge clk);

        // ---- Test 2: Read back 4 words from 0x100 ----
        $display("[INFO] Test 2: Read back 4 words from 0x100");
        begin
            int rd_count;
            fork
                issue_read(64'h100, 16'd16);
                capture_read(rd_count);
            join
            check("rd_count", rd_count, 4);
            check("word0", read_buf[0], 32'hAABBCCDD);
            check("word1", read_buf[1], 32'h11223344);
            check("word2", read_buf[2], 32'h55667788);
            check("word3", read_buf[3], 32'h99AABBCC);
        end
        wait_dma_done();
        @(posedge clk);

        // ---- Test 3: Write 64 bytes (max single burst) ----
        $display("[INFO] Test 3: Write 64 bytes (16 words)");
        for (int i = 0; i < 16; i++)
            write_buf[i] = 32'(i) + 32'hDEAD0000;
        do_dma_write(64'h200, 16'd64, 16);
        wait_dma_done();
        @(posedge clk);

        // ---- Test 4: Read back 64 bytes ----
        $display("[INFO] Test 4: Read back 64 bytes from 0x200");
        begin
            int rd_count;
            fork
                issue_read(64'h200, 16'd64);
                capture_read(rd_count);
            join
            check("rd_count_64", rd_count, 16);
            for (int i = 0; i < 16; i++)
                check($sformatf("word%0d", i), read_buf[i], 32'(i) + 32'hDEAD0000);
        end
        wait_dma_done();
        @(posedge clk);

        // ---- Test 5: Chained burst — write 128 bytes ----
        $display("[INFO] Test 5: Write 128 bytes (chained burst)");
        for (int i = 0; i < 32; i++)
            write_buf[i] = 32'(i) * 32'h00010001;
        do_dma_write(64'h400, 16'd128, 32);
        wait_dma_done();
        @(posedge clk);

        // ---- Test 6: Read back 128 bytes ----
        $display("[INFO] Test 6: Read back 128 bytes from 0x400");
        begin
            int rd_count;
            fork
                issue_read(64'h400, 16'd128);
                capture_read(rd_count);
            join
            check("rd_count_128", rd_count, 32);
            for (int i = 0; i < 32; i++)
                check($sformatf("word%0d", i), read_buf[i], 32'(i) * 32'h00010001);
        end
        wait_dma_done();
        @(posedge clk);

        // Summary
        $display("========================================");
        $display("AXI DMA test: %0d PASS, %0d FAIL", pass_count, fail_count);
        if (fail_count == 0)
            $display("[PASS] All AXI DMA tests passed");
        else
            $display("[FAIL] Some AXI DMA tests failed");
        $display("========================================");

        #100;
        $finish;
    end

    initial begin
        #(100_000 * CLK_PERIOD);
        $display("[FAIL] Simulation timeout");
        $finish;
    end

endmodule
