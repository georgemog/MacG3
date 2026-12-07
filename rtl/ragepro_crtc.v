/*
 * ragepro_crtc.v -- ATI Rage Pro display path: CRTC timing, scanout,
 * DAC/palette, hardware cursor
 *
 * Timing: pixel counter h / line counter v advance on a pixel clock enable
 * (pix_ce from the card top). Geometry from the CRTC registers as the model
 * decodes them (sim/ragepro/ragepro.cc, ragepro_fb.cc):
 *   h_total = (CRTC_H_TOTAL_DISP[8:0]+1)*8, h_disp = ([23:16]+1)*8
 *   v_total =  CRTC_V_TOTAL_DISP[10:0]+1,   v_disp =  [26:16]+1
 *   unprogrammed (v_total < 2): 800 x 525 totals, like the model's 525-line
 *   default for its line counter.
 * Sync from CRTC_H/V_SYNC_STRT_WID (strt*8 + dly, wid*8; lines for V).
 *
 * Scanout: at the start of vertical blank the frame parameters are latched
 * (CRTC_OFF_PITCH, pixel width from CRTC_GEN_CNTL[10:8], h_disp) and a
 * fetcher reads each displayed line, ceil(h_disp*bytes/4) words from
 * offset*8 + line*pitch*bytes, in bursts of up to BURST words (8 in the sim default, 32 on the board) into a FIFO,
 * up to two reads in flight (the next one is issued when the card takes the
 * command, m_ack; room counts the words still on the way). An
 * unpacker hands bytes_per_pixel bytes (little-endian) per pixel; bytes
 * beyond VRAM_SIZE read as black, as in the model's dump.
 *   8 bpp: palette[pix & DAC_MASK], 6-bit DAC (<<2) unless DAC_CNTL[8]
 *   15/16 bpp: 555 / 565, 24/32 bpp: B,G,R in bytes 0,1,2
 * The display is black while CRTC_EN (GEN_CNTL[25]) is 0 or
 * CRTC_DISPLAY_DIS (GEN_CNTL[6]) is 1.
 *
 * Hardware cursor (GEN_TEST_CNTL[7]): 64x64, 2 bits per pixel, 16 bytes a
 * row at CUR_OFFSET*8, pixel n of a row in bits [2n+1:2n] (LSB first);
 * 00 = CUR_CLR0, 01 = CUR_CLR1, 10 = transparent, 11 = inverted screen.
 * CUR_CLRn[31:8] = R,G,B. Top-left at CUR_HORZ_VERT_POSN ([10:0] x,
 * [26:16] y). CUR_HORZ_VERT_OFF [5:0] = image pixels skipped at the start
 * of each row; [21:16] = rows cut off the cursor's height (64 - n shown).
 * The vertical offset does not move the image: a driver clipping the
 * cursor at the top edge advances CUR_OFFSET by 2 per row itself (Mac OS
 * 8.6 ATI driver, measured on the board 2026-12-03; Linux atyfb the same).
 * Adding it again read rows past the 1 KB image (a white line).
 * The row for line y is fetched during the horizontal blank of line y-1.
 *
 * Output: a pixel stream, one pixel per pix_stb (the clock after pix_ce),
 * with de/hs/vs; the sim captures it into a PPM, the board feeds ascal.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro_crtc #(
    parameter VRAM_SIZE = 2*1024*1024,
    parameter FIFO_AW   = 9,
    parameter BURST     = 8              /* max words per scanout read, 1..32 */
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        pix_ce,

    /* register shadows */
    input  wire [31:0] h_total_disp,
    input  wire [31:0] h_sync,
    input  wire [31:0] v_total_disp,
    input  wire [31:0] v_sync,
    input  wire [31:0] off_pitch,
    input  wire [31:0] gen_cntl,
    input  wire        dac_8bit,
    input  wire [7:0]  dac_mask,
    input  wire        cur_en,
    input  wire [31:0] cur_clr0,
    input  wire [31:0] cur_clr1,
    input  wire [19:0] cur_offset,
    input  wire [31:0] cur_posn,
    input  wire [31:0] cur_hv_off,
    input  wire [10:0] vline_target,

    /* palette write (CPU via DAC_DATA) and readback */
    input  wire        pal_we,
    input  wire [7:0]  pal_widx,
    input  wire [1:0]  pal_wcomp,
    input  wire [7:0]  pal_wdata,
    input  wire        pal_re,
    input  wire [7:0]  pal_ridx,
    output wire [23:0] pal_rdata,          /* {B,G,R}, next clock */

    /* VRAM read master (word addresses) */
    output reg         m_req,
    output reg  [20:0] m_addr,
    output reg  [5:0]  m_len,
    input  wire        m_ack,              /* command taken: m_req may drop */
    input  wire        m_done,             /* last word of the oldest read delivered */
    input  wire        m_rvalid,
    input  wire [31:0] m_rdata,

    /* status */
    output reg  [10:0] vline,
    output wire        in_vblank,
    output reg         ev_vblank,          /* one clock, start of vertical blank */
    output reg         ev_vline,           /* one clock, line == vline_target */
    output reg         underflow,

    /* pixel stream */
    output reg         pix_stb,
    output reg  [7:0]  pix_r,
    output reg  [7:0]  pix_g,
    output reg  [7:0]  pix_b,
    output reg         pix_de,
    output reg         pix_hs,
    output reg         pix_vs,
    output reg         pix_sof             /* first pixel of a frame (line 0, pixel 0) */
);

