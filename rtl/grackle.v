/*
 * grackle.v -- Motorola MPC106 "Grackle" host bridge, configuration side
 *
 * Address map B (as programmed by the Beige G3 ROM):
 *   0xFEC00000-0xFEDFFFFF  CONFIG_ADDR (little-endian CF8 layout; the ROM
 *                          writes it with stwbrx)
 *   0xFEE00000-0xFEEFFFFF  CONFIG_DATA (byte lane = addr[1:0])
 *
 * Bus 0 devices (Gossamer):
 *   dev 0x00  MPC106 itself: vendor 0x1057, device 0x0002, rev 0x40,
 *             class 0x060000. Full 256-byte register file (memory
 *             start/end 0x80-0x9C, bank enable 0xA0, PICR1/2 0xA8/0xAC,
 *             error regs 0xC0-0xCF, MCCR1-4 0xF0-0xFC ...) with the
 *             ID/class bytes read-only. Reset values: PMCR1/ODCR as the
 *             MPC106 manual, PICR1 0xFF100010, PICR2 0x000C060C, MCCR1
 *             0xFF820000, MCCR4 0x00100000.
 *   dev 0x10  Heathrow (Mac I/O): vendor 0x106B, device 0x0010, class
 *             0xFF0000, BAR0 = 512 KB memory window (0xFFF80000 mask).
 *             BAR0 drives heathrow_bar for the top-level decoder.
 *   dev 0x12  ATI Rage Pro: with RAGEPRO_PRESENT=1 the config cycle goes
 *             out on the ext_cfg_* port (the PCI target outside this
 *             module: the C++ model in the sim, the Rage Pro RTL later);
 *             ext_cfg_off = register byte offset, data in the same bus
 *             format as below; the target answers with ext_cfg_ack and
 *             ext_cfg_devsel (0 = no device: all ones).
 *   others    master abort: reads all ones, writes ignored.
 *
 * Config space is stored as bytes in PCI (little-endian) order. Bus data
 * is right-justified, PPC significance: a 4-byte read at offset 0 returns
 * {b0,b1,b2,b3}, i.e. the byte-swapped register (lwbrx in the ROM swaps
 * it back); 2-byte reads return {b[o],b[o+1]}; byte reads b[o].
 */
