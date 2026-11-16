/*
 * dbdma.v -- Apple DBDMA channel registers (Heathrow +0x8000..+0x9FFF)
 *
 * Register model only: no command-list engine yet, so a channel never
 * becomes ACTIVE (no transfers, no interrupts).
 *
 * Channels are 0x100 apart (Heathrow: +0x8000 SCSI, +0x8100 floppy,
 * +0x8200/+0x8300 Ethernet tx/rx, +0x8400..+0x8700 ESCC A/B tx/rx,
 * +0x8800 audio out, +0x8900 audio in, +0x8B00/+0x8C00 IDE 0/1);
 * 32 slots decoded. Per channel (little-endian registers):
 *   +0x00  ChannelControl  write: bits 31:16 = mask, 15:0 = value;
 *                          control bits RUN 15, PAUSE 14, FLUSH 13 (self-
 *                          clearing), WAKE 12, S7..S0 7:0
 *   +0x04  ChannelStatus   read: RUN/PAUSE/WAKE/S bits as set, ACTIVE (10),
 *                          DEAD (11), BT, flags = 0
 *   +0x08  CommandPtrHi, +0x0C CommandPtrLo, +0x10 InterruptSelect,
 *   +0x14  BranchSelect,  +0x18 WaitSelect,  +0x1C reserved: plain r/w
 * Bus data is in PPC significance; control/status are byte-swapped to the
 * little-endian register value. Example from POST (audio out, startup
 * chime): W4 +0x880C 2000e0ff (CommandPtrLo = ffe00020, a command list in
 * ROM), W4 +0x8800 008000f0 (mask f000, set RUN), R4 +0x8804 -> 00800000
 * here; DingusPPC returns 00840000 (RUN | ACTIVE) for ~78k polls while the
 * chime plays (P2-3 diff), then 00800000.
 */
`include "macg3_bus.vh"

module dbdma (
    input  wire        clk,
    input  wire        rst_n,

    /* bus slave; addr is offset from heathrow BAR */
    input  wire [23:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    output reg         ack
);

function [31:0] bswap(input [31:0] v);
    bswap = {v[7:0], v[15:8], v[23:16], v[31:24]};
endfunction

/* 32 channel slots x 8 regs; reg 0 holds the control/status bits (LE) */
reg [31:0] ch_regs [0:255];
wire [4:0] ch_num  = addr[12:8];
wire [2:0] reg_num = addr[4:2];
wire [7:0] reg_idx = {ch_num, reg_num};
wire [7:0] ctl_idx = {ch_num, 3'd0};
wire [31:0] wle    = bswap(wdata);
localparam [15:0] CTL_BITS = 16'hD0FF;   /* RUN, PAUSE, WAKE, S7..S0 (FLUSH self-clears) */

integer i;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0;
        ack   <= 1'b0;
        for (i = 0; i < 256; i = i + 1)
            ch_regs[i] <= 32'h0;
    end else begin
        ack <= 1'b0;
        if (we || re) begin
            ack <= 1'b1;
            if (re) begin
                case (reg_num)
                    3'd0:    rdata <= 32'h0;
                    3'd1:    rdata <= bswap({16'h0, ch_regs[ctl_idx][15:0] & CTL_BITS});
                    default: rdata <= ch_regs[reg_idx];
                endcase
            end
            if (we) begin
                case (reg_num)
                    3'd0: ch_regs[ctl_idx] <= {16'h0,
                              (ch_regs[ctl_idx][15:0] & ~wle[31:16]) | (wle[15:0] & wle[31:16])};
                    3'd1: ;                                  /* status is read-only */
                    default: ch_regs[reg_idx] <= wdata;
                endcase
            end
        end
    end
end

endmodule
