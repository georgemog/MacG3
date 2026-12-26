/*
 * macg3_fpga.v -- MacG3 chipset on the DE10-Nano: macg3_top behind the
 * HPS bridges (docs/phase3.md section 2). One clock domain (clk).
 *
 *   H2F  (0xC0000000, 32-bit)  -> macg3_h2f  -> macg3_top CPU bus
 *   LW   (0xFF200000)          -> macg3_seam (control, counters, console)
 *   F2H  (ACP window)          <- macg3_acp  <- DBDMA master + IRQ mirror +
 *                                 macg3_blk engine (disk DDR buffer)
 *   ESCC ch A                  <-> macg3_uart (UART_TXD/RXD -> /dev/ttyS1)
 *   hps_io sd_* (Main_MiSTer)  -> macg3_hpsdisk -> ATA / SCSI / CD drives
 *   hps_io slot 3 (Main_MiSTer) -> macg3_hpsfd  -> SWIM3 floppy (docs/swim3.md)
 *   LW 0x10000-0x1FFFF         -> macg3_blk (Linux helper g3disk; per-unit
 *                                 override of hps_io)
 *   LW 0x20000-0x2FFFF         -> BMac frame slots / ring (rtl/bmac.v; Linux
 *                                 daemon macg3_net bridges them to eth0)
 *   pci_* (Grackle dev 0x12)   <-> ragepro_sys (ATI Rage Pro, VRAM in DDR3 on
 *                                 the DDRAM_* f2sdram port, pixels -> sys/ video)
 *
 * The bridge atoms are instantiated here; sys/sysmem.sv leaves them out
 * when MACG3_HPS_BRIDGES is defined (MacG3.qsf).
 */
module macg3_fpga (
    input  wire        clk,
    input  wire        reset,         /* MiSTer reset (active high) */
    input  wire [1:0]  mon_sel,       /* OSD monitor: 0 13" RGB, 1 MultiScan 17, 2 MultiScan 21, 3 VGA */
    input  wire [31:0] osd_status,    /* OSD status[31:0] for the HPS (seam OSD 0x94; run_main.sh boot device, RAM) */

    /* Rage Pro: VRAM (MiSTer DDRAM_*, clocked by clk) and pixel stream */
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
    output wire        pix_uf,            /* scanout FIFO underflow (debug) */

    output wire [15:0] audio_l,
    output wire [15:0] audio_r,
    output wire        audio_stb,

    output wire        uart_txd,
    input  wire        uart_rxd,

    /* hps_io keyboard / mouse (macg3_ps2adb) */
    input  wire [10:0] ps2_key,
    input  wire [24:0] ps2_mouse,

    output wire        led_irq,
    output wire        led_act,

    /* hps_io block devices, unit order (0 ATA, 1 SCSI, 2 CD; MacG3.sv maps the slots) */
    input  wire [2:0]  img_mounted,
    input  wire        img_readonly,
    input  wire [63:0] img_size,
    output wire [95:0] sd_lba,
    output wire [17:0] sd_blk_cnt,
    output wire [2:0]  sd_rd,
    output wire [2:0]  sd_wr,
    input  wire [2:0]  sd_ack,
    input  wire [12:0] sd_buff_addr,
    input  wire [15:0] sd_buff_dout,
    input  wire        sd_buff_wr,
    output wire [47:0] sd_buff_din,
    output wire [2:0]  disk_act,        /* request pending per unit (LEDs) */

    /* hps_io slot 3: SWIM3 floppy image (macg3_hpsfd); shares img_readonly/img_size and the
       sd_buff_* data lines with slots 0-2 */
    input  wire        fd_img_mounted,
    output wire [31:0] fd_sd_lba,
    output wire        fd_sd_rd,
    output wire        fd_sd_wr,
    input  wire        fd_sd_ack,
    output wire [15:0] fd_sd_buff_din
);

/* ------------------------------------------------------------------ */
/* HPS bridge atoms                                                     */
/* ------------------------------------------------------------------ */
/* H2F (full, 32-bit) */
wire [11:0]  h_awid, h_arid, h_wid;
wire [29:0]  h_awaddr, h_araddr;
wire [3:0]   h_awlen, h_arlen, h_awcache, h_arcache;
wire [2:0]   h_awsize, h_arsize, h_awprot, h_arprot;
wire [1:0]   h_awburst, h_arburst, h_awlock, h_arlock;
wire         h_awvalid, h_arvalid, h_wlast, h_wvalid, h_bready, h_rready;
wire [127:0] h_wdata;
wire [15:0]  h_wstrb;
wire         h_awready, h_wready, h_bvalid, h_arready, h_rlast, h_rvalid;
wire [11:0]  h_bid, h_rid;
wire [1:0]   h_bresp, h_rresp;
wire [31:0]  h_rdata;

