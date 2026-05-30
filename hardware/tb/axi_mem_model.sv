// Behavioral AXI4 memory slave model for FlashAttention testbench.
// Supports INCR bursts, 32-bit data bus, 64KB address space.

`timescale 1ns/1ps

module axi_mem_model
    import fa_pkg::*;
(
    input  logic clk,
    input  logic rst_n,

    // AXI4 Slave — Read
    input  logic [63:0] s_axi_araddr,
    input  logic [7:0]  s_axi_arlen,
    input  logic [2:0]  s_axi_arsize,
    input  logic [1:0]  s_axi_arburst,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rlast,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    // AXI4 Slave — Write Address
    input  logic [63:0] s_axi_awaddr,
    input  logic [7:0]  s_axi_awlen,
    input  logic [2:0]  s_axi_awsize,
    input  logic [1:0]  s_axi_awburst,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    // Write Data
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wlast,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    // Write Response
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready
);

    localparam int MEM_SIZE = 1 << 20; // 1MB
    logic [7:0] mem [0:MEM_SIZE-1];

    initial begin
        for (int i = 0; i < MEM_SIZE; i++) mem[i] = 8'h00;
    end

    // ============================================================
    // Read path
    // ============================================================
    logic [63:0] rd_addr_q;
    logic [7:0]  rd_len_q;
    logic [8:0]  rd_count_q;
    logic        rd_active_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_axi_arready <= 1'b1;
            s_axi_rvalid  <= 1'b0;
            s_axi_rdata   <= '0;
            s_axi_rresp   <= 2'b00;
            s_axi_rlast   <= 1'b0;
            rd_active_q   <= 1'b0;
            rd_addr_q     <= '0;
            rd_len_q      <= '0;
            rd_count_q    <= '0;
        end else begin
            if (!rd_active_q) begin
                s_axi_arready <= 1'b1;
                if (s_axi_arvalid && s_axi_arready) begin
                    s_axi_arready <= 1'b0;
                    rd_addr_q     <= s_axi_araddr;
                    rd_len_q      <= s_axi_arlen;
                    rd_count_q    <= '0;
                    rd_active_q   <= 1'b1;
                    s_axi_rdata   <= mem_read(s_axi_araddr);
                    s_axi_rresp   <= 2'b00;
                    s_axi_rlast   <= (s_axi_arlen == 0);
                    s_axi_rvalid  <= 1'b1;
                end
            end else begin
                if (s_axi_rready && s_axi_rvalid) begin
                    if (rd_count_q == rd_len_q) begin
                        s_axi_rvalid <= 1'b0;
                        rd_active_q  <= 1'b0;
                    end else begin
                        rd_count_q <= rd_count_q + 1;
                        rd_addr_q  <= rd_addr_q + 64'd4;
                        s_axi_rdata <= mem_read(rd_addr_q + 64'd4);
                        s_axi_rlast <= (rd_count_q + 1 == rd_len_q);
                    end
                end
            end
        end
    end

    // ============================================================
    // Write path
    // ============================================================
    logic [63:0] wr_addr_q;
    logic [7:0]  wr_len_q;
    logic        wr_recv_q;
    logic        wr_b_pending_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_axi_awready  <= 1'b1;
            s_axi_wready   <= 1'b0;
            s_axi_bvalid   <= 1'b0;
            s_axi_bresp    <= 2'b00;
            wr_recv_q      <= 1'b0;
            wr_b_pending_q <= 1'b0;
            wr_addr_q      <= '0;
            wr_len_q       <= '0;
        end else begin
            // B response phase
            if (wr_b_pending_q) begin
                if (s_axi_bready && s_axi_bvalid) begin
                    s_axi_bvalid   <= 1'b0;
                    wr_b_pending_q <= 1'b0;
                end
            end

            if (!wr_recv_q && !wr_b_pending_q) begin
                // AW phase
                s_axi_awready <= 1'b1;
                s_axi_wready  <= 1'b0;
                if (s_axi_awvalid && s_axi_awready) begin
                    s_axi_awready  <= 1'b0;
                    wr_addr_q      <= s_axi_awaddr;
                    wr_len_q       <= s_axi_awlen;
                    wr_recv_q      <= 1'b1;
                    s_axi_wready   <= 1'b1;
                end
            end else if (wr_recv_q && !wr_b_pending_q) begin
                // W phase
                if (s_axi_wvalid && s_axi_wready) begin
                    // Inline write — little-endian
                    if (s_axi_wstrb[0]) begin
                        mem[wr_addr_q]   = s_axi_wdata[7:0];
                        mem[wr_addr_q+1] = s_axi_wdata[15:8];
                    end
                    if (s_axi_wstrb[1]) begin
                        mem[wr_addr_q+2] = s_axi_wdata[23:16];
                        mem[wr_addr_q+3] = s_axi_wdata[31:24];
                    end
                    if (s_axi_wstrb[2]) begin
                        // Not used for 32-bit bus, but handle for safety
                    end
                    if (s_axi_wstrb[3]) begin
                        // Not used for 32-bit bus
                    end

                    if (s_axi_wlast) begin
                        wr_recv_q      <= 1'b0;
                        s_axi_wready   <= 1'b0;
                        s_axi_bvalid   <= 1'b1;
                        s_axi_bresp    <= 2'b00;
                        wr_b_pending_q <= 1'b1;
                    end else begin
                        wr_addr_q <= wr_addr_q + 64'd4;
                    end
                end
            end
        end
    end

    // ============================================================
    // Memory read helper
    // ============================================================
    function automatic logic [31:0] mem_read(input logic [63:0] addr);
        logic [31:0] word;
        word = {mem[addr+3], mem[addr+2], mem[addr+1], mem[addr]};
        return word;
    endfunction

endmodule
