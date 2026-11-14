/*
 * grackle.v -- Motorola MPC106 Grackle (PCI host bridge) model
 *
 * Implements:
 *   PCI Configuration Space Map B
 *     CONFIG_ADDR  0xFEC00000  (CF8-style, little-endian: stwbrx)
 *     CONFIG_DATA  0xFEE00000  (read/write selected register)
 *   Grackle own config registers (dev 0, fn 0):
 *     0x00  Vendor/Device ID     0x00021057 (Motorola MPC106)
 *     0x04  Command/Status
 *     0x08  Class/RevID          host bridge, rev 0x40
 *     0xA8  PICR1                processor interface control 1
 *     0xAC  PICR2                processor interface control 2
 *     0x70  PMCR1                power management control
 *     0xF0  MCCR1..MCCR4         memory controller configuration
 *     0xF4..0xFC
 *   Heathrow config (dev 1, fn 0):
 *     0x00  Vendor/Device ID     0x0017106B (Apple Heathrow)
 *     0x04  Command/Status
 *     0x10  BAR0                 programmed to 0xF3000000 by ROM
 *   All other devices: master-abort (all-ones read)
 *   ROM decode signal: rom_access when addr in [rom_base, rom_top]
 *
 * Address map:
 *   Guest PA 0xFEC00000 = CONFIG_ADDR register (write)
 *   Guest PA 0xFEE00000 = CONFIG_DATA register (r/w)
 *   Guest PA 0xFFF00000..0xFFFFFFFF = ROM (4 MB, via rom_access)
 *   Guest PA 0xFFC00000..0xFFF00000-1 = ROM lower half (4 MB total)
 *
 * Bus interface: synchronous, 1-cycle access.
 * Data in/out in PPC (big-endian) significance.
 *
 * The ROM is not decoded here (handled in macg3_top.v as a direct
 * pointer bypass); this module asserts rom_space when it detects a
 * ROM-range access so the top can flag it.
 */
