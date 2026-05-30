// FlashAttention IP top-level — competition deliverable.
// Exposes only AXI4-Lite slave + AXI4 Master + irq.
// Internal: fa_axi_lite_slave + fa_ctrl + fa_core + fa_buf_ctrl + fa_axi_master

`timescale 1ns/1ps

module fa_ip_top
    import fa_pkg::*;
(
    input  logic clk,
    input  logic rst_n,

    // AXI4-Lite Slave
    input  logic [31:0] s_axi_awaddr,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,
    input  logic [31:0] s_axi_araddr,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    // AXI4 Master — Read
    output logic [63:0] m_axi_araddr,
    output logic [7:0]  m_axi_arlen,
    output logic [2:0]  m_axi_arsize,
    output logic [1:0]  m_axi_arburst,
    output logic        m_axi_arvalid,
    input  logic        m_axi_arready,
    input  logic [31:0] m_axi_rdata,
    input  logic [1:0]  m_axi_rresp,
    input  logic        m_axi_rlast,
    input  logic        m_axi_rvalid,
    output logic        m_axi_rready,
    // AXI4 Master — Write Address
    output logic [63:0] m_axi_awaddr,
    output logic [7:0]  m_axi_awlen,
    output logic [2:0]  m_axi_awsize,
    output logic [1:0]  m_axi_awburst,
    output logic        m_axi_awvalid,
    input  logic        m_axi_awready,
    // AXI4 Master — Write Data
    output logic [31:0] m_axi_wdata,
    output logic [3:0]  m_axi_wstrb,
    output logic        m_axi_wlast,
    output logic        m_axi_wvalid,
    input  logic        m_axi_wready,
    // AXI4 Master — Write Response
    input  logic [1:0]  m_axi_bresp,
    input  logic        m_axi_bvalid,
    output logic        m_axi_bready,

    // Interrupt
    output logic        irq
);

    // ============================================================
    // Internal wires
    // ============================================================
    // CSR -> ctrl
    logic        start_pulse, soft_reset, irq_en, causal_en;
    logic        done_clr;
    logic [31:0] q_base_l, q_base_h, k_base_l, k_base_h;
    logic [31:0] v_base_l, v_base_h, o_base_l, o_base_h;
    logic [31:0] stride_bytes_reg, neg_large_reg, scale_reg;

    // ctrl -> core
    logic        core_start;
    logic        core_busy, core_done, core_error;
    logic [31:0] ctrl_cycles;
    logic [31:0] core_rd_bytes, core_wr_bytes;
    logic [31:0] task_rd_bytes_q, task_wr_bytes_q;
    logic [8:0]  cur_row_w;

    // ============================================================
    // Task-level bandwidth accumulators
    // core 在 S_IDLE 每次 start 都会重置 rd_bytes/wr_bytes，所以 core 输出
    // 只反映“最后一行”的累计。这里在 fa_ip_top 跨多行累计，
    // 仅在 task 起点 (start_pulse) 时清零，在每行 core_done 边沿把
    // core 输出加进 task 计数。
    // ============================================================
    logic core_done_q;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            task_rd_bytes_q <= 32'd0;
            task_wr_bytes_q <= 32'd0;
            core_done_q     <= 1'b0;
        end else begin
            core_done_q <= core_done;
            if (start_pulse) begin
                task_rd_bytes_q <= 32'd0;
                task_wr_bytes_q <= 32'd0;
            end else if (core_done && !core_done_q) begin
                // core 完成一行 → 把该行的 rd/wr 字节累加进 task 计数
                task_rd_bytes_q <= task_rd_bytes_q + core_rd_bytes;
                task_wr_bytes_q <= task_wr_bytes_q + core_wr_bytes;
            end
        end
    end

    // ctrl -> buf_ctrl
    logic        req_load_q, req_load_kv, req_store_o;
    logic [7:0]  req_row;
    logic        load_done, store_done;

    // DMA <-> buf_ctrl
    logic        cmd_valid, cmd_ready;
    logic [63:0] cmd_addr;
    logic [15:0] cmd_bytes;
    logic        cmd_is_write;
    logic        rd_data_valid, rd_last;
    logic [31:0] rd_data;
    logic        wr_data_valid, wr_last, wr_data_ready;
    logic [31:0] wr_data;
    logic        dma_done;

    // Core <-> buf_ctrl
    logic signed [DATA_W-1:0] q_buf [0:D-1];
    logic [7:0]  k_row_addr;
    logic signed [DATA_W-1:0] k_rdata [0:D-1];
    logic [7:0]  v_row_addr;
    logic signed [DATA_W-1:0] v_rdata [0:D-1];
    logic        o_row_wr_en;
    logic [7:0]  o_row_addr;
    logic signed [DATA_W-1:0] o_row_data [0:D-1];

    // ctrl status
    logic        ctrl_busy, ctrl_done_w1c, ctrl_error;

    // Assemble 64-bit base addresses
    logic [63:0] q_base_full, k_base_full, v_base_full, o_base_full;
    assign q_base_full = {q_base_h, q_base_l};
    assign k_base_full = {k_base_h, k_base_l};
    assign v_base_full = {v_base_h, v_base_l};
    assign o_base_full = {o_base_h, o_base_l};

    // Scale and neg_large as Q8.8
    logic signed [DATA_W-1:0] scale_q8, neg_large_q8;
    assign scale_q8   = scale_reg[DATA_W-1:0];
    assign neg_large_q8 = neg_large_reg[DATA_W-1:0];

    // IRQ: fire when done and irq_en
    logic done_flag;
    assign done_flag = ctrl_done_w1c;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            irq <= 1'b0;
        else if (done_flag && irq_en)
            irq <= 1'b1;
        else if (done_clr)
            irq <= 1'b0;
    end

    // ============================================================
    // AXI4-Lite Slave (CSR)
    // ============================================================
    fa_axi_lite_slave u_csr (
        .clk(clk), .rst_n(rst_n),
        .s_axi_awaddr(s_axi_awaddr), .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata), .s_axi_wstrb(s_axi_wstrb),
        .s_axi_wvalid(s_axi_wvalid), .s_axi_wready(s_axi_wready),
        .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid),
        .s_axi_bready(s_axi_bready),
        .s_axi_araddr(s_axi_araddr), .s_axi_arvalid(s_axi_arvalid),
        .s_axi_arready(s_axi_arready),
        .s_axi_rdata(s_axi_rdata), .s_axi_rresp(s_axi_rresp),
        .s_axi_rvalid(s_axi_rvalid), .s_axi_rready(s_axi_rready),
        .reg_start_pulse(start_pulse),
        .reg_soft_reset(soft_reset),
        .reg_irq_en(irq_en),
        .reg_busy(ctrl_busy),
        .reg_done_w1c(ctrl_done_w1c),
        .reg_done_clr(done_clr),
        .reg_error(ctrl_error),
        .reg_causal_en(causal_en),
        .reg_q_base_l(q_base_l), .reg_q_base_h(q_base_h),
        .reg_k_base_l(k_base_l), .reg_k_base_h(k_base_h),
        .reg_v_base_l(v_base_l), .reg_v_base_h(v_base_h),
        .reg_o_base_l(o_base_l), .reg_o_base_h(o_base_h),
        .reg_stride_bytes(stride_bytes_reg),
        .reg_neg_large(neg_large_reg),
        .reg_scale(scale_reg),
        .reg_cycles(ctrl_cycles),
        .reg_rd_bytes(task_rd_bytes_q),
        .reg_wr_bytes(task_wr_bytes_q)
    );

    // ============================================================
    // AXI4 Master DMA
    // ============================================================
    fa_axi_master u_dma (
        .clk(clk), .rst_n(rst_n),
        .m_axi_araddr(m_axi_araddr), .m_axi_arlen(m_axi_arlen),
        .m_axi_arsize(m_axi_arsize), .m_axi_arburst(m_axi_arburst),
        .m_axi_arvalid(m_axi_arvalid), .m_axi_arready(m_axi_arready),
        .m_axi_rdata(m_axi_rdata), .m_axi_rresp(m_axi_rresp),
        .m_axi_rlast(m_axi_rlast), .m_axi_rvalid(m_axi_rvalid),
        .m_axi_rready(m_axi_rready),
        .m_axi_awaddr(m_axi_awaddr), .m_axi_awlen(m_axi_awlen),
        .m_axi_awsize(m_axi_awsize), .m_axi_awburst(m_axi_awburst),
        .m_axi_awvalid(m_axi_awvalid), .m_axi_awready(m_axi_awready),
        .m_axi_wdata(m_axi_wdata), .m_axi_wstrb(m_axi_wstrb),
        .m_axi_wlast(m_axi_wlast), .m_axi_wvalid(m_axi_wvalid),
        .m_axi_wready(m_axi_wready),
        .m_axi_bresp(m_axi_bresp), .m_axi_bvalid(m_axi_bvalid),
        .m_axi_bready(m_axi_bready),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
        .cmd_addr(cmd_addr), .cmd_bytes(cmd_bytes),
        .cmd_is_write(cmd_is_write),
        .rd_data_valid(rd_data_valid), .rd_data(rd_data),
        .rd_last(rd_last),
        .wr_data_valid(wr_data_valid), .wr_data(wr_data),
        .wr_last(wr_last), .wr_data_ready(wr_data_ready),
        .dma_done(dma_done)
    );

    // ============================================================
    // Buffer Controller
    // ============================================================
    fa_buf_ctrl u_buf (
        .clk(clk), .rst_n(rst_n),
        .q_base(q_base_full), .k_base(k_base_full),
        .v_base(v_base_full), .o_base(o_base_full),
        .stride_bytes(stride_bytes_reg),
        .req_load_q(req_load_q), .req_row(req_row),
        .req_load_kv(req_load_kv),
        .load_done(load_done),
        .req_store_o(req_store_o), .store_done(store_done),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
        .cmd_addr(cmd_addr), .cmd_bytes(cmd_bytes),
        .cmd_is_write(cmd_is_write),
        .rd_data_valid(rd_data_valid), .rd_data(rd_data),
        .rd_last(rd_last),
        .wr_data_valid(wr_data_valid), .wr_data(wr_data),
        .wr_last(wr_last), .wr_data_ready(wr_data_ready),
        .q_buf(q_buf),
        .k_row_addr(k_row_addr), .k_rdata(k_rdata),
        .v_row_addr(v_row_addr), .v_rdata(v_rdata),
        .o_row_wr_en(o_row_wr_en), .o_row_addr(o_row_addr),
        .o_row_data(o_row_data)
    );

    // ============================================================
    // Compute Core
    // ============================================================
    fa_core u_core (
        .clk(clk), .rst_n(rst_n),
        .start(core_start), .causal_en(causal_en),
        .i_row_in(cur_row_w),
        .busy(core_busy), .done_o(core_done), .error_o(core_error),
        .cycle_count(),
        .q_buf(q_buf),
        .k_row_addr(k_row_addr), .k_rdata(k_rdata),
        .v_row_addr(v_row_addr), .v_rdata(v_rdata),
        .o_row_wr_en(o_row_wr_en), .o_row_addr(o_row_addr),
        .o_row_data(o_row_data),
        .scale_q(scale_q8), .neg_large(neg_large_q8),
        .rd_bytes(core_rd_bytes), .wr_bytes(core_wr_bytes)
    );

    // ============================================================
    // Orchestration FSM
    // ============================================================
    fa_ctrl u_ctrl (
        .clk(clk), .rst_n(rst_n),
        .start_pulse(start_pulse), .causal_en(causal_en),
        .q_base(q_base_full), .k_base(k_base_full),
        .v_base(v_base_full), .o_base(o_base_full),
        .stride_bytes(stride_bytes_reg),
        .busy(ctrl_busy), .done_w1c(ctrl_done_w1c),
        .error_o(ctrl_error),
        .cycles_o(ctrl_cycles),
        .core_start(core_start),
        .core_busy(core_busy), .core_done(core_done),
        .core_error(core_error),
        .req_load_q(req_load_q), .req_row(req_row),
        .req_load_kv(req_load_kv),
        .load_done(load_done),
        .req_store_o(req_store_o), .store_done(store_done),
        .dma_done(dma_done),
        .cur_row(cur_row_w)
    );

endmodule
