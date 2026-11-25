/*
 * ragepro_fit.v -- standalone Quartus fit of the Rage Pro RTL (resource and
 * timing estimate only, not part of the core). Every port is registered and
 * placed on a virtual pin, so the numbers are the card's own logic at
 * clk_sys (66.67 MHz), 6 MB VRAM.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
module ragepro_fit (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        pci_req, pci_cfg, pci_io, pci_we,
    input  wire [31:0] pci_addr, pci_wdata,
    input  wire [1:0]  pci_size,
    output reg  [31:0] pci_rdata,
    output reg         pci_ack, pci_devsel, irq,
    input  wire [2:0]  sense_std,
    input  wire [5:0]  sense_ext,
    output reg         vr_req, vr_we,
    output reg  [20:0] vr_addr,
    output reg  [31:0] vr_wdata,
    output reg  [3:0]  vr_be,
    output reg  [5:0]  vr_len,
    input  wire        vr_ack, vr_rvalid,
    input  wire [31:0] vr_rdata,
    output reg         pix_stb, pix_de, pix_hs, pix_vs, pix_sof,
    output reg  [7:0]  pix_r, pix_g, pix_b
);
reg        i_req, i_cfg, i_io, i_we, i_vack, i_rvalid, i_rst;
reg [31:0] i_addr, i_wdata, i_rdata;
reg [1:0]  i_size;
reg [2:0]  i_sstd;
reg [5:0]  i_sext;
always @(posedge clk) begin
    i_rst <= rst_n;
    i_req <= pci_req; i_cfg <= pci_cfg; i_io <= pci_io; i_we <= pci_we;
    i_addr <= pci_addr; i_wdata <= pci_wdata; i_size <= pci_size;
    i_sstd <= sense_std; i_sext <= sense_ext;
    i_vack <= vr_ack; i_rvalid <= vr_rvalid; i_rdata <= vr_rdata;
end
wire [31:0] o_rdata, o_vwdata;
wire        o_ack, o_devsel, o_irq, o_vreq, o_vwe, o_stb, o_de, o_hs, o_vs, o_sof;
wire [20:0] o_vaddr;
wire [3:0]  o_vbe;
wire [5:0]  o_vlen;
wire [7:0]  o_r, o_g, o_b;
ragepro #(.VRAM_SIZE(6*1024*1024)) u_card (
    .clk(clk), .rst_n(i_rst),
    .pci_req(i_req), .pci_cfg(i_cfg), .pci_io(i_io), .pci_we(i_we), .pci_addr(i_addr),
    .pci_wdata(i_wdata), .pci_size(i_size), .pci_rdata(o_rdata), .pci_ack(o_ack),
    .pci_devsel(o_devsel), .irq(o_irq), .sense_std(i_sstd), .sense_ext(i_sext),
    .vr_req(o_vreq), .vr_we(o_vwe), .vr_addr(o_vaddr), .vr_wdata(o_vwdata), .vr_be(o_vbe),
    .vr_len(o_vlen), .vr_ack(i_vack), .vr_rvalid(i_rvalid), .vr_rdata(i_rdata),
    .pix_stb(o_stb), .pix_r(o_r), .pix_g(o_g), .pix_b(o_b), .pix_de(o_de), .pix_hs(o_hs),
    .pix_vs(o_vs), .pix_sof(o_sof), .dbg_idle(), .dbg_quiet(), .dbg_underflow()
);
always @(posedge clk) begin
    pci_rdata <= o_rdata; pci_ack <= o_ack; pci_devsel <= o_devsel; irq <= o_irq;
    vr_req <= o_vreq; vr_we <= o_vwe; vr_addr <= o_vaddr; vr_wdata <= o_vwdata; vr_be <= o_vbe; vr_len <= o_vlen;
    pix_stb <= o_stb; pix_de <= o_de; pix_hs <= o_hs; pix_vs <= o_vs; pix_sof <= o_sof;
    pix_r <= o_r; pix_g <= o_g; pix_b <= o_b;
end
endmodule
