//============================================================================
//
//  MacG3 -- Power Macintosh G3 (Beige) for MiSTer, Phase 3 core.
//
//  The PowerPC runs in software on HPS core #1 (bare-metal g3cpu firmware);
//  this core holds the chipset (rtl/macg3_top.v) behind the HPS bridges.
//  See docs/phase3.md.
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
assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_DIN, DDRAM_BE, DDRAM_RD, DDRAM_WE} = '0;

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

assign VIDEO_ARX = 13'd4;
assign VIDEO_ARY = 13'd3;

`include "build_id.v"
localparam CONF_STR = {
	"MacG3;;",
	"-;",
	"-,CPU runs on HPS core #1;",
	"-,Console: /dev/ttyS1 115200;",
	"-;",
	"SC0,IMGVHDHDADSK,SCSI HDD (ID 0);",
	"SC1,IMGVHDHDADSK,ATA HDD (IDE0);",
	"SC2,ISOCDRTOAIMG,CD-ROM (ID 3);",
	"-;",
	"T[0],Reset chipset;",
	"R[0],Reset chipset and close OSD;",
	"V,v",`BUILD_DATE
};

wire   [1:0] buttons;
wire [127:0] status;

// Block devices (docs/phase3.md section 6): hps_io slot 0 = SCSI disk ID 0 (unit 1), slot 1 = ATA IDE0
// (unit 0), slot 2 = CD-ROM ID 3 (unit 2). 512-byte sectors, 16-bit buffer words.
wire  [2:0] img_mounted;
wire        img_readonly;
wire [63:0] img_size;
wire [31:0] sd_lba[3];
wire  [5:0] sd_blk_cnt[3];
wire  [2:0] sd_rd, sd_wr, sd_ack;
wire [12:0] sd_buff_addr;
wire [15:0] sd_buff_dout;
wire [15:0] sd_buff_din[3];
wire        sd_buff_wr;

hps_io #(.CONF_STR(CONF_STR), .WIDE(1), .VDNUM(3), .BLKSZ(2)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),
	.buttons(buttons),
	.status(status),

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
assign sd_rd = {u_rd[2], u_rd[0], u_rd[1]};
assign sd_wr = {u_wr[2], u_wr[0], u_wr[1]};

///////////////////////   CLOCKS   ///////////////////////////////

wire clk_sys;     // 66.67 MHz: chipset, HPS bridges
wire clk_vid;     // 25 MHz: status screen
wire pll_locked;
pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys),
	.outclk_1(clk_vid),
	.locked(pll_locked)
);

wire reset = RESET | status[0] | buttons[1] | ~pll_locked;

///////////////////////   CHIPSET   //////////////////////////////

wire [15:0] snd_l, snd_r;
wire        snd_stb;
wire        led_irq, led_act;

macg3_fpga macg3
(
	.clk(clk_sys),
	.reset(reset),
	.audio_l(snd_l),
	.audio_r(snd_r),
	.audio_stb(snd_stb),
	.uart_txd(UART_TXD),
	.uart_rxd(UART_RXD),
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
	.disk_act(disk_act)
);

reg [15:0] aud_l, aud_r;
always @(posedge clk_sys) if (snd_stb) begin aud_l <= snd_l; aud_r <= snd_r; end
assign AUDIO_L = aud_l;
assign AUDIO_R = aud_r;

assign LED_USER = led_act;
assign LED_DISK = {1'b0, |disk_act};

///////////////////////   VIDEO (640x480 status screen)  /////////

reg  [9:0] hc, vc;
reg        hs, vs, de;
always @(posedge clk_vid) begin
	hc <= (hc == 10'd799) ? 10'd0 : hc + 10'd1;
	if (hc == 10'd799) vc <= (vc == 10'd524) ? 10'd0 : vc + 10'd1;
	hs <= ~(hc >= 10'd656 && hc < 10'd752);
	vs <= ~(vc >= 10'd490 && vc < 10'd492);
	de <= (hc < 10'd640) && (vc < 10'd480);
end

reg [1:0] irq_v, act_v;
always @(posedge clk_vid) begin irq_v <= {irq_v[0], led_irq}; act_v <= {act_v[0], led_act}; end

// Beige-grey screen; top strip shows chipset activity (green) and IRQ (amber)
wire strip = vc < 10'd16;
wire [7:0] r = strip ? (hc < 320 ? 8'd0 : (irq_v[1] ? 8'd255 : 8'd40)) : 8'd168;
wire [7:0] g = strip ? (hc < 320 ? (act_v[1] ? 8'd220 : 8'd40) : (irq_v[1] ? 8'd170 : 8'd40)) : 8'd164;
wire [7:0] b = strip ? 8'd30 : 8'd150;

assign CLK_VIDEO = clk_vid;
assign CE_PIXEL  = 1'b1;
assign VGA_DE    = de;
assign VGA_HS    = hs;
assign VGA_VS    = vs;
assign VGA_R     = de ? r : 8'd0;
assign VGA_G     = de ? g : 8'd0;
assign VGA_B     = de ? b : 8'd0;

endmodule
