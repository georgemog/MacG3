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
 * 0x7FFC00, BE framebuffer at 0x800000 (same bytes; MEM_CNTL[25:24] /
 * [27:26] swap the bytes of 16 / 32 bpp pixels in the lower / upper one). BAR1
 * 256 B I/O = register bytes 0x00-0xFF. BAR2 4 KB memory, wraps at 2 KB:
 * [0x400, 0x7FF] block 0, [0, 0x3FF] block 1. VRAM beyond VRAM_SIZE and
 * BAR hits with the command bit off are not claimed (master abort).
 *
 * Register file: 512 dwords (MM offsets 0-0x7FC) in a RAM, every dword
 * readable/writable as in the model, plus shadows of the registers the
 * hardware uses. Computed reads: CRTC_VLINE_CRNT, CRTC_INT_CNTL (bit 0 =
 * vertical blank), CLOCK_CNTL (PLL data byte), GP_IO (Apple monitor sense),
 * DAC_REGS (index/mask, palette data popped on a lane-1 read), FIFO_STAT,
 * GUI_STAT, CONFIG_CNTL (CFG_MEM_AP_LOC [13:4] = BAR0[31:22], read-only:
 * OS X 10.2's ATIRagePro takes the VRAM address from it), CONFIG_CHIP_ID,
 * CONFIG_STAT0.
 *
 * Ordering: as on the mach64, only draw-engine registers are queued.
 * Writes to block 0 dwords 0x40-0xFF and to block 1 go into a 16-entry
 * FIFO and are applied in order by one consumer (register RAM, shadows,
 * 2D triggers, host data); reads of them and framebuffer accesses wait
 * until the FIFO is empty and the engine is not drawing, so the CPU sees
 * the same sequential state as the model. Block 0 dwords 0x00-0x3F (CRTC,
 * cursor, GP_IO, CLOCK_CNTL, BUS/CONFIG/MEM_CNTL, DAC, GEN_TEST_CNTL, ...)
 * are read and written directly, between two FIFO entries, without waiting
 * for the engine: the engine only uses them when an operation starts
 * (CRTC_H_TOTAL_DISP: default pitch, CRTC_GEN_CNTL: default depth), so a
 * write to those two still waits until the FIFO is empty and the engine
 * idle. CRTC_INT_CNTL has its own path (B_INTW): an interrupt ack must
 * take effect before the handler returns, even mid-blit.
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
 * VRAM port: one command at a time (up to two scanout reads in flight,
 * see the arbiter). vr_req is held with
 * vr_we/addr/wdata/be/len until a one-clock vr_ack; a write is complete
 * with the ack, a read of vr_len words (1..SCAN_BURST, consecutive word addresses)
 * returns them on vr_rvalid/vr_rdata (at or after the ack). Data is
 * little-endian: byte k of the word = VRAM byte addr*4+k.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro #(
    parameter VRAM_SIZE = 2*1024*1024,    /* 2, 4 or 6 MB */
    parameter PIX_NUM   = 9,              /* fixed pixel clock = clk * PIX_NUM / PIX_DEN */
    parameter PIX_DEN   = 20,
    parameter PIX_DYN   = 0,              /* 1: pixel clock from the PLL registers (docs/hires.md) */
    parameter [16:0] PIX_K        = 17'd28151,  /* 2 * 14.31818 MHz / f_clk * 65536 (66.67 MHz) */
    parameter [16:0] PIX_CAP      = 17'd65536,  /* max step 8/15/16 bpp (65536 = a pixel every clock) */
    parameter [16:0] PIX_CAP_DEEP = 17'd43691,  /* max step 24/32 bpp (44.4 MHz at 66.67) */
    parameter SCAN_BURST = 8              /* scanout read burst, words (1..32) */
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
    output wire [5:0]  vr_len,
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
                 I_CLOCK_CNTL = 9'h024, I_MEM_CNTL = 9'h02C, I_DAC_REGS = 9'h030, I_DAC_CNTL = 9'h031,
                 I_GEN_TEST = 9'h034, I_CNFG_CNTL = 9'h037, I_CHIP_ID = 9'h038, I_STAT0 = 9'h039,
                 I_DST_OFF_PITCH = 9'h040, I_DST_X = 9'h041, I_DST_Y = 9'h042, I_DST_Y_X = 9'h043,
                 I_DST_WIDTH = 9'h044, I_DST_HEIGHT = 9'h045, I_DST_HEIGHT_WIDTH = 9'h046,
                 I_DST_X_WIDTH = 9'h047, I_DST_CNTL = 9'h04C,
                 I_SRC_OFF_PITCH = 9'h060, I_SRC_X = 9'h061, I_SRC_Y = 9'h062, I_SRC_Y_X = 9'h063,
                 I_SRC_W1 = 9'h064, I_SRC_H1 = 9'h065, I_SRC_H1W1 = 9'h066,
                 I_SRC_XS = 9'h067, I_SRC_YS = 9'h068, I_SRC_YXS = 9'h069,
                 I_SRC_W2 = 9'h06A, I_SRC_H2 = 9'h06B, I_SRC_H2W2 = 9'h06C, I_SRC_CNTL = 9'h06D,
                 I_HOST_DATA0 = 9'h080, I_HOST_DATAF = 9'h08F, I_HOST_CNTL = 9'h090,
                 I_PAT0 = 9'h0A0, I_PAT1 = 9'h0A1, I_PAT_CNTL = 9'h0A2,
                 I_SC_LEFT = 9'h0A8, I_SC_RIGHT = 9'h0A9, I_SC_LR = 9'h0AA,
                 I_SC_TOP = 9'h0AB, I_SC_BOTTOM = 9'h0AC, I_SC_TB = 9'h0AD,
                 I_BKGD_CLR = 9'h0B0, I_FRGD_CLR = 9'h0B1, I_WRITE_MASK = 9'h0B2,
                 I_PIX_WIDTH = 9'h0B4, I_DP_MIX = 9'h0B5, I_DP_SRC = 9'h0B6,
                 I_DST_X_Y = 9'h0BA, I_DST_WIDTH_HEIGHT = 9'h0BB,
                 I_SET_GUI2 = 9'h0BE, I_CLR_CMP_CNTL = 9'h0C2,
                 I_FIFO_STAT = 9'h0C4, I_TRAJ = 9'h0CC, I_GUI_STAT = 9'h0CE;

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
reg [15:0] s_src_w1, s_src_h1, s_src_xs, s_src_ys, s_src_w2, s_src_h2;
reg [2:0]  s_src_cntl, s_pat_cntl;
reg [1:0]  s_host_cntl, s_src_m;
reg [31:0] s_pat0, s_pat1;
reg [3:0]  s_pix_dst;
reg [3:0]  s_aper;              /* MEM_CNTL[27:24]: aperture byte order */
reg        s_pix_order;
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
wire        e_busy, e_hd_wait;
reg         e_hd_stb;
reg  [31:0] e_hd_word;
reg         e_abort;

/* pixel size: DP_DST_PIX_WIDTH, else the display depth */
wire [2:0]  g_crtc_bpb = (s_gen_cntl[10:8] == 3'd3 || s_gen_cntl[10:8] == 3'd4) ? 3'd2 :
                         (s_gen_cntl[10:8] == 3'd5) ? 3'd3 :
                         (s_gen_cntl[10:8] == 3'd6) ? 3'd4 : 3'd1;
wire [2:0]  g_bpb = (s_pix_dst == 4'd2) ? 3'd1 :
                    (s_pix_dst == 4'd3 || s_pix_dst == 4'd4) ? 3'd2 :
                    (s_pix_dst == 4'd5) ? 3'd3 :
                    (s_pix_dst == 4'd6) ? 3'd4 : g_crtc_bpb;
wire [12:0] g_disp_w  = ({5'b0, s_h_total[23:16]} + 13'd1) << 3;
wire [12:0] g_dpitch  = (s_dst_off_pitch[31:22] == 10'd0) ? g_disp_w : {s_dst_off_pitch[31:22], 3'b0};
wire [12:0] g_spitch  = (s_src_off_pitch[31:22] == 10'd0) ? g_dpitch : {s_src_off_pitch[31:22], 3'b0};

wire        e_vr_req, e_vr_we;
wire [20:0] e_vr_addr;
wire [31:0] e_vr_wdata;
wire [3:0]  e_vr_be;
wire [5:0]  e_vr_len;
reg         e_vr_done, e_vr_rvalid;

ragepro_2d #(.VRAM_SIZE(VRAM_SIZE)) u_2d (
    .clk(clk), .rst_n(rst_n),
    .start(e_start), .abort(e_abort), .bpb(g_bpb),
    .dst_x(s_dst_x), .dst_y(s_dst_y), .w(e_w), .h(e_h),
    .x_inc(s_dst_cntl[0]), .y_inc(s_dst_cntl[1]),
    .src_x(s_src_x), .src_y(s_src_y), .src_xs(s_src_xs), .src_ys(s_src_ys),
    .src_w1(s_src_w1), .src_h1(s_src_h1), .src_w2(s_src_w2), .src_h2(s_src_h2),
    .src_patt(s_src_cntl[0]), .src_rot(s_src_cntl[1]), .src_lin(s_src_cntl[2]),
    .dst_base({9'b0, s_dst_off_pitch[19:0], 3'b0}), .dst_pitch_px(g_dpitch),
    .src_base({9'b0, s_src_off_pitch[19:0], 3'b0}), .src_pitch_px(g_spitch),
    .sc_l(s_sc_l), .sc_r(s_sc_r), .sc_t(s_sc_t), .sc_b(s_sc_b),
    .fsel(s_src_f), .bsel(s_src_b), .msel(s_src_m),
    .mix_f(s_mix_f), .mix_b(s_mix_b),
    .frgd(s_frgd), .bkgd(s_bkgd), .wmask(s_wmask),
    .pat0(s_pat0), .pat1(s_pat1), .pat_cntl(s_pat_cntl),
    .msb_first(!s_pix_order), .host_align(s_host_cntl[0]), .host_be(s_host_cntl[1]),
    .busy(e_busy), .hd_wait(e_hd_wait), .hd_stb(e_hd_stb), .hd_word(e_hd_word),
    .m_req(e_vr_req), .m_we(e_vr_we), .m_addr(e_vr_addr), .m_wdata(e_vr_wdata), .m_be(e_vr_be), .m_len(e_vr_len),
    .m_done(e_vr_done), .m_rvalid(e_vr_rvalid), .m_rdata(vr_rdata)
);

/* ------------------------------------------------------------------ */
/* Write consumer                                                       */
/* ------------------------------------------------------------------ */
localparam C_IDLE = 3'd0, C_RD = 3'd1, C_MERGE = 3'd2, C_UP = 3'd3,
           C_TRIG = 3'd5, C_WAIT = 3'd6, C_HD = 3'd7;
reg [2:0]  c_st;
reg [3:0]  c_k;                 /* C_UP: component number */
reg        c_go;                /* C_UP: start the engine afterwards */
reg [8:0]  c_idx;
reg [31:0] c_d;
reg [3:0]  c_be;
reg [31:0] c_nv;
reg [15:0] c_tw, c_th;          /* trigger size */

wire [31:0] c_mask = {{8{c_be[3]}}, {8{c_be[2]}}, {8{c_be[1]}}, {8{c_be[0]}}};
wire [31:0] c_merged = (reg_q & ~c_mask) | (c_d & c_mask);

/* Composite registers (full-dword writes): their halves / fields go to
 * the component registers, one per clock in C_UP (the model's
 * RagePro::on_reg_write / set_gui_engine2). */
function c_comp(input [8:0] i);
    c_comp = (i == I_DST_Y_X) || (i == I_DST_X_Y) || (i == I_SRC_Y_X) || (i == I_SRC_H1W1) ||
             (i == I_SRC_YXS) || (i == I_SRC_H2W2) || (i == I_SC_LR) || (i == I_SC_TB) ||
             (i == I_DST_HEIGHT_WIDTH) || (i == I_DST_WIDTH_HEIGHT) || (i == I_DST_X_WIDTH) ||
             (i == I_TRAJ) || (i == I_SET_GUI2);
endfunction
function [9:0] pitch8(input [3:0] k);      /* DST_PITCH / 8 of the ENGINE2 table */
    case (k)
    4'd1: pitch8 = 10'd40;   4'd2: pitch8 = 10'd44;   4'd3: pitch8 = 10'd48;   4'd4: pitch8 = 10'd80;
    4'd5: pitch8 = 10'd100;  4'd6: pitch8 = 10'd112;  4'd7: pitch8 = 10'd64;   4'd8: pitch8 = 10'd128;
    4'd9: pitch8 = 10'd144;  4'd10: pitch8 = 10'd160; 4'd11: pitch8 = 10'd50;  4'd12: pitch8 = 10'd104;
    4'd13: pitch8 = 10'd200; 4'd14: pitch8 = 10'd56;  4'd15: pitch8 = 10'd256; default: pitch8 = 10'd0;
    endcase
endfunction
reg [8:0]  u_idx;
reg [31:0] u_val;
reg        u_last;
always @(*) begin : unpack
    reg [31:0] lo, hi, v;
    v  = c_nv;
    lo = {16'b0, c_nv[15:0]};
    hi = {16'b0, c_nv[31:16]};
    u_last = (c_k == 4'd1);
    u_idx = c_idx; u_val = 32'd0;
    case (c_idx)
    I_DST_Y_X:          begin u_idx = c_k[0] ? I_DST_X : I_DST_Y;       u_val = c_k[0] ? hi : lo; end
    I_DST_X_Y:          begin u_idx = c_k[0] ? I_DST_Y : I_DST_X;       u_val = c_k[0] ? hi : lo; end
    I_SRC_Y_X:          begin u_idx = c_k[0] ? I_SRC_X : I_SRC_Y;       u_val = c_k[0] ? hi : lo; end
    I_SRC_H1W1:         begin u_idx = c_k[0] ? I_SRC_W1 : I_SRC_H1;     u_val = c_k[0] ? hi : lo; end
    I_SRC_YXS:          begin u_idx = c_k[0] ? I_SRC_XS : I_SRC_YS;     u_val = c_k[0] ? hi : lo; end
    I_SRC_H2W2:         begin u_idx = c_k[0] ? I_SRC_W2 : I_SRC_H2;     u_val = c_k[0] ? hi : lo; end
    I_SC_LR:            begin u_idx = c_k[0] ? I_SC_RIGHT : I_SC_LEFT;  u_val = c_k[0] ? hi : lo; end
    I_SC_TB:            begin u_idx = c_k[0] ? I_SC_BOTTOM : I_SC_TOP;  u_val = c_k[0] ? hi : lo; end
    I_DST_HEIGHT_WIDTH: begin u_idx = c_k[0] ? I_DST_WIDTH : I_DST_HEIGHT; u_val = c_k[0] ? hi : lo; end
    I_DST_WIDTH_HEIGHT: begin u_idx = c_k[0] ? I_DST_HEIGHT : I_DST_WIDTH; u_val = c_k[0] ? hi : lo; end
    I_DST_X_WIDTH:      begin u_idx = c_k[0] ? I_DST_WIDTH : I_DST_X;   u_val = c_k[0] ? hi : lo; end
    I_TRAJ: begin                   /* DST_CNTL | SRC_CNTL << 16 | PAT_CNTL << 24 | HOST_CNTL << 28 */
        u_last = (c_k == 4'd3);
        case (c_k[1:0])
        2'd0: begin u_idx = I_DST_CNTL;  u_val = lo; end
        2'd1: begin u_idx = I_SRC_CNTL;  u_val = {24'b0, v[23:16]}; end
        2'd2: begin u_idx = I_PAT_CNTL;  u_val = {29'b0, v[26:24]}; end
        default: begin u_idx = I_HOST_CNTL; u_val = {30'b0, v[29:28]}; end
        endcase
    end
    I_SET_GUI2: begin
        u_last = (c_k == 4'd15);
        case (c_k)
        4'd0:  begin u_idx = I_DP_MIX;   u_val = {12'b0, v[7:4], 12'b0, v[3:0]}; end
        4'd1:  begin u_idx = I_DP_SRC;   u_val = {14'b0, v[15:14], 5'b0, v[13:11], 5'b0, v[10:8]}; end
        4'd2:  begin u_idx = I_DST_CNTL; u_val = {30'b0, v[17:16]}; end
        4'd3:  begin u_idx = I_PAT_CNTL; u_val = {31'b0, v[18]}; end
        4'd4:  begin u_idx = I_SRC_CNTL; u_val = v[19] ? 32'd3 : 32'd0; end
        4'd5:  begin u_idx = I_WRITE_MASK; u_val = v[22] ? 32'hFFFFFFFF : s_wmask; end
        4'd6:  begin u_idx = I_PIX_WIDTH; u_val = {21'b0, v[26] ? v[25:23] : 3'd0, 5'b0, v[25:23]}; end
        4'd7:  begin u_idx = I_DST_OFF_PITCH;
                     u_val = (v[30:27] == 4'd0) ? s_dst_off_pitch : {pitch8(v[30:27]), s_dst_off_pitch[21:0]}; end
        4'd8:  begin u_idx = I_SRC_OFF_PITCH; u_val = v[31] ? s_dst_off_pitch : 32'd0; end
        4'd9:  u_idx = I_DST_X;
        4'd10: u_idx = I_DST_Y;
        4'd11: u_idx = I_DST_WIDTH;
        4'd12: u_idx = I_DST_HEIGHT;
        4'd13: u_idx = I_SRC_X;
        4'd14: u_idx = I_SRC_Y;
        default: u_idx = I_CLR_CMP_CNTL;
        endcase
    end
    default: ;
    endcase
end

/* shadow / register RAM update: the written dword (C_MERGE) or a component (C_UP) */
wire        c_hd_reg = (c_idx >= I_HOST_DATA0) && (c_idx <= I_HOST_DATAF);
wire        c_ro = (c_idx == I_CHIP_ID) || (c_idx == I_STAT0) || (c_idx == I_FIFO_STAT) || (c_idx == I_GUI_STAT);

/* bus access registers */
reg        r_cfg, r_we, r_reg;
reg [2:0]  r_n;                 /* bytes */
reg [31:0] r_wdata, r_val;
reg [10:0] r_roff;
reg [22:0] r_voff;
reg        r_upper;            /* VRAM access through the upper (BE) aperture */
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

wire [8:0] r_idx = r_roff[10:2];

/* bus side */
localparam B_IDLE = 5'd0, B_HOLD = 5'd1, B_CFG = 5'd2, B_CFGR = 5'd3, B_WAITQ = 5'd4,
           B_RREG = 5'd5, B_RREG2 = 5'd6, B_PUSH = 5'd7, B_VW0 = 5'd8, B_VW1 = 5'd9,
           B_VR0 = 5'd10, B_VR1 = 5'd11, B_ACK = 5'd12, B_CFGR2 = 5'd13, B_INTW = 5'd14,
           B_DW1 = 5'd15, B_DW2 = 5'd16;
reg [4:0]  b_st;
/* direct registers (block 0 dwords 0x00-0x3F: CRTC, cursor, GP_IO, clock,
 * bus/config/memory control, DAC, GEN_TEST): not queued, as on the mach64.
 * The bus takes the register RAM port (dr_lock: the consumer pops no FIFO
 * entry) once the consumer is between entries, then reads it or
 * read-merge-writes it (dw_go). */
reg        r_dir, r_dq;
reg        dr_lock, dw_go;
/* CRTC_INT_CNTL write from the bus, applied at once (not through the FIFO) */
reg        ic_we;
reg  [3:0] ic_be;
reg [31:0] ic_d;

wire quiet = (wf_count == 5'd0) && !wf_rd && (c_st == C_IDLE) && !e_busy && !wf_wr;
/* consumer not using the register RAM (not between a pop and its write) */
wire c_safe = (c_st != C_RD) && (c_st != C_MERGE) && (c_st != C_UP);
/* direct write applied this clock: the bus's dword merged into the RAM word */
wire [31:0] dw_mask   = {{8{r_be[3]}}, {8{r_be[2]}}, {8{r_be[1]}}, {8{r_be[0]}}};
wire [31:0] dw_merged = (reg_q & ~dw_mask) | (r_d & dw_mask);
wire        dw_ro     = (r_idx == I_CHIP_ID) || (r_idx == I_STAT0);
/* register write applied (FIFO consumer or direct): RAM, PLL, DAC */
wire        ap_en  = (c_st == C_MERGE && !c_ro) || (dw_go && !dw_ro);
wire [8:0]  ap_idx = dw_go ? r_idx : c_idx;
wire [3:0]  ap_be  = dw_go ? r_be : c_be;
wire [31:0] ap_val = dw_go ? dw_merged : c_merged;
wire        sh_en  = ap_en || (c_st == C_UP);
wire [8:0]  sh_idx = (c_st == C_UP) ? u_idx : ap_idx;
wire [31:0] sh_val = (c_st == C_UP) ? u_val : ap_val;
wire idle  = quiet && !e_hd_wait;
assign dbg_quiet = quiet;
assign dbg_idle  = idle && (b_st == B_IDLE || b_st == B_HOLD);

/* events from the CRTC */
wire ev_vblank, ev_vline;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        c_st <= C_IDLE; c_idx <= 9'd0; c_d <= 32'd0; c_be <= 4'd0; c_nv <= 32'd0;
        c_tw <= 16'd0; c_th <= 16'd0; c_k <= 4'd0; c_go <= 1'b0;
        wf_rd <= 1'b0; rf_we <= 1'b0; rf_waddr <= 9'd0; rf_wdata <= 32'd0;
        e_start <= 1'b0; e_w <= 16'd0; e_h <= 16'd0; e_abort <= 1'b0;
        e_hd_stb <= 1'b0; e_hd_word <= 32'd0;
        s_h_total <= 32'd0; s_h_sync <= 32'd0; s_v_total <= 32'd0; s_v_sync <= 32'd0;
        s_off_pitch <= 32'd0; s_gen_cntl <= 32'h40; s_vline <= 11'd0;
        s_cur_clr0 <= 32'd0; s_cur_clr1 <= 32'd0; s_cur_posn <= 32'd0; s_cur_off <= 32'd0;
        s_cur_offset <= 20'd0; s_gp_io <= 32'd0; s_clock_cntl <= 32'd0;
        s_dac_8bit <= 1'b0; s_cur_en <= 1'b0;
        s_dst_off_pitch <= 32'd0; s_src_off_pitch <= 32'd0;
        s_dst_x <= 16'd0; s_dst_y <= 16'd0; s_dst_w <= 16'd0; s_dst_h <= 16'd0;
        s_src_x <= 16'd0; s_src_y <= 16'd0; s_dst_cntl <= 2'd0;
        s_src_w1 <= 16'd0; s_src_h1 <= 16'd0; s_src_xs <= 16'd0; s_src_ys <= 16'd0;
        s_src_w2 <= 16'd0; s_src_h2 <= 16'd0; s_src_cntl <= 3'd0; s_pat_cntl <= 3'd0;
        s_host_cntl <= 2'd0; s_src_m <= 2'd0; s_pat0 <= 32'd0; s_pat1 <= 32'd0;
        s_pix_dst <= 4'd0; s_pix_order <= 1'b0; s_aper <= 4'd0;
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
        C_IDLE: if (!wf_empty && !wf_rd && !dr_lock) begin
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
                /* composites and triggers (full-dword writes), host data */
                if (c_be == 4'hF) begin
                    if (c_comp(c_idx)) begin
                        c_k  <= 4'd0;
                        c_go <= (c_idx == I_DST_HEIGHT_WIDTH) || (c_idx == I_DST_WIDTH_HEIGHT) ||
                                (c_idx == I_DST_X_WIDTH);
                        c_tw <= (c_idx == I_DST_WIDTH_HEIGHT) ? c_merged[15:0] : c_merged[31:16];
                        c_th <= (c_idx == I_DST_HEIGHT_WIDTH) ? c_merged[15:0] :
                                (c_idx == I_DST_WIDTH_HEIGHT) ? c_merged[31:16] : s_dst_h;
                        c_st <= C_UP;
                    end else if (c_idx == I_DST_WIDTH && !c_merged[31]) begin
                        c_tw <= c_merged[15:0]; c_th <= s_dst_h; c_st <= C_TRIG;
                    end
                end
                if (c_hd_reg && e_hd_wait) begin
                    e_hd_stb  <= 1'b1;
                    e_hd_word <= c_merged;
                    c_st      <= C_HD;
                end
            end
        end
        C_UP: begin                      /* one component register a clock */
            rf_we    <= 1'b1;
            rf_waddr <= u_idx;
            rf_wdata <= u_val;
            c_k      <= c_k + 4'd1;
            if (u_last) c_st <= c_go ? C_TRIG : C_IDLE;
        end
        C_TRIG: begin
            if (c_tw == 16'd0 || c_th == 16'd0) c_st <= C_IDLE;
            else if (e_hd_wait) e_abort <= 1'b1;      /* new op abandons an open host-data op */
            else begin
                e_w <= c_tw; e_h <= c_th;
                e_start <= 1'b1;
                c_st <= C_WAIT;
            end
        end
        C_WAIT: if (!e_start && !e_busy) c_st <= C_IDLE;   /* fill/blit done, or host data open */
        C_HD:   if (!e_hd_stb && !e_busy) c_st <= C_IDLE;
        default: c_st <= C_IDLE;
        endcase

        /* a register write (consumer or direct): RAM word, PLL, DAC */
        if (ap_en) begin
            if (ap_idx != I_INT_CNTL) begin
                rf_we    <= 1'b1;
                rf_waddr <= ap_idx;
                rf_wdata <= (ap_idx == I_CLOCK_CNTL) ? (ap_val & ~32'h40) :
                            (ap_idx == I_DST_WIDTH && ap_be == 4'hF) ? (ap_val & 32'h7FFFFFFF) : ap_val;
            end
            case (ap_idx)
            I_CLOCK_CNTL: begin
                s_clock_cntl <= ap_val & ~32'h40;
                if (ap_be[2] && ap_val[9]) pll[ap_val[15:10]] <= ap_val[23:16];
            end
            I_DAC_REGS: begin : dacw
                reg [7:0] wi;
                reg [1:0] wc;
                wi = dac_widx; wc = dac_wcomp;
                if (ap_be[0]) begin wi = ap_val[7:0]; wc = 2'd0; end
                if (ap_be[1]) begin
                    pal_we    <= 1'b1;
                    pal_widx  <= wi;
                    pal_wcomp <= wc;
                    pal_wdata <= ap_val[15:8];
                    if (wc == 2'd2) begin wc = 2'd0; wi = wi + 8'd1; end
                    else wc = wc + 2'd1;
                end
                dac_widx  <= wi;
                dac_wcomp <= wc;
                if (ap_be[2]) dac_mask <= ap_val[23:16];
            end
            default: ;
            endcase
        end

        /* shadows of the registers the hardware uses */
        if (sh_en) begin
            case (sh_idx)
            I_H_TOTAL:       s_h_total   <= sh_val;
            I_H_SYNC:        s_h_sync    <= sh_val;
            I_V_TOTAL:       s_v_total   <= sh_val;
            I_V_SYNC:        s_v_sync    <= sh_val;
            I_VLINE:         s_vline     <= sh_val[10:0];
            I_OFF_PITCH:     s_off_pitch <= sh_val;
            I_GEN_CNTL:      s_gen_cntl  <= sh_val;
            I_CUR_CLR0:      s_cur_clr0  <= sh_val;
            I_CUR_CLR1:      s_cur_clr1  <= sh_val;
            I_CUR_OFFSET:    s_cur_offset <= sh_val[19:0];
            I_CUR_POSN:      s_cur_posn  <= sh_val;
            I_CUR_OFF:       s_cur_off   <= sh_val;
            I_GP_IO:         s_gp_io     <= sh_val;
            I_DAC_CNTL:      s_dac_8bit  <= sh_val[8];
            I_GEN_TEST:      s_cur_en    <= sh_val[7];
            I_DST_OFF_PITCH: s_dst_off_pitch <= sh_val;
            I_SRC_OFF_PITCH: s_src_off_pitch <= sh_val;
            I_DST_X:         s_dst_x     <= sh_val[15:0];
            I_DST_Y:         s_dst_y     <= sh_val[15:0];
            I_DST_WIDTH:     s_dst_w     <= sh_val[15:0];
            I_DST_HEIGHT:    s_dst_h     <= sh_val[15:0];
            I_DST_CNTL:      s_dst_cntl  <= sh_val[1:0];
            I_SRC_X:         s_src_x     <= sh_val[15:0];
            I_SRC_Y:         s_src_y     <= sh_val[15:0];
            I_SRC_W1:        s_src_w1    <= sh_val[15:0];
            I_SRC_H1:        s_src_h1    <= sh_val[15:0];
            I_SRC_XS:        s_src_xs    <= sh_val[15:0];
            I_SRC_YS:        s_src_ys    <= sh_val[15:0];
            I_SRC_W2:        s_src_w2    <= sh_val[15:0];
            I_SRC_H2:        s_src_h2    <= sh_val[15:0];
            I_SRC_CNTL:      s_src_cntl  <= sh_val[2:0];
            I_HOST_CNTL:     s_host_cntl <= sh_val[1:0];
            I_PAT0:          s_pat0      <= sh_val;
            I_PAT1:          s_pat1      <= sh_val;
            I_PAT_CNTL:      s_pat_cntl  <= sh_val[2:0];
            I_SC_LEFT:       s_sc_l      <= sh_val[15:0];
            I_SC_RIGHT:      s_sc_r      <= sh_val[15:0];
            I_SC_TOP:        s_sc_t      <= sh_val[15:0];
            I_SC_BOTTOM:     s_sc_b      <= sh_val[15:0];
            I_BKGD_CLR:      s_bkgd      <= sh_val;
            I_FRGD_CLR:      s_frgd      <= sh_val;
            I_WRITE_MASK:    s_wmask     <= sh_val;
            I_MEM_CNTL:      s_aper      <= sh_val[27:24];
            I_PIX_WIDTH:     begin s_pix_dst <= sh_val[3:0]; s_pix_order <= sh_val[24]; end
            I_DP_MIX:        begin s_mix_f <= sh_val[19:16]; s_mix_b <= sh_val[3:0]; end
            I_DP_SRC:        begin s_src_f <= sh_val[10:8];  s_src_b <= sh_val[2:0]; s_src_m <= sh_val[17:16]; end
            default: ;
            endcase
        end

        /* CRTC_INT_CNTL: write-1-to-clear status bits, hardware events */
        begin : intc
            reg [31:0] ic;
            ic = int_cntl;
            /* direct bus path (B_INTW): like the real mach64, CRTC registers
             * are not queued behind draw-engine writes; an interrupt ack
             * stuck behind a long blit kept the line up after the ISR
             * returned (9.2.2 crash, docs/debug_922_crash.md 13.2) */
            if (ic_we) begin : icw
                reg [31:0] m;
                m  = {{8{ic_be[3]}}, {8{ic_be[2]}}, {8{ic_be[1]}}, {8{ic_be[0]}}};
                ic = (((int_cntl & ~m) | (ic_d & m)) & ~32'h514) |
                     (int_cntl & 32'h514 & ~(ic_d & m));
            end
            if (ev_vblank) ic = ic | 32'h4;
            if (ev_vline)  ic = ic | 32'h10;
            int_cntl <= ic;
        end
    end
end

assign irq = (int_cntl[2] & int_cntl[1]) | (int_cntl[4] & int_cntl[3]);

/* ------------------------------------------------------------------ */
/* VRAM arbiter: CRTC > bus > engine                                    */
/* A command is presented until vr_ack; a read's words then come back in */
/* order. Up to two scanout reads may be in flight (the CRTC overlaps   */
/* the DDR latency of its next burst); anything else - every write, bus */
/* and engine reads - waits until no read is in flight. On the board,   */
/* letting writes and other reads in alongside open reads broke 9.2.2   */
/* (boot stall at the Finder, 2 of 2 runs; never in the sim): the HPS   */
/* f2sdram port queues reads and writes separately, so a read can pass  */
/* an earlier posted write. The bus and the engine have one transaction */
/* at a time and hold their request until done.                         */
/* ------------------------------------------------------------------ */
wire        c_vr_req;
wire [20:0] c_vr_addr;
wire [5:0]  c_vr_len;
reg         c_vr_done, c_vr_rvalid, c_vr_ack;

reg         b_vr_req, b_vr_we;
reg  [20:0] b_vr_addr;
reg  [31:0] b_vr_wdata;
reg  [3:0]  b_vr_be;
reg         b_vr_done, b_vr_rvalid;

reg         a_cmd;              /* command presented, not yet acked */
reg  [1:0]  a_own;              /* its owner: 1 crtc, 2 bus, 3 engine */
reg         a_we;
reg         q0v, q1v;           /* reads in flight, q0 = the one returning words */
reg  [1:0]  q0o, q1o;
reg  [5:0]  q0l, q1l;           /* words still to come */

assign vr_req   = a_cmd;
assign vr_we    = a_we;
assign vr_addr  = (a_own == 2'd1) ? c_vr_addr : (a_own == 2'd2) ? b_vr_addr : e_vr_addr;
assign vr_wdata = (a_own == 2'd2) ? b_vr_wdata : e_vr_wdata;
assign vr_be    = (a_own == 2'd2) ? b_vr_be : (a_own == 2'd3) ? e_vr_be : 4'hF;
assign vr_len   = (a_own == 2'd1) ? c_vr_len : (a_own == 2'd3) ? e_vr_len : 6'd1;

wire a_wdone = a_cmd && vr_ack && a_we;                       /* write complete */
wire a_rlast = vr_rvalid && q0v && q0l == 6'd1;               /* last word of q0 */
always @(*) begin
    c_vr_ack    = a_cmd && vr_ack && a_own == 2'd1;
    c_vr_done   = a_rlast && q0o == 2'd1;
    b_vr_done   = (a_wdone && a_own == 2'd2) || (a_rlast && q0o == 2'd2);
    e_vr_done   = (a_wdone && a_own == 2'd3) || (a_rlast && q0o == 2'd3);
    c_vr_rvalid = vr_rvalid && q0o == 2'd1;
    b_vr_rvalid = vr_rvalid && q0o == 2'd2;
    e_vr_rvalid = vr_rvalid && q0o == 2'd3;
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        a_cmd <= 1'b0; a_own <= 2'd0; a_we <= 1'b0;
        q0v <= 1'b0; q1v <= 1'b0; q0o <= 2'd0; q1o <= 2'd0; q0l <= 6'd0; q1l <= 6'd0;
    end else begin : arb
        reg       v0, v1;
        reg [1:0] o0, o1;
        reg [5:0] l0, l1;
        v0 = q0v; v1 = q1v; o0 = q0o; o1 = q1o; l0 = q0l; l1 = q1l;
        /* a word of q0 */
        if (vr_rvalid && v0) begin
            if (l0 == 6'd1) begin v0 = v1; o0 = o1; l0 = l1; v1 = 1'b0; end
            else l0 = l0 - 6'd1;
        end
        /* command taken: a read joins the queue */
        if (a_cmd && vr_ack) begin
            a_cmd <= 1'b0;
            if (!a_we) begin
                if (!v0) begin v0 = 1'b1; o0 = a_own; l0 = vr_len; end
                else     begin v1 = 1'b1; o1 = a_own; l1 = vr_len; end
            end
        end else if (!a_cmd) begin
            if (c_vr_req && !q1v && (!q0v || q0o == 2'd1)) begin a_cmd <= 1'b1; a_own <= 2'd1; a_we <= 1'b0; end
            else if (b_vr_req && !q0v && !q1v)          begin a_cmd <= 1'b1; a_own <= 2'd2; a_we <= b_vr_we; end
            else if (e_vr_req && !q0v && !q1v)          begin a_cmd <= 1'b1; a_own <= 2'd3; a_we <= e_vr_we; end
        end
        q0v <= v0; q1v <= v1; q0o <= o0; q1o <= o1; q0l <= l0; q1l <= l1;
    end
end

/* ------------------------------------------------------------------ */
/* Pixel clock enable, CRTC                                             */
/* ------------------------------------------------------------------ */
reg       pix_ce;
generate if (PIX_DYN == 0) begin : g_pix_fixed
reg [7:0] pix_acc;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin pix_acc <= 8'd0; pix_ce <= 1'b0; end
    else if (pix_acc + PIX_NUM >= PIX_DEN) begin pix_acc <= pix_acc + PIX_NUM - PIX_DEN; pix_ce <= 1'b1; end
    else begin pix_acc <= pix_acc + PIX_NUM; pix_ce <= 1'b0; end
end
end else begin : g_pix_pll
/* Pixel clock from the PLL registers (docs/hires.md section 2):
 *   f = 2 * XTAL * VCLKn_FB_DIV / (PLL_REF_DIV * post), n = CLOCK_CNTL[1:0],
 *   post = {1,2,4,8,3,5,6,12}[PLL_EXT_CNTL[n+4], VCLK_POST_DIV[2n+1:2n]].
 * step = FB * PIX_K / (REF * post), a 16-bit fraction of clk, from a
 * sequential divider that runs all the time (23 clocks a result). Unset or
 * slower than ~8 MHz: the fixed PIX_NUM/PIX_DEN step. Capped at PIX_CAP
 * (PIX_CAP_DEEP for 24/32 bpp: scanout bandwidth). */
localparam [16:0] STEP_FIX = (PIX_NUM * 65536) / PIX_DEN;
localparam [16:0] STEP_MIN = 17'd7864;
wire [1:0] p_sel  = s_clock_cntl[1:0];
wire [7:0] p_ref  = pll[2];
wire [7:0] p_fb   = pll[7 + p_sel];
wire [2:0] p_pidx = {pll[11][4 + p_sel], pll[6][{p_sel, 1'b1}], pll[6][{p_sel, 1'b0}]};
reg  [3:0] p_post;
always @(*) case (p_pidx)
    3'd0: p_post = 4'd1;  3'd1: p_post = 4'd2;  3'd2: p_post = 4'd4;  3'd3: p_post = 4'd8;
    3'd4: p_post = 4'd3;  3'd5: p_post = 4'd5;  3'd6: p_post = 4'd6;  default: p_post = 4'd12;
endcase
reg  [24:0] d_num;
reg  [11:0] d_den;
reg  [12:0] d_rem;
reg  [24:0] d_quo;
reg  [4:0]  d_cnt;
reg  [16:0] step_r;
wire [12:0] d_try = {d_rem[11:0], d_num[24]};
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        d_num <= 25'd0; d_den <= 12'd0; d_rem <= 13'd0; d_quo <= 25'd0; d_cnt <= 5'd0;
        step_r <= STEP_FIX;
    end else if (d_cnt == 5'd0) begin
        /* result of the last pass, then start the next */
        if (d_den == 12'd0 || d_quo < {8'd0, STEP_MIN}) step_r <= STEP_FIX;
        else if (d_quo > 25'd65536)                     step_r <= 17'd65536;
        else                                            step_r <= d_quo[16:0];
        d_num <= p_fb * PIX_K;
        d_den <= p_ref * p_post;
        d_rem <= 13'd0; d_quo <= 25'd0;
        d_cnt <= 5'd25;
    end else begin
        /* restoring division, one quotient bit a clock, MSB first */
        if (d_try >= {1'b0, d_den}) begin
            d_rem <= d_try - {1'b0, d_den};
            d_quo <= {d_quo[23:0], 1'b1};
        end else begin
            d_rem <= d_try;
            d_quo <= {d_quo[23:0], 1'b0};
        end
        d_num <= {d_num[23:0], 1'b0};
        d_cnt <= d_cnt - 5'd1;
    end
end
wire        p_deep = (s_gen_cntl[10:8] == 3'd5) || (s_gen_cntl[10:8] == 3'd6);
wire [16:0] p_cap  = p_deep ? PIX_CAP_DEEP : PIX_CAP;
wire [16:0] p_step = (step_r > p_cap) ? p_cap : step_r;
reg  [15:0] pix_acc;
wire [17:0] pix_sum = {2'b0, pix_acc} + {1'b0, p_step};
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin pix_acc <= 16'd0; pix_ce <= 1'b0; end
    else begin pix_acc <= pix_sum[15:0]; pix_ce <= |pix_sum[17:16]; end
end
end endgenerate

wire [23:0] pal_rdata;
wire [10:0] vline;
wire        in_vblank;

ragepro_crtc #(.VRAM_SIZE(VRAM_SIZE), .BURST(SCAN_BURST)) u_crtc (
    .clk(clk), .rst_n(rst_n), .pix_ce(pix_ce),
    .h_total_disp(s_h_total), .h_sync(s_h_sync), .v_total_disp(s_v_total), .v_sync(s_v_sync),
    .off_pitch(s_off_pitch), .gen_cntl(s_gen_cntl), .dac_8bit(s_dac_8bit), .dac_mask(dac_mask),
    .cur_en(s_cur_en), .cur_clr0(s_cur_clr0), .cur_clr1(s_cur_clr1), .cur_offset(s_cur_offset),
    .cur_posn(s_cur_posn), .cur_hv_off(s_cur_off), .vline_target(s_vline),
    .pal_we(pal_we), .pal_widx(pal_widx), .pal_wcomp(pal_wcomp), .pal_wdata(pal_wdata),
    .pal_re(pal_re), .pal_ridx(dac_ridx), .pal_rdata(pal_rdata),
    .m_req(c_vr_req), .m_addr(c_vr_addr), .m_len(c_vr_len), .m_ack(c_vr_ack),
    .m_done(c_vr_done), .m_rvalid(c_vr_rvalid), .m_rdata(vr_rdata),
    .vline(vline), .in_vblank(in_vblank), .ev_vblank(ev_vblank), .ev_vline(ev_vline),
    .underflow(dbg_underflow),
    .pix_stb(pix_stb), .pix_r(pix_r), .pix_g(pix_g), .pix_b(pix_b),
    .pix_de(pix_de), .pix_hs(pix_hs), .pix_vs(pix_vs), .pix_sof(pix_sof)
);

/* ------------------------------------------------------------------ */
/* Bus FSM                                                              */
/* ------------------------------------------------------------------ */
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
always @(*) begin
    case (r_idx)
    I_VLINE:      rd_dword = (reg_q & 32'h7FF) | {5'b0, vline, 16'b0};
    I_INT_CNTL:   rd_dword = {int_cntl[31:1], in_vblank};
    I_CLOCK_CNTL: rd_dword = (reg_q & 32'hFF00FFFF) | {8'b0, pll[reg_q[15:10]], 16'b0};
    I_GP_IO:      rd_dword = gpio_pins(reg_q, sense_std, sense_ext);
    I_DAC_REGS:   rd_dword = {dac_ridx, dac_mask, 8'h00, dac_widx};
    I_CNFG_CNTL:  rd_dword = {reg_q[31:14], bar0_hi, 2'b00, reg_q[3:0]};   /* AP_LOC = BAR0[31:22] */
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
/* MEM_CNTL aperture byte order ([25:24] lower, [27:26] upper; 1 = 16 bpp,
 * 2 = 32 bpp swapping): byte k of an access is VRAM byte (offset + k) ^ v_x */
wire [1:0]  v_mode = r_upper ? s_aper[3:2] : s_aper[1:0];
wire [1:0]  v_x = (v_mode == 2'd1) ? 2'd1 : (v_mode == 2'd2) ? 2'd3 : 2'd0;
reg  [63:0] v_wd;               /* write window */
reg  [7:0]  v_wbe;
integer B;
always @(*) begin : wwin
    reg [2:0] p;
    p = 3'd0;
    v_wd = 64'd0; v_wbe = 8'd0;
    for (B = 0; B < 4; B = B + 1)
        if (B < r_n) begin
            p = {1'b0, r_voff[1:0]} + B[2:0];
            p = {p[2], p[1:0] ^ v_x};
            v_wd[p * 8 +: 8] = r_wdata >> (8 * (r_n - 1 - B));
            v_wbe[p] = 1'b1;
        end
end
function [31:0] vbytes(input [63:0] win, input [1:0] l0, input [2:0] n, input [1:0] x);
    integer k;
    reg [2:0] p;
    begin
        vbytes = 32'd0;
        for (k = 0; k < 4; k = k + 1)
            if (k < n) begin
                p = {1'b0, l0} + k[2:0];
                p = {p[2], p[1:0] ^ x};
                vbytes = (vbytes << 8) | {24'b0, win[p * 8 +: 8]};
            end
    end
endfunction

assign rf_raddr = (c_st == C_RD) ? c_idx : r_idx;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        b_st <= B_IDLE; pci_ack <= 1'b0; pci_devsel <= 1'b0; pci_rdata <= 32'd0;
        r_cfg <= 1'b0; r_we <= 1'b0; r_reg <= 1'b0; r_n <= 3'd4; r_wdata <= 32'd0; r_val <= 32'd0;
        r_roff <= 11'd0; r_voff <= 23'd0; r_upper <= 1'b0; r_coff <= 8'd0; r_i <= 3'd0; r_w0 <= 32'd0; r_hit <= 1'b0;
        wf_wr <= 1'b0; wf_din <= 45'd0;
        r_dir <= 1'b0; r_dq <= 1'b0; dr_lock <= 1'b0; dw_go <= 1'b0;
        ic_we <= 1'b0; ic_be <= 4'd0; ic_d <= 32'd0;
        b_vr_req <= 1'b0; b_vr_we <= 1'b0; b_vr_addr <= 21'd0; b_vr_wdata <= 32'd0; b_vr_be <= 4'd0;
        cfg_cmd_lo <= 8'd0; cfg_cmd_hi <= 1'b0; cfg_cls <= 8'd0; cfg_lat <= 8'd0; cfg_irqline <= 8'd0;
        bar0_hi <= 8'd0; bar1_hi <= 24'd0; bar2_hi <= 20'd0;
        cfgram_we <= 1'b0; cfgram_addr <= 6'd0; cfgram_wd <= 32'd0; cfgram_be <= 4'd0;
        dac_ridx <= 8'd0; dac_rcomp <= 2'd0; pal_re <= 1'b0;
    end else begin
        pci_ack   <= 1'b0;
        wf_wr     <= 1'b0;
        dw_go     <= 1'b0;
        ic_we     <= 1'b0;
        cfgram_we <= 1'b0;
        pal_re    <= 1'b0;

        /* DAC_REGS byte 3 written: read index (applied when the write is consumed) */
        if (ap_en && ap_idx == I_DAC_REGS && ap_be[3]) begin
            dac_ridx <= ap_val[31:24]; dac_rcomp <= 2'd0;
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
            r_upper <= pci_addr[23];
            r_dir   <= d_reg && d_roff[10:8] == 3'd0;
            r_dq    <= pci_we && (d_roff[10:2] == I_H_TOTAL || d_roff[10:2] == I_GEN_CNTL);
            if (pci_cfg) b_st <= B_CFG;
            else if (!d_hit) begin
                pci_rdata <= 32'hFFFFFFFF; pci_devsel <= 1'b0; pci_ack <= 1'b1; b_st <= B_HOLD;
            end else if (d_reg && d_roff[10:2] == I_INT_CNTL) b_st <= pci_we ? B_INTW : B_RREG2;
            else if (d_reg && pci_we && d_roff[10:8] != 3'd0) b_st <= B_PUSH;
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

        /* ---- CRTC_INT_CNTL write: direct ---- */
        B_INTW: begin
            ic_we <= 1'b1; ic_be <= r_be; ic_d <= r_d;
            pci_rdata <= 32'd0; pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
        end

        /* ---- wait until the CPU may see sequential state ---- */
        /* ---- direct register: take the RAM port; a write the engine
         * reads (display width, depth) waits for the engine first ---- */
        B_WAITQ: if (r_dir) begin
            if (!dr_lock) begin
                if (!r_dq || (quiet && !wf_wr)) dr_lock <= 1'b1;
            end else if (c_safe) begin
                if (r_we) b_st <= B_DW1;      /* RAM read address = r_idx now */
                else begin
                    b_st <= B_RREG;
                    if (r_idx == I_DAC_REGS) pal_re <= 1'b1;
                end
            end
        end else if (quiet && !wf_wr) begin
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
        B_DW1: begin dw_go <= 1'b1; b_st <= B_DW2; end   /* reg_q valid: merge + write */
        B_DW2: begin
            dr_lock <= 1'b0;
            pci_rdata <= 32'd0; pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
        end
        B_RREG2: begin
            if (r_idx == I_FIFO_STAT)      pci_rdata <= lanes_out(fifo_stat, r_l0, r_n);
            else if (r_idx == I_GUI_STAT)  pci_rdata <= lanes_out(gui_stat, r_l0, r_n);
            else if (r_idx == I_DAC_REGS && r_be_rd[1]) begin
                pci_rdata <= lanes_out(rd_dword | {16'b0, pal_rdata[dac_rcomp*8 +: 8], 8'b0}, r_l0, r_n);
                if (dac_rcomp == 2'd2) begin dac_rcomp <= 2'd0; dac_ridx <= dac_ridx + 8'd1; end
                else dac_rcomp <= dac_rcomp + 2'd1;
            end else
                pci_rdata <= lanes_out(rd_dword, r_l0, r_n);
            dr_lock <= 1'b0;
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
            pci_rdata <= r_we ? 32'd0 : vbytes({vr_rdata, r_w0}, r_voff[1:0], r_n, v_x);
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
                pci_rdata <= vbytes({32'hFFFFFFFF, r_w0}, r_voff[1:0], r_n, v_x);
                pci_devsel <= 1'b1; pci_ack <= 1'b1; b_st <= B_HOLD;
            end
        end
        default: b_st <= B_IDLE;
        endcase
    end
end

endmodule
