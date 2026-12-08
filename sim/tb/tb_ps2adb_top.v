/*
 * tb_ps2adb_top.v -- bench top for the ADB input path of the board core:
 * macg3_seam (LW AXI3, G3SEAM_ADB_KEY/_MOUSE) + macg3_ps2adb (hps_io PS/2
 * translator and merge), wired as in fpga/rtl/macg3_fpga.v.
 * Driven by sim/tb/tb_ps2adb.cpp (make -C sim tb_ps2adb).
 */
module tb_ps2adb_top (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [11:0] awid,
    input  wire [20:0] awaddr,
    input  wire [3:0]  awlen,
    input  wire        awvalid,
    output wire        awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wlast,
    input  wire        wvalid,
    output wire        wready,
    output wire [11:0] bid,
    output wire [1:0]  bresp,
    output wire        bvalid,
    input  wire        bready,
    input  wire [11:0] arid,
    input  wire [20:0] araddr,
    input  wire [3:0]  arlen,
    input  wire        arvalid,
    output wire        arready,
    output wire [11:0] rid,
    output wire [31:0] rdata,
    output wire [1:0]  rresp,
    output wire        rlast,
    output wire        rvalid,
    input  wire        rready,

    input  wire [10:0] ps2_key,
    input  wire [24:0] ps2_mouse,

    output wire [7:0]  adb_kbd_code,
    output wire        adb_kbd_stb,
    output wire [7:0]  adb_mouse_dx,
    output wire [7:0]  adb_mouse_dy,
    output wire        adb_mouse_btn,
    output wire        adb_mouse_stb,

    /* a PS/2 event was waiting while the seam strobed (bench coverage) */
    output wire        kbd_collide,
    output wire        mouse_collide,
    output wire        kbd_stall      /* hps_io toggle held: slot full and blocked */
);

wire [7:0] s_kbd_code, s_mouse_dx, s_mouse_dy;
wire       s_kbd_stb, s_mouse_btn, s_mouse_stb;

macg3_seam u_seam (
    .clk(clk), .rst_n(rst_n),
    .awid(awid), .awaddr(awaddr), .awlen(awlen), .awvalid(awvalid), .awready(awready),
    .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
    .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
    .arid(arid), .araddr(araddr), .arlen(arlen), .arvalid(arvalid), .arready(arready),
    .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
    .chip_reset(), .dma_en(), .irq_en(),
    .ram_base(), .ram_size(), .rom_base(), .rom_size(), .irq_addr(),
    .irq(1'b0), .escc_rx_ready(1'b0), .uart_tx_empty(1'b1),
    .pwr_off(1'b0), .pwr_restart(1'b0),
    .bd_addr(), .bd_we(), .bd_wdata(), .bd_rdata(8'h0),
    .mmio_stb(1'b0), .mmio_tmo_stb(1'b0), .mmio_pa(32'h0),
    .dma_stb(1'b0), .dma_err_stb(1'b0), .audio_stb(1'b0), .irqwr_stb(1'b0),
    .dma_err_pa(32'h0), .dma_err_we(1'b0), .dma_err_be(4'h0), .dma_romwr_stb(1'b0),
    .uart_rx_stb(1'b0), .uart_ovr_stb(1'b0), .escc_take_stb(1'b0),
    .con_char(8'h0), .con_stb(1'b0),
    .rx_char(), .rx_stb(),
    .adb_kbd_code(s_kbd_code), .adb_kbd_stb(s_kbd_stb),
    .adb_mouse_dx(s_mouse_dx), .adb_mouse_dy(s_mouse_dy), .adb_mouse_btn(s_mouse_btn),
    .adb_mouse_stb(s_mouse_stb),
    .bk_req(), .bk_sel(), .bk_we(), .bk_addr(), .bk_wdata(),
    .bk_ack(1'b0), .bk_rdata(32'h0),
    .fd_eject(), .fd_insert(), .fd_speed(), .fd_dbg(32'h0), .fd_dbg_cnt(32'h0),
    .fd_trc_arm(), .fd_trc_pop(), .fd_trc_q(32'h0), .fd_trc_n(14'h0),
    .osd_status(32'h000000A5)
);

macg3_ps2adb u_ps2adb (
    .clk(clk), .rst_n(rst_n),
    .ps2_key(ps2_key), .ps2_mouse(ps2_mouse),
    .s_kbd_code(s_kbd_code), .s_kbd_stb(s_kbd_stb),
    .s_mouse_dx(s_mouse_dx), .s_mouse_dy(s_mouse_dy), .s_mouse_btn(s_mouse_btn),
    .s_mouse_stb(s_mouse_stb),
    .adb_kbd_code(adb_kbd_code), .adb_kbd_stb(adb_kbd_stb),
    .adb_mouse_dx(adb_mouse_dx), .adb_mouse_dy(adb_mouse_dy), .adb_mouse_btn(adb_mouse_btn),
    .adb_mouse_stb(adb_mouse_stb)
);

assign kbd_collide   = u_ps2adb.k_full & s_kbd_stb;
assign mouse_collide = u_ps2adb.m_full & s_mouse_stb;
assign kbd_stall     = (ps2_key[10] != u_ps2adb.k_tog) & u_ps2adb.k_full & s_kbd_stb;

endmodule
