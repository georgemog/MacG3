/*
 * ragepro_stub.v -- ATI 3D Rage Pro PCI config stub
 *
 * Phase 2: enough PCI config space for the ROM's probe to complete
 * without master-abort.  The Heathrow Grackle device 2 (Rage Pro) is
 * enumerated by the ROM; without a response the ROM logs an error.
 *
 * PCI config space (accessed via Grackle CONFIG_ADDR/DATA):
 *   dev 2 fn 0:
 *     0x00  Vendor/Device ID  0x4754 1002  (ATI Rage Pro = 0x4754, vendor 0x1002)
 *     0x04  Command/Status    bus master + memory space
 *     0x08  Class/RevID       0x03000000 (display controller), rev 0x5C
 *     0x10  BAR0              aperture base (init 0, ROM programs it)
 *
 * This stub is instantiated in macg3_top.v and exports its config
 * registers to the Grackle module via a simple port.
 *
 * Note: the full Rage Pro software model is in sim/ragepro/ (Phase 5a).
 * This stub only handles PCI enumeration so POST completes.
 */
`include "macg3_bus.vh"

module ragepro_stub (
    input  wire        clk,
    input  wire        rst_n,

    /* PCI config register read (called by grackle for dev 2 config) */
    input  wire [5:0]  cfg_reg6,    /* bits [7:2] of config offset */
    input  wire [31:0] cfg_wdata,
    input  wire        cfg_we,
    output wire [31:0] cfg_rdata
);

reg [31:0] bar0;
reg [31:0] cmd_status;

assign cfg_rdata =
    (cfg_reg6 == 6'h00) ? 32'h47541002 :  /* Rage Pro, ATI */
    (cfg_reg6 == 6'h01) ? cmd_status :
    (cfg_reg6 == 6'h02) ? 32'h0300005C :  /* display ctrl, rev 0x5C */
    (cfg_reg6 == 6'h04) ? bar0 :
    32'hFFFFFFFF;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        bar0       <= 32'h0;
        cmd_status <= 32'h00000006;
    end else if (cfg_we) begin
        case (cfg_reg6)
            6'h01: cmd_status <= cfg_wdata;
            6'h04: bar0       <= cfg_wdata & 32'hFF000000;
            default: ;
        endcase
    end
end

endmodule
