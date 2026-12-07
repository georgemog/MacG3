/*
 * ragepro_sys.v -- ATI Rage Pro card + its DDR3 VRAM controller: the unit
 * that sits on the macg3_top pci_* target port on the board
 * (fpga/rtl/macg3_fpga.v) and is the Verilated top in the sim
 * (sim/ragepro/ragepro_rtl.cc serves the Avalon port from a byte array).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro_sys #(
    parameter        VRAM_SIZE  = 2*1024*1024,
    parameter        PIX_NUM    = 9,
    parameter        PIX_DEN    = 20,
    parameter        PIX_DYN    = 0,      /* 1: pixel clock from the PLL registers */
    parameter [16:0] PIX_K        = 17'd28151,
    parameter [16:0] PIX_CAP      = 17'd65536,
    parameter [16:0] PIX_CAP_DEEP = 17'd43691,
    parameter        SCAN_BURST = 32,
    parameter [31:0] VRAM_BASE  = 32'h3C000000
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        pci_req,
    input  wire        pci_cfg,
    input  wire        pci_io,
    input  wire        pci_we,
    input  wire [31:0] pci_addr,
    input  wire [31:0] pci_wdata,
    input  wire [1:0]  pci_size,
    output wire [31:0] pci_rdata,
    output wire        pci_ack,
    output wire        pci_devsel,
    output wire        irq,

    input  wire [2:0]  sense_std,
    input  wire [5:0]  sense_ext,

    output wire [28:0] ddr_addr,
    output wire [7:0]  ddr_burstcnt,
    output wire        ddr_rd,
    output wire        ddr_we,
    output wire [63:0] ddr_din,
    output wire [7:0]  ddr_be,
    input  wire        ddr_busy,
    input  wire [63:0] ddr_dout,
    input  wire        ddr_dout_ready,

    output wire        pix_stb,
    output wire [7:0]  pix_r,
    output wire [7:0]  pix_g,
    output wire [7:0]  pix_b,
    output wire        pix_de,
    output wire        pix_hs,
    output wire        pix_vs,
    output wire        pix_sof,

    output wire        dbg_idle,          /* card idle and no VRAM command outstanding */
    output wire        dbg_hd_wait,       /* a host-data op waits for words */
    output wire        dbg_quiet,
    output wire        dbg_underflow
);

wire        vr_req, vr_we, vr_ack, vr_rvalid;
wire [20:0] vr_addr;
wire [31:0] vr_wdata, vr_rdata;
wire [3:0]  vr_be;
wire [5:0]  vr_len;
wire        card_idle, card_quiet, vram_busy;
/* bench status: idle / quiet also wait for a posted write still in the
   Avalon command register (the card counts a write done at its ack; the
   Avalon port keeps it in order, so only a direct look at VRAM can tell) */
assign dbg_idle    = card_idle && !vram_busy;
assign dbg_quiet   = card_quiet && !vram_busy;
assign dbg_hd_wait = card_quiet && !card_idle;

ragepro #(.VRAM_SIZE(VRAM_SIZE), .PIX_NUM(PIX_NUM), .PIX_DEN(PIX_DEN), .PIX_DYN(PIX_DYN), .PIX_K(PIX_K),
          .PIX_CAP(PIX_CAP), .PIX_CAP_DEEP(PIX_CAP_DEEP), .SCAN_BURST(SCAN_BURST)) u_card (
    .clk(clk), .rst_n(rst_n),
    .pci_req(pci_req), .pci_cfg(pci_cfg), .pci_io(pci_io), .pci_we(pci_we),
    .pci_addr(pci_addr), .pci_wdata(pci_wdata), .pci_size(pci_size),
    .pci_rdata(pci_rdata), .pci_ack(pci_ack), .pci_devsel(pci_devsel), .irq(irq),
    .sense_std(sense_std), .sense_ext(sense_ext),
    .vr_req(vr_req), .vr_we(vr_we), .vr_addr(vr_addr), .vr_wdata(vr_wdata), .vr_be(vr_be),
    .vr_len(vr_len), .vr_ack(vr_ack), .vr_rvalid(vr_rvalid), .vr_rdata(vr_rdata),
    .pix_stb(pix_stb), .pix_r(pix_r), .pix_g(pix_g), .pix_b(pix_b),
    .pix_de(pix_de), .pix_hs(pix_hs), .pix_vs(pix_vs), .pix_sof(pix_sof),
    .dbg_idle(card_idle), .dbg_quiet(card_quiet), .dbg_underflow(dbg_underflow)
);

ragepro_vram #(.BASE(VRAM_BASE)) u_vram (
    .clk(clk), .rst_n(rst_n),
    .vr_req(vr_req), .vr_we(vr_we), .vr_addr(vr_addr), .vr_wdata(vr_wdata), .vr_be(vr_be),
    .vr_len(vr_len), .vr_ack(vr_ack), .vr_rvalid(vr_rvalid), .vr_rdata(vr_rdata),
    .ddr_addr(ddr_addr), .ddr_burstcnt(ddr_burstcnt), .ddr_rd(ddr_rd), .ddr_we(ddr_we),
    .ddr_din(ddr_din), .ddr_be(ddr_be), .ddr_busy(ddr_busy),
    .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_dout_ready),
    .dbg_busy(vram_busy)
);

endmodule