localparam VRAM_WORDS = VRAM_SIZE / 4;
localparam [5:0] BURST6 = BURST;

/* ------------------------------------------------------------------ */
/* Geometry                                                             */
/* ------------------------------------------------------------------ */
wire        unprog = (v_total_disp[10:0] == 11'd0);           /* v_total < 2 */
wire [11:0] ht = unprog ? 12'd800 : ({3'b0, h_total_disp[8:0]} + 12'd1) << 3;
wire [11:0] hd = ({4'b0, h_total_disp[23:16]} + 12'd1) << 3;
wire [11:0] vt = unprog ? 12'd525 : {1'b0, v_total_disp[10:0]} + 12'd1;
wire [11:0] vd = {1'b0, v_total_disp[26:16]} + 12'd1;
wire [11:0] hs_s = {1'b0, h_sync[7:0], 3'b0} + {9'b0, h_sync[10:8]};
wire [11:0] hs_e = hs_s + {4'b0, h_sync[20:16], 3'b0};
wire [11:0] vs_s = {1'b0, v_sync[10:0]};
wire [11:0] vs_e = vs_s + {7'b0, v_sync[20:16]};

function [2:0] bpb_of(input [2:0] pw);     /* bytes per pixel */
    case (pw)
    3'd3, 3'd4: bpb_of = 3'd2;
    3'd5:       bpb_of = 3'd3;
    3'd6:       bpb_of = 3'd4;
    default:    bpb_of = 3'd1;
    endcase
endfunction

reg [11:0] h, v;
assign in_vblank = (v >= vd);
wire h_last = (h >= ht - 12'd1);
wire v_last = (v >= vt - 12'd1);
wire [11:0] v_next = v_last ? 12'd0 : v + 12'd1;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        h <= 12'd0; v <= 12'd0; vline <= 11'd0;
        ev_vblank <= 1'b0; ev_vline <= 1'b0;
    end else begin
        ev_vblank <= 1'b0;
        ev_vline  <= 1'b0;
        if (pix_ce) begin
            if (h_last) begin
                h <= 12'd0;
                v <= v_next;
                vline <= v_next[10:0];
                if (v_next == vd) ev_vblank <= 1'b1;
                if (v_next[10:0] == vline_target) ev_vline <= 1'b1;
            end else
                h <= h + 12'd1;
        end
    end
end

/* ------------------------------------------------------------------ */
/* Frame parameters, latched at the start of vertical blank            */
/* ------------------------------------------------------------------ */
reg [2:0]  f_pw;                 /* CRTC_PIX_WIDTH */
reg [2:0]  f_bpb;
reg [11:0] f_hd;
reg [11:0] f_vd;
reg [11:0] f_wpl;                /* words per line */
reg [31:0] f_base;               /* byte address of line 0 */
reg [31:0] f_pitch;              /* bytes per line */

wire [2:0]  n_bpb   = bpb_of(gen_cntl[10:8]);
wire [12:0] n_ppx   = (off_pitch[31:22] == 10'd0) ? {1'b0, hd} : {off_pitch[31:22], 3'b0};
wire [14:0] n_bytes = hd * n_bpb;                  /* <= 2048*4 */

/* ------------------------------------------------------------------ */
/* Fetcher                                                              */
/* ------------------------------------------------------------------ */
reg         restart_pend;
reg         active_frame;        /* parameters valid, lines to fetch */
reg  [11:0] fl;                  /* line being fetched */
reg  [11:0] fw;                  /* next word within the line */
reg  [31:0] fline;               /* byte address of line fl */
reg  [1:0]  n_out;               /* reads issued, last word not yet in (0-2) */
reg         t0_cur, t1_cur;      /* oldest / second read is a cursor row */
reg  [6:0]  infl;                /* line words requested, not yet in the FIFO */
reg  [1:0]  cur_wcnt;

/* FIFO entries: {valid, data} */
wire        q_full;
wire [FIFO_AW:0] q_count;
wire [32:0] q_dout;
wire        q_empty;
reg         q_wr;
reg  [32:0] q_din;
reg         q_clr;
wire        q_rd;

ragepro_fifo_fr #(.AW(FIFO_AW), .W(33)) u_q (
    .clk(clk), .rst_n(rst_n), .clr(q_clr),
    .wr(q_wr), .din(q_din), .full(q_full), .count(q_count),
    .rd(q_rd), .dout(q_dout), .empty(q_empty)
);

wire [31:0] fword  = fline[31:2] + {20'b0, fw};    /* word address (wraps like the model's uint32) */
wire        fvalid = (fline[31:2] + {20'b0, fw}) < VRAM_WORDS;
wire [11:0] f_left = f_wpl - fw;
wire [31:0] v_left = VRAM_WORDS - fword;
wire [5:0]  f_len  = (f_left < {6'b0, BURST6}) ? f_left[5:0] :
                     ((v_left < {26'b0, BURST6}) ? v_left[5:0] : BURST6);
wire [FIFO_AW+1:0] q_plus = {1'b0, q_count} + {{(FIFO_AW-5){1'b0}}, infl};   /* held + on the way */
wire        room   = (q_plus <= ((1 << FIFO_AW) - (BURST + 4)));

/* cursor geometry */
wire [10:0] cur_x  = cur_posn[10:0];
wire [10:0] cur_y  = cur_posn[26:16];
wire [5:0]  cur_hx = cur_hv_off[5:0];
wire [5:0]  cur_vy = cur_hv_off[21:16];
reg         cur_pend;            /* fetch the cursor row for line cur_line */
reg  [5:0]  cur_iy;
reg  [127:0] cur_next, cur_row;
reg         cur_next_v, cur_row_v;
wire [11:0] tl     = v_next;     /* line after the current one */
wire [11:0] cur_dy = tl - {1'b0, cur_y};
wire        cur_hit_line = cur_en && (tl >= {1'b0, cur_y}) &&
                           (cur_dy < (12'd64 - {6'b0, cur_vy}));
wire [31:0] cur_wa = {9'b0, cur_offset, 1'b0} + {24'b0, cur_iy, 2'b0};   /* (off*8 + iy*16) / 4 */

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        restart_pend <= 1'b0; active_frame <= 1'b0;
        fl <= 12'd0; fw <= 12'd0; fline <= 32'd0;
        n_out <= 2'd0; t0_cur <= 1'b0; t1_cur <= 1'b0; infl <= 7'd0; cur_wcnt <= 2'd0;
        m_req <= 1'b0; m_addr <= 21'd0; m_len <= 6'd0;
        q_wr <= 1'b0; q_din <= 33'd0; q_clr <= 1'b0;
        f_pw <= 3'd2; f_bpb <= 3'd1; f_hd <= 12'd8; f_vd <= 12'd1; f_wpl <= 12'd2;
        f_base <= 32'd0; f_pitch <= 32'd8;
        cur_pend <= 1'b0; cur_iy <= 6'd0;
        cur_next <= 128'd0; cur_row <= 128'd0; cur_next_v <= 1'b0; cur_row_v <= 1'b0;
    end else begin
        q_wr  <= 1'b0;
        q_clr <= 1'b0;

        if (ev_vblank) restart_pend <= 1'b1;

        /* cursor row: request at the start of the horizontal blank */
        if (pix_ce && h == hd) begin
            cur_next_v <= 1'b0;
            if (cur_hit_line) begin
                cur_pend <= 1'b1;
                cur_iy   <= cur_dy[5:0];             /* not + cur_vy: see the header */
            end
        end
        if (pix_ce && h_last) begin
            cur_row   <= cur_next;
            cur_row_v <= cur_next_v && cur_en;
        end

        /* read data: the oldest read's words, in order */
        begin : fetch
            reg [1:0] no;
            reg [6:0] fi;
            no = n_out; fi = infl;
            if (m_ack) m_req <= 1'b0;
            if (m_rvalid) begin
                if (t0_cur) begin
                    cur_next[cur_wcnt*32 +: 32] <= m_rdata;
                    cur_wcnt <= cur_wcnt + 2'd1;
                end else begin
                    q_wr  <= 1'b1;
                    q_din <= {1'b1, m_rdata};
                    fi = fi - 7'd1;
                end
            end
            if (m_done) begin
                no = no - 2'd1;
                t0_cur <= t1_cur;
                if (t0_cur) cur_next_v <= 1'b1;
            end
            /* next command: up to two in flight, one presented at a time */
            if (!m_req && !m_ack) begin
                if (restart_pend) begin
                    if (n_out == 2'd0) begin
                        /* new frame: latch parameters, flush */
                        restart_pend <= 1'b0;
                        q_clr   <= 1'b1;
                        f_pw    <= gen_cntl[10:8];
                        f_bpb   <= n_bpb;
                        f_hd    <= hd;
                        f_vd    <= vd;
                        f_wpl   <= (n_bytes[14:0] + 15'd3) >> 2;
                        f_base  <= {9'b0, off_pitch[19:0], 3'b0};
                        f_pitch <= n_ppx * n_bpb;
                        fline   <= {9'b0, off_pitch[19:0], 3'b0};
                        fl <= 12'd0; fw <= 12'd0;
                        fi = 7'd0;
                        active_frame <= 1'b1;
                    end
                end else if (n_out != 2'd2) begin
                    if (cur_pend) begin
                        cur_pend <= 1'b0;
                        if (cur_wa + 32'd4 <= VRAM_WORDS) begin
                            cur_wcnt <= 2'd0;
                            if (no == 2'd0) t0_cur <= 1'b1; else t1_cur <= 1'b1;
                            no = no + 2'd1;
                            m_req <= 1'b1; m_addr <= cur_wa[20:0]; m_len <= 6'd4;
                        end else begin
                            cur_next   <= {64{2'b10}};          /* outside VRAM: transparent */
                            cur_next_v <= 1'b1;
                        end
                    end else if (active_frame && !q_clr && room) begin
                        if (fl >= f_vd) begin
                            active_frame <= 1'b0;
                        end else if (fw >= f_wpl) begin
                            fw    <= 12'd0;
                            fl    <= fl + 12'd1;
                            fline <= fline + f_pitch;
                        end else if (!fvalid) begin
                            q_wr  <= 1'b1;
                            q_din <= {1'b0, 32'd0};
                            fw    <= fw + 12'd1;
                        end else begin
                            if (no == 2'd0) t0_cur <= 1'b0; else t1_cur <= 1'b0;
                            no = no + 2'd1;
                            fi = fi + {1'b0, f_len};
                            m_req <= 1'b1; m_addr <= fword[20:0]; m_len <= f_len;
                            fw <= fw + {6'b0, f_len};
                        end
                    end
                end
            end
            n_out <= no;
            infl  <= fi;
        end
    end
end

/* ------------------------------------------------------------------ */
/* Unpacker: byte buffer in front of the FIFO                           */
/* ------------------------------------------------------------------ */
reg  [63:0] ub;                  /* bytes, byte 0 = next */
reg  [7:0]  ubv;                 /* byte valid (inside VRAM) */
reg  [3:0]  un;                  /* bytes held */
reg  [11:0] uw;                  /* words taken this line */

wire active  = (h < hd) && (v < vd);
wire line_end = pix_ce && active && (h == hd - 12'd1);
wire take    = pix_ce && active;
wire have    = (un >= {1'b0, f_bpb});
wire [3:0] un_after = (take && have) ? un - {1'b0, f_bpb} : un;
assign q_rd  = !q_empty && !line_end && !restart_pend && !q_clr && (un_after <= 4'd4) &&
               (uw < f_wpl) && !(ev_vblank);

wire [31:0] pix_val = (f_bpb == 3'd1) ? {24'b0, ub[7:0]} :
                      (f_bpb == 3'd2) ? {16'b0, ub[15:0]} :
                      (f_bpb == 3'd3) ? {8'b0, ub[23:0]} : ub[31:0];
wire        pix_ok  = (f_bpb == 3'd1) ? ubv[0] :
                      (f_bpb == 3'd2) ? &ubv[1:0] :
                      (f_bpb == 3'd3) ? &ubv[2:0] : &ubv[3:0];

/* shift out a pixel, append a word */
reg [63:0] ub_s;
reg [7:0]  ubv_s;
always @(*) begin
    ub_s  = ub;
    ubv_s = ubv;
    if (take && have) begin
        ub_s  = ub  >> ({3'b0, f_bpb} << 3);
        ubv_s = ubv >> f_bpb;
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        ub <= 64'd0; ubv <= 8'd0; un <= 4'd0; uw <= 12'd0; underflow <= 1'b0;
    end else begin
        underflow <= take && !have;
        if (ev_vblank || line_end || restart_pend || q_clr) begin
            ub <= 64'd0; ubv <= 8'd0; un <= 4'd0; uw <= 12'd0;
        end else begin
            ub  <= ub_s;
            ubv <= ubv_s;
            un  <= un_after;
            if (q_rd) begin
                ub[un_after*8 +: 32]  <= q_dout[31:0];
                ubv[un_after +: 4]    <= {4{q_dout[32]}};
                un  <= un_after + 4'd4;
                uw  <= uw + 12'd1;
            end
        end
    end
end

/* ------------------------------------------------------------------ */
/* Palette: CPU copy (readback) and scanout copy                        */
/* ------------------------------------------------------------------ */
wire [2:0] pal_be = (pal_wcomp == 2'd0) ? 3'b001 : (pal_wcomp == 2'd1) ? 3'b010 : 3'b100;
wire [23:0] pal_wd = {3{pal_wdata}};

ragepro_ram_be #(.AW(8), .NB(3)) u_pal_cpu (
    .clk(clk), .we(pal_we), .waddr(pal_widx), .wdata(pal_wd), .wbe(pal_be),
    .re(pal_re), .raddr(pal_ridx), .rdata(pal_rdata)
);

wire [23:0] pal_q;
wire [7:0]  pal_idx = pix_val[7:0] & dac_mask;
ragepro_ram_be #(.AW(8), .NB(3)) u_pal_scan (
    .clk(clk), .we(pal_we), .waddr(pal_widx), .wdata(pal_wd), .wbe(pal_be),
    .re(pix_ce), .raddr(pal_idx), .rdata(pal_q)
);

/* ------------------------------------------------------------------ */
/* Output pipeline (advances on pix_ce)                                 */
/* ------------------------------------------------------------------ */
reg        s1_act, s1_hs, s1_vs, s1_ok, s1_have, s1_sof;
reg [11:0] s1_x, s1_y;
reg [31:0] s1_pix;
reg [2:0]  s1_pw;

wire blank = !gen_cntl[25] || gen_cntl[6];

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        s1_act <= 1'b0; s1_hs <= 1'b0; s1_vs <= 1'b0; s1_ok <= 1'b0; s1_have <= 1'b0; s1_sof <= 1'b0;
        s1_x <= 12'd0; s1_y <= 12'd0; s1_pix <= 32'd0; s1_pw <= 3'd2;
        pix_stb <= 1'b0;
    end else begin
        pix_stb <= pix_ce;
        if (pix_ce) begin
            s1_act  <= active;
            s1_sof  <= (h == 12'd0) && (v == 12'd0);
            s1_hs   <= (h >= hs_s) && (h < hs_e);
            s1_vs   <= (v >= vs_s) && (v < vs_e);
            s1_x    <= h;
            s1_y    <= v;
            s1_pix  <= pix_val;
            s1_ok   <= pix_ok;
            s1_have <= have;
            s1_pw   <= f_pw;
        end
    end
end

/* stage 2: colour + cursor */
reg [7:0] c_r, c_g, c_b;
always @(*) begin
    case (s1_pw)
    3'd3: begin c_r = {s1_pix[14:10], 3'b0}; c_g = {s1_pix[9:5], 3'b0};  c_b = {s1_pix[4:0], 3'b0}; end
    3'd4: begin c_r = {s1_pix[15:11], 3'b0}; c_g = {s1_pix[10:5], 2'b0}; c_b = {s1_pix[4:0], 3'b0}; end
    3'd5, 3'd6: begin c_r = s1_pix[23:16]; c_g = s1_pix[15:8]; c_b = s1_pix[7:0]; end
    default: begin
        c_r = dac_8bit ? pal_q[7:0]   : {pal_q[5:0], 2'b0};
        c_g = dac_8bit ? pal_q[15:8]  : {pal_q[13:8], 2'b0};
        c_b = dac_8bit ? pal_q[23:16] : {pal_q[21:16], 2'b0};
    end
    endcase
    if (!(s1_ok && s1_have)) begin c_r = 8'd0; c_g = 8'd0; c_b = 8'd0; end
end

wire [11:0] cdx    = s1_x - {1'b0, cur_x};
wire        cur_in = cur_row_v && (s1_x >= {1'b0, cur_x}) && (cdx < (12'd64 - {6'b0, cur_hx}));
wire [5:0]  cix    = cdx[5:0] + cur_hx;
wire [1:0]  ccode  = cur_row[{cix, 1'b0} +: 2];

initial begin pix_sof = 1'b0; pix_r = 8'd0; pix_g = 8'd0; pix_b = 8'd0; pix_de = 1'b0; pix_hs = 1'b0; pix_vs = 1'b0; end
always @(posedge clk) begin
    if (pix_ce) begin
        pix_de <= s1_act;
        pix_sof <= s1_sof;
        pix_hs <= s1_hs;
        pix_vs <= s1_vs;
        if (!s1_act || blank) begin
            pix_r <= 8'd0; pix_g <= 8'd0; pix_b <= 8'd0;
        end else if (cur_in && ccode == 2'd0) begin
            pix_r <= cur_clr0[31:24]; pix_g <= cur_clr0[23:16]; pix_b <= cur_clr0[15:8];
        end else if (cur_in && ccode == 2'd1) begin
            pix_r <= cur_clr1[31:24]; pix_g <= cur_clr1[23:16]; pix_b <= cur_clr1[15:8];
        end else if (cur_in && ccode == 2'd3) begin
            pix_r <= ~c_r; pix_g <= ~c_g; pix_b <= ~c_b;
        end else begin
            pix_r <= c_r; pix_g <= c_g; pix_b <= c_b;
        end
    end
end

endmodule


/* First-word-fall-through FIFO at full rate: one pop every clock (the
 * shared ragepro_fifo in ragepro_ram.v refetches its head from the RAM
 * after a pop, one word per two clocks: that capped 32 bpp scanout at
 * clk/2 words, docs/hires.md section 3). A staging register behind the head
 * holds the word a RAM read in flight brings while the head is not popped.
 * Same ports and count semantics as ragepro_fifo. */
module ragepro_fifo_fr #(
    parameter AW = 4,
    parameter W  = 32
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clr,            /* synchronous flush */
    input  wire          wr,
    input  wire [W-1:0]  din,
    output wire          full,
    output wire [AW:0]   count,          /* entries held, incl. the head */
    input  wire          rd,
    output reg  [W-1:0]  dout,
    output reg           empty
);

reg  [W-1:0] mem [0:(1<<AW)-1];
reg  [AW-1:0] wp, rp;
reg  [AW:0]   n_ram;                     /* entries in RAM, not yet read out */
reg  [W-1:0]  rd_q;
reg           rd_valid;                  /* rd_q loaded last clock */
reg  [W-1:0]  stg;
reg           stg_v;

integer i;
initial for (i = 0; i < (1 << AW); i = i + 1) mem[i] = {W{1'b0}};

wire       take = rd && !empty;
/* head + staging + the word arriving now, less the pop: at most one of
   the two output places may be taken when the next RAM read lands */
wire [1:0] occ  = {1'b0, !empty} + {1'b0, stg_v} + {1'b0, rd_valid} - {1'b0, take};
wire       fetch = (n_ram != 0) && (occ <= 2'd1);

assign full  = (n_ram >= (1 << AW) - 1);
assign count = n_ram + (empty ? 1'b0 : 1'b1) + (stg_v ? 1'b1 : 1'b0) + (rd_valid ? 1'b1 : 1'b0);

always @(posedge clk) begin
    if (wr && !full) mem[wp] <= din;
    rd_q <= mem[rp];
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        wp <= 0; rp <= 0; n_ram <= 0; rd_valid <= 1'b0; empty <= 1'b1; dout <= {W{1'b0}};
        stg <= {W{1'b0}}; stg_v <= 1'b0;
    end else if (clr) begin
        wp <= 0; rp <= 0; n_ram <= 0; rd_valid <= 1'b0; empty <= 1'b1; stg_v <= 1'b0;
    end else begin
        if (wr && !full) wp <= wp + 1'b1;
        if (fetch) rp <= rp + 1'b1;
        n_ram <= n_ram + ((wr && !full) ? 1'b1 : 1'b0) - (fetch ? 1'b1 : 1'b0);
        rd_valid <= fetch;
        if (empty || take) begin
            if (stg_v) begin
                dout <= stg; empty <= 1'b0;
                if (rd_valid) stg <= rd_q; else stg_v <= 1'b0;
            end else if (rd_valid) begin
                dout <= rd_q; empty <= 1'b0;
            end else
                empty <= 1'b1;
        end else if (rd_valid) begin
            stg <= rd_q; stg_v <= 1'b1;
        end
    end
end

endmodule
