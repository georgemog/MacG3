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
	"T[0],Reset chipset;",
	"R[0],Reset chipset and close OSD;",
	"V,v",`BUILD_DATE
};

wire   [1:0] buttons;
wire [127:0] status;

hps_io #(.CONF_STR(CONF_STR)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(),
	.buttons(buttons),
	.status(status)
);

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
	.led_act(led_act)
);

reg [15:0] aud_l, aud_r;
always @(posedge clk_sys) if (snd_stb) begin aud_l <= snd_l; aud_r <= snd_r; end
assign AUDIO_L = aud_l;
assign AUDIO_R = aud_r;

assign LED_USER = led_act;
assign LED_DISK = {1'b0, led_irq};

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
