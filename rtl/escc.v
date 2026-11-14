/*
 * escc.v -- Zilog Z85C30 ESCC, MacRISC addressing (Heathrow +0x13000)
 *
 * Offsets from the ESCC base:
 *   +0x00 ch B control   +0x10 ch B data
 *   +0x20 ch A control   +0x30 ch A data
 *
 * Polled operation only (what the ROM and Open Firmware use on ttya):
 *   - Control accesses go through the WR0 register pointer: a write to
 *     the control port with the pointer at 0 is WR0 (bits 2:0 = next
 *     register, command 001 in bits 5:3 = "point high" adds 8); the next
 *     control access (read or write) uses the pointer, then it returns
 *     to 0. Write registers are stored; only the pointer has effect.
 *   - RR0: bit 0 Rx character available, bit 2 Tx buffer empty (always,
 *     transmission is instant), bit 3 DCD, bit 5 CTS (both asserted).
 *     RR1: bit 0 all sent. Other RRs read 0.
 *   - Ch A data write: byte goes out on tx_char/tx_valid (console).
 *   - Ch A data read: returns the received byte and empties the buffer.
 *     rx_char/rx_valid load a one-byte receive buffer (rx_ready = empty).
 *   - Channel B: transmit discarded, never receives.
 * No interrupts, no DMA (DBDMA ESCC channels are not used by OF).
 */
`include "macg3_bus.vh"

module escc (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    output reg  [7:0]  tx_char,
    output reg         tx_valid,
    input  wire        tx_ready,

    input  wire [7:0]  rx_char,
    input  wire        rx_valid,
    output wire        rx_ready
);

wire chn_a = addr[5];
wire data  = addr[4];

reg [3:0] ptr_a, ptr_b;
reg [7:0] wr_a [0:15];
reg [7:0] wr_b [0:15];
reg [7:0] rx_buf;
reg       rx_full;

assign rx_ready = !rx_full;

function [7:0] rr(input [3:0] n, input full);
    case (n)
        4'd0:    rr = {2'b00, 1'b1, 1'b0, 1'b1, 1'b1, 1'b0, full};
        4'd1:    rr = 8'h01;
        default: rr = 8'h00;
    endcase
endfunction

integer i;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata    <= 32'h0;
        ack      <= 1'b0;
        tx_char  <= 8'h0;
        tx_valid <= 1'b0;
        ptr_a    <= 4'h0;
        ptr_b    <= 4'h0;
        rx_buf   <= 8'h0;
        rx_full  <= 1'b0;
        for (i = 0; i < 16; i = i + 1) begin wr_a[i] <= 8'h0; wr_b[i] <= 8'h0; end
    end else begin
        ack      <= 1'b0;
        tx_valid <= 1'b0;

        if (rx_valid && !rx_full) begin
            rx_buf  <= rx_char;
            rx_full <= 1'b1;
        end

        if (we || re) begin
            ack <= 1'b1;
            if (data) begin
                if (re) begin
                    if (chn_a) begin
                        rdata   <= {24'h0, rx_buf};
                        rx_full <= 1'b0;
                    end else
                        rdata <= 32'h0;
                end
                if (we && chn_a && tx_ready) begin
                    tx_char  <= wdata[7:0];
                    tx_valid <= 1'b1;
                end
            end else if (chn_a) begin
                if (re) rdata <= {24'h0, rr(ptr_a, rx_full)};
                if (we) begin
                    if (ptr_a == 4'h0)
                        ptr_a <= {wdata[5:3] == 3'b001, wdata[2:0]};
                    else
                        wr_a[ptr_a] <= wdata[7:0];
                end
                if (!(we && ptr_a == 4'h0)) ptr_a <= 4'h0;
            end else begin
                if (re) rdata <= {24'h0, rr(ptr_b, 1'b0)};
                if (we) begin
                    if (ptr_b == 4'h0)
                        ptr_b <= {wdata[5:3] == 3'b001, wdata[2:0]};
                    else
                        wr_b[ptr_b] <= wdata[7:0];
                end
                if (!(we && ptr_b == 4'h0)) ptr_b <= 4'h0;
            end
        end
    end
end

endmodule
