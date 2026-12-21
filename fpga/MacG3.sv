//============================================================================
//
//  MacG3 -- Power Macintosh G3 (Beige) for MiSTer, Phase 3 core.
//
//  The PowerPC runs in software on HPS core #1 (bare-metal g3cpu firmware);
//  this core holds the chipset (rtl/macg3_top.v) behind the HPS bridges,
//  and the ATI Rage Pro (rtl/ragepro_sys.v: VRAM in DDR3 on DDRAM_*, pixel
//  stream to the sys/ video path). See docs/phase3.md, docs/phase5.md.
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign AUDIO_S = 1;
assign AUDIO_MIX = 0;

assign LED_POWER = 0;
assign BUTTONS = 0;


`include "build_id.v"
// OSD (docs/osd_menu.md). Every option is read by the board launcher (macg3_launch.sh -> run_main.sh) through the
// seam OSD register (0x94 = status[31:0]); disk paths come from Main_MiSTer's config/MacG3.s0-s3. Status bits:
//   [4:3] monitor (RTL, at restart)  [5] boot from CD-ROM  [7:6] RAM 128/256/64 MB  [8] CD-ROM on IDE1 (RTL + launcher)
//   [10:9] Mac OS auto/8-9/X  [12:11] CPU auto/G3 750/G4 7400  [14] no autostart at load
//   [15] PRAM/NVRAM reset at the next boot (launcher; MiSTer_MacG3 clears it once done)
//   [19:18] Ethernet eth0/eth1/tun/Off (MiSTer_MacG3 skips eth1 without a second NIC, tun without /dev/net/tun)
//   R[16] Power key, R[17] Restart: handled by the MacG3 Main_MiSTer (MiSTer_MacG3), which runs the launcher.
//   R[20] Reset settings: MiSTer_MacG3 opens Main_MiSTer's own "Reset settings?" page (a no-op under stock Main).
//   R[21] / R[22] Load / Save configuration: MiSTer_MacG3's config pages (config/MacG3_cfg1-7.bin + Startup config).
//   Text lines "Mac OS:", "ROM:", "JIT:" are filled in by MiSTer_MacG3 (what will boot, ROM / jitrom.bin md5).
//   [13] (old Ethernet On/Off: may still be set in old saved configs) must stay unused.
//   [2:1] (old Video debug modes) and [0] are unused; neither resets the chipset any more (core #1 may be running).
localparam CONF_STR = {
	"MacG3;;",
	"-,Mac OS:;",
	"R[16],Power key;",
	"R[17],Restart Mac;",
	"-;",
	"P1,CD & HDD;",
	"P1-;",
	"P1-,Floppy (1.44 MB / 720 KB);",
	"P1SC3,IMGDSK,Floppy:;",
	"P1-,SCSI 0  (Mac OS 8 / 9);",
	"P1SC0,IMGVHDHDADSK,SCSI 0:;",
	"P1-,IDE 0   (X, 8/9 ATA driver);",
	"P1SC1,IMGVHDHDADSK,IDE 0:;",
	"P1-,CD-ROM;",
	"P1SC2,ISOCDRTOAIMG,CD-ROM:;",
	"P1O[8],CD-ROM bus,SCSI ID 3,IDE1 (ATAPI);",
	"P1-;",
	"P1O[5],Boot from,Hard disk,CD-ROM;",
	"P1-;",
	"P1-,Eject: Enter then Backspace;",
	"P2,System;",
	"P2-;",
	"P2O[10:9],Mac OS,Auto,8 / 9,X;",
	"P2O[12:11],CPU,Auto,G3 (750),G4 (7400);",
	"P2O[7:6],RAM,128 MB,256 MB,64 MB;",
	"P2-;",
	"P2-,ROM:;",
	"P2O[15],PRAM / NVRAM,Keep,Reset at boot;",
	"P2-;",
	"P2O[19:18],Ethernet,eth0,eth1,tun,Off;",
	"P2O[14],Start at load,Yes,No;",
	"P2-,JIT:;",
	"P2-;",
	"P2-,Applies at the next boot;",
	"P3,Video & Sound;",
	"P3-;",
	"P3O[4:3],Monitor,13in RGB 640x480,MultiScan 17in,MultiScan 21in,VGA-SVGA;",
	"P3-;",
	"P3-,Monitor applies at restart;",
	"-;",
	"R[21],Load configuration;",
	"R[22],Save configuration;",
	"-;",
	"R[20],Reset settings;",
	"V,v",`BUILD_DATE
};

