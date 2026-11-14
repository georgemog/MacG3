/*
 * heathrow_pic.v -- Heathrow interrupt controller (2 x 32 sources)
 *
 * Register layout (offsets from the Heathrow base; Heathrow registers are
 * little-endian, bit n = interrupt source n of the group):
 *   +0x10  IntEvents2   read: events2 & mask2
 *   +0x14  IntMask2     r/w
 *   +0x18  IntClear2    write 1s: clear events (bit 31 ignored)
 *   +0x1C  IntLevels2   read: current source levels
 *   +0x20  IntEvents1   read: events1 & mask1
 *   +0x24  IntMask1     r/w (bit 31 = IntMode, mirrored into mask2[31])
 *   +0x28  IntClear1    write 1s: clear events
 *   +0x2C  IntLevels1   read: current source levels
 *   (+0x34 ID, +0x38 feature control, +0x3C aux control: heathrow_top)
 *
 * Bus data is in PPC significance (byte at the lowest address in bits
 * 31:24), so a 32-bit access is byte-swapped to/from the register value.
 * Sources are level inputs; an event latches while the level is high and
 * stays until cleared (edge sources re-latch only on a new pulse).
 * irq_out = any (events & mask) in either group.
 *
 * Source numbers used on the Beige (group 1): 12 MESH, 13/14 ATA,
 * 15 ESCC A, 16 ESCC B, 17 AWACS, 18 VIA/Cuda, 19 SWIM3.
 */
module heathrow_pic (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    input  wire [31:0] src1,
    input  wire [31:0] src2,

    output wire        irq_out
);

function [31:0] bswap(input [31:0] v);
    bswap = {v[7:0], v[15:8], v[23:16], v[31:24]};
endfunction

reg [31:0] mask1, mask2, events1, events2;
wire [31:0] wv = bswap(wdata);

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mask1   <= 32'h0;
        mask2   <= 32'h0;
        events1 <= 32'h0;
        events2 <= 32'h0;
        rdata   <= 32'h0;
        ack     <= 1'b0;
    end else begin
        events1 <= events1 | src1;
        events2 <= events2 | src2;
        ack <= 1'b0;
        if (we || re) begin
            ack <= 1'b1;
            case (addr[7:2])
                6'h04: if (re) rdata <= bswap(events2 & mask2);          /* 0x10 */
                6'h05: begin                                             /* 0x14 */
                    if (re) rdata <= bswap(mask2);
                    if (we) mask2 <= {mask2[31], wv[30:0]};
                end
                6'h06: begin                                             /* 0x18 */
                    if (re) rdata <= 32'h0;
                    if (we) events2 <= (events2 & ~{1'b0, wv[30:0]}) | src2;
                end
                6'h07: if (re) rdata <= bswap(src2);                     /* 0x1C */
                6'h08: if (re) rdata <= bswap(events1 & mask1);          /* 0x20 */
                6'h09: begin                                             /* 0x24 */
                    if (re) rdata <= bswap(mask1);
                    if (we) begin
                        mask1 <= wv;
                        mask2 <= {wv[31], mask2[30:0]};
                    end
                end
                6'h0A: begin                                             /* 0x28 */
                    if (re) rdata <= 32'h0;
                    if (we) events1 <= (events1 & ~wv) | src1;
                end
                6'h0B: if (re) rdata <= bswap(src1);                     /* 0x2C */
                default: if (re) rdata <= 32'h0;
            endcase
        end
    end
end

assign irq_out = |(events1 & mask1) | |(events2[30:0] & mask2[30:0]);

endmodule
