/*
 * dbdma.v -- Apple DBDMA engine stub (Heathrow +0x8000)
 *
 * Phase 2: register-file stub only.  Each channel has 8 32-bit
 * registers.  No actual DMA transfers; accepting writes keeps the
 * ROM from getting master-abort errors when it clears the channels.
 *
 * Channel layout (8 channels × 0x200 bytes = 0x1000 total):
 *   channel N base = DBDMA_BASE + N * 0x200
 *   +0x00  CONTROL   (w: set/clear bits, r: status)
 *   +0x04  STATUS    (r: current status)
 *   +0x08  CMDPTR_HI (r/w: command list physical address high)
 *   +0x0C  CMDPTR    (r/w: command list physical address)
 *   +0x10  INTR_SEL  (r/w: interrupt select)
 *   +0x14  BRANCH_SEL(r/w: branch select)
 *   +0x18  WAIT_SEL  (r/w: wait select)
 *   +0x1C  XFER_MODE (r/w: transfer mode)
 *
 * STATUS bits (returned on read of CONTROL/STATUS):
 *   bit 23: ACTIVE  = 0 (channel idle)
 *   bit 24: DEAD    = 0
 *   bit 25: WAKE    = 0
 *   bit 27: RUN     = 0
 *   rest    = 0
 *
 * References:
 *   Apple DBDMA Developer Note (1996)
 *   Linux drivers/dma/ppc/mpc5200_pcp.c, arch/powerpc/include/asm/dbdma.h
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

/* 8 channels × 8 regs each = 64 32-bit registers */
reg [31:0] ch_regs [0:63];

/* Channel and register select from address:
   addr[11:9] = channel (0..7) relative to DBDMA base
   addr[4:2]  = register within channel (0..7) */
wire [2:0] ch_num = addr[11:9];
wire [2:0] reg_num = addr[4:2];
wire [5:0] reg_idx = {ch_num, reg_num};

integer i;

initial begin
    for (i = 0; i < 64; i = i + 1)
        ch_regs[i] = 32'h0;
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        rdata <= 32'h0;
        ack   <= 1'b0;
        for (i = 0; i < 64; i = i + 1)
            ch_regs[i] <= 32'h0;
    end else begin
        ack <= 1'b0;
        if (we || re) begin
            ack <= 1'b1;
            if (re)
                rdata <= ch_regs[reg_idx];
            if (we) begin
                /* CONTROL write: upper 16 bits are "set" mask,
                   lower 16 bits are "clear" mask (Apple DBDMA spec) */
                if (reg_num == 3'd0)
                    ch_regs[reg_idx] <= (ch_regs[reg_idx] | {16'h0, wdata[31:16]}) &
                                        ~{16'h0, wdata[15:0]};
                else
                    ch_regs[reg_idx] <= wdata;
            end
        end
    end
end

endmodule