`include "macg3_bus.vh"

module grackle (
    input  wire        clk,
    input  wire        rst_n,

    /* CPU bus slave (address decoder already gated; we always see
       accesses in our range) */
    input  wire [31:0] addr,
    input  wire [31:0] wdata,     /* PPC significance */
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    input  wire [1:0]  size,      /* 0=byte,1=hword,2=word */
    output reg         ack,
    output reg         err,

    /* Heathrow BAR decoded value (output for macg3_top address
       decoder to pick up Heathrow base address) */
    output reg  [31:0] heathrow_bar,

    /* ROM address range: 0xFFC00000..0xFFFFFFFF (8 MB window) */
    output wire        rom_space
);

/* PCI config address latch (little-endian CF8 register) */
reg [31:0] cfg_addr_le;   /* little-endian as written by stwbrx */

/* Convert from PPC-significance 32-bit to little-endian 32-bit */
function [31:0] ppc_to_le;
    input [31:0] v;
    ppc_to_le = {v[7:0], v[15:8], v[23:16], v[31:24]};
endfunction

/* CONFIG_ADDR decoded fields (from little-endian value) */
wire        cfg_en   = cfg_addr_le[31];
wire [4:0]  cfg_dev  = cfg_addr_le[15:11];
wire [2:0]  cfg_fn   = cfg_addr_le[10:8];
wire [7:2]  cfg_reg6 = cfg_addr_le[7:2];   /* dword offset >> 2 */

/* Grackle (dev 0) register file */
reg [31:0] grackle_picr1;
reg [31:0] grackle_picr2;
reg [31:0] grackle_pmcr1;
reg [31:0] grackle_mccr1;
reg [31:0] grackle_mccr2;
reg [31:0] grackle_mccr3;
reg [31:0] grackle_mccr4;
reg [31:0] grackle_cmd_status;

/* Heathrow (dev 1) config registers */
reg [31:0] heathrow_cmd_status;

/* ATI Rage Pro (dev 2) config registers */
reg [31:0] ragepro_bar0;
reg [31:0] ragepro_cmd_status;

/* ROM decode: covers 0xFFC00000..0xFFFFFFFF (8 MB max) */
assign rom_space = (addr >= 32'hFFC00000);

/* CONFIG_DATA read mux (combinatorial) */
function [31:0] cfg_read_dev0;
    input [5:0] reg6;   /* bits [7:2] of config offset */
    case (reg6)
        6'h00: cfg_read_dev0 = 32'h00021057; /* vendor 0x1057 Motorola, dev 0x0002 MPC106 */
        6'h01: cfg_read_dev0 = grackle_cmd_status;
        6'h02: cfg_read_dev0 = 32'h06000040; /* class=host bridge (0x0600), rev 0x40 */
        6'h2A: cfg_read_dev0 = grackle_picr1;  /* 0xA8/4 = 0x2A */
        6'h2B: cfg_read_dev0 = grackle_picr2;  /* 0xAC/4 = 0x2B */
        6'h1C: cfg_read_dev0 = grackle_pmcr1;  /* 0x70/4 = 0x1C */
        6'h3C: cfg_read_dev0 = grackle_mccr1;  /* 0xF0/4 = 0x3C */
        6'h3D: cfg_read_dev0 = grackle_mccr2;
        6'h3E: cfg_read_dev0 = grackle_mccr3;
        6'h3F: cfg_read_dev0 = grackle_mccr4;
        default: cfg_read_dev0 = 32'hFFFFFFFF;
    endcase
endfunction

function [31:0] cfg_read_dev1;
    input [5:0] reg6;
    case (reg6)
        6'h00: cfg_read_dev1 = 32'h0017106B; /* Apple Heathrow */
        6'h01: cfg_read_dev1 = heathrow_cmd_status;
        6'h04: cfg_read_dev1 = heathrow_bar; /* BAR0 offset 0x10/4=0x04 */
        default: cfg_read_dev1 = 32'hFFFFFFFF;
    endcase
endfunction

function [31:0] cfg_read_dev2;
    input [5:0] reg6;
    case (reg6)
        6'h00: cfg_read_dev2 = 32'h47541002; /* ATI vendor 0x1002, Rage Pro 0x4754 */
        6'h01: cfg_read_dev2 = ragepro_cmd_status;
        6'h02: cfg_read_dev2 = 32'h03000005; /* class=display, rev 0x5C → 0x0300005C
                                                 Note: rev in LE is bits[7:0] */
        6'h04: cfg_read_dev2 = ragepro_bar0;  /* BAR0 at 0x10 */
        default: cfg_read_dev2 = 32'hFFFFFFFF;
    endcase
endfunction

/* CONFIG_DATA read (the value is in little-endian; convert to PPC) */
wire [31:0] cfg_data_le;
assign cfg_data_le =
    (!cfg_en)                   ? 32'hFFFFFFFF :
    (cfg_dev == 5'd0 && cfg_fn == 3'd0) ? cfg_read_dev0(cfg_reg6) :
    (cfg_dev == 5'd1 && cfg_fn == 3'd0) ? cfg_read_dev1(cfg_reg6) :
    (cfg_dev == 5'd2 && cfg_fn == 3'd0) ? cfg_read_dev2(cfg_reg6) :
                                           32'hFFFFFFFF;

/* Bus access handler */
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        cfg_addr_le       <= 32'h0;
        grackle_picr1     <= 32'hFF148108; /* typical reset default */
        grackle_picr2     <= 32'h00000000;
        grackle_pmcr1     <= 32'h00000000;
        grackle_mccr1     <= 32'hFF820000; /* 1 bank, some default */
        grackle_mccr2     <= 32'h00000000;
        grackle_mccr3     <= 32'h00000000;
        grackle_mccr4     <= 32'h00000000;
        grackle_cmd_status<= 32'h00000006; /* bus master + memory space */
        heathrow_bar      <= 32'hF3000000; /* pre-programmed default */
        heathrow_cmd_status<= 32'h00000000;
        ragepro_bar0      <= 32'h00000000;
        ragepro_cmd_status<= 32'h00000000;
        rdata             <= 32'h0;
        ack               <= 1'b0;
        err               <= 1'b0;
    end else begin
        ack <= 1'b0;
        err <= 1'b0;

        if (we || re) begin
            ack <= 1'b1;

            /* CONFIG_ADDR write (0xFEC00000) */
            if (addr == 32'hFEC00000 && we) begin
                cfg_addr_le <= ppc_to_le(wdata);
            end

            /* CONFIG_DATA access (0xFEE00000) */
            else if (addr == 32'hFEE00000) begin
                if (re) begin
                    rdata <= ppc_to_le(cfg_data_le); /* back to PPC sig */
                end
                if (we && cfg_en) begin
                    /* Write to config register */
                    if (cfg_dev == 5'd0 && cfg_fn == 3'd0) begin
                        case (cfg_reg6)
                            6'h01: grackle_cmd_status <= ppc_to_le(wdata);
                            6'h2A: grackle_picr1 <= ppc_to_le(wdata);
                            6'h2B: grackle_picr2 <= ppc_to_le(wdata);
                            6'h1C: grackle_pmcr1 <= ppc_to_le(wdata);
                            6'h3C: grackle_mccr1 <= ppc_to_le(wdata);
                            6'h3D: grackle_mccr2 <= ppc_to_le(wdata);
                            6'h3E: grackle_mccr3 <= ppc_to_le(wdata);
                            6'h3F: grackle_mccr4 <= ppc_to_le(wdata);
                            default: ;
                        endcase
                    end else if (cfg_dev == 5'd1 && cfg_fn == 3'd0) begin
                        case (cfg_reg6)
                            6'h01: heathrow_cmd_status <= ppc_to_le(wdata);
                            /* BAR0 write (offset 0x10): update heathrow_bar
                               ROM writes 0x000000F3 in PPC sig = 0xF3000000 LE */
                            6'h04: heathrow_bar <= ppc_to_le(wdata) & 32'hFFFFFFF0;
                            default: ;
                        endcase
                    end else if (cfg_dev == 5'd2 && cfg_fn == 3'd0) begin
                        case (cfg_reg6)
                            6'h01: ragepro_cmd_status <= ppc_to_le(wdata);
                            6'h04: ragepro_bar0 <= ppc_to_le(wdata) & 32'hFFFFFFF0;
                            default: ;
                        endcase
                    end
                end
            end

            else begin
                /* Address in our range but not known: master abort */
                rdata <= 32'hFFFFFFFF;
                err   <= 1'b0; /* return all-ones, not an exception */
            end
        end
    end
end

endmodule
