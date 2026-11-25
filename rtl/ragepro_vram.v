/*
 * ragepro_vram.v -- Rage Pro VRAM controller: the card's VRAM port on a
 * 64-bit Avalon-MM master (the MiSTer DDRAM_* port = HPS f2sdram, DDR3).
 *
 * VRAM lives in a reserved DDR3 region: byte b of VRAM = DDR byte BASE + b
 * (docs/phase5.md, "VRAM backing"). The HPS sees the same bytes at that
 * physical address, which is how the board VRAM dumps are taken.
 *
 * Card side (rtl/ragepro.v "VRAM port"): one transaction at a time; the
 * card's arbiter already orders scanout > CPU aperture > 2D engine, so this
 * module has one command port, not three. vr_req is held until a one-clock
 * vr_ack.
 *   write: one 32-bit word with byte enables -> one 64-bit Avalon write
 *          (burst 1, the word's lanes enabled). Posted: vr_ack as soon as
 *          the command is registered; the next command waits until Avalon
 *          has taken it (DDRAM_BUSY low).
 *   read:  vr_len words (1..32) from word vr_addr -> one Avalon read burst
 *          of ceil((vr_addr[0] + vr_len) / 2) qwords; vr_ack with the
 *          command, then the words on vr_rvalid in address order, one per
 *          clock as the qwords arrive (a 32-entry qword FIFO decouples the
 *          two). The first low half is skipped for an odd start address,
 *          the last high half dropped when the span ends on an even word.
 *          A second read is accepted while the first one's words are still
 *          coming (two read descriptors, a 64-qword FIFO), so the DDR
 *          latency of the next burst overlaps the current one; a write
 *          waits until no read is open (on the board the HPS f2sdram port
 *          let reads pass posted writes when they overlapped).
 * Ordering: a read issued after a write was taken is assumed to see it
 * (posted writes are not tracked, as before). Writes are never taken while
 * a read is open: doing so broke 9.2.2 on the board (HPS f2sdram keeps a
 * port's reads and writes in separate queues).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro_vram #(
    parameter [31:0] BASE = 32'h3C000000    /* DDR byte address of VRAM byte 0, 8-byte aligned */
) (
    input  wire        clk,
    input  wire        rst_n,

    /* card VRAM port */
    input  wire        vr_req,
    input  wire        vr_we,
    input  wire [20:0] vr_addr,             /* word address */
    input  wire [31:0] vr_wdata,
    input  wire [3:0]  vr_be,
    input  wire [5:0]  vr_len,
    output reg         vr_ack,
    output reg         vr_rvalid,
    output reg  [31:0] vr_rdata,

    /* Avalon-MM master (MiSTer DDRAM_*), qword addresses */
    output reg  [28:0] ddr_addr,
    output reg  [7:0]  ddr_burstcnt,
    output reg         ddr_rd,
    output reg         ddr_we,
    output reg  [63:0] ddr_din,
    output reg  [7:0]  ddr_be,
    input  wire        ddr_busy,
    input  wire [63:0] ddr_dout,
    input  wire        ddr_dout_ready,

    output wire        dbg_busy             /* read in flight or command not yet taken */
);

wire [28:0] q_addr = BASE[31:3] + {9'b0, vr_addr[20:1]};
wire [6:0]  n_q    = ({6'b0, vr_addr[0]} + {1'b0, vr_len} + 7'd1) >> 1;

reg         rd_open;                /* read words still to deliver */
reg  [5:0]  left;
reg         half;                   /* next word = high half of the head qword */
reg         d1v;                    /* second read queued behind the open one */
reg  [5:0]  d1_left;
reg         d1_half;

wire        f_empty;
wire [63:0] f_dout;
wire [6:0]  f_count;
wire        f_full;
wire        f_rd = rd_open && !f_empty && left != 6'd0 && (half || left == 6'd1);

ragepro_fifo #(.AW(6), .W(64)) u_rq (
    .clk(clk), .rst_n(rst_n), .clr(1'b0),
    .wr(ddr_dout_ready), .din(ddr_dout), .full(f_full), .count(f_count),
    .rd(f_rd), .dout(f_dout), .empty(f_empty)
);

assign dbg_busy = rd_open || ddr_rd || ddr_we;

/* this clock: a command taken, the open read's last word delivered */
wire acc = !(ddr_rd || ddr_we) && vr_req && !vr_ack && (!rd_open || (!vr_we && !d1v));
wire fin = rd_open && !f_empty && left == 6'd1;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        vr_ack <= 1'b0; vr_rvalid <= 1'b0; vr_rdata <= 32'd0;
        ddr_addr <= 29'd0; ddr_burstcnt <= 8'd1; ddr_rd <= 1'b0; ddr_we <= 1'b0;
        ddr_din <= 64'd0; ddr_be <= 8'd0;
        rd_open <= 1'b0; left <= 6'd0; half <= 1'b0;
        d1v <= 1'b0; d1_left <= 6'd0; d1_half <= 1'b0;
    end else begin
        vr_ack    <= 1'b0;
        vr_rvalid <= 1'b0;

        /* command phase */
        if (ddr_rd || ddr_we) begin
            if (!ddr_busy) begin ddr_rd <= 1'b0; ddr_we <= 1'b0; end
        end else if (acc) begin
            vr_ack   <= 1'b1;
            ddr_addr <= q_addr;
            if (vr_we) begin
                ddr_we       <= 1'b1;
                ddr_burstcnt <= 8'd1;
                ddr_din      <= {vr_wdata, vr_wdata};
                ddr_be       <= vr_addr[0] ? {vr_be, 4'b0} : {4'b0, vr_be};
            end else begin
                ddr_rd       <= 1'b1;
                ddr_burstcnt <= {1'b0, n_q};
                ddr_be       <= 8'hFF;
                if (!rd_open) begin
                    rd_open <= 1'b1;
                    left    <= vr_len;
                    half    <= vr_addr[0];
                end else if (!fin) begin
                    d1v     <= 1'b1;
                    d1_left <= vr_len;
                    d1_half <= vr_addr[0];
                end                                    /* else: becomes the open read below */
            end
        end

        /* read data: one word per clock from the qword FIFO */
        if (rd_open && !f_empty && left != 6'd0) begin
            vr_rvalid <= 1'b1;
            vr_rdata  <= half ? f_dout[63:32] : f_dout[31:0];
            left      <= left - 6'd1;
            half      <= ~half;
            if (left == 6'd1) begin                   /* next queued read, if any */
                if (d1v) begin
                    left <= d1_left; half <= d1_half; d1v <= 1'b0;
                end else if (acc && !vr_we) begin     /* taken this clock */
                    left <= vr_len; half <= vr_addr[0];
                end else
                    rd_open <= 1'b0;
            end
        end
    end
end

endmodule
