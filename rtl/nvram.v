/*
 * nvram.v -- 8 KB NVRAM (Heathrow +0x60000)
 *
 * On the Beige G3 the NVRAM is a 8192-byte NV-RAM chip accessed via
 * the Heathrow MacIO aperture.  Open Firmware stores its configuration
 * variables here (including "auto-boot?" and "boot-device").
 *
 * Address mapping: Heathrow BAR + 0x60000 + (byte_offset * 16)
 * i.e. every byte of NVRAM occupies 16 bytes of bus space; only the
 * first byte of each 16-byte cell is used.
 *
 * Phase 2: implement as a simple byte array.
 * Initial contents: 0xFF (erased).  The sim can override this by
 * loading a saved NVRAM image (see sim/sim_top.cpp nvram_load()).
 * When the ROM first boots with blank NVRAM, Open Firmware will
 * initialise the partition and set default variables.
 *
 * To get "auto-boot? false" you can either:
 *   a) Boot once with a blank NVRAM image, let OF set up its default
 *      partition, then at the OF "ok" prompt type:
 *         setenv auto-boot? false  (enter key)
 *         bye
 *      and save the NVRAM image: sim/tools/save_nvram.sh
 *   b) Use the pre-built nvram_ab_false.bin from sim/data/ (provided
 *      with Phase 2 results).
 *
 * References:
 *   Apple NVRAM Partition format (Technical Note HW26)
 *   Linux drivers/char/nvram.c, arch/powerpc/platforms/powermac/nvram.c
 */
`include "macg3_bus.vh"

module nvram (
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

/* 8 KB NVRAM array */
reg [7:0] mem [0:8191];

/* Each NVRAM byte occupies 16 bytes of bus space.
   NVRAM byte index = (addr - 0x60000) / 16
   The offset from heathrow BAR seen here is already offset by 0x60000
   in the top-level decoder, so addr here is the raw sub-offset.
   We receive addr[23:0] relative to heathrow BAR, so:
   nvram_idx = addr[16:4]  (addr[23:17] should be 0, addr[3:0] ignored) */
wire [12:0] nv_idx = addr[16:4];  /* 13-bit index into 8K array */

integer i;

initial begin
    for (i = 0; i < 8192; i = i + 1)
        mem[i] = 8'hFF;
end

/* memory port without reset, so synthesis maps it to block RAM */
reg [7:0] q;
always @(posedge clk) begin
    if (we) mem[nv_idx] <= wdata[7:0];
    q <= mem[nv_idx];
end

/* rdata/ack one clock after the access, as before (q holds the old byte
   on a write, which nobody reads) */
always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        ack <= 1'b0;
    else
        ack <= we || re;
end
always @(*) rdata = {24'h0, q};

endmodule