wire   [1:0] buttons;
wire [127:0] status;
wire  [10:0] ps2_key;
wire  [24:0] ps2_mouse;

// Block devices (docs/phase3.md section 6): hps_io slot 0 = SCSI disk ID 0 (unit 1), slot 1 = ATA IDE0
// (unit 0), slot 2 = CD-ROM ID 3 (unit 2), slot 3 = SWIM3 floppy (macg3_hpsfd, docs/swim3.md).
// 512-byte sectors, 16-bit buffer words.
wire  [3:0] img_mounted;
wire        img_readonly;
wire [63:0] img_size;
wire [31:0] sd_lba[4];
wire  [5:0] sd_blk_cnt[4];
wire  [3:0] sd_rd, sd_wr, sd_ack;
wire [12:0] sd_buff_addr;
wire [15:0] sd_buff_dout;
wire [15:0] sd_buff_din[4];
wire        sd_buff_wr;

hps_io #(.CONF_STR(CONF_STR), .WIDE(1), .VDNUM(4), .BLKSZ(2)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),
	.buttons(buttons),
	.status(status),
	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),

	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(sd_lba),
	.sd_blk_cnt(sd_blk_cnt),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din(sd_buff_din),
	.sd_buff_wr(sd_buff_wr)
);

// unit order <-> slot order
wire [95:0] u_lba;
wire [17:0] u_cnt;
wire  [2:0] u_rd, u_wr;
wire [47:0] u_din;
wire  [2:0] disk_act;
assign sd_lba[0] = u_lba[63:32];  assign sd_blk_cnt[0] = u_cnt[11:6];  assign sd_buff_din[0] = u_din[31:16];
assign sd_lba[1] = u_lba[31:0];   assign sd_blk_cnt[1] = u_cnt[5:0];   assign sd_buff_din[1] = u_din[15:0];
assign sd_lba[2] = u_lba[95:64];  assign sd_blk_cnt[2] = u_cnt[17:12]; assign sd_buff_din[2] = u_din[47:32];
wire        fd_rd, fd_wr;           // slot 3: macg3_hpsfd inside macg3_fpga
assign sd_rd = {fd_rd, u_rd[2], u_rd[0], u_rd[1]};
assign sd_wr = {fd_wr, u_wr[2], u_wr[0], u_wr[1]};
assign sd_blk_cnt[3] = 6'd0;        // floppy: one sector per request

///////////////////////   CLOCKS   ///////////////////////////////

wire clk_sys;     // 66.67 MHz: chipset, HPS bridges, Rage Pro (pixel clock = clk_sys*9/20)
wire clk_vid;     // 25 MHz: unused since the Rage Pro drives the video
wire pll_locked;
pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys),
	.outclk_1(clk_vid),
	.locked(pll_locked)
);

wire reset = RESET | ~pll_locked;   // OSD Reset/Restart and the USER button go to the launcher (core #1 may be running)

///////////////////////   CHIPSET   //////////////////////////////

wire [15:0] snd_l, snd_r;
wire        snd_stb;
wire        led_irq, led_act;
wire        pix_stb, pix_de, pix_hs, pix_vs, pix_sof, pix_uf;
wire  [7:0] pix_r, pix_g, pix_b;

assign DDRAM_CLK = clk_sys;

