/*
 * ragepro.v -- ATI 3D Rage Pro (mach64 GT), Phase 5a: PCI target, register
 * file, display, 2D engine. The C++ model sim/ragepro/ is the reference;
 * every register read and every VRAM byte must match it (see
 * sim/ragepro/ragepro_rtl.cc and sim/tb/tb_ragepro.cpp).
 *
 * PCI target port: the macg3_top pci_* protocol. pci_req is held until a
 * one-clock pci_ack; pci_devsel with the ack = claimed. pci_cfg: config
 * cycle, pci_addr[7:0] = byte offset, data with the byte at the offset most
 * significant (Grackle CONFIG_DATA). Otherwise a PCI memory (pci_io = 0) or
 * I/O (pci_io = 1) cycle of 1/2/4 bytes (pci_size 0/1/2) at pci_addr, data
 * right-justified, byte at pci_addr most significant. The card ignores
 * pci_req for one clock after an ack (the master drops it on the ack).
 *
 * Identity and decode (as the model): 0x1002:0x4750 rev 0x5C, class 030000,
 * subsystem 0x1002:0x6987, INTA, min-grant 8. BAR0 16 MB memory: LE
 * framebuffer [0, 0x7FF800), register block 1 at 0x7FF800, block 0 at
 * 0x7FFC00, BE framebuffer at 0x800000 (same bytes, no swapping). BAR1
 * 256 B I/O = register bytes 0x00-0xFF. BAR2 4 KB memory, wraps at 2 KB:
 * [0x400, 0x7FF] block 0, [0, 0x3FF] block 1. VRAM beyond VRAM_SIZE and
 * BAR hits with the command bit off are not claimed (master abort).
 *
 * Register file: 512 dwords (MM offsets 0-0x7FC) in a RAM, every dword
 * readable/writable as in the model, plus shadows of the registers the
 * hardware uses. Computed reads: CRTC_VLINE_CRNT, CRTC_INT_CNTL (bit 0 =
 * vertical blank), CLOCK_CNTL (PLL data byte), GP_IO (Apple monitor sense),
 * DAC_REGS (index/mask, palette data popped on a lane-1 read), FIFO_STAT,
 * GUI_STAT, CONFIG_CHIP_ID, CONFIG_STAT0.
 *
 * Ordering: every register write goes into a 16-entry FIFO and is applied
 * in order by one consumer (register RAM, shadows, PLL/DAC side effects,
 * 2D triggers, host data). Register reads (other than FIFO_STAT/GUI_STAT)
 * and framebuffer accesses wait until the FIFO is empty and the engine is
 * not drawing, so the CPU sees the same sequential state as the model.
 * FIFO_STAT: one bit per used entry from bit 15 down; GUI_STAT: bit 0 =
 * engine active (FIFO not empty, drawing, or waiting for host data),
 * [23:16] = 128 - used entries (model: 0x00800000 = idle).
 *
 * Interrupt: CRTC_INT_CNTL bit 2 (VBLANK_INT) is set at the start of
 * vertical blank, bit 4 (VLINE_INT) when the line counter reaches
 * CRTC_VLINE_CRNT[10:0]; both write-1-to-clear (with bits 8/10, as the
 * model). irq = (bit2 & bit1) | (bit4 & bit3). On the Beige board this
 * is Heathrow source 22 (OF "AAPL,interrupts" 0x16).
 *
 * VRAM port: one transaction at a time. vr_req is held with
 * vr_we/addr/wdata/be/len until a one-clock vr_ack; a write is complete
 * with the ack, a read of vr_len words (1..8, consecutive word addresses)
 * returns them on vr_rvalid/vr_rdata (at or after the ack). Data is
 * little-endian: byte k of the word = VRAM byte addr*4+k.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro #(
    parameter VRAM_SIZE = 2*1024*1024,    /* 2, 4 or 6 MB */
    parameter PIX_NUM   = 9,              /* pixel clock = clk * PIX_NUM / PIX_DEN */
    parameter PIX_DEN   = 20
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
    output reg  [31:0] pci_rdata,
    output reg         pci_ack,
    output reg         pci_devsel,
    output wire        irq,

    input  wire [2:0]  sense_std,         /* Apple monitor sense, standard code */
    input  wire [5:0]  sense_ext,         /* extended code */

    output wire        vr_req,
    output wire        vr_we,
    output wire [20:0] vr_addr,
    output wire [31:0] vr_wdata,
    output wire [3:0]  vr_be,
    output wire [3:0]  vr_len,
    input  wire        vr_ack,
    input  wire        vr_rvalid,
    input  wire [31:0] vr_rdata,

    output wire        pix_stb,
    output wire [7:0]  pix_r,
    output wire [7:0]  pix_g,
    output wire [7:0]  pix_b,
    output wire        pix_de,
    output wire        pix_hs,
    output wire        pix_vs,
    output wire        pix_sof,

    output wire        dbg_idle,          /* FIFO empty, engine idle, no host-data op open */
    output wire        dbg_quiet,         /* register reads / FB accesses may proceed */
    output wire        dbg_underflow
);

localparam [31:0] VRAM_WORDS = VRAM_SIZE / 4;

