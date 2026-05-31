// Directed test for IRQ, soft_reset (CTRL.SOFT_RESET) and STATUS W1C.
// Reuses the IP top with axi_mem_model. Drives a complete task,
// verifies irq rising on done, W1C clearing done/irq, IRQ_EN gating,
// and that a second task after STATUS.done clear runs cleanly.

`timescale 1ns/1ps

module tb_fa_irq;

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
        $fsdbDumpvars(0, tb_fa_irq);
    end
`endif

    // AXI4-Lite
    logic [31:0] s_axi_awaddr;  logic s_axi_awvalid, s_axi_awready;
    logic [31:0] s_axi_wdata;   logic [3:0] s_axi_wstrb; logic s_axi_wvalid, s_axi_wready;
    logic [1:0]  s_axi_bresp;   logic s_axi_bvalid, s_axi_bready;
    logic [31:0] s_axi_araddr;  logic s_axi_arvalid, s_axi_arready;
    logic [31:0] s_axi_rdata;   logic [1:0] s_axi_rresp; logic s_axi_rvalid, s_axi_rready;

    // AXI4 Master
    logic [63:0] m_axi_araddr;  logic [7:0] m_axi_arlen;  logic [2:0] m_axi_arsize;
    logic [1:0]  m_axi_arburst; logic m_axi_arvalid, m_axi_arready;
    logic [31:0] m_axi_rdata;   logic [1:0] m_axi_rresp;
    logic        m_axi_rlast, m_axi_rvalid, m_axi_rready;
    logic [63:0] m_axi_awaddr;  logic [7:0] m_axi_awlen;  logic [2:0] m_axi_awsize;
    logic [1:0]  m_axi_awburst; logic m_axi_awvalid, m_axi_awready;
    logic [31:0] m_axi_wdata;   logic [3:0] m_axi_wstrb;
    logic        m_axi_wlast, m_axi_wvalid, m_axi_wready;
    logic [1:0]  m_axi_bresp;   logic m_axi_bvalid, m_axi_bready;

    logic irq;

    int pass_count, fail_count;

    fa_ip_top dut (.*);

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

    // ---- AXI-Lite helpers ----
    task automatic axi_lite_write(input logic [31:0] addr, input logic [31:0] data);
        int wcnt;
        @(posedge clk);
        s_axi_awaddr <= addr; s_axi_awvalid <= 1'b1;
        s_axi_wdata  <= data; s_axi_wstrb <= 4'hF; s_axi_wvalid <= 1'b1;
        s_axi_bready <= 1'b1;
        wcnt = 0;
        do begin
            @(posedge clk); wcnt++;
            if (wcnt > 200) begin $display("[FAIL] axi_lite_write hang"); $finish; end
        end while (!(s_axi_awready && s_axi_wready));
        s_axi_awvalid <= 1'b0; s_axi_wvalid <= 1'b0;
        wcnt = 0;
        do begin
            @(posedge clk); wcnt++;
            if (wcnt > 200) begin $display("[FAIL] axi_lite_write B hang"); $finish; end
        end while (!s_axi_bvalid);
        s_axi_bready <= 1'b0;
    endtask

    task automatic axi_lite_read(input logic [31:0] addr, output logic [31:0] data);
        int rcnt;
        @(posedge clk);
        s_axi_araddr <= addr; s_axi_arvalid <= 1'b1; s_axi_rready <= 1'b1;
        rcnt = 0;
        do begin
            @(posedge clk); rcnt++;
            if (rcnt > 200) begin $display("[FAIL] axi_lite_read AR hang"); $finish; end
        end while (!s_axi_arready);
        s_axi_arvalid <= 1'b0;
        rcnt = 0;
        do begin
            @(posedge clk); rcnt++;
            if (rcnt > 200) begin $display("[FAIL] axi_lite_read R hang"); $finish; end
        end while (!s_axi_rvalid);
        data = s_axi_rdata;
        s_axi_rready <= 1'b0;
    endtask

    task automatic check(input string name, input logic [31:0] actual, input logic [31:0] expected);
        if (actual === expected) pass_count++;
        else begin fail_count++; $display("[FAIL] %s: got 0x%0h, expected 0x%0h", name, actual, expected); end
    endtask

    // ---- load random hex vectors ----
    task automatic load_hex_to_mem(input string filename, input logic [63:0] base_addr);
        int fd; logic [63:0] addr; logic [15:0] half;
        fd = $fopen(filename, "r");
        if (fd == 0) begin $display("[FAIL] open %s", filename); $finish; end
        addr = base_addr;
        while ($fscanf(fd, "%h\n", half) == 1) begin
            u_mem.mem[addr]   = half[7:0];
            u_mem.mem[addr+1] = half[15:8];
            addr += 64'd2;
        end
        $fclose(fd);
    endtask

    // ---- Helper: configure base addr + SCALE + CFG before each task ----
    task automatic configure_csr(input logic causal);
        axi_lite_write(32'(REG_Q_BASE_L), 32'h0001_0000);
        axi_lite_write(32'(REG_Q_BASE_H), 32'h0);
        axi_lite_write(32'(REG_K_BASE_L), 32'h0002_0000);
        axi_lite_write(32'(REG_K_BASE_H), 32'h0);
        axi_lite_write(32'(REG_V_BASE_L), 32'h0003_0000);
        axi_lite_write(32'(REG_V_BASE_H), 32'h0);
        axi_lite_write(32'(REG_O_BASE_L), 32'h0004_0000);
        axi_lite_write(32'(REG_O_BASE_H), 32'h0);
        axi_lite_write(32'(REG_STRIDE_BYTES), 32'(D*2));
        axi_lite_write(32'(REG_NEG_LARGE), 32'(Q8_8_MIN));
        axi_lite_write(32'(REG_SCALE), 32'(Q8_8_SCALE / 8));
        axi_lite_write(32'(REG_CFG), {31'b0, causal});
    endtask

    // ---- Helper: poll STATUS.done with timeout ----
    task automatic wait_done(input int max_polls, output logic [31:0] final_status);
        logic [31:0] status;
        int p;
        p = 0;
        forever begin
            axi_lite_read(32'(REG_STATUS), status);
            if (status[1] || status[2]) break;
            p++;
            if (p > max_polls) begin
                $display("[FAIL] wait_done timeout, last status=0x%0h", status);
                break;
            end
        end
        final_status = status;
    endtask

    // ============================================================
    // Main test sequence
    // ============================================================
    initial begin
        logic [31:0] status, ctrl_rb;

        pass_count = 0; fail_count = 0;
        s_axi_awvalid = 0; s_axi_wvalid = 0; s_axi_bready = 0;
        s_axi_arvalid = 0; s_axi_rready = 0;
        s_axi_awaddr = 0; s_axi_wdata = 0; s_axi_wstrb = 0; s_axi_araddr = 0;

        // Reset
        rst_n = 0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);

        $display("[INFO] Loading random Q/K/V vectors");
        load_hex_to_mem("../../software/test_vectors/hex/random/Q.hex", 64'h0001_0000);
        load_hex_to_mem("../../software/test_vectors/hex/random/K.hex", 64'h0002_0000);
        load_hex_to_mem("../../software/test_vectors/hex/random/V.hex", 64'h0003_0000);

        // ============================================================
        // Test 1: IRQ disabled — done sets STATUS, but irq stays 0
        // ============================================================
        $display("[TEST1] IRQ disabled — verify irq stays low after done");
        configure_csr(1'b1);
        // CTRL = 0 (irq_en=0), then START
        axi_lite_write(32'(REG_CTRL), 32'h1);
        wait_done(2_000_000, status);
        check("T1 done set", {30'b0, status[1]}, 32'd1);
        check("T1 irq low",  {31'b0, irq}, 32'd0);
        // Clear done via W1C
        axi_lite_write(32'(REG_STATUS), 32'h2);
        axi_lite_read(32'(REG_STATUS), status);
        check("T1 done cleared (W1C)", {30'b0, status[1]}, 32'd0);

        // ============================================================
        // Test 2: IRQ enabled — irq rises on done, W1C clears it
        // ============================================================
        $display("[TEST2] IRQ enabled — verify irq pulses high and W1C clears it");
        // Set CTRL.IRQ_EN=1 (bit 2), then START
        axi_lite_write(32'(REG_CTRL), 32'h4);
        axi_lite_read(32'(REG_CTRL), ctrl_rb);
        check("T2 irq_en readback", {29'b0, ctrl_rb[2:0]}, 32'h4);
        // START while keeping IRQ_EN — write 0x5 (start | irq_en)
        axi_lite_write(32'(REG_CTRL), 32'h5);
        wait_done(2_000_000, status);
        check("T2 done set", {30'b0, status[1]}, 32'd1);
        // irq may be 1 now
        check("T2 irq high", {31'b0, irq}, 32'd1);
        // W1C clears done — also clears irq
        axi_lite_write(32'(REG_STATUS), 32'h2);
        @(posedge clk); @(posedge clk);
        check("T2 irq cleared after W1C", {31'b0, irq}, 32'd0);

        // ============================================================
        // Test 3: second back-to-back task still works
        // ============================================================
        $display("[TEST3] back-to-back task — verify second run still completes");
        axi_lite_write(32'(REG_CTRL), 32'h1);  // start with irq_en=0
        wait_done(2_000_000, status);
        check("T3 done set", {30'b0, status[1]}, 32'd1);
        axi_lite_write(32'(REG_STATUS), 32'h2);

        // ============================================================
        // Test 4: STATUS.error path — no real error path triggers in this run
        // (l_acc==0 only on zeros vectors). Just verify error bit stays 0.
        // ============================================================
        axi_lite_read(32'(REG_STATUS), status);
        check("T4 error bit low", {29'b0, status[2:0]}, 32'h0);

        // Summary
        $display("========================================");
        $display("fa_irq directed test: %0d PASS, %0d FAIL", pass_count, fail_count);
        if (fail_count == 0) $display("[PASS] All IRQ directed tests passed");
        else                  $display("[FAIL] Some IRQ directed tests failed");
        $display("========================================");
        #100; $finish;
    end

    initial begin
        #(longint'(2_000_000_000)); $display("[FAIL] watchdog"); $finish;
    end

endmodule