`include "macg3_bus.vh"

module grackle #(
    parameter RAGEPRO_PRESENT = 0
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    input  wire        we,
    input  wire        re,
    input  wire [1:0]  size,      /* 0=byte,1=hword,2=word */
    output reg         ack,
    output reg         err,

    output wire [31:0] heathrow_bar,
    output wire        rom_space,

    /* external config target (dev 0x12) */
    output reg         ext_cfg_req,       /* held until ext_cfg_ack */
    output reg         ext_cfg_we,
    output reg  [7:0]  ext_cfg_off,
    output reg  [1:0]  ext_cfg_size,
    output reg  [31:0] ext_cfg_wdata,
    input  wire [31:0] ext_cfg_rdata,
    input  wire        ext_cfg_ack,
    input  wire        ext_cfg_devsel
);

assign rom_space = (addr >= 32'hFFC00000);

/* ------------------------------------------------------------------ */
/* Config spaces                                                        */
/* ------------------------------------------------------------------ */
reg [7:0] g  [0:255];     /* MPC106 */
reg [7:0] h  [0:63];      /* Heathrow */
reg [31:0] cfg_addr;      /* CONFIG_ADDR, as a little-endian value */

wire        cfg_en  = cfg_addr[31];
wire [7:0]  cfg_bus = cfg_addr[23:16];
wire [4:0]  cfg_dev = cfg_addr[15:11];
wire [2:0]  cfg_fn  = cfg_addr[10:8];
wire [7:0]  cfg_reg = {cfg_addr[7:2], 2'b00};

localparam [1:0] D_NONE = 2'd0, D_G = 2'd1, D_H = 2'd2, D_A = 2'd3;
wire [1:0] sel = (!cfg_en || cfg_bus != 8'd0 || cfg_fn != 3'd0) ? D_NONE :
                 (cfg_dev == 5'h00) ? D_G :
                 (cfg_dev == 5'h10) ? D_H :
                 (cfg_dev == 5'h12 && RAGEPRO_PRESENT != 0) ? D_A : D_NONE;

assign heathrow_bar = {h[8'h13], h[8'h12], h[8'h11] & 8'hF8, 8'h00};

function [7:0] rd_byte(input [1:0] d, input [7:0] o);
    case (d)
        D_G:     rd_byte = g[o];
        D_H:     rd_byte = (o < 8'd64) ? h[o[5:0]] : 8'h00;
        default: rd_byte = 8'hFF;
    endcase
endfunction

/* Read-only bytes (IDs, class, header type, status low byte) */
function ro_byte(input [7:0] o);
    ro_byte = (o <= 8'h03) || (o >= 8'h08 && o <= 8'h0B) || (o == 8'h0E) ||
              (o == 8'h06);
endfunction

/* BAR size masks: bits that stay 0 in each byte of a BAR */
function [7:0] h_mask(input [5:0] o);
    case (o)
        6'h10: h_mask = 8'h00;  6'h11: h_mask = 8'h00;   /* 512 KB */
        6'h12: h_mask = 8'hF8;  6'h13: h_mask = 8'hFF;
        default: h_mask = 8'hFF;
    endcase
endfunction

/* Access geometry */
wire [1:0] boff  = addr[1:0];
wire [2:0] nbyte = (size == 2'd0) ? 3'd1 : (size == 2'd1) ? 3'd2 : 3'd4;
wire       is_ca = (addr[31:21] == 11'b1111_1110_110);   /* FEC00000-FEDFFFFF */
wire       is_cd = (addr[31:20] == 12'hFEE);

integer i;
reg [7:0]  o;
reg [31:0] acc;
reg [7:0]  b;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        for (i = 0; i < 256; i = i + 1) g[i] = 8'h00;
        for (i = 0; i < 64; i = i + 1) h[i] = 8'h00;
        /* MPC106 */
        g[8'h00] = 8'h57; g[8'h01] = 8'h10; g[8'h02] = 8'h02; g[8'h03] = 8'h00;
        g[8'h04] = 8'h06; g[8'h06] = 8'h80;
        g[8'h08] = 8'h40; g[8'h0B] = 8'h06;
        g[8'h70] = 8'h00; g[8'h72] = 8'h00; g[8'h73] = 8'hCD;
        {g[8'hAB], g[8'hAA], g[8'hA9], g[8'hA8]} = 32'hFF100010;
        {g[8'hAF], g[8'hAE], g[8'hAD], g[8'hAC]} = 32'h000C060C;
        {g[8'hF3], g[8'hF2], g[8'hF1], g[8'hF0]} = 32'hFF820000;
        {g[8'hFF], g[8'hFE], g[8'hFD], g[8'hFC]} = 32'h00100000;
        /* Heathrow: BAR0 preset to 0xF3000000 (the ROM reprograms it) */
        h[8'h00] = 8'h6B; h[8'h01] = 8'h10; h[8'h02] = 8'h10; h[8'h03] = 8'h00;
        h[8'h08] = 8'h01; h[8'h0B] = 8'hFF;
        h[8'h13] = 8'hF3;
        cfg_addr = 32'h0;
        rdata <= 32'h0;
        ack   <= 1'b0;
        err   <= 1'b0;
        ext_cfg_req   <= 1'b0;
        ext_cfg_we    <= 1'b0;
        ext_cfg_off   <= 8'h0;
        ext_cfg_size  <= 2'd0;
        ext_cfg_wdata <= 32'h0;
    end else begin
        ack <= 1'b0;
        err <= 1'b0;
        if (ext_cfg_req && ext_cfg_ack) begin
            ext_cfg_req <= 1'b0;
            ack   <= 1'b1;
            rdata <= ext_cfg_devsel ? ext_cfg_rdata : 32'hFFFFFFFF;
        end
        if ((we || re) && is_cd && sel == D_A) begin
            ext_cfg_req   <= 1'b1;
            ext_cfg_we    <= we;
            ext_cfg_off   <= cfg_reg + {6'd0, boff};
            ext_cfg_size  <= size;
            ext_cfg_wdata <= wdata;
        end else if (we || re) begin
            ack <= 1'b1;
            if (is_ca) begin
                if (we) cfg_addr = {wdata[7:0], wdata[15:8], wdata[23:16], wdata[31:24]};
                if (re) rdata <= {cfg_addr[7:0], cfg_addr[15:8], cfg_addr[23:16], cfg_addr[31:24]};
            end else if (is_cd) begin
                /* loop over the four byte lanes of the dword (constant low
                   address bits per lane: one 64-entry decode per lane);
                   an access never crosses the dword (PCI config) */
                if (re) begin
                    acc = 32'h0;
                    for (i = 0; i < 4; i = i + 1)
                        if (i >= boff && i < boff + nbyte)
                            acc = {acc[23:0], rd_byte(sel, {cfg_reg[7:2], i[1:0]})};
                    rdata <= acc;
                end
                if (we) begin
                    for (i = 0; i < 4; i = i + 1)
                        if (i >= boff && i < boff + nbyte) begin
                            o = {cfg_reg[7:2], i[1:0]};
                            b = wdata >> (8 * (boff + nbyte - 1 - i));
                            case (sel)
                                D_G: if (!ro_byte(o)) g[o] = b;
                                D_H: if (o < 8'd64 && !ro_byte(o)) h[o[5:0]] = b & h_mask(o[5:0]);
                                default: ;
                            endcase
                        end
                end
            end else
                rdata <= 32'hFFFFFFFF;
        end
    end
end

endmodule