/* register byte offsets (dword index = off >> 2) */
localparam [8:0] I_H_TOTAL = 9'h000, I_H_SYNC = 9'h001, I_V_TOTAL = 9'h002, I_V_SYNC = 9'h003,
                 I_VLINE   = 9'h004, I_OFF_PITCH = 9'h005, I_INT_CNTL = 9'h006, I_GEN_CNTL = 9'h007,
                 I_CUR_CLR0 = 9'h018, I_CUR_CLR1 = 9'h019, I_CUR_OFFSET = 9'h01A,
                 I_CUR_POSN = 9'h01B, I_CUR_OFF = 9'h01C, I_GP_IO = 9'h01E,
                 I_CLOCK_CNTL = 9'h024, I_DAC_REGS = 9'h030, I_DAC_CNTL = 9'h031,
                 I_GEN_TEST = 9'h034, I_CHIP_ID = 9'h038, I_STAT0 = 9'h039,
                 I_DST_OFF_PITCH = 9'h040, I_DST_X = 9'h041, I_DST_Y = 9'h042,
                 I_DST_WIDTH = 9'h044, I_DST_HEIGHT = 9'h045, I_DST_HEIGHT_WIDTH = 9'h046,
                 I_DST_X_WIDTH = 9'h047, I_DST_CNTL = 9'h04C,
                 I_SRC_OFF_PITCH = 9'h060, I_SRC_X = 9'h061, I_SRC_Y = 9'h062,
                 I_HOST_DATA0 = 9'h080, I_HOST_DATAF = 9'h08F,
                 I_SC_LEFT = 9'h0A8, I_SC_RIGHT = 9'h0A9, I_SC_TOP = 9'h0AB, I_SC_BOTTOM = 9'h0AC,
                 I_BKGD_CLR = 9'h0B0, I_FRGD_CLR = 9'h0B1, I_WRITE_MASK = 9'h0B2,
                 I_DP_MIX = 9'h0B5, I_DP_SRC = 9'h0B6,
                 I_DST_X_Y = 9'h0BA, I_DST_WIDTH_HEIGHT = 9'h0BB,
                 I_SET_GUI2 = 9'h0BE, I_SET_GUI = 9'h0BF,
                 I_FIFO_STAT = 9'h0C4, I_GUI_STAT = 9'h0CE;

localparam [31:0] CHIP_ID = 32'h5C004750;
localparam [31:0] STAT0   = 32'h00000005;

/* ------------------------------------------------------------------ */
/* PCI configuration space                                              */
/* ------------------------------------------------------------------ */
reg  [7:0]  cfg_cmd_lo;
reg         cfg_cmd_hi;
reg  [7:0]  cfg_cls, cfg_lat, cfg_irqline;
reg  [7:0]  bar0_hi;           /* BAR0[31:24] */
reg  [23:0] bar1_hi;           /* BAR1[31:8]  */
reg  [19:0] bar2_hi;           /* BAR2[31:12] */

reg         cfgram_we;
reg  [5:0]  cfgram_addr;
reg  [31:0] cfgram_wd;
reg  [3:0]  cfgram_be;
wire [31:0] cfgram_q;
ragepro_ram_be #(.AW(6), .NB(4)) u_cfgram (
    .clk(clk), .we(cfgram_we), .waddr(cfgram_addr), .wdata(cfgram_wd), .wbe(cfgram_be),
    .re(1'b1), .raddr(cfgram_addr), .rdata(cfgram_q)
);

function [7:0] cfg_rom(input [7:0] o, input [7:0] cmdl, input cmdh, input [7:0] cls,
                       input [7:0] lat, input [7:0] irql, input [7:0] b0,
                       input [23:0] b1, input [19:0] b2);
    case (o)
    8'h00: cfg_rom = 8'h02;  8'h01: cfg_rom = 8'h10;
    8'h02: cfg_rom = 8'h50;  8'h03: cfg_rom = 8'h47;
    8'h04: cfg_rom = cmdl;   8'h05: cfg_rom = {7'b0, cmdh};
    8'h08: cfg_rom = 8'h5C;  8'h0B: cfg_rom = 8'h03;
    8'h0C: cfg_rom = cls;    8'h0D: cfg_rom = lat;
    8'h13: cfg_rom = b0;
    8'h14: cfg_rom = 8'h01;                    /* I/O space flag */
    8'h15: cfg_rom = b1[7:0];
    8'h16: cfg_rom = b1[15:8];
    8'h17: cfg_rom = b1[23:16];
    8'h19: cfg_rom = {b2[3:0], 4'h0};
    8'h1A: cfg_rom = b2[11:4];
    8'h1B: cfg_rom = b2[19:12];
    8'h2C: cfg_rom = 8'h02;  8'h2D: cfg_rom = 8'h10;
    8'h2E: cfg_rom = 8'h87;  8'h2F: cfg_rom = 8'h69;
    8'h3C: cfg_rom = irql;   8'h3D: cfg_rom = 8'h01;
    8'h3E: cfg_rom = 8'h08;
    default: cfg_rom = 8'h00;
    endcase
endfunction

