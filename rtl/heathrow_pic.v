/*
 * heathrow_pic.v -- Heathrow interrupt controller (2 × 32 sources)
 *
 * Register layout (offsets from heathrow BAR, group 1):
 *   +0x20  IntEvents1   read: pending (latched), write: clear bits
 *   +0x24  IntMask1     r/w: 1=source enabled; IRQ asserted when
 *                       (events1 & mask1) != 0
 *   +0x28  IntClear1    write: clear event bits (alias for write to events)
 *   +0x2C  IntLevels1   read-only: current hardware level per source
 *   +0x30  IntEvents2   same for group 2 sources 32..63
 *   +0x34  IntMask2
 *   +0x38  IntClear2 / Feature control (see heathrow_top)
 *   +0x3C  IntLevels2
 *
 * irq_out: asserted whenever (events1 & mask1) != 0 or
 *          (events2 & mask2) != 0.
 *
 * Sources are set by the hardware through the src_* inputs.
 * Phase 2: no hardware sources connected; all events driven by software
 * test or by explicit writes.
 *
 * Values are in PPC (big-endian) significance.
 */
module heathrow_pic (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr is offset from heathrow BAR */
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack,

    /* hardware interrupt sources (active high, level) */
    input  wire [31:0] src1,   /* group 1: sources 0..31 */
    input  wire [31:0] src2,   /* group 2: sources 32..63 */

    /* combined IRQ output to CPU */
    output wire        irq_out
);

reg [31:0] mask1;
reg [31:0] mask2;
reg [31:0] events1;   /* sticky: set by src1 rising or explicit write */
reg [31:0] events2;

/* Latch hardware sources into events (level-triggered) */
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mask1   <= 32'h0;
        mask2   <= 32'h0;
        events1 <= 32'h0;
        events2 <= 32'h0;
        rdata   <= 32'h0;
        ack     <= 1'b0;
    end else begin
        /* latch hardware sources */
        events1 <= events1 | src1;
        events2 <= events2 | src2;

        ack <= 1'b0;
        if (we || re) begin
            ack <= 1'b1;
            case (addr[7:0])
                8'h20: begin  /* IntEvents1 */
                    if (re)  rdata <= events1;
                    if (we)  events1 <= events1 & ~wdata;  /* write-to-clear */
                end
                8'h24: begin  /* IntMask1 */
                    if (re)  rdata <= mask1;
                    if (we)  mask1 <= wdata;
                end
                8'h28: begin  /* IntClear1 */
                    if (we)  events1 <= events1 & ~wdata;
                    if (re)  rdata <= 32'h0;
                end
                8'h2C: begin  /* IntLevels1 (read-only) */
                    if (re)  rdata <= src1;
                end
                8'h30: begin  /* IntEvents2 */
                    if (re)  rdata <= events2;
                    if (we)  events2 <= events2 & ~wdata;
                end
                8'h34: begin  /* IntMask2 */
                    if (re)  rdata <= mask2;
                    if (we)  mask2 <= wdata;
                end
                8'h38: begin  /* IntClear2 */
                    if (we)  events2 <= events2 & ~wdata;
                    if (re)  rdata <= 32'h0;
                end
                8'h3C: begin  /* IntLevels2 */
                    if (re)  rdata <= src2;
                end
                default: begin
                    if (re)  rdata <= 32'h0;
                end
            endcase
        end
    end
end

assign irq_out = |(events1 & mask1) | |(events2 & mask2);

endmodule
