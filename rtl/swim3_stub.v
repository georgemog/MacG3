/*
 * swim3_stub.v -- SWIM3 floppy controller stub (Heathrow +0x15000)
 *
 * Phase 2: returns 0 for all reads.  The ROM probes SWIM3 for the
 * floppy drive; without a response it logs a note and continues.
 */
`include "macg3_bus.vh"

module swim3_stub (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack
);

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0;
        ack   <= 1'b0;
    end else begin
        ack <= 1'b0;
        if (we || re) begin
            ack   <= 1'b1;
            rdata <= 32'h0;
        end
    end
end

endmodule