wire [31:0] bar0 = {bar0_hi, 24'h0};
wire [31:0] bar1 = {bar1_hi, 8'h0};
wire [31:0] bar2 = {bar2_hi, 12'h0};

/* ------------------------------------------------------------------ */
/* Decode of a memory / I/O cycle                                       */
/* ------------------------------------------------------------------ */
reg         d_hit, d_reg;
reg  [10:0] d_roff;            /* register byte offset 0..0x7FF */
reg  [22:0] d_voff;            /* VRAM byte offset */
always @(*) begin
    d_hit = 1'b0; d_reg = 1'b0; d_roff = 11'd0; d_voff = 23'd0;
    if (pci_io) begin
        if (cfg_cmd_lo[0] && bar1 != 32'd0 && pci_addr[31:8] == bar1_hi) begin
            d_hit = 1'b1; d_reg = 1'b1; d_roff = {3'b0, pci_addr[7:0]};
        end
    end else if (cfg_cmd_lo[1]) begin
        if (bar0 != 32'd0 && pci_addr[31:24] == bar0_hi) begin
            if (pci_addr[23]) begin
                if ({9'b0, pci_addr[22:0]} < VRAM_SIZE) begin d_hit = 1'b1; d_voff = pci_addr[22:0]; end
            end else if (pci_addr[22:10] == 13'h1FFF) begin
                d_hit = 1'b1; d_reg = 1'b1; d_roff = {1'b0, pci_addr[9:0]};
            end else if (pci_addr[22:10] == 13'h1FFE) begin
                d_hit = 1'b1; d_reg = 1'b1; d_roff = {1'b1, pci_addr[9:0]};
            end else if ({9'b0, pci_addr[22:0]} < VRAM_SIZE) begin
                d_hit = 1'b1; d_voff = pci_addr[22:0];
            end
        end else if (bar2 != 32'd0 && pci_addr[31:12] == bar2_hi) begin
            d_hit = 1'b1; d_reg = 1'b1; d_roff = {~pci_addr[10], pci_addr[9:0]};
        end
    end
end

/* ------------------------------------------------------------------ */
/* Register RAM                                                         */
/* ------------------------------------------------------------------ */
reg  [31:0] regs [0:511];
reg  [31:0] reg_q;
reg         rf_we;
reg  [8:0]  rf_waddr;
reg  [31:0] rf_wdata;
wire [8:0]  rf_raddr;
integer ri;
initial begin
    for (ri = 0; ri < 512; ri = ri + 1) regs[ri] = 32'd0;
    regs[I_GEN_CNTL]  = 32'h00000040;
    regs[I_SC_RIGHT]  = 32'd4095;
    regs[I_SC_BOTTOM] = 32'd16383;
    regs[I_CHIP_ID]   = CHIP_ID;
    regs[I_STAT0]     = STAT0;
    reg_q = 32'd0;
end
always @(posedge clk) begin
    if (rf_we) regs[rf_waddr] <= rf_wdata;
    reg_q <= regs[rf_raddr];
end

/* shadows */
reg [31:0] s_h_total, s_h_sync, s_v_total, s_v_sync, s_off_pitch, s_gen_cntl;
reg [10:0] s_vline;
reg [31:0] s_cur_clr0, s_cur_clr1, s_cur_posn, s_cur_off;
reg [19:0] s_cur_offset;
reg [31:0] s_gp_io, s_clock_cntl;
reg        s_dac_8bit, s_cur_en;
reg [31:0] s_dst_off_pitch, s_src_off_pitch;
reg [15:0] s_dst_x, s_dst_y, s_dst_w, s_dst_h, s_src_x, s_src_y;
reg [1:0]  s_dst_cntl;
reg [15:0] s_sc_l, s_sc_r, s_sc_t, s_sc_b;
reg [31:0] s_bkgd, s_frgd, s_wmask;
reg [3:0]  s_mix_f, s_mix_b;
reg [2:0]  s_src_f, s_src_b;
reg [31:0] int_cntl;
reg [7:0]  pll [0:63];
reg [7:0]  dac_widx, dac_ridx, dac_mask;
reg [1:0]  dac_wcomp, dac_rcomp;
reg        pal_we;
reg  [7:0] pal_widx, pal_wdata;
reg  [1:0] pal_wcomp;
reg        pal_re;
reg [15:0] e_w, e_h;
integer    pi;
initial for (pi = 0; pi < 64; pi = pi + 1) pll[pi] = 8'd0;

/* ------------------------------------------------------------------ */
/* Write FIFO                                                           */
/* ------------------------------------------------------------------ */
reg         wf_wr;
reg  [44:0] wf_din;            /* {be[3:0], idx[8:0], data[31:0]} */
wire        wf_full, wf_empty;
wire [4:0]  wf_count;
wire [44:0] wf_dout;
reg         wf_rd;
ragepro_fifo #(.AW(4), .W(45)) u_wf (
    .clk(clk), .rst_n(rst_n), .clr(1'b0),
    .wr(wf_wr), .din(wf_din), .full(wf_full), .count(wf_count),
    .rd(wf_rd), .dout(wf_dout), .empty(wf_empty)
);

/* ------------------------------------------------------------------ */
/* 2D engine                                                            */
/* ------------------------------------------------------------------ */
reg         e_start;
reg  [1:0]  e_mode;
wire        e_busy, e_hd_wait;
reg         e_hd_stb;
reg  [31:0] e_hd_word;
reg         e_abort;

wire [2:0]  g_bpb = (s_gen_cntl[10:8] == 3'd3 || s_gen_cntl[10:8] == 3'd4) ? 3'd2 :
                    (s_gen_cntl[10:8] == 3'd5) ? 3'd3 :
                    (s_gen_cntl[10:8] == 3'd6) ? 3'd4 : 3'd1;
wire [12:0] g_disp_w  = ({5'b0, s_h_total[23:16]} + 13'd1) << 3;
wire [12:0] g_dpitch  = (s_dst_off_pitch[31:22] == 10'd0) ? g_disp_w : {s_dst_off_pitch[31:22], 3'b0};
wire [12:0] g_spitch  = (s_src_off_pitch[31:22] == 10'd0) ? g_dpitch : {s_src_off_pitch[31:22], 3'b0};

wire        e_vr_req, e_vr_we;
wire [20:0] e_vr_addr;
wire [31:0] e_vr_wdata;
wire [3:0]  e_vr_be;
reg         e_vr_done, e_vr_rvalid;

ragepro_2d #(.VRAM_SIZE(VRAM_SIZE)) u_2d (
    .clk(clk), .rst_n(rst_n),
    .start(e_start), .abort(e_abort), .mode(e_mode),
    .bpb(g_bpb),
    .dst_x(s_dst_x), .dst_y(s_dst_y), .w(e_w), .h(e_h),
    .src_x(s_src_x), .src_y(s_src_y),
    .dst_base({9'b0, s_dst_off_pitch[19:0], 3'b0}), .dst_pitch_px(g_dpitch),
    .src_base({9'b0, s_src_off_pitch[19:0], 3'b0}), .src_pitch_px(g_spitch),
    .sc_l(s_sc_l), .sc_r(s_sc_r), .sc_t(s_sc_t), .sc_b(s_sc_b),
    .mix_f(s_mix_f), .mix_b(s_mix_b),
    .frgd(s_frgd), .bkgd(s_bkgd), .fill_clr(s_src_f == 3'd1 ? s_frgd : s_bkgd),
    .wmask(s_wmask), .x_right(s_dst_cntl[0]), .y_down(s_dst_cntl[1]),
    .busy(e_busy), .hd_wait(e_hd_wait), .hd_stb(e_hd_stb), .hd_word(e_hd_word),
    .m_req(e_vr_req), .m_we(e_vr_we), .m_addr(e_vr_addr), .m_wdata(e_vr_wdata), .m_be(e_vr_be),
    .m_done(e_vr_done), .m_rvalid(e_vr_rvalid), .m_rdata(vr_rdata)
);

/* ------------------------------------------------------------------ */
/* Write consumer                                                       */
/* ------------------------------------------------------------------ */
localparam C_IDLE = 3'd0, C_RD = 3'd1, C_MERGE = 3'd2, C_X = 3'd3, C_Y = 3'd4,
           C_TRIG = 3'd5, C_WAIT = 3'd6, C_HD = 3'd7;
reg [2:0]  c_st;
reg [8:0]  c_idx;
reg [31:0] c_d;
reg [3:0]  c_be;
reg [31:0] c_nv;
reg [15:0] c_tw, c_th;          /* trigger size */
reg        c_trig_x;            /* DST_X_WIDTH: DST_X before the trigger */
reg        c_xy;                /* DST_X_Y: DST_X then DST_Y */

wire [31:0] c_mask = {{8{c_be[3]}}, {8{c_be[2]}}, {8{c_be[1]}}, {8{c_be[0]}}};
wire [31:0] c_merged = (reg_q & ~c_mask) | (c_d & c_mask);
wire        c_hd_reg = (c_idx >= I_HOST_DATA0) && (c_idx <= I_HOST_DATAF);
wire        c_ro = (c_idx == I_CHIP_ID) || (c_idx == I_STAT0) || (c_idx == I_FIFO_STAT) || (c_idx == I_GUI_STAT);

/* bus side */
localparam B_IDLE = 4'd0, B_HOLD = 4'd1, B_CFG = 4'd2, B_CFGR = 4'd3, B_WAITQ = 4'd4,
           B_RREG = 4'd5, B_RREG2 = 4'd6, B_PUSH = 4'd7, B_VW0 = 4'd8, B_VW1 = 4'd9,
           B_VR0 = 4'd10, B_VR1 = 4'd11, B_ACK = 4'd12, B_CFGR2 = 4'd13;
reg [3:0]  b_st;

wire quiet = (wf_count == 5'd0) && !wf_rd && (c_st == C_IDLE) && !e_busy && !wf_wr;
wire idle  = quiet && !e_hd_wait;
assign dbg_quiet = quiet;
assign dbg_idle  = idle && (b_st == B_IDLE || b_st == B_HOLD);

/* events from the CRTC */
wire ev_vblank, ev_vline;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        c_st <= C_IDLE; c_idx <= 9'd0; c_d <= 32'd0; c_be <= 4'd0; c_nv <= 32'd0;
        c_tw <= 16'd0; c_th <= 16'd0; c_trig_x <= 1'b0; c_xy <= 1'b0;
        wf_rd <= 1'b0; rf_we <= 1'b0; rf_waddr <= 9'd0; rf_wdata <= 32'd0;
        e_start <= 1'b0; e_mode <= 2'd0; e_w <= 16'd0; e_h <= 16'd0; e_abort <= 1'b0;
        e_hd_stb <= 1'b0; e_hd_word <= 32'd0;
        s_h_total <= 32'd0; s_h_sync <= 32'd0; s_v_total <= 32'd0; s_v_sync <= 32'd0;
        s_off_pitch <= 32'd0; s_gen_cntl <= 32'h40; s_vline <= 11'd0;
        s_cur_clr0 <= 32'd0; s_cur_clr1 <= 32'd0; s_cur_posn <= 32'd0; s_cur_off <= 32'd0;
        s_cur_offset <= 20'd0; s_gp_io <= 32'd0; s_clock_cntl <= 32'd0;
        s_dac_8bit <= 1'b0; s_cur_en <= 1'b0;
        s_dst_off_pitch <= 32'd0; s_src_off_pitch <= 32'd0;
        s_dst_x <= 16'd0; s_dst_y <= 16'd0; s_dst_w <= 16'd0; s_dst_h <= 16'd0;
        s_src_x <= 16'd0; s_src_y <= 16'd0; s_dst_cntl <= 2'd0;
        s_sc_l <= 16'd0; s_sc_r <= 16'd4095; s_sc_t <= 16'd0; s_sc_b <= 16'd16383;
        s_bkgd <= 32'd0; s_frgd <= 32'd0; s_wmask <= 32'd0;
        s_mix_f <= 4'd0; s_mix_b <= 4'd0; s_src_f <= 3'd0; s_src_b <= 3'd0;
        int_cntl <= 32'd0;
        dac_widx <= 8'd0; dac_wcomp <= 2'd0; dac_mask <= 8'hFF;
    end else begin
        wf_rd    <= 1'b0;
        rf_we    <= 1'b0;
        e_start  <= 1'b0;
        e_abort  <= 1'b0;
        e_hd_stb <= 1'b0;
        pal_we   <= 1'b0;

        case (c_st)
        C_IDLE: if (!wf_empty && !wf_rd) begin
            wf_rd <= 1'b1;
            c_be  <= wf_dout[44:41];
            c_idx <= wf_dout[40:32];
            c_d   <= wf_dout[31:0];
            c_st  <= C_RD;               /* RAM read address = c_idx next clock */
        end
        C_RD: c_st <= C_MERGE;           /* reg_q valid next clock */
        C_MERGE: begin
            c_nv <= c_merged;
            c_st <= C_IDLE;
            if (!c_ro) begin
                if (c_idx != I_INT_CNTL) begin
                    rf_we    <= 1'b1;
                    rf_waddr <= c_idx;
                    rf_wdata <= (c_idx == I_CLOCK_CNTL) ? (c_merged & ~32'h40) : c_merged;
                end
                case (c_idx)
                I_H_TOTAL:       s_h_total   <= c_merged;
                I_H_SYNC:        s_h_sync    <= c_merged;
                I_V_TOTAL:       s_v_total   <= c_merged;
                I_V_SYNC:        s_v_sync    <= c_merged;
                I_VLINE:         s_vline     <= c_merged[10:0];
                I_OFF_PITCH:     s_off_pitch <= c_merged;
                I_GEN_CNTL:      s_gen_cntl  <= c_merged;
                I_CUR_CLR0:      s_cur_clr0  <= c_merged;
                I_CUR_CLR1:      s_cur_clr1  <= c_merged;
                I_CUR_OFFSET:    s_cur_offset <= c_merged[19:0];
                I_CUR_POSN:      s_cur_posn  <= c_merged;
                I_CUR_OFF:       s_cur_off   <= c_merged;
                I_GP_IO:         s_gp_io     <= c_merged;
                I_DAC_CNTL:      s_dac_8bit  <= c_merged[8];
                I_GEN_TEST:      s_cur_en    <= c_merged[7];
                I_DST_OFF_PITCH: s_dst_off_pitch <= c_merged;
                I_SRC_OFF_PITCH: s_src_off_pitch <= c_merged;
                I_DST_X:         s_dst_x     <= c_merged[15:0];
                I_DST_Y:         s_dst_y     <= c_merged[15:0];
                I_DST_WIDTH:     s_dst_w     <= c_merged[15:0];
                I_DST_HEIGHT:    s_dst_h     <= c_merged[15:0];
                I_DST_CNTL:      s_dst_cntl  <= c_merged[1:0];
                I_SRC_X:         s_src_x     <= c_merged[15:0];
                I_SRC_Y:         s_src_y     <= c_merged[15:0];
                I_SC_LEFT:       s_sc_l      <= c_merged[15:0];
                I_SC_RIGHT:      s_sc_r      <= c_merged[15:0];
                I_SC_TOP:        s_sc_t      <= c_merged[15:0];
                I_SC_BOTTOM:     s_sc_b      <= c_merged[15:0];
                I_BKGD_CLR:      s_bkgd      <= c_merged;
                I_FRGD_CLR:      s_frgd      <= c_merged;
                I_WRITE_MASK:    s_wmask     <= c_merged;
                I_DP_MIX:        begin s_mix_f <= c_merged[19:16]; s_mix_b <= c_merged[3:0]; end
                I_DP_SRC:        begin s_src_f <= c_merged[10:8];  s_src_b <= c_merged[2:0]; end
                I_CLOCK_CNTL: begin
                    s_clock_cntl <= c_merged & ~32'h40;
                    if (c_be[2] && c_merged[9]) pll[c_merged[15:10]] <= c_merged[23:16];
                end
                I_DAC_REGS: begin : dacw
                    reg [7:0] wi;
                    reg [1:0] wc;
                    wi = dac_widx; wc = dac_wcomp;
                    if (c_be[0]) begin wi = c_merged[7:0]; wc = 2'd0; end
                    if (c_be[1]) begin
                        pal_we    <= 1'b1;
                        pal_widx  <= wi;
                        pal_wcomp <= wc;
                        pal_wdata <= c_merged[15:8];
                        if (wc == 2'd2) begin wc = 2'd0; wi = wi + 8'd1; end
                        else wc = wc + 2'd1;
                    end
                    dac_widx  <= wi;
                    dac_wcomp <= wc;
                    if (c_be[2]) dac_mask <= c_merged[23:16];
                end
                default: ;
                endcase

                /* triggers (full-dword writes) and host data */
                if (c_be == 4'hF) begin
                    case (c_idx)
                    I_DST_HEIGHT_WIDTH: begin c_tw <= c_merged[15:0]; c_th <= c_merged[31:16]; c_st <= C_TRIG; end
                    I_DST_X_WIDTH: begin
                        c_tw <= c_merged[15:0]; c_th <= s_dst_h;
                        c_trig_x <= 1'b1; c_st <= C_X;
                    end
                    I_DST_WIDTH_HEIGHT: begin c_tw <= c_merged[31:16]; c_th <= c_merged[15:0]; c_st <= C_TRIG; end
                    I_DST_X_Y: begin c_xy <= 1'b1; c_st <= C_X; end
                    I_SET_GUI, I_SET_GUI2: begin c_tw <= s_dst_w; c_th <= s_dst_h; c_st <= C_TRIG; end
                    default: ;
                    endcase
                end
                if (c_hd_reg && e_hd_wait) begin
                    e_hd_stb  <= 1'b1;
                    e_hd_word <= c_merged;
                    c_st      <= C_HD;
                end
            end
        end
        C_X: begin                       /* DST_X := packed x */
            rf_we    <= 1'b1;
            rf_waddr <= I_DST_X;
            rf_wdata <= c_trig_x ? {16'b0, c_nv[31:16]} : {16'b0, c_nv[15:0]};
            s_dst_x  <= c_trig_x ? c_nv[31:16] : c_nv[15:0];
            if (c_trig_x) begin c_trig_x <= 1'b0; c_st <= C_TRIG; end
            else c_st <= C_Y;
        end
        C_Y: begin
            rf_we    <= 1'b1;
            rf_waddr <= I_DST_Y;
            rf_wdata <= {16'b0, c_nv[31:16]};
            s_dst_y  <= c_nv[31:16];
            c_xy     <= 1'b0;
            c_st     <= C_IDLE;
        end
        C_TRIG: begin
            if (c_tw == 16'd0 || c_th == 16'd0) c_st <= C_IDLE;
            else if (e_hd_wait) e_abort <= 1'b1;      /* new op abandons an open host-data op */
            else begin
                e_w <= c_tw; e_h <= c_th;
                e_mode <= (s_src_f == 3'd2) ? ((s_src_b != 3'd2) ? 2'd2 : 2'd3) :
                          (s_src_f == 3'd3) ? 2'd1 : 2'd0;
                e_start <= 1'b1;
                c_st <= C_WAIT;
            end
        end
        C_WAIT: if (!e_start && !e_busy) c_st <= C_IDLE;   /* fill/blit done, or host data open */
        C_HD:   if (!e_hd_stb && !e_busy) c_st <= C_IDLE;
        default: c_st <= C_IDLE;
        endcase

        /* CRTC_INT_CNTL: write-1-to-clear status bits, hardware events */
        begin : intc
            reg [31:0] ic;
            ic = int_cntl;
            if (c_st == C_MERGE && c_idx == I_INT_CNTL)
                ic = (((int_cntl & ~c_mask) | (c_d & c_mask)) & ~32'h514) |
                     (int_cntl & 32'h514 & ~(c_d & c_mask));
            if (ev_vblank) ic = ic | 32'h4;
            if (ev_vline)  ic = ic | 32'h10;
            int_cntl <= ic;
        end
    end
end

assign irq = (int_cntl[2] & int_cntl[1]) | (int_cntl[4] & int_cntl[3]);

/* ------------------------------------------------------------------ */
/* VRAM arbiter: CRTC > bus > engine                                    */
/* ------------------------------------------------------------------ */
wire        c_vr_req;
wire [20:0] c_vr_addr;
wire [3:0]  c_vr_len;
reg         c_vr_done, c_vr_rvalid;

reg         b_vr_req, b_vr_we;
reg  [20:0] b_vr_addr;
reg  [31:0] b_vr_wdata;
reg  [3:0]  b_vr_be;
reg         b_vr_done, b_vr_rvalid;

reg  [1:0]  a_own;              /* 0 none, 1 crtc, 2 bus, 3 engine */
reg         a_cmd;              /* command not yet acked */
reg  [3:0]  a_left;             /* read words still to come */
reg         a_we;

assign vr_req   = a_cmd;
assign vr_we    = (a_own == 2'd2) ? b_vr_we : (a_own == 2'd3) ? e_vr_we : 1'b0;
assign vr_addr  = (a_own == 2'd1) ? c_vr_addr : (a_own == 2'd2) ? b_vr_addr : e_vr_addr;
assign vr_wdata = (a_own == 2'd2) ? b_vr_wdata : e_vr_wdata;
assign vr_be    = (a_own == 2'd2) ? b_vr_be : (a_own == 2'd3) ? e_vr_be : 4'hF;
assign vr_len   = (a_own == 2'd1) ? c_vr_len : 4'd1;

wire a_fin = (a_own != 2'd0) && ((a_we && a_cmd && vr_ack) || (!a_we && vr_rvalid && a_left == 4'd1));
always @(*) begin
    c_vr_done   = a_fin && a_own == 2'd1;
    b_vr_done   = a_fin && a_own == 2'd2;
    e_vr_done   = a_fin && a_own == 2'd3;
    c_vr_rvalid = vr_rvalid && a_own == 2'd1;
    b_vr_rvalid = vr_rvalid && a_own == 2'd2;
    e_vr_rvalid = vr_rvalid && a_own == 2'd3;
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        a_own <= 2'd0; a_cmd <= 1'b0; a_left <= 4'd0; a_we <= 1'b0;
    end else if (a_own == 2'd0) begin
        if (c_vr_req)      begin a_own <= 2'd1; a_cmd <= 1'b1; a_we <= 1'b0;     a_left <= c_vr_len; end
        else if (b_vr_req) begin a_own <= 2'd2; a_cmd <= 1'b1; a_we <= b_vr_we;  a_left <= 4'd1; end
        else if (e_vr_req) begin a_own <= 2'd3; a_cmd <= 1'b1; a_we <= e_vr_we;  a_left <= 4'd1; end
    end else begin
        if (a_cmd && vr_ack) a_cmd <= 1'b0;
        if (vr_rvalid && !a_we) a_left <= a_left - 4'd1;
        if (a_fin) a_own <= 2'd0;
    end
end

/* ------------------------------------------------------------------ */
/* Pixel clock enable, CRTC                                             */
/* ------------------------------------------------------------------ */
reg [7:0] pix_acc;
reg       pix_ce;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin pix_acc <= 8'd0; pix_ce <= 1'b0; end
    else if (pix_acc + PIX_NUM >= PIX_DEN) begin pix_acc <= pix_acc + PIX_NUM - PIX_DEN; pix_ce <= 1'b1; end
    else begin pix_acc <= pix_acc + PIX_NUM; pix_ce <= 1'b0; end
end

wire [23:0] pal_rdata;
wire [10:0] vline;
wire        in_vblank;

ragepro_crtc #(.VRAM_SIZE(VRAM_SIZE)) u_crtc (
    .clk(clk), .rst_n(rst_n), .pix_ce(pix_ce),
    .h_total_disp(s_h_total), .h_sync(s_h_sync), .v_total_disp(s_v_total), .v_sync(s_v_sync),
    .off_pitch(s_off_pitch), .gen_cntl(s_gen_cntl), .dac_8bit(s_dac_8bit), .dac_mask(dac_mask),
    .cur_en(s_cur_en), .cur_clr0(s_cur_clr0), .cur_clr1(s_cur_clr1), .cur_offset(s_cur_offset),
    .cur_posn(s_cur_posn), .cur_hv_off(s_cur_off), .vline_target(s_vline),
    .pal_we(pal_we), .pal_widx(pal_widx), .pal_wcomp(pal_wcomp), .pal_wdata(pal_wdata),
    .pal_re(pal_re), .pal_ridx(dac_ridx), .pal_rdata(pal_rdata),
    .m_req(c_vr_req), .m_addr(c_vr_addr), .m_len(c_vr_len),
    .m_done(c_vr_done), .m_rvalid(c_vr_rvalid), .m_rdata(vr_rdata),
    .vline(vline), .in_vblank(in_vblank), .ev_vblank(ev_vblank), .ev_vline(ev_vline),
    .underflow(dbg_underflow),
    .pix_stb(pix_stb), .pix_r(pix_r), .pix_g(pix_g), .pix_b(pix_b),
    .pix_de(pix_de), .pix_hs(pix_hs), .pix_vs(pix_vs), .pix_sof(pix_sof)
);

/* ------------------------------------------------------------------ */
/* Bus FSM                                                              */
/* ------------------------------------------------------------------ */
reg        r_cfg, r_we, r_reg;
reg [2:0]  r_n;                 /* bytes */
reg [31:0] r_wdata, r_val;
reg [10:0] r_roff;
reg [22:0] r_voff;
reg [7:0]  r_coff;              /* config byte pointer */
reg [2:0]  r_i;                 /* byte counter */
reg [31:0] r_w0;                /* first VRAM word read */
reg        r_hit;
wire [7:0] cfgram_q_byte = cfgram_q[r_coff[1:0]*8 +: 8];

/* register lanes of the access */
wire [1:0] r_l0 = r_roff[1:0];
reg  [3:0] r_be;
reg [31:0] r_d;                 /* LE dword with the written bytes in place */
integer L;
always @(*) begin
    r_be = 4'd0;
    r_d  = 32'd0;
    for (L = 0; L < 4; L = L + 1) begin : lanes
        reg [1:0] i;
        i = L[1:0] - r_l0;
        if ({1'b0, i} < r_n) begin
            r_be[L] = 1'b1;
            r_d[L*8 +: 8] = r_wdata >> (8 * (r_n - 1 - i));
        end
    end
end

/* reads: the model passes ((1 << size) - 1) << (off & 3), truncated */
wire [6:0] r_be_rd7 = (r_n == 3'd1 ? 7'h1 : r_n == 3'd2 ? 7'h3 : 7'hF) << r_l0;
wire [3:0] r_be_rd  = r_be_rd7[3:0];

/* GP_IO monitor sense (model RagePro::gpio_pins) */
function [31:0] gpio_pins(input [31:0] r, input [2:0] sstd, input [5:0] sext);
    reg [2:0] oe, ov, low, mon, lines;
    begin
        oe = {r[29], r[28], r[24]};
        ov = {r[13], r[12], r[8]};
        low = oe & ~ov;
        case (low)
        3'd4:    mon = {1'b1, sext[5:4]};
        3'd2:    mon = {sext[3], 1'b1, sext[2]};
        3'd1:    mon = {sext[1:0], 1'b1};
        default: mon = sstd;
        endcase
        lines = (mon & ~oe) | (ov & oe);
        gpio_pins = (r & ~32'h00003100) | {18'b0, lines[2], lines[1], 3'b0, lines[0], 8'b0};
    end
endfunction

/* value of a register dword for a read (lane 1 of DAC_REGS filled in B_RREG2) */
reg [31:0] rd_dword;
wire [8:0] r_idx = r_roff[10:2];
always @(*) begin
    case (r_idx)
    I_VLINE:      rd_dword = (reg_q & 32'h7FF) | {5'b0, vline, 16'b0};
    I_INT_CNTL:   rd_dword = {int_cntl[31:1], in_vblank};
    I_CLOCK_CNTL: rd_dword = (reg_q & 32'hFF00FFFF) | {8'b0, pll[reg_q[15:10]], 16'b0};
    I_GP_IO:      rd_dword = gpio_pins(reg_q, sense_std, sense_ext);
    I_DAC_REGS:   rd_dword = {dac_ridx, dac_mask, 8'h00, dac_widx};
    I_CHIP_ID:    rd_dword = CHIP_ID;
    I_STAT0:      rd_dword = STAT0;
    default:      rd_dword = reg_q;
    endcase
end

wire [4:0]  fifo_used = wf_count + ((c_st != C_IDLE) ? 5'd1 : 5'd0);
wire [4:0]  fifo_used16 = (fifo_used > 5'd16) ? 5'd16 : fifo_used;
wire [31:0] fifo_stat = {16'b0, ~(16'hFFFF >> fifo_used16)};
wire [31:0] gui_stat  = {8'b0, 8'd128 - {3'b0, fifo_used}, 15'b0, !idle};

/* byte i of a dword d in bus order: lane (l0 + i) & 3 */
function [31:0] lanes_out(input [31:0] d, input [1:0] l0, input [2:0] n);
    integer k;
    reg [1:0] ln;
    begin
        lanes_out = 32'd0;
        for (k = 0; k < 4; k = k + 1)
            if (k < n) begin
                ln = l0 + k[1:0];
                lanes_out = (lanes_out << 8) | {24'b0, d[ln*8 +: 8]};
            end
    end
endfunction

/* VRAM: up to two words, window of 8 bytes */
wire [20:0] v_wa0 = r_voff[22:2];
wire [20:0] v_wa1 = r_voff[22:2] + 21'd1;
wire        v_span = ({1'b0, r_voff[1:0]} + r_n) > 4'd4;
wire        v_ok0 = ({11'b0, v_wa0} < VRAM_WORDS);
wire        v_ok1 = ({11'b0, v_wa1} < VRAM_WORDS);
reg  [63:0] v_wd;               /* write window */
reg  [7:0]  v_wbe;
integer B;
always @(*) begin
    v_wd = 64'd0; v_wbe = 8'd0;
    for (B = 0; B < 4; B = B + 1)
        if (B < r_n) begin
            v_wd[(r_voff[1:0] + B) * 8 +: 8] = r_wdata >> (8 * (r_n - 1 - B));
            v_wbe[r_voff[1:0] + B] = 1'b1;
        end
end
function [31:0] vbytes(input [63:0] win, input [1:0] l0, input [2:0] n);
    integer k;
    begin
        vbytes = 32'd0;
        for (k = 0; k < 4; k = k + 1)
            if (k < n) vbytes = (vbytes << 8) | {24'b0, win[(l0 + k) * 8 +: 8]};
    end
endfunction

assign rf_raddr = (c_st != C_IDLE) ? c_idx : r_idx;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        b_st <= B_IDLE; pci_ack <= 1'b0; pci_devsel <= 1'b0; pci_rdata <= 32'd0;
        r_cfg <= 1'b0; r_we <= 1'b0; r_reg <= 1'b0; r_n <= 3'd4; r_wdata <= 32'd0; r_val <= 32'd0;
        r_roff <= 11'd0; r_voff <= 23'd0; r_coff <= 8'd0; r_i <= 3'd0; r_w0 <= 32'd0; r_hit <= 1'b0;
        wf_wr <= 1'b0; wf_din <= 45'd0;
        b_vr_req <= 1'b0; b_vr_we <= 1'b0; b_vr_addr <= 21'd0; b_vr_wdata <= 32'd0; b_vr_be <= 4'd0;
        cfg_cmd_lo <= 8'd0; cfg_cmd_hi <= 1'b0; cfg_cls <= 8'd0; cfg_lat <= 8'd0; cfg_irqline <= 8'd0;
        bar0_hi <= 8'd0; bar1_hi <= 24'd0; bar2_hi <= 20'd0;
        cfgram_we <= 1'b0; cfgram_addr <= 6'd0; cfgram_wd <= 32'd0; cfgram_be <= 4'd0;
        dac_ridx <= 8'd0; dac_rcomp <= 2'd0; pal_re <= 1'b0;
    end else begin
        pci_ack   <= 1'b0;
        wf_wr     <= 1'b0;
        cfgram_we <= 1'b0;
        pal_re    <= 1'b0;

        /* DAC_REGS byte 3 written: read index (applied when the write is consumed) */
        if (c_st == C_MERGE && !c_ro && c_idx == I_DAC_REGS && c_be[3]) begin
            dac_ridx <= c_merged[31:24]; dac_rcomp <= 2'd0;
        end

        case (b_st)
        B_IDLE: if (pci_req) begin
            r_cfg   <= pci_cfg;
            r_we    <= pci_we;
            r_n     <= (pci_size == 2'd0) ? 3'd1 : (pci_size == 2'd1) ? 3'd2 : 3'd4;
            r_wdata <= pci_wdata;
            r_val   <= 32'd0;
            r_i     <= 3'd0;
            r_coff  <= pci_addr[7:0];
            r_hit   <= d_hit;
            r_reg   <= d_reg;
            r_roff  <= d_roff;
            r_voff  <= d_voff;
            if (pci_cfg) b_st <= B_CFG;
            else if (!d_hit) begin
                pci_rdata <= 32'hFFFFFFFF; pci_devsel <= 1'b0; pci_ack <= 1'b1; b_st <= B_HOLD;
            end else if (d_reg && pci_we) b_st <= B_PUSH;
            else if (d_reg && (d_roff[10:2] == I_FIFO_STAT || d_roff[10:2] == I_GUI_STAT)) b_st <= B_RREG2;
            else b_st <= B_WAITQ;
        end
        B_HOLD: b_st <= B_IDLE;

        /* ---- config space, one byte per step ---- */
        B_CFG: begin
            if (r_i == r_n) begin
                pci_rdata <= r_val; pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
            end else if (r_coff >= 8'h40) begin
                cfgram_addr <= r_coff[7:2];
                if (r_we) begin
                    cfgram_we <= 1'b1;
                    cfgram_be <= 4'b0001 << r_coff[1:0];
                    cfgram_wd <= {4{r_wdata[(r_n - 1 - r_i) * 8 +: 8]}};
                    r_coff <= r_coff + 8'd1; r_i <= r_i + 3'd1;
                end else
                    b_st <= B_CFGR;
            end else begin
                if (r_we) begin : cfgw
                    reg [7:0] b;
                    b = r_wdata[(r_n - 1 - r_i) * 8 +: 8];
                    case (r_coff)
                    8'h04: cfg_cmd_lo <= b & 8'h47;
                    8'h05: cfg_cmd_hi <= b[0];
                    8'h0C: cfg_cls <= b;
                    8'h0D: cfg_lat <= b;
                    8'h3C: cfg_irqline <= b;
                    8'h13: bar0_hi <= b;
                    8'h15: bar1_hi[7:0] <= b;
                    8'h16: bar1_hi[15:8] <= b;
                    8'h17: bar1_hi[23:16] <= b;
                    8'h19: bar2_hi[3:0] <= b[7:4];
                    8'h1A: bar2_hi[11:4] <= b;
                    8'h1B: bar2_hi[19:12] <= b;
                    default: ;
                    endcase
                end else
                    r_val <= {r_val[23:0], cfg_rom(r_coff, cfg_cmd_lo, cfg_cmd_hi, cfg_cls, cfg_lat,
                                                   cfg_irqline, bar0_hi, bar1_hi, bar2_hi)};
                r_coff <= r_coff + 8'd1; r_i <= r_i + 3'd1;
            end
        end
        B_CFGR: b_st <= B_CFGR2;            /* RAM address set last clock */
        B_CFGR2: begin
            r_val  <= {r_val[23:0], cfgram_q_byte};
            r_coff <= r_coff + 8'd1; r_i <= r_i + 3'd1;
            b_st   <= B_CFG;
        end

        /* ---- register write: into the FIFO ---- */
        B_PUSH: if (!wf_full && !wf_wr) begin
            wf_wr  <= 1'b1;
            wf_din <= {r_be, r_idx, r_d};
            pci_rdata <= 32'd0; pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
        end

        /* ---- wait until the CPU may see sequential state ---- */
        B_WAITQ: if (quiet && !wf_wr) begin
            if (r_reg) begin
                b_st <= B_RREG;                /* RAM read address = r_idx now */
                if (r_idx == I_DAC_REGS) pal_re <= 1'b1;
            end else if (r_we) begin
                b_vr_req <= v_ok0; b_vr_we <= 1'b1; b_vr_addr <= v_wa0;
                b_vr_wdata <= v_wd[31:0]; b_vr_be <= v_wbe[3:0];
                b_st <= v_ok0 ? B_VW0 : B_VW1;
            end else begin
                b_vr_req <= v_ok0; b_vr_we <= 1'b0; b_vr_addr <= v_wa0;
                r_w0 <= 32'hFFFFFFFF;
                b_st <= v_ok0 ? B_VR0 : B_VR1;
            end
        end
        B_RREG: b_st <= B_RREG2;              /* reg_q / palette valid next clock */
        B_RREG2: begin
            if (r_idx == I_FIFO_STAT)      pci_rdata <= lanes_out(fifo_stat, r_l0, r_n);
            else if (r_idx == I_GUI_STAT)  pci_rdata <= lanes_out(gui_stat, r_l0, r_n);
            else if (r_idx == I_DAC_REGS && r_be_rd[1]) begin
                pci_rdata <= lanes_out(rd_dword | {16'b0, pal_rdata[dac_rcomp*8 +: 8], 8'b0}, r_l0, r_n);
                if (dac_rcomp == 2'd2) begin dac_rcomp <= 2'd0; dac_ridx <= dac_ridx + 8'd1; end
                else dac_rcomp <= dac_rcomp + 2'd1;
            end else
                pci_rdata <= lanes_out(rd_dword, r_l0, r_n);
            pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
        end

        /* ---- VRAM write: word 0, then word 1 if the access spans ---- */
        B_VW0: if (b_vr_done) begin
            b_vr_req <= 1'b0;
            b_st <= B_VW1;
        end
        B_VW1: begin
            if (v_span && v_ok1 && !b_vr_req) begin
                b_vr_req <= 1'b1; b_vr_we <= 1'b1; b_vr_addr <= v_wa1;
                b_vr_wdata <= v_wd[63:32]; b_vr_be <= v_wbe[7:4];
                b_st <= B_ACK;
            end else begin
                pci_rdata <= 32'd0; pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
            end
        end
        B_ACK: if (b_vr_done) begin
            b_vr_req <= 1'b0;
            pci_rdata <= r_we ? 32'd0 : vbytes({vr_rdata, r_w0}, r_voff[1:0], r_n);
            pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
        end

        /* ---- VRAM read ---- */
        B_VR0: if (b_vr_done) begin
            b_vr_req <= 1'b0;
            r_w0 <= vr_rdata;
            b_st <= B_VR1;
        end
        B_VR1: begin
            if (v_span && v_ok1 && !b_vr_req) begin
                b_vr_req <= 1'b1; b_vr_we <= 1'b0; b_vr_addr <= v_wa1;
                b_st <= B_ACK;
            end else begin
                pci_rdata <= vbytes({32'hFFFFFFFF, r_w0}, r_voff[1:0], r_n);
                pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
            end
        end
        default: b_st <= B_IDLE;
        endcase
    end
end

endmodule