cyclonev_hps_interface_hps2fpga hps2fpga (
    .port_size_config (2'b00),          /* 32-bit */
    .clk     (clk),
    .awid    (h_awid),    .awaddr  (h_awaddr),  .awlen   (h_awlen),   .awsize  (h_awsize),
    .awburst (h_awburst), .awlock  (h_awlock),  .awcache (h_awcache), .awprot  (h_awprot),
    .awvalid (h_awvalid), .awready (h_awready),
    .wid     (h_wid),     .wdata   (h_wdata),   .wstrb   (h_wstrb),   .wlast   (h_wlast),
    .wvalid  (h_wvalid),  .wready  (h_wready),
    .bid     (h_bid),     .bresp   (h_bresp),   .bvalid  (h_bvalid),  .bready  (h_bready),
    .arid    (h_arid),    .araddr  (h_araddr),  .arlen   (h_arlen),   .arsize  (h_arsize),
    .arburst (h_arburst), .arlock  (h_arlock),  .arcache (h_arcache), .arprot  (h_arprot),
    .arvalid (h_arvalid), .arready (h_arready),
    .rid     (h_rid),     .rdata   ({96'h0, h_rdata}), .rresp (h_rresp), .rlast (h_rlast),
    .rvalid  (h_rvalid),  .rready  (h_rready)
);

/* LW H2F */
wire [11:0]  l_awid, l_arid, l_wid;
wire [20:0]  l_awaddr, l_araddr;
wire [3:0]   l_awlen, l_arlen, l_awcache, l_arcache;
wire [2:0]   l_awsize, l_arsize, l_awprot, l_arprot;
wire [1:0]   l_awburst, l_arburst, l_awlock, l_arlock;
wire         l_awvalid, l_arvalid, l_wlast, l_wvalid, l_bready, l_rready;
wire [31:0]  l_wdata;
wire [3:0]   l_wstrb;
wire         l_awready, l_wready, l_bvalid, l_arready, l_rlast, l_rvalid;
wire [11:0]  l_bid, l_rid;
wire [1:0]   l_bresp, l_rresp;
wire [31:0]  l_rdata;

cyclonev_hps_interface_hps2fpga_light_weight hps2fpga_light_weight (
    .clk     (clk),
    .awid    (l_awid),    .awaddr  (l_awaddr),  .awlen   (l_awlen),   .awsize  (l_awsize),
    .awburst (l_awburst), .awlock  (l_awlock),  .awcache (l_awcache), .awprot  (l_awprot),
    .awvalid (l_awvalid), .awready (l_awready),
    .wid     (l_wid),     .wdata   (l_wdata),   .wstrb   (l_wstrb),   .wlast   (l_wlast),
    .wvalid  (l_wvalid),  .wready  (l_wready),
    .bid     (l_bid),     .bresp   (l_bresp),   .bvalid  (l_bvalid),  .bready  (l_bready),
    .arid    (l_arid),    .araddr  (l_araddr),  .arlen   (l_arlen),   .arsize  (l_arsize),
    .arburst (l_arburst), .arlock  (l_arlock),  .arcache (l_arcache), .arprot  (l_arprot),
    .arvalid (l_arvalid), .arready (l_arready),
    .rid     (l_rid),     .rdata   (l_rdata),   .rresp   (l_rresp),   .rlast   (l_rlast),
    .rvalid  (l_rvalid),  .rready  (l_rready)
);

/* F2H (32-bit) into the ACP window */
wire [7:0]   f_awid, f_arid, f_wid, f_bid, f_rid;
wire [31:0]  f_awaddr, f_araddr, f_wdata;
wire [3:0]   f_awlen, f_arlen, f_awcache, f_arcache, f_wstrb;
wire [2:0]   f_awsize, f_arsize, f_awprot, f_arprot;
wire [1:0]   f_awburst, f_arburst, f_awlock, f_arlock, f_bresp, f_rresp;
wire [4:0]   f_awuser, f_aruser;
wire         f_awvalid, f_awready, f_wlast, f_wvalid, f_wready, f_bvalid, f_bready;
wire         f_arvalid, f_arready, f_rlast, f_rvalid, f_rready;
wire [127:0] f_rdata;

cyclonev_hps_interface_fpga2hps fpga2hps (
    .port_size_config (2'b00),          /* 32-bit */
    .clk     (clk),
    .awid    (f_awid),    .awaddr  (f_awaddr),  .awlen   (f_awlen),   .awsize  (f_awsize),
    .awburst (f_awburst), .awlock  (f_awlock),  .awcache (f_awcache), .awprot  (f_awprot),
    .awvalid (f_awvalid), .awready (f_awready), .awuser  (f_awuser),
    .wid     (f_wid),     .wdata   ({96'h0, f_wdata}), .wstrb ({12'h0, f_wstrb}), .wlast (f_wlast),
    .wvalid  (f_wvalid),  .wready  (f_wready),
    .bid     (f_bid),     .bresp   (f_bresp),   .bvalid  (f_bvalid),  .bready  (f_bready),
    .arid    (f_arid),    .araddr  (f_araddr),  .arlen   (f_arlen),   .arsize  (f_arsize),
    .arburst (f_arburst), .arlock  (f_arlock),  .arcache (f_arcache), .arprot  (f_arprot),
    .arvalid (f_arvalid), .arready (f_arready), .aruser  (f_aruser),
    .rid     (f_rid),     .rdata   (f_rdata),   .rresp   (f_rresp),   .rlast   (f_rlast),
    .rvalid  (f_rvalid),  .rready  (f_rready)
);

/* ------------------------------------------------------------------ */
/* Resets                                                               */
/* ------------------------------------------------------------------ */
reg [1:0] rst_sync;
always @(posedge clk or posedge reset)
    if (reset) rst_sync <= 2'b00;
    else       rst_sync <= {rst_sync[0], 1'b1};
wire bridge_rst_n = rst_sync[1];          /* bridges, seam: MiSTer reset only */

wire chip_reset;
wire pwr_off, pwr_restart;            /* Cuda power control, sticky until chip reset */
wire [8:0] pr_addr;                   /* Cuda PRAM/RTC backdoor from the seam (v3.6) */
wire       pr_we;
wire [7:0] pr_wdata, pr_rdata;
reg  [1:0] chip_sync;
always @(posedge clk or negedge bridge_rst_n)
    if (!bridge_rst_n)   chip_sync <= 2'b00;
    else if (chip_reset) chip_sync <= 2'b00;
    else                 chip_sync <= {chip_sync[0], 1'b1};
wire chip_rst_n = chip_sync[1];           /* chipset: also the seam CTRL bit */

/* ------------------------------------------------------------------ */
/* H2F slave -> chipset bus                                             */
/* ------------------------------------------------------------------ */
wire [31:0] cpu_addr, cpu_wdata, cpu_rdata;
wire        cpu_we, cpu_re, cpu_ack, cpu_err;
wire [1:0]  cpu_size;
wire        mmio_stb, mmio_tmo;

macg3_h2f u_h2f (
    .clk(clk), .rst_n(bridge_rst_n),
    .awid(h_awid), .awaddr(h_awaddr), .awlen(h_awlen), .awsize(h_awsize),
    .awvalid(h_awvalid), .awready(h_awready),
    .wdata(h_wdata[31:0]), .wstrb(h_wstrb[3:0]), .wlast(h_wlast), .wvalid(h_wvalid), .wready(h_wready),
    .bid(h_bid), .bresp(h_bresp), .bvalid(h_bvalid), .bready(h_bready),
    .arid(h_arid), .araddr(h_araddr), .arlen(h_arlen), .arsize(h_arsize),
    .arvalid(h_arvalid), .arready(h_arready),
    .rid(h_rid), .rdata(h_rdata), .rresp(h_rresp), .rlast(h_rlast), .rvalid(h_rvalid), .rready(h_rready),
    .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_rdata(cpu_rdata),
    .cpu_we(cpu_we), .cpu_re(cpu_re), .cpu_size(cpu_size), .cpu_ack(cpu_ack),
    .acc_stb(mmio_stb), .tmo_stb(mmio_tmo)
);

/* ------------------------------------------------------------------ */
/* Chipset                                                              */
/* ------------------------------------------------------------------ */
wire        irq;
wire [7:0]  tx_char;
wire        tx_valid, tx_ready;
wire [7:0]  esc_rx_char;
wire        esc_rx_valid, esc_rx_ready;
wire [31:0] dma_addr, dma_wdata, dma_rdata;
wire        dma_req, dma_we, dma_ack;
wire [3:0]  dma_be;
wire [2:0]  audio_rate;

/* Block devices: unit 0 ATA IDE0 (disk_*), 1 SCSI ID 0 (scsi_*), 2 CD ID 3 (cd_*),
   served by hps_io (macg3_hpsdisk) or the LW server (macg3_blk); docs/phase3.md section 6. */
wire [2:0]  dv_present, dv_req, dv_wr, dv_ack, dv_bwe;
wire        dv_wp;
wire [95:0] dv_size, dv_lba;
wire [14:0] dv_cnt;
wire [35:0] dv_baddr;
wire [47:0] dv_bwdata, dv_rdata;
wire [2:0]  lw_present, lw_blip, lw_req, lw_ack, lw_bwe;
wire        lw_wp;
wire [31:0] lw_size0, lw_size1, lw_size2;
wire [11:0] lw_baddr;
wire [15:0] lw_bwdata;
wire [2:0]  hps_busy;
assign disk_act = dv_req;
wire [7:0]  adb_kbd_code, adb_mouse_dx, adb_mouse_dy;
wire        adb_kbd_stb, adb_mouse_btn, adb_mouse_stb;
wire [7:0]  s_adb_kbd_code, s_adb_mouse_dx, s_adb_mouse_dy;
wire        s_adb_kbd_stb, s_adb_mouse_btn, s_adb_mouse_stb;

/* SWIM3 floppy: hps_io slot 3 (macg3_hpsfd), eject/insert/speed from the seam FLOPPY register */
wire        fd_mounted, fd_wp, fd_eject, fd_insert, fd_req, fd_write, fd_ack, fd_bwe;
wire [31:0] fd_sectors, fd_lba, fd_dbg, fd_dbg_cnt;
wire [7:0]  fd_speed;
wire        fd_trc_arm, fd_trc_pop;
wire [31:0] fd_trc_q;
wire [13:0] fd_trc_n;
wire [11:0] fd_baddr;
wire [15:0] fd_bwdata, fd_brdata;

macg3_hpsfd u_hpsfd (
    .clk(clk), .rst_n(bridge_rst_n), .chip_rst_n(chip_rst_n),
    .fd_mounted(fd_mounted), .fd_sectors(fd_sectors), .fd_wp(fd_wp),
    .fd_req(fd_req), .fd_write(fd_write), .fd_lba(fd_lba), .fd_ack(fd_ack),
    .fd_buf_addr(fd_baddr), .fd_buf_wdata(fd_bwdata), .fd_buf_we(fd_bwe), .fd_buf_rdata(fd_brdata),
    .img_mounted(fd_img_mounted), .img_readonly(img_readonly), .img_size(img_size),
    .sd_lba(fd_sd_lba), .sd_rd(fd_sd_rd), .sd_wr(fd_sd_wr), .sd_ack(fd_sd_ack),
    .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
    .sd_buff_din(fd_sd_buff_din)
);

/* Rage Pro on the pci_* target port (RAGEPRO_PRESENT=1: dev 0x12, PCI memory
   and I/O cycles, pci_irq -> Heathrow source 22). */
wire        pci_req, pci_cfg, pci_io, pci_we, pci_ack, pci_devsel, pci_irq;
wire [31:0] pci_addr, pci_wdata, pci_rdata;
wire [1:0]  pci_size;

wire [31:0] ram_base, ram_size, rom_base, rom_size, irq_addr;
wire [31:0] seam_cfg;                  /* seam CFG (v3.11): bit0 CD-ROM on IDE1 (ATAPI) */
wire        cd_atapi = seam_cfg[0] | osd_status[8];

macg3_top #(.RAGEPRO_PRESENT(1)) u_top (
    .clk(clk), .rst_n(chip_rst_n),
    .cpu_addr(cpu_addr), .cpu_wdata(cpu_wdata), .cpu_rdata(cpu_rdata),
    .cpu_we(cpu_we), .cpu_re(cpu_re), .cpu_size(cpu_size), .cpu_ack(cpu_ack), .cpu_err(cpu_err),
    .irq_out(irq),
    .escc_tx_char(tx_char), .escc_tx_valid(tx_valid), .escc_tx_ready(tx_ready),
    .escc_rx_char(esc_rx_char), .escc_rx_valid(esc_rx_valid), .escc_rx_ready(esc_rx_ready),
    .bd_addr(pr_addr), .bd_we(pr_we), .bd_wdata(pr_wdata), .bd_rdata(pr_rdata),
    .ram_size(ram_size),
    .cd_atapi(cd_atapi),
    .adb_kbd_code(adb_kbd_code), .adb_kbd_stb(adb_kbd_stb),
    .adb_mouse_dx(adb_mouse_dx), .adb_mouse_dy(adb_mouse_dy), .adb_mouse_btn(adb_mouse_btn),
    .adb_mouse_stb(adb_mouse_stb),
    .pwr_off(pwr_off), .pwr_restart(pwr_restart),
    .dma_addr(dma_addr), .dma_req(dma_req), .dma_we(dma_we), .dma_wdata(dma_wdata),
    .dma_be(dma_be), .dma_rdata(dma_rdata), .dma_ack(dma_ack),
    .disk_present(dv_present[0]), .disk_size(dv_size[31:0]), .disk_req(dv_req[0]), .disk_write(dv_wr[0]),
    .disk_lba(dv_lba[31:0]), .disk_cnt(dv_cnt[4:0]), .disk_ack(dv_ack[0]),
    .disk_buf_addr(dv_baddr[11:0]), .disk_buf_wdata(dv_bwdata[15:0]), .disk_buf_we(dv_bwe[0]),
    .disk_buf_rdata(dv_rdata[15:0]),
    .scsi_present(dv_present[1]), .scsi_size(dv_size[63:32]), .scsi_wp(dv_wp), .scsi_req(dv_req[1]),
    .scsi_write(dv_wr[1]), .scsi_lba(dv_lba[63:32]), .scsi_cnt(dv_cnt[9:5]), .scsi_ack(dv_ack[1]),
    .scsi_buf_addr(dv_baddr[23:12]), .scsi_buf_wdata(dv_bwdata[31:16]), .scsi_buf_we(dv_bwe[1]),
    .scsi_buf_rdata(dv_rdata[31:16]),
    .cd_present(dv_present[2]), .cd_size(dv_size[95:64]), .cd_req(dv_req[2]), .cd_write(dv_wr[2]),
    .cd_lba(dv_lba[95:64]), .cd_cnt(dv_cnt[14:10]), .cd_ack(dv_ack[2]),
    .cd_buf_addr(dv_baddr[35:24]), .cd_buf_wdata(dv_bwdata[47:32]), .cd_buf_we(dv_bwe[2]),
    .cd_buf_rdata(dv_rdata[47:32]),
    .fd_mounted(fd_mounted), .fd_sectors(fd_sectors), .fd_wp(fd_wp), .fd_eject(fd_eject),
    .fd_insert(fd_insert), .fd_speed(fd_speed), .fd_dbg(fd_dbg), .fd_dbg_cnt(fd_dbg_cnt),
    .fd_trc_arm(fd_trc_arm), .fd_trc_pop(fd_trc_pop), .fd_trc_q(fd_trc_q), .fd_trc_n(fd_trc_n),
    .fd_req(fd_req), .fd_write(fd_write), .fd_lba(fd_lba), .fd_ack(fd_ack),
    .fd_buf_addr(fd_baddr), .fd_buf_wdata(fd_bwdata), .fd_buf_we(fd_bwe), .fd_buf_rdata(fd_brdata),
    .audio_l(audio_l), .audio_r(audio_r), .audio_stb(audio_stb), .audio_rate(audio_rate),
    .pci_req(pci_req), .pci_cfg(pci_cfg), .pci_io(pci_io), .pci_we(pci_we), .pci_addr(pci_addr),
    .pci_wdata(pci_wdata), .pci_size(pci_size),
    .pci_rdata(pci_rdata), .pci_ack(pci_ack), .pci_devsel(pci_devsel), .pci_irq(pci_irq),
    .net_rst_n(bridge_rst_n), .net_req(sb_req && sb_sel), .net_we(sb_we), .net_addr(sb_addr),
    .net_wdata(sb_wdata), .net_ack(net_ack), .net_rdata(net_rdata)
);

/* ------------------------------------------------------------------ */
/* ATI Rage Pro (docs/phase5.md "Board")                                */
/* ------------------------------------------------------------------ */
/* 6 MB VRAM at DDR PA 0x3C000000 (outside Linux, g3mem 0x27000000-0x2FFFFFFF
   and ascal 0x20000000-0x217FFFFF). Monitor sense from the OSD (docs/hires.md):
   0 = Apple 13" RGB (6 / 0x2B, the sim's default; POST and the OS offer only
   640x480), 1 = Multiple Scan 17 (6 / 0x0B), 2 = Multiple Scan 20/21
   (6 / 0x23), 3 = VGA/SVGA (7 / 0x17). Pixel clock from the card's PLL
   registers, capped at clk (8/16 bpp) or 44.4 MHz (24/32 bpp). Reset with
   the chipset. */
reg [2:0] mon_std;
reg [5:0] mon_ext;
always @(posedge clk) case (mon_sel)
    2'd1:    begin mon_std <= 3'd6; mon_ext <= 6'h0B; end
    2'd2:    begin mon_std <= 3'd6; mon_ext <= 6'h23; end
    2'd3:    begin mon_std <= 3'd7; mon_ext <= 6'h17; end
    default: begin mon_std <= 3'd6; mon_ext <= 6'h2B; end
endcase
ragepro_sys #(
    .VRAM_SIZE (6*1024*1024),
    .PIX_NUM   (9), .PIX_DEN (20),          /* 30 MHz until the PLL is programmed */
    .PIX_DYN   (1),
    .SCAN_BURST(32),
    .VRAM_BASE (32'h3C000000)
) u_ragepro (
    .clk(clk), .rst_n(chip_rst_n),
    .pci_req(pci_req), .pci_cfg(pci_cfg), .pci_io(pci_io), .pci_we(pci_we),
    .pci_addr(pci_addr), .pci_wdata(pci_wdata), .pci_size(pci_size),
    .pci_rdata(pci_rdata), .pci_ack(pci_ack), .pci_devsel(pci_devsel), .irq(pci_irq),
    .sense_std(mon_std), .sense_ext(mon_ext),
    .ddr_addr(ddr_addr), .ddr_burstcnt(ddr_burstcnt), .ddr_rd(ddr_rd), .ddr_we(ddr_we),
    .ddr_din(ddr_din), .ddr_be(ddr_be), .ddr_busy(ddr_busy),
    .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_dout_ready),
    .pix_stb(pix_stb), .pix_r(pix_r), .pix_g(pix_g), .pix_b(pix_b),
    .pix_de(pix_de), .pix_hs(pix_hs), .pix_vs(pix_vs), .pix_sof(pix_sof),
    .dbg_idle(), .dbg_quiet(), .dbg_hd_wait(), .dbg_underflow(pix_uf)
);

/* ------------------------------------------------------------------ */
/* Seam registers                                                       */
/* ------------------------------------------------------------------ */
wire        dma_en, irq_en;
wire        dma_stb, dma_err, dma_romwr, irqwr_stb, uart_tx_empty;
wire        uart_rx_byte, uart_rx_ovr;
wire [7:0]  seam_rx_char, uart_rx_char;
wire        seam_rx_stb, uart_rx_stb;
wire        sb_req, sb_sel, sb_we, sb_ack;
wire [15:0] sb_addr;
wire [31:0] sb_wdata, sb_rdata;
wire        blk_ack, net_ack;
wire [31:0] blk_rdata, net_rdata;
assign sb_ack   = blk_ack | net_ack;
assign sb_rdata = sb_sel ? net_rdata : blk_rdata;

macg3_seam u_seam (
    .clk(clk), .rst_n(bridge_rst_n),
    .awid(l_awid), .awaddr(l_awaddr), .awlen(l_awlen), .awvalid(l_awvalid), .awready(l_awready),
    .wdata(l_wdata), .wstrb(l_wstrb), .wlast(l_wlast), .wvalid(l_wvalid), .wready(l_wready),
    .bid(l_bid), .bresp(l_bresp), .bvalid(l_bvalid), .bready(l_bready),
    .arid(l_arid), .araddr(l_araddr), .arlen(l_arlen), .arvalid(l_arvalid), .arready(l_arready),
    .rid(l_rid), .rdata(l_rdata), .rresp(l_rresp), .rlast(l_rlast), .rvalid(l_rvalid), .rready(l_rready),
    .chip_reset(chip_reset), .dma_en(dma_en), .irq_en(irq_en),
    .ram_base(ram_base), .ram_size(ram_size), .rom_base(rom_base), .rom_size(rom_size),
    .irq_addr(irq_addr),
    .irq(irq), .escc_rx_ready(esc_rx_ready), .uart_tx_empty(uart_tx_empty),
    .pwr_off(pwr_off), .pwr_restart(pwr_restart),
    .bd_addr(pr_addr), .bd_we(pr_we), .bd_wdata(pr_wdata), .bd_rdata(pr_rdata),
    .mmio_stb(mmio_stb), .mmio_tmo_stb(mmio_tmo), .mmio_pa(cpu_addr),
    .dma_stb(dma_stb), .dma_err_stb(dma_err), .audio_stb(audio_stb), .irqwr_stb(irqwr_stb),
    .dma_err_pa(dma_addr), .dma_err_we(dma_we), .dma_err_be(dma_be), .dma_romwr_stb(dma_romwr),
    .uart_rx_stb(uart_rx_byte), .uart_ovr_stb(uart_rx_ovr), .escc_take_stb(esc_rx_valid && esc_rx_ready),
    .con_char(tx_char), .con_stb(tx_valid),
    .rx_char(seam_rx_char), .rx_stb(seam_rx_stb),
    .adb_kbd_code(s_adb_kbd_code), .adb_kbd_stb(s_adb_kbd_stb),
    .adb_mouse_dx(s_adb_mouse_dx), .adb_mouse_dy(s_adb_mouse_dy), .adb_mouse_btn(s_adb_mouse_btn),
    .adb_mouse_stb(s_adb_mouse_stb),
    .bk_req(sb_req), .bk_sel(sb_sel), .bk_we(sb_we), .bk_addr(sb_addr), .bk_wdata(sb_wdata),
    .bk_ack(sb_ack), .bk_rdata(sb_rdata),
    .fd_eject(fd_eject), .fd_insert(fd_insert), .fd_speed(fd_speed),
    .fd_dbg(fd_dbg), .fd_dbg_cnt(fd_dbg_cnt),
    .fd_trc_arm(fd_trc_arm), .fd_trc_pop(fd_trc_pop), .fd_trc_q(fd_trc_q), .fd_trc_n(fd_trc_n),
    .osd_status(osd_status),
    .cfg(seam_cfg)
);

/* ------------------------------------------------------------------ */
/* ADB input: MiSTer PS/2 keyboard/mouse merged with the seam events    */
/* (docs/phase3.md "Input")                                             */
/* ------------------------------------------------------------------ */
macg3_ps2adb u_ps2adb (
    .clk(clk), .rst_n(bridge_rst_n),
    .ps2_key(ps2_key), .ps2_mouse(ps2_mouse),
    .s_kbd_code(s_adb_kbd_code), .s_kbd_stb(s_adb_kbd_stb),
    .s_mouse_dx(s_adb_mouse_dx), .s_mouse_dy(s_adb_mouse_dy), .s_mouse_btn(s_adb_mouse_btn),
    .s_mouse_stb(s_adb_mouse_stb),
    .adb_kbd_code(adb_kbd_code), .adb_kbd_stb(adb_kbd_stb),
    .adb_mouse_dx(adb_mouse_dx), .adb_mouse_dy(adb_mouse_dy), .adb_mouse_btn(adb_mouse_btn),
    .adb_mouse_stb(adb_mouse_stb)
);

/* ------------------------------------------------------------------ */
/* Block-device server                                                  */
/* ------------------------------------------------------------------ */
/* block engine bursts to/from the disk DDR buffer through the ACP master
   (docs/disk_ddr.md phase 2) */
wire        bx_req, bx_we, bx_wvalid, bx_wtake, bx_rbeat, bx_rready, bx_done, bx_err;
wire [31:0] bx_addr, bx_wdata, bx_rdata;

macg3_blk u_blk (
    .clk(clk), .rst_n(bridge_rst_n),
    .bk_req(sb_req && !sb_sel), .bk_we(sb_we), .bk_addr(sb_addr), .bk_wdata(sb_wdata),
    .bk_ack(blk_ack), .bk_rdata(blk_rdata),
    .present(lw_present), .blip(lw_blip), .wp(lw_wp), .size0(lw_size0), .size1(lw_size1), .size2(lw_size2),
    .req(lw_req), .wr(dv_wr), .lba0(dv_lba[31:0]), .lba1(dv_lba[63:32]), .lba2(dv_lba[95:64]),
    .cnt0(dv_cnt[4:0]), .cnt1(dv_cnt[9:5]), .cnt2(dv_cnt[14:10]), .ack(lw_ack),
    .buf_addr(lw_baddr), .buf_wdata(lw_bwdata), .buf_we(lw_bwe),
    .rdata0(dv_rdata[15:0]), .rdata1(dv_rdata[31:16]), .rdata2(dv_rdata[47:32]),
    .dev_present(dv_present), .dev_size(dv_size), .dev_req(dv_req), .dev_ack(dv_ack),
    .hps_busy(hps_busy),
    .bx_req(bx_req), .bx_we(bx_we), .bx_addr(bx_addr), .bx_wdata(bx_wdata), .bx_wvalid(bx_wvalid),
    .bx_wtake(bx_wtake), .bx_rdata(bx_rdata), .bx_rbeat(bx_rbeat), .bx_rready(bx_rready),
    .bx_done(bx_done), .bx_err(bx_err)
);

macg3_hpsdisk u_hpsdisk (
    .clk(clk), .rst_n(bridge_rst_n),
    .dev_req(dv_req), .dev_wr(dv_wr), .dev_lba(dv_lba), .dev_cnt(dv_cnt), .dev_rdata(dv_rdata),
    .dev_present(dv_present), .dev_wp(dv_wp), .dev_size(dv_size), .dev_ack(dv_ack),
    .dev_buf_addr(dv_baddr), .dev_buf_wdata(dv_bwdata), .dev_buf_we(dv_bwe),
    .lw_present(lw_present), .lw_blip(lw_blip), .lw_wp(lw_wp), .lw_size({lw_size2, lw_size1, lw_size0}), .lw_req(lw_req),
    .lw_ack(lw_ack), .lw_buf_addr(lw_baddr), .lw_buf_wdata(lw_bwdata), .lw_buf_we(lw_bwe),
    .img_mounted(img_mounted), .img_readonly(img_readonly), .img_size(img_size),
    .sd_lba(sd_lba), .sd_blk_cnt(sd_blk_cnt), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
    .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
    .sd_buff_din(sd_buff_din), .hps_busy(hps_busy)
);

/* ------------------------------------------------------------------ */
/* ACP master                                                           */
/* ------------------------------------------------------------------ */
macg3_acp u_acp (
    .clk(clk), .rst_n(bridge_rst_n),
    .dma_en(dma_en), .irq_en(irq_en),
    .ram_base(ram_base), .ram_size(ram_size), .rom_base(rom_base), .rom_size(rom_size),
    .irq_addr(irq_addr), .irq(irq),
    .dma_addr(dma_addr), .dma_req(dma_req), .dma_we(dma_we), .dma_wdata(dma_wdata),
    .dma_be(dma_be), .dma_rdata(dma_rdata), .dma_ack(dma_ack),
    .bx_req(bx_req), .bx_we(bx_we), .bx_addr(bx_addr), .bx_wdata(bx_wdata), .bx_wvalid(bx_wvalid),
    .bx_wtake(bx_wtake), .bx_rdata(bx_rdata), .bx_rbeat(bx_rbeat), .bx_rready(bx_rready),
    .bx_done(bx_done), .bx_err(bx_err),
    .awid(f_awid), .awaddr(f_awaddr), .awlen(f_awlen), .awsize(f_awsize), .awburst(f_awburst),
    .awlock(f_awlock), .awcache(f_awcache), .awprot(f_awprot), .awvalid(f_awvalid),
    .awready(f_awready), .awuser(f_awuser),
    .wid(f_wid), .wdata(f_wdata), .wstrb(f_wstrb), .wlast(f_wlast), .wvalid(f_wvalid), .wready(f_wready),
    .bid(f_bid), .bresp(f_bresp), .bvalid(f_bvalid), .bready(f_bready),
    .arid(f_arid), .araddr(f_araddr), .arlen(f_arlen), .arsize(f_arsize), .arburst(f_arburst),
    .arlock(f_arlock), .arcache(f_arcache), .arprot(f_arprot), .arvalid(f_arvalid),
    .arready(f_arready), .aruser(f_aruser),
    .rid(f_rid), .rdata(f_rdata[31:0]), .rresp(f_rresp), .rlast(f_rlast), .rvalid(f_rvalid), .rready(f_rready),
    .dma_stb(dma_stb), .err_stb(dma_err), .romwr_stb(dma_romwr), .irqwr_stb(irqwr_stb)
);

/* ------------------------------------------------------------------ */
/* Console: ESCC ch A <-> UART (+ seam input)                           */
/* ------------------------------------------------------------------ */
macg3_uart u_uart (
    .clk(clk), .rst_n(bridge_rst_n),
    .tx_char(tx_char), .tx_stb(tx_valid), .tx_ready(tx_ready), .tx_empty(uart_tx_empty),
    .txd(uart_txd),
    .rxd(uart_rxd), .rx_char(uart_rx_char), .rx_stb(uart_rx_stb), .rx_ack(esc_rx_ready && !seam_rx_stb),
    .rx_ovr(uart_rx_ovr), .rx_byte_stb(uart_rx_byte)
);

/* seam input has priority; each source holds its byte until the ESCC is ready */
assign esc_rx_char  = seam_rx_stb ? seam_rx_char : uart_rx_char;
assign esc_rx_valid = seam_rx_stb | uart_rx_stb;

/* ------------------------------------------------------------------ */
/* LEDs                                                                 */
/* ------------------------------------------------------------------ */
reg [22:0] act;
always @(posedge clk) act <= mmio_stb ? 23'h7FFFFF : (act != 0 ? act - 23'd1 : 23'd0);
assign led_act = act != 0;
assign led_irq = irq;

endmodule
