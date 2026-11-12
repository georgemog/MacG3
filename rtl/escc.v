/*
 * escc.v -- Zilog Z85C30 ESCC (Heathrow +0x13000)
 *
 * Models the Z85C30 serial controller in polling mode.
 * The ROM uses ESCC channel A for the Open Firmware serial console.
 *
 * Address map (offsets from ESCC base at heathrow+0x13000):
 *   Ch A control:  +0x0020  (write WR, read RR)
 *   Ch A data:     +0x0030
 *   Ch B control:  +0x0000
 *   Ch B data:     +0x0010
 *
 * WR0 = command register (write to control port)
 * RR0 = status register (read from control port):
 *   bit 2: TX buffer empty (always 1 in Phase 2)
 *   bit 0: RX character available (0 = no input)
 *
 * Phase 2: TX output is captured in an internal FIFO and exported to
 * the C++ wrapper via DPI-C (see sim_top.cpp escc_tx_read()).  RX
 * is always empty.  All register writes are accepted but ignored
 * (we just need TxRDY=1 so the ROM can write to the console).
 */
`include "macg3_bus.vh"

module escc (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr is offset from heathrow BAR */
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    /* TX output FIFO interface (connected to sim_top for console) */
    output reg  [7:0]  tx_char,
    output reg         tx_valid,   /* strobe: 1 for one cycle when byte ready */
    input  wire        tx_ready    /* 1 = consumer ready (always 1 in sim) */
);

/* WR pointer for multi-byte register access (Z85C30 uses WR0 to select
   which WR to write next).  Phase 2: just track pointer, ignore content. */
reg [2:0] wr_ptr_a;
reg [2:0] wr_ptr_b;

/* RR0 status bits for channel A:
   bit 2 = TxRDY (always 1)
   bit 0 = RxRDY (always 0 in Phase 2)
*/
wire [7:0] rr0_a = 8'h04;  /* TxRDY=1, RxRDY=0 */
wire [7:0] rr0_b = 8'h04;

/* ESCC address decode (relative to heathrow BAR base, upper bits from
   the top-level decoder):
   Offset from ESCC base (Heathrow+0x13000):
     +0x0000  Ch B control
     +0x0010  Ch B data
     +0x0020  Ch A control
     +0x0030  Ch A data
   Each register occupies multiple bus bytes; we look at addr[5:4]. */
wire escc_chn_a  = (addr[5] == 1'b1);  /* bit 5: 1=ch A, 0=ch B */
wire escc_data   = (addr[4] == 1'b1);  /* bit 4: 1=data, 0=ctrl */

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata    <= 32'h0;
        ack      <= 1'b0;
        tx_char  <= 8'h0;
        tx_valid <= 1'b0;
        wr_ptr_a <= 3'h0;
        wr_ptr_b <= 3'h0;
    end else begin
        ack      <= 1'b0;
        tx_valid <= 1'b0;

        if (we || re) begin
            ack <= 1'b1;
            if (escc_data) begin
                /* Data register */
                if (re) begin
                    rdata <= 32'h00;  /* no RX data */
                end
                if (we && escc_chn_a) begin
                    /* TX: output byte to console */
                    tx_char  <= wdata[7:0];
                    tx_valid <= 1'b1;
                end
            end else begin
                /* Control register */
                if (re) begin
                    rdata <= {24'h0, (escc_chn_a ? rr0_a : rr0_b)};
                end
                if (we) begin
                    /* Track WR pointer (WR0 write with bits [2:0] != 0
                       selects next register; 0 = reset pointer) */
                    if (escc_chn_a) begin
                        if (wr_ptr_a == 3'h0)
                            wr_ptr_a <= wdata[2:0];  /* new pointer */
                        else
                            wr_ptr_a <= 3'h0;        /* consumed */
                    end else begin
                        if (wr_ptr_b == 3'h0)
                            wr_ptr_b <= wdata[2:0];
                        else
                            wr_ptr_b <= 3'h0;
                    end
                end
            end
        end
    end
end

endmodule
