// Self-checking integration testbench for fa_ip_top.
// Initializes memory with Q/K/V data, drives AXI4-Lite CSR to configure and
// start computation, polls STATUS, then reads back O via DMA and compares
// against golden reference from software test vectors.

`timescale 1ns/1ps

module tb_fa_ip_top;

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
        $fsdbDumpvars(0, tb_fa_ip_top);
    end
`endif

    // ---- AXI4-Lite bus ----
    logic [31:0] s_axi_awaddr;  logic s_axi_awvalid, s_axi_awready;
    logic [31:0] s_axi_wdata;   logic [3:0] s_axi_wstrb; logic s_axi_wvalid, s_axi_wready;
    logic [1:0]  s_axi_bresp;   logic s_axi_bvalid, s_axi_bready;
    logic [31:0] s_axi_araddr;  logic s_axi_arvalid, s_axi_arready;
    logic [31:0] s_axi_rdata;   logic [1:0] s_axi_rresp; logic s_axi_rvalid, s_axi_rready;

    // ---- AXI4 Master bus ----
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

    // ---- DUT ----
    fa_ip_top dut (.*);

    // ---- AXI Memory Model ----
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

    // ============================================================
    // AXI4-Lite helper tasks
    // ============================================================
    task automatic axi_lite_write(input logic [31:0] addr, input logic [31:0] data);
        int wait_cnt;
        @(posedge clk);
        s_axi_awaddr = addr; s_axi_awvalid = 1'b1;
        s_axi_wdata  = data; s_axi_wstrb  = 4'hF; s_axi_wvalid = 1'b1;
        s_axi_bready = 1'b1;
        // Wait for AW and W handshake
        wait_cnt = 0;
        while (!s_axi_awready || !s_axi_wready) begin
            @(posedge clk);
            wait_cnt++;
            if (wait_cnt > 100) begin
                $display("[FAIL] axi_lite_write to 0x%h: AW/W ready never asserted. awready=%b wready=%b",
                    addr, s_axi_awready, s_axi_wready);
                $finish;
            end
        end
        @(posedge clk);
        s_axi_awvalid = 1'b0; s_axi_wvalid = 1'b0;
        // Wait for B
        wait_cnt = 0;
        while (!s_axi_bvalid) begin
            @(posedge clk);
            wait_cnt++;
            if (wait_cnt > 100) begin
                $display("[FAIL] axi_lite_write to 0x%h: B never asserted", addr);
                $finish;
            end
        end
        @(posedge clk);
        s_axi_bready = 1'b0;
    endtask

    task automatic axi_lite_read(input logic [31:0] addr, output logic [31:0] data);
        @(posedge clk);
        s_axi_araddr = addr; s_axi_arvalid = 1'b1; s_axi_rready = 1'b1;
        while (!s_axi_arready) @(posedge clk);
        @(posedge clk);
        s_axi_arvalid = 1'b0;
        while (!s_axi_rvalid) @(posedge clk);
        data = s_axi_rdata;
        @(posedge clk);
        s_axi_rready = 1'b0;
    endtask

    // ============================================================
    // Memory initialization via AXI4 Master (direct write to mem model)
    // ============================================================
    logic signed [15:0] o_golden [0:N*D-1];

    int pass_count, fail_count;

    task automatic check(input string name, input logic [31:0] actual, input logic [31:0] expected);
        if (actual === expected) pass_count++;
        else begin fail_count++; $display("[FAIL] %s: got 0x%0h, expected 0x%0h", name, actual, expected); end
    endtask

    // Load hex vectors (16-bit per line) into memory model using backdoor write
    task automatic load_hex_to_mem(input string filename, input logic [63:0] base_addr);
        int fd;
        logic [63:0] addr;
        logic [15:0] half;
        fd = $fopen(filename, "r");
        if (fd == 0) begin
            $display("[FAIL] Cannot open %s", filename);
            $finish;
        end
        addr = base_addr;
        while ($fscanf(fd, "%h\n", half) == 1) begin
            u_mem.mem[addr]   = half[7:0];
            u_mem.mem[addr+1] = half[15:8];
            addr += 64'd2;
        end
        $fclose(fd);
    endtask

    // Read back O data (16-bit elements) from memory model via backdoor
    task automatic read_o_from_mem(input logic [63:0] base_addr, output logic signed [15:0] obuf [0:N*D-1]);
        for (int i = 0; i < N*D; i++) begin
            logic [63:0] addr;
            addr = base_addr + 64'(i * 2);
            obuf[i] = {u_mem.mem[addr+1], u_mem.mem[addr]};
        end
    endtask

    // ============================================================
    // Main test sequence
    // ============================================================
    initial begin
        string test_name;
        string vec_dir_arg;
        string vec_base;
        string q_path, k_path, v_path, o_path;

        pass_count = 0; fail_count = 0;

        // ---- Resolve test vector path ----
        // +TEST=<name>          : random|zeros|ones|incremental|extreme|small_values
        // +VEC_DIR=<path>       : optional override of base hex directory
        if (!$value$plusargs("TEST=%s", test_name))
            test_name = "random";
        if (!$value$plusargs("VEC_DIR=%s", vec_dir_arg))
            vec_dir_arg = "../../software/test_vectors/hex";

        // 顶层 hex/ 下旧的 Q.hex/K.hex/V.hex/O_ref.hex 已弃用，所有向量都走子目录
        vec_base = {vec_dir_arg, "/", test_name};
        q_path = {vec_base, "/Q.hex"};
        k_path = {vec_base, "/K.hex"};
        v_path = {vec_base, "/V.hex"};
        o_path = {vec_base, "/O_ref.hex"};
        $display("[INFO] Test vector: %s (dir=%s)", test_name, vec_base);

        // Initialize AXI-Lite bus
        s_axi_awvalid = 1'b0; s_axi_awaddr = '0;
        s_axi_wvalid  = 1'b0; s_axi_wdata  = '0; s_axi_wstrb = '0;
        s_axi_bready  = 1'b0;
        s_axi_arvalid = 1'b0; s_axi_araddr = '0;
        s_axi_rready  = 1'b0;

        // Reset
        rst_n = 1'b0;
        repeat(5) @(posedge clk);
        rst_n = 1'b1;
        repeat(3) @(posedge clk);

        // ---- Load test vectors into memory model ----
        $display("[INFO] Loading Q/K/V hex vectors into memory model");
        load_hex_to_mem(q_path, 64'h0001_0000);
        load_hex_to_mem(k_path, 64'h0002_0000);
        load_hex_to_mem(v_path, 64'h0003_0000);

        // ---- Load golden O for comparison ----
        begin
            int fd;
            fd = $fopen(o_path, "r");
            if (fd == 0) begin
                $display("[FAIL] Cannot open golden O vector: %s", o_path);
                $finish;
            end
            for (int i = 0; i < N*D; i++) begin
                logic [15:0] half;
                void'($fscanf(fd, "%h\n", half));
                o_golden[i] = half;
            end
            $fclose(fd);
        end

        // ---- Configure CSR registers ----
        $display("[INFO] Configuring CSR registers t=%0t", $time);
        axi_lite_write(32'(REG_Q_BASE_L), 32'h0001_0000);
        $display("[DBG] after Q_BASE_L t=%0t", $time);
        axi_lite_write(32'(REG_Q_BASE_H), 32'h0000_0000);
        axi_lite_write(32'(REG_K_BASE_L), 32'h0002_0000);
        axi_lite_write(32'(REG_K_BASE_H), 32'h0000_0000);
        axi_lite_write(32'(REG_V_BASE_L), 32'h0003_0000);
        axi_lite_write(32'(REG_V_BASE_H), 32'h0000_0000);
        axi_lite_write(32'(REG_O_BASE_L), 32'h0004_0000);
        axi_lite_write(32'(REG_O_BASE_H), 32'h0000_0000);
        axi_lite_write(32'(REG_STRIDE_BYTES), 32'(D * 2));  // 128 bytes
        axi_lite_write(32'(REG_NEG_LARGE), 32'(Q8_8_MIN));
        // scale = 1 / sqrt(d) in Q8.8 — for d=64, sqrt(d)=8, so scale_q = 256/8 = 32
        axi_lite_write(32'(REG_SCALE), 32'(Q8_8_SCALE / 8));
        axi_lite_write(32'(REG_CFG), 32'h1);  // causal_en=1

        // ---- Verify CSR read-back ----
        begin
            logic [31:0] val;
            axi_lite_read(32'(REG_Q_BASE_L), val);
            check("q_base_l_rd", val, 32'h0001_0000);
            axi_lite_read(32'(REG_CFG), val);
            check("cfg_rd", val, 32'h1);
        end

        // ---- Start computation ----
        $display("[INFO] Starting FlashAttention computation at t=%0t", $time);
        axi_lite_write(32'(REG_CTRL), 32'h1);  // start=1
        $display("[INFO] START written at t=%0t", $time);

        // ---- Poll STATUS until done ----
        begin
            logic [31:0] status;
            int poll_count;
            poll_count = 0;
            forever begin
                axi_lite_read(32'(REG_STATUS), status);
                if (status[1]) begin  // done bit
                    $display("[INFO] STATUS=0x%0h (done) after %0d polls at t=%0t", status, poll_count, $time);
                    break;
                end
                if (status[2]) begin  // error bit
                    $display("[FAIL] Error detected, STATUS=0x%0h at t=%0t", status, $time);
                    break;
                end
                poll_count++;
                if (poll_count % 500000 == 0) begin
                    $display("[DBG] poll=%0d t=%0t ctrl_state=%0d core_busy=%b dma_state=%0d cur_row=%0d core_j=%0d",
                        poll_count, $time, dut.u_ctrl.state_q, dut.core_busy,
                        dut.u_dma.state_q, dut.u_ctrl.i_row_q, dut.u_core.j_tile_q);
                end
                if (poll_count > 30_000_000) begin
                    $display("[FAIL] Timeout polling STATUS");
                    break;
                end
            end
        end

        // ---- Read CYCLES + bandwidth counters ----
        begin
            logic [31:0] cycles, rd_bytes, wr_bytes;
            axi_lite_read(32'(REG_CYCLES),   cycles);
            axi_lite_read(32'(REG_RD_BYTES), rd_bytes);
            axi_lite_read(32'(REG_WR_BYTES), wr_bytes);
            $display("[INFO] Cycle count: %0d", cycles);
            $display("[INFO] DMA bytes  : rd=%0d (%0d KB), wr=%0d (%0d KB)",
                      rd_bytes, rd_bytes / 1024, wr_bytes, wr_bytes / 1024);
        end

        // ---- Read back O from memory model and compare ----
        $display("[INFO] Reading back O data and comparing with golden");
        begin
            logic signed [15:0] o_actual [0:N*D-1];
            int fail_elems;
            longint sum_abs_err;
            int max_abs_err;
            int diff;
            read_o_from_mem(64'h0004_0000, o_actual);

            fail_elems  = 0;
            sum_abs_err = 0;
            max_abs_err = 0;
            for (int i = 0; i < N*D; i++) begin
                // X-prop guard: any X/Z bit ⇒ hard fail
                if (^o_actual[i] === 1'bx) begin
                    fail_elems++;
                    if (fail_elems <= 10)
                        $display("[FAIL] elem %0d: got X/Z (0x%h), expected 0x%04h",
                                  i, o_actual[i], o_golden[i]);
                    continue;
                end
                diff = o_actual[i] - o_golden[i];
                if (diff < 0) diff = -diff;
                sum_abs_err += diff;
                if (diff > max_abs_err) max_abs_err = diff;
                if (diff > 2) begin
                    fail_elems++;
                    if (fail_elems <= 10)
                        $display("[FAIL] elem %0d: got 0x%04h, expected 0x%04h, diff=%0d",
                                  i, o_actual[i], o_golden[i], diff);
                end
            end

            $display("[INFO] MAE = %0.6f LSB (sum=%0d / %0d elems), MaxAE = %0d LSB",
                      real'(sum_abs_err) / real'(N*D), sum_abs_err, N*D, max_abs_err);
            if (fail_elems == 0)
                $display("[INFO] All O elements within +/-2 LSB tolerance");
            else
                $display("[FAIL] %0d elements exceed tolerance", fail_elems);
            check("o_data", fail_elems == 0 ? 32'h1 : 32'h0, 32'h1);
        end

        // ---- Clear done flag ----
        axi_lite_write(32'(REG_STATUS), 32'h2);  // W1C done bit

        // Summary
        $display("========================================");
        $display("fa_ip_top integration test: %0d PASS, %0d FAIL", pass_count, fail_count);
        if (fail_count == 0) $display("[PASS] All integration tests passed");
        else $display("[FAIL] Some integration tests failed");
        $display("========================================");
        #100; $finish;
    end

    initial begin #(longint'(500_000_000) * CLK_PERIOD); $display("[FAIL] Timeout watchdog"); $finish; end

endmodule
