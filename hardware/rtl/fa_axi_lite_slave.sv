// AXI4-Lite slave register file for FlashAttention IP.
// Implements the competition-mandated register map.

`timescale 1ns/1ps

module fa_axi_lite_slave
    import fa_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,

    // AXI4-Lite Slave — Write Address
    input  logic [31:0] s_axi_awaddr,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    // Write Data
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    // Write Response
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,
    // Read Address
    input  logic [31:0] s_axi_araddr,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    // Read Data
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    // Register outputs
    output logic        reg_start_pulse,
    output logic        reg_soft_reset,
    output logic        reg_irq_en,
    input  logic        reg_busy,
    input  logic        reg_done_w1c,
    output logic        reg_done_clr,
    input  logic        reg_error,
    output logic        reg_causal_en,
    output logic [31:0] reg_q_base_l,  reg_q_base_h,
    output logic [31:0] reg_k_base_l,  reg_k_base_h,
    output logic [31:0] reg_v_base_l,  reg_v_base_h,
    output logic [31:0] reg_o_base_l,  reg_o_base_h,
    output logic [31:0] reg_stride_bytes,
    output logic [31:0] reg_neg_large,
    output logic [31:0] reg_scale,
    input  logic [31:0] reg_cycles,
    input  logic [31:0] reg_rd_bytes,
    input  logic [31:0] reg_wr_bytes
);

    // ============================================================
    // Register storage
    // ============================================================
    logic        ctrl_irq_en_q, ctrl_soft_reset_q;
    logic        cfg_causal_en_q;
    logic [31:0] q_base_l_q, q_base_h_q;
    logic [31:0] k_base_l_q, k_base_h_q;
    logic [31:0] v_base_l_q, v_base_h_q;
    logic [31:0] o_base_l_q, o_base_h_q;
    logic [31:0] stride_bytes_q, neg_large_q, scale_q_q;
    logic        done_flag_q;

    // Write pulse (1-cycle when a register write commits)
    logic        wr_commit;
    logic [7:0]  wr_addr_q;
    logic [31:0] wr_data_q;

    // ============================================================
    // AXI write-path FSM
    //
    // awready/wready 在 wr_phase==0 时组合输出为 1，使主机一旦把
    // awvalid/wvalid 拉高即可在同拍完成握手 — 避免 standalone TB
    // 因为 ready 一直为 0 而 hang。
    // ============================================================
    logic [1:0] wr_phase;

    // 组合 ready 输出
    assign s_axi_awready = (wr_phase == 2'd0) && rst_n;
    assign s_axi_wready  = (wr_phase == 2'd0) && rst_n;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_phase     <= 2'd0;
            s_axi_bvalid <= 1'b0;
            s_axi_bresp  <= 2'b00;
            wr_commit    <= 1'b0;
            wr_addr_q    <= '0;
            wr_data_q    <= '0;
        end else begin
            wr_commit <= 1'b0;

            case (wr_phase)
                2'd0: begin
                    s_axi_bvalid <= 1'b0;
                    if (s_axi_awvalid && s_axi_wvalid) begin
                        wr_addr_q <= s_axi_awaddr[7:0];
                        wr_data_q <= s_axi_wdata;
                        wr_commit <= 1'b1;
                        wr_phase  <= 2'd1;
                    end
                end
                2'd1: begin
                    s_axi_bvalid <= 1'b1;
                    s_axi_bresp  <= 2'b00;
                    if (s_axi_bvalid && s_axi_bready) begin
                        s_axi_bvalid <= 1'b0;
                        wr_phase     <= 2'd0;
                    end
                end
                default: wr_phase <= 2'd0;
            endcase
        end
    end

    // ============================================================
    // AXI read-path FSM
    //
    // arready 在 rd_phase==0 时组合输出为 1，rdata/rvalid 在握手
    // 下一拍出现，与 standalone TB 的 wait(arready) 行为吻合。
    // ============================================================
    logic [1:0] rd_phase;

    assign s_axi_arready = (rd_phase == 2'd0) && rst_n;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_phase     <= 2'd0;
            s_axi_rvalid <= 1'b0;
            s_axi_rresp  <= 2'b00;
            s_axi_rdata  <= '0;
        end else begin
            case (rd_phase)
                2'd0: begin
                    s_axi_rvalid <= 1'b0;
                    if (s_axi_arvalid) begin
                        s_axi_rdata  <= do_read(s_axi_araddr[7:0]);
                        s_axi_rresp  <= 2'b00;
                        s_axi_rvalid <= 1'b1;
                        rd_phase     <= 2'd1;
                    end
                end
                2'd1: begin
                    if (s_axi_rvalid && s_axi_rready) begin
                        s_axi_rvalid <= 1'b0;
                        rd_phase     <= 2'd0;
                    end
                end
                default: rd_phase <= 2'd0;
            endcase
        end
    end

    // ============================================================
    // Read mux (function, no sequential drivers)
    // ============================================================
    function automatic logic [31:0] do_read(input logic [7:0] addr);
        case (addr)
            REG_CTRL:         return {29'b0, ctrl_irq_en_q, ctrl_soft_reset_q, 1'b0};
            REG_STATUS:       return {29'b0, reg_error, done_flag_q, reg_busy};
            REG_CFG:          return {31'b0, cfg_causal_en_q};
            REG_Q_BASE_L:     return q_base_l_q;
            REG_Q_BASE_H:     return q_base_h_q;
            REG_K_BASE_L:     return k_base_l_q;
            REG_K_BASE_H:     return k_base_h_q;
            REG_V_BASE_L:     return v_base_l_q;
            REG_V_BASE_H:     return v_base_h_q;
            REG_O_BASE_L:     return o_base_l_q;
            REG_O_BASE_H:     return o_base_h_q;
            REG_STRIDE_BYTES: return stride_bytes_q;
            REG_NEG_LARGE:    return neg_large_q;
            REG_SCALE:        return scale_q_q;
            REG_CYCLES:       return reg_cycles;
            REG_RD_BYTES:     return reg_rd_bytes;
            REG_WR_BYTES:     return reg_wr_bytes;
            default:          return 32'b0;
        endcase
    endfunction

    // ============================================================
    // Single always_ff for all registers + start/done pulses
    // ============================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ctrl_irq_en_q   <= 1'b0;
            ctrl_soft_reset_q <= 1'b0;
            cfg_causal_en_q <= 1'b0;
            q_base_l_q      <= '0; q_base_h_q <= '0;
            k_base_l_q      <= '0; k_base_h_q <= '0;
            v_base_l_q      <= '0; v_base_h_q <= '0;
            o_base_l_q      <= '0; o_base_h_q <= '0;
            stride_bytes_q  <= 32'(D * 2);
            neg_large_q     <= 32'(Q8_8_MIN);
            scale_q_q       <= 32'(Q8_8_SCALE / 8);  // 1/sqrt(64) ≈ 0.125 in Q8.8 = 32
            done_flag_q     <= 1'b0;
            reg_start_pulse <= 1'b0;
            reg_done_clr    <= 1'b0;
        end else begin
            reg_start_pulse <= 1'b0;
            reg_done_clr    <= 1'b0;

            // Done flag: set by core, clear by W1C
            if (reg_done_w1c) done_flag_q <= 1'b1;

            // Register writes from AXI
            if (wr_commit) begin
                case (wr_addr_q)
                    REG_CTRL: begin
                        if (wr_data_q[0]) reg_start_pulse <= 1'b1;
                        ctrl_soft_reset_q <= wr_data_q[1];
                        ctrl_irq_en_q     <= wr_data_q[2];
                    end
                    REG_STATUS: begin
                        if (wr_data_q[1]) reg_done_clr <= 1'b1;
                    end
                    REG_CFG:          cfg_causal_en_q <= wr_data_q[0];
                    REG_Q_BASE_L:     q_base_l_q      <= wr_data_q;
                    REG_Q_BASE_H:     q_base_h_q      <= wr_data_q;
                    REG_K_BASE_L:     k_base_l_q      <= wr_data_q;
                    REG_K_BASE_H:     k_base_h_q      <= wr_data_q;
                    REG_V_BASE_L:     v_base_l_q      <= wr_data_q;
                    REG_V_BASE_H:     v_base_h_q      <= wr_data_q;
                    REG_O_BASE_L:     o_base_l_q      <= wr_data_q;
                    REG_O_BASE_H:     o_base_h_q      <= wr_data_q;
                    REG_STRIDE_BYTES: stride_bytes_q  <= wr_data_q;
                    REG_NEG_LARGE:    neg_large_q     <= wr_data_q;
                    REG_SCALE:        scale_q_q       <= wr_data_q;
                    default: ;
                endcase

                // W1C: clear done after write decode
                if (wr_addr_q == REG_STATUS && wr_data_q[1])
                    done_flag_q <= 1'b0;
            end
        end
    end

    // Assign outputs
    assign reg_irq_en       = ctrl_irq_en_q;
    assign reg_soft_reset   = ctrl_soft_reset_q;
    assign reg_causal_en    = cfg_causal_en_q;
    assign reg_q_base_l     = q_base_l_q;   assign reg_q_base_h = q_base_h_q;
    assign reg_k_base_l     = k_base_l_q;   assign reg_k_base_h = k_base_h_q;
    assign reg_v_base_l     = v_base_l_q;   assign reg_v_base_h = v_base_h_q;
    assign reg_o_base_l     = o_base_l_q;   assign reg_o_base_h = o_base_h_q;
    assign reg_stride_bytes = stride_bytes_q;
    assign reg_neg_large    = neg_large_q;
    assign reg_scale        = scale_q_q;

endmodule