macg3_fpga macg3
(
	.clk(clk_sys),
	.reset(reset),
	.mon_sel(status[4:3]),
	.osd_status(status[31:0]),
	.ddr_addr(DDRAM_ADDR),
	.ddr_burstcnt(DDRAM_BURSTCNT),
	.ddr_rd(DDRAM_RD),
	.ddr_we(DDRAM_WE),
	.ddr_din(DDRAM_DIN),
	.ddr_be(DDRAM_BE),
	.ddr_busy(DDRAM_BUSY),
	.ddr_dout(DDRAM_DOUT),
	.ddr_dout_ready(DDRAM_DOUT_READY),
	.pix_stb(pix_stb),
	.pix_r(pix_r),
	.pix_g(pix_g),
	.pix_b(pix_b),
	.pix_de(pix_de),
	.pix_hs(pix_hs),
	.pix_vs(pix_vs),
	.pix_sof(pix_sof),
	.pix_uf(pix_uf),
	.audio_l(snd_l),
	.audio_r(snd_r),
	.audio_stb(snd_stb),
	.uart_txd(UART_TXD),
	.uart_rxd(UART_RXD),
	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),
	.led_irq(led_irq),
	.led_act(led_act),
	.img_mounted({img_mounted[2], img_mounted[0], img_mounted[1]}),
	.img_readonly(img_readonly),
	.img_size(img_size),
	.sd_lba(u_lba),
	.sd_blk_cnt(u_cnt),
	.sd_rd(u_rd),
	.sd_wr(u_wr),
	.sd_ack({sd_ack[2], sd_ack[0], sd_ack[1]}),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_wr(sd_buff_wr),
	.sd_buff_din(u_din),
	.disk_act(disk_act),
	.fd_img_mounted(img_mounted[3]),
	.fd_sd_lba(sd_lba[3]),
	.fd_sd_rd(fd_rd),
	.fd_sd_wr(fd_wr),
	.fd_sd_ack(sd_ack[3]),
	.fd_sd_buff_din(sd_buff_din[3])
);

reg [15:0] aud_l, aud_r;
always @(posedge clk_sys) if (snd_stb) begin aud_l <= snd_l; aud_r <= snd_r; end
assign AUDIO_L = aud_l;
assign AUDIO_R = aud_r;

assign LED_USER = led_act;
assign LED_DISK = {1'b0, |disk_act};

///////////////////////   VIDEO: Rage Pro CRTC   //////////////

// One pixel per pix_stb (about every 2.2 clk_sys); the CRTC holds R/G/B/DE/
// HS/VS between strobes. Sync polarity follows the CRTC registers;
// sys_top's sync_fix normalises it for ascal / the analog output.
// Active size of the last frame -> VIDEO_ARX/ARY (square pixels). (The OSD "Video" debug strip / colour bars
// were removed with the OSD tidy-up, docs/osd_menu.md.)
reg        de_q;
reg [11:0] dx, dy, aw, vid_w = 12'd4, vid_h = 12'd3;
always @(posedge clk_sys) if (pix_stb) begin
	de_q <= pix_de;
	if (pix_de) dx <= de_q ? dx + 12'd1 : 12'd0;
	if (de_q && !pix_de) begin dy <= dy + 12'd1; aw <= dx + 12'd1; end
	if (pix_sof && dy >= 12'd200 && aw >= 12'd256) begin vid_w <= aw; vid_h <= dy; end
	if (pix_sof) dy <= 12'd0;
end
wire [23:0] rgb = pix_de ? {pix_r, pix_g, pix_b} : 24'h0;

// Aspect: square pixels (Mac), the active size of the last frame (640x480 = 4:3 as before).
assign VIDEO_ARX = {1'b0, vid_w};
assign VIDEO_ARY = {1'b0, vid_h};

assign CLK_VIDEO = clk_sys;
assign CE_PIXEL  = pix_stb;
assign VGA_DE    = pix_de;
assign VGA_HS    = pix_hs;
assign VGA_VS    = pix_vs;
assign VGA_R     = rgb[23:16];
assign VGA_G     = rgb[15:8];
assign VGA_B     = rgb[7:0];

endmodule
