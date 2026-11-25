/*
 * ragepro_2d.v -- ATI Rage Pro 2D engine: the rectangle operations of the
 * C++ model (sim/ragepro/ragepro_2d.cc, which documents the semantics),
 * pixel for pixel.
 *
 * Per pixel: mono bit m (msel 0 = 1, 1 = 8x8 pattern, 2 = host data,
 * 3 = 1), colour from fsel (m = 1) / bsel (m = 0): 0 bkgd, 1 frgd,
 * 2 colour host pixel, 3 blit source, 4 colour pattern, else 0; mix
 * mix_f / mix_b (16 codes); write mask (0 = all ones); scissor
 * SC_LEFT..SC_RIGHT x SC_TOP..SC_BOTTOM skips the write, sources still
 * advance. DST_X/Y is the first pixel; x_inc / y_inc give the direction.
 * Blit source from SRC_X/Y in the same directions; src_patt: each row
 * restarts at SRC_X, spans of src_w1 then (src_rot) src_w2 pixels from
 * src_xs (else src_w1 from SRC_X); y the same; a zero span is one pixel.
 * src_lin: linear from src_base. Host data: mono (msel = 2) bit stream,
 * byte k of a word, MSB first (msb_first) or LSB first, packed or
 * byte-aligned rows (host_align); colour (fsel or bsel = 2) pixels packed
 * LSB first (one a word at 3 bytes), host_be swaps 16-bit / reverses
 * 32-bit pixels. A pixel at byte offset base + y*pitch*bytes + x*bytes
 * (32-bit arithmetic, as the model) that does not fit in VRAM_SIZE reads
 * as 0 and is not written. Pitch in pixels.
 *
 * Memory: one write-back word cache for the destination (dirty byte mask,
 * filled from VRAM only when a pixel needs the old value) and one read
 * cache for the source; a source read of the word held in the destination
 * cache uses that cache, and destination writes update the source cache,
 * so overlapping blits give the model's sequential result in either
 * direction. Both are written back and dropped at the end of an operation
 * and before waiting for host data.
 *
 * Word path: an operation with 1, 2 or 4-byte pixels, no host data, mono
 * source 1 (msel 0/3, so fsel and mix_f for every pixel), a constant
 * colour (fsel 0/1/5-7) or a blit source (not linear; a tiled source is
 * cut into segments, one per source span, each with its own source
 * offset), and no x wrap below 0, draws each row segment in whole VRAM
 * words when its clipped destination (and source) bytes lie in VRAM and
 * the source does not overlap the destination row against the x
 * direction; otherwise the rest of the row goes pixel by pixel as above
 * (from that segment's pixel, source x and span count). Segments are cut into chunks of up to 16
 * words: one burst read of the source words (17, funnel shifted by the
 * source-destination byte offset), one of the destination words when the
 * mix or write mask needs them, then one write per word, back to back,
 * with the scissor / span edges as byte enables. Pixels never straddle a
 * word (bases 8-byte aligned, pitch a multiple of 8 pixels), so a word op
 * is the per-pixel op on each of its pixels; with the overlap rule each
 * source byte is read before the destination write that would change it,
 * so the result is the model's sequential one. The pixel caches are
 * written back and dropped before the first word row.
 *
 * Fast pixel path: a pixel-path pixel that lies in one word goes from
 * S_GETD straight to the next pixel when that word is in the destination
 * cache (with valid data if the mix or write mask needs it) or the old
 * value is not needed; a dirty word it replaces is written back in the
 * background (wb_pend; every state that starts another VRAM access waits
 * for it). Two clocks a pixel for patterns, host data, 24 bpp pixels that
 * do not straddle a word, pixel-path blit rows.
 *
 * Host data: the engine waits (hd_wait) for hd_stb/hd_word whenever a
 * pixel needs a new word, and finishes with the last pixel. abort drops an
 * open host-data operation.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

module ragepro_2d #(
    parameter VRAM_SIZE = 2*1024*1024
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start,
    input  wire        abort,
    input  wire [2:0]  bpb,
    input  wire [15:0] dst_x, dst_y, w, h,
    input  wire        x_inc, y_inc,
    input  wire [15:0] src_x, src_y, src_xs, src_ys, src_w1, src_h1, src_w2, src_h2,
    input  wire        src_patt, src_rot, src_lin,
    input  wire [31:0] dst_base,
    input  wire [12:0] dst_pitch_px,
    input  wire [31:0] src_base,
    input  wire [12:0] src_pitch_px,
    input  wire [15:0] sc_l, sc_r, sc_t, sc_b,
    input  wire [2:0]  fsel, bsel,
    input  wire [1:0]  msel,
    input  wire [3:0]  mix_f, mix_b,
    input  wire [31:0] frgd, bkgd, wmask,
    input  wire [31:0] pat0, pat1,
    input  wire [2:0]  pat_cntl,
    input  wire        msb_first, host_align, host_be,

    output wire        busy,
    output wire        hd_wait,
    input  wire        hd_stb,
    input  wire [31:0] hd_word,

    output reg         m_req,
    output reg         m_we,
    output reg  [20:0] m_addr,
    output reg  [31:0] m_wdata,
    output reg  [3:0]  m_be,
    output reg  [5:0]  m_len,
    input  wire        m_done,
    input  wire        m_rvalid,
    input  wire [31:0] m_rdata
);

localparam [31:0] VSZ = VRAM_SIZE;

function [31:0] rop(input [3:0] m, input [31:0] s, input [31:0] d);
    case (m)
    4'h0: rop = ~d;           4'h1: rop = 32'd0;
    4'h2: rop = 32'hFFFFFFFF; 4'h3: rop = d;
    4'h4: rop = ~s;           4'h5: rop = s ^ d;
    4'h6: rop = ~(s ^ d);     4'h7: rop = s;
    4'h8: rop = ~(s & d);     4'h9: rop = ~s | d;
    4'hA: rop = s | ~d;       4'hB: rop = s | d;
    4'hC: rop = s & d;        4'hD: rop = s & ~d;
    4'hE: rop = ~s & d;       default: rop = ~(s | d);
    endcase
endfunction
function uses_dst(input [3:0] m);
    uses_dst = !(m == 4'h1 || m == 4'h2 || m == 4'h4 || m == 4'h7);
endfunction
function [31:0] mul18x16(input [17:0] a, input [15:0] b);
    reg [33:0] p;
    begin
        p = a * b;
        mul18x16 = p[31:0];
    end
endfunction
function [31:0] times_bpb(input [17:0] x, input [2:0] b);
    case (b)
    3'd2: times_bpb = {13'b0, x, 1'b0};
    3'd3: times_bpb = {14'b0, x} + {13'b0, x, 1'b0};
    3'd4: times_bpb = {12'b0, x, 2'b0};
    default: times_bpb = {14'b0, x};
    endcase
endfunction

/* ---- operation parameters (latched at start) ---- */
reg [2:0]  o_bpb;
reg [15:0] o_w, o_h;
reg [15:0] o_scl, o_scr, o_sct, o_scb;
reg [3:0]  o_mf, o_mb;
reg [31:0] o_frgd, o_bkgd, o_wmask;
reg        o_wm_on, o_xr, o_yinc;
reg [31:0] o_dpb, o_spb;          /* pitch in bytes */
reg [17:0] o_x0, o_sx0, o_sy0, o_sxs, o_sys;
reg [15:0] o_sw1, o_sh1, o_sw2, o_sh2;
reg        o_spat, o_srot, o_slin;
reg [2:0]  o_fsel, o_bsel;
reg [1:0]  o_msel;
reg [1:0]  o_hmode;               /* 0 none, 1 mono host, 2 colour host */
reg [31:0] o_pat0, o_pat1;
reg [2:0]  o_patc;
reg        o_msb, o_halign, o_hbe;

/* ---- iteration ---- */
reg [15:0] r, c;
reg [17:0] dx, dy, sx, sy;
reg [15:0] xcnt, ycnt;
reg [31:0] drow, srow, daddr, saddr, slin;
reg [31:0] hw;                    /* host word */
reg [5:0]  hb;                    /* bits / pixels used of hw */
reg [31:0] s_val, res;
reg [31:0] dst_base_q, src_base_q;
reg [3:0]  p_mix;

/* ---- caches ---- */
reg        dc_v, dc_rd;
reg [20:0] dc_a;
reg [31:0] dc_d;
reg [3:0]  dc_dirty;
reg        sc_v;
reg [20:0] sc_a;
reg [31:0] sc_d;

/* ---- state ---- */
localparam S_IDLE = 6'd0, S_INIT = 6'd1, S_ROW = 6'd2, S_PIX = 6'd3, S_GETS = 6'd4,
           S_GETD = 6'd5, S_CALC = 6'd6, S_PUT = 6'd7, S_NEXT = 6'd8, S_HWAIT = 6'd9,
           S_FLUSH = 6'd10, S_K = 6'd11, S_KWB = 6'd12, S_KFD = 6'd13, S_KFS = 6'd14,
           S_FLUSH2 = 6'd15, S_SV = 6'd16, S_ROW2 = 6'd17,
           S_W1 = 6'd18, S_W2 = 6'd19, S_W3 = 6'd20, S_WC = 6'd21, S_WSR = 6'd22, S_WSR2 = 6'd23,
           S_WDR = 6'd24, S_WDR2 = 6'd25, S_WW0 = 6'd26, S_WW1 = 6'd27, S_WW2 = 6'd28, S_WWC = 6'd29,
           S_WWW = 6'd30, S_WEND = 6'd31, S_W0 = 6'd32, S_WSEG = 6'd33, S_W0B = 6'd34;
reg [5:0]  st, k_ret;
reg [5:0]  fl_ret;                /* flush: then S_HWAIT, S_IDLE or the word path */

/* ---- word path (rows of whole VRAM words, see the header) ---- */
localparam [31:0] VWORDS = VRAM_SIZE / 4;
reg        o_wok, o_blit, o_ud;   /* op may use it; blit source; old destination needed */
reg [31:0] o_cw, o_wmr;           /* constant source / write mask, replicated per pixel */
reg [17:0] w_dmin, w_dmax, w_sxoff;   /* segment: destination x span, source x - destination x */
reg [15:0] w_c, w_len, w_xn;      /* row pixels done, segment length, span count (as xcnt) */
reg [17:0] w_ds, w_sst;           /* segment start x, source x */
reg [31:0] w_da;                  /* its destination byte address */
reg [17:0] w_pxl, w_pxh;          /* clipped pixel span of the row */
reg [33:0] w_lo, w_hi, w_slo, w_shi;   /* its destination / source bytes */
reg [20:0] w_wl, w_wh, w_cur, w_q, w_clo;
reg [1:0]  w_sh;
reg [3:0]  w_cn;                  /* words in the chunk - 1 */
reg        w_last;
reg [4:0]  w_i, w_bi;
reg [4:0]  s_ra, d_ra;
reg [31:0] s_prev;
wire [31:0] sb_q, db_q;
ragepro_ram_be #(.AW(5), .NB(4)) u_sbuf (
    .clk(clk), .we(st == S_WSR2 && m_rvalid), .waddr(w_bi), .wdata(m_rdata), .wbe(4'hF),
    .re(1'b1), .raddr(s_ra), .rdata(sb_q));
ragepro_ram_be #(.AW(5), .NB(4)) u_dbuf (
    .clk(clk), .we(st == S_WDR2 && m_rvalid), .waddr(w_bi), .wdata(m_rdata), .wbe(4'hF),
    .re(1'b1), .raddr(d_ra), .rdata(db_q));
function [31:0] rep_px(input [31:0] v, input [2:0] b);
    rep_px = (b == 3'd1) ? {4{v[7:0]}} : (b == 3'd2) ? {2{v[15:0]}} : v;
endfunction
/* the word w_clo + w_i of a chunk */
wire [20:0] ww_a   = w_clo + {16'b0, w_i};
wire [63:0] ww_sw  = {sb_q, s_prev} >> {w_sh, 3'b0};
wire [31:0] ww_s   = o_blit ? ww_sw[31:0] : o_cw;
wire [31:0] ww_d   = o_ud ? db_q : 32'd0;
wire [31:0] ww_res = (rop(o_mf, ww_s, ww_d) & o_wmr) | (ww_d & ~o_wmr);
wire [3:0]  ww_be  = ((ww_a == w_wl) ? (4'hF << w_lo[1:0]) : 4'hF) &
                     ((ww_a == w_wh) ? (4'hF >> (2'd3 - w_hi[1:0])) : 4'hF);
wire        ww_go  = (st == S_WWC) || (st == S_WWW && m_done && w_i <= {1'b0, w_cn});
/* chunk */
wire [20:0] wc_rem = o_xr ? (w_wh - w_cur) : (w_cur - w_wl);
wire [3:0]  wc_n1  = (wc_rem > 21'd15) ? 4'd15 : wc_rem[3:0];

/* cache op */
localparam K_GETS = 2'd0, K_GETD = 2'd1, K_PUT = 2'd2;
reg [1:0]  k_op;
reg        k_ch;                  /* chunk 0 / 1 */
reg [31:0] k_addr;                /* pixel byte address */
reg [31:0] k_val;                 /* get: assembled value; put: value to write */

assign hd_wait = (st == S_HWAIT);
assign busy    = (st != S_IDLE) && (st != S_HWAIT);

/* chunks of the pixel at k_addr */
wire [1:0]  k_l0  = k_addr[1:0];
wire [2:0]  k_n0  = ({1'b0, k_l0} + o_bpb > 3'd4) ? (3'd4 - {1'b0, k_l0}) : o_bpb;
wire [2:0]  k_n1  = o_bpb - k_n0;
wire [20:0] k_w   = k_ch ? (k_addr[22:2] + 21'd1) : k_addr[22:2];
wire [1:0]  k_lane = k_ch ? 2'd0 : k_l0;
wire [2:0]  k_n   = k_ch ? k_n1 : k_n0;
wire [2:0]  k_off = k_ch ? k_n0 : 3'd0;   /* first pixel byte in this chunk */
wire [3:0]  k_lm  = ((4'b1 << k_n) - 4'd1) << k_lane;   /* lanes of the chunk */

wire        dc_hit = dc_v && dc_a == k_w;
wire        sc_hit = sc_v && sc_a == k_w;

/* pixel in VRAM? (model: off + bytes > size -> skip) */
function pix_in(input [31:0] a, input [2:0] b);
    pix_in = (a <= VSZ - {29'b0, b});
endfunction

/* bytes of word wd at the chunk's lanes into k_val */
function [31:0] put_bytes(input [31:0] v, input [31:0] wd, input [1:0] lane, input [2:0] n, input [2:0] off);
    integer i;
    begin
        put_bytes = v;
        for (i = 0; i < 4; i = i + 1)
            if (i < n) put_bytes[(off + i) * 8 +: 8] = wd[(lane + i) * 8 +: 8];
    end
endfunction
/* pixel bytes of v into word wd at the chunk's lanes */
function [31:0] word_bytes(input [31:0] wd, input [31:0] v, input [1:0] lane, input [2:0] n, input [2:0] off);
    integer i;
    begin
        word_bytes = wd;
        for (i = 0; i < 4; i = i + 1)
            if (i < n) word_bytes[(lane + i) * 8 +: 8] = v[(off + i) * 8 +: 8];
    end
endfunction

/* fast pixel path (S_GETD): the pixel lies in one word, that word is in the
   destination cache (or the old value is not needed); a dirty word being
   replaced is written back in the background (wb_pend) */
reg         wb_pend;
wire [1:0]  fp_l   = daddr[1:0];
wire        fp_fit = ({1'b0, fp_l} + o_bpb) <= 3'd4;
wire        fp_hit = dc_v && dc_a == daddr[22:2];
wire        fp_nd  = uses_dst(p_mix) || o_wm_on;
wire [4:0]  fp_lm5 = ((5'b1 << o_bpb) - 5'd1) << fp_l;
wire [3:0]  fp_lm  = fp_lm5[3:0];
wire [31:0] fp_dv  = fp_nd ? put_bytes(32'd0, dc_d, fp_l, o_bpb, 3'd0) : 32'd0;
wire [31:0] fp_res = (rop(p_mix, s_val, fp_dv) & o_wmask) | (fp_dv & ~o_wmask);
wire [31:0] fp_dcw = word_bytes(dc_d, fp_res, fp_l, o_bpb, 3'd0);
wire [31:0] fp_scw = word_bytes(sc_d, fp_res, fp_l, o_bpb, 3'd0);
wire        fp_sch = sc_v && sc_a == daddr[22:2];

wire [31:0] mk = {{8{dc_dirty[3]}}, {8{dc_dirty[2]}}, {8{dc_dirty[1]}}, {8{dc_dirty[0]}}};

/* host pixel source */
wire [2:0]  h_bsel  = o_msb ? ~hb[2:0] : hb[2:0];
wire        h_bit   = hw[{hb[4:3], h_bsel}];
wire [31:0] h_raw   = (o_bpb == 3'd1) ? {24'b0, hw[hb[1:0]*8 +: 8]} :
                      (o_bpb == 3'd2) ? {16'b0, hw[hb[0]*16 +: 16]} :
                      (o_bpb == 3'd3) ? {8'b0, hw[23:0]} : hw;
wire [31:0] h_cpix  = !o_hbe ? h_raw :
                      (o_bpb == 3'd2) ? {16'b0, h_raw[7:0], h_raw[15:8]} :
                      (o_bpb == 3'd4) ? {h_raw[7:0], h_raw[15:8], h_raw[23:16], h_raw[31:24]} : h_raw;
wire [5:0]  h_ppw   = (o_bpb == 3'd1) ? 6'd4 : (o_bpb == 3'd2) ? 6'd2 : 6'd1;
wire        h_need  = (o_hmode == 2'd1) ? (hb >= 6'd32) : (o_hmode == 2'd2) ? (hb >= h_ppw) : 1'b0;

/* patterns (screen aligned) */
wire [31:0] p_row   = dy[2] ? o_pat1 : o_pat0;
wire [7:0]  p_byte  = p_row[dy[1:0]*8 +: 8];
wire        p_bit   = p_byte[o_msb ? ~dx[2:0] : dx[2:0]];
wire [31:0] p_c8    = dx[2] ? o_pat1 : o_pat0;
wire [31:0] p_c4    = dy[0] ? o_pat1 : o_pat0;
wire [31:0] p_col   = o_patc[2] ? {24'b0, p_c8[dx[1:0]*8 +: 8]} :
                      o_patc[1] ? {24'b0, p_c4[dx[1:0]*8 +: 8]} : 32'd0;

/* this pixel */
wire        px_m    = (o_msel == 2'd1) ? p_bit : (o_msel == 2'd2) ? h_bit : 1'b1;
wire [2:0]  px_sel  = px_m ? o_fsel : o_bsel;
wire [31:0] px_val  = (px_sel == 3'd0) ? o_bkgd :
                      (px_sel == 3'd1) ? o_frgd :
                      (px_sel == 3'd2) ? ((o_hmode == 2'd2) ? h_cpix : 32'd0) :
                      (px_sel == 3'd4) ? p_col : 32'd0;

wire        clip_in = (dx >= {2'b0, o_scl}) && (dx <= {2'b0, o_scr}) &&
                      (dy >= {2'b0, o_sct}) && (dy <= {2'b0, o_scb});

/* next pixel / row / end of the operation (S_NEXT, and the fast pixel
   path in S_GETD) */
task next_px;
    reg [5:0] hn;
    begin
            hn = (o_hmode != 2'd0) ? hb + 6'd1 : hb;
            slin <= slin + {29'b0, o_bpb};
            if (o_spat && xcnt <= 16'd1) begin
                sx   <= o_srot ? o_sxs : o_sx0;
                xcnt <= o_srot ? o_sw2 : o_sw1;
            end else begin
                sx   <= o_xr ? sx + 18'd1 : sx - 18'd1;
                xcnt <= xcnt - 16'd1;
            end
            if (c + 16'd1 < o_w) begin
                hb    <= hn;
                c     <= c + 16'd1;
                dx    <= o_xr ? dx + 18'd1 : dx - 18'd1;
                daddr <= o_xr ? daddr + {29'b0, o_bpb} : daddr - {29'b0, o_bpb};
                st <= S_PIX;
            end else begin
                hb <= (o_hmode == 2'd1 && o_halign) ? ((hn + 6'd7) & 6'b111000) : hn;
                if (o_spat && ycnt <= 16'd1) begin
                    sy   <= o_srot ? o_sys : o_sy0;
                    ycnt <= o_srot ? o_sh2 : o_sh1;
                end else begin
                    sy   <= o_yinc ? sy + 18'd1 : sy - 18'd1;
                    ycnt <= ycnt - 16'd1;
                end
                if (r + 16'd1 < o_h) begin
                    r    <= r + 16'd1;
                    dy   <= o_yinc ? dy + 18'd1 : dy - 18'd1;
                    drow <= o_yinc ? drow + o_dpb : drow - o_dpb;
                    st <= S_ROW;
                end else begin
                    fl_ret <= S_IDLE;
                    st <= S_FLUSH;
                end
            end
    end
endtask

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st <= S_IDLE; k_ret <= S_IDLE; fl_ret <= S_IDLE;
        m_len <= 6'd1;
        o_wok <= 1'b0; o_blit <= 1'b0; o_ud <= 1'b0; o_cw <= 32'd0; o_wmr <= 32'd0;
        w_dmin <= 18'd0; w_dmax <= 18'd0; w_sxoff <= 18'd0;
        w_c <= 16'd0; w_len <= 16'd0; w_xn <= 16'd0; w_ds <= 18'd0; w_sst <= 18'd0; w_da <= 32'd0;
        w_pxl <= 18'd0; w_pxh <= 18'd0; w_lo <= 34'd0; w_hi <= 34'd0; w_slo <= 34'd0; w_shi <= 34'd0;
        w_wl <= 21'd0; w_wh <= 21'd0; w_cur <= 21'd0; w_q <= 21'd0; w_clo <= 21'd0;
        w_sh <= 2'd0; w_cn <= 4'd0; w_last <= 1'b0; w_i <= 5'd0; w_bi <= 5'd0;
        s_ra <= 5'd0; d_ra <= 5'd0; s_prev <= 32'd0;
        m_req <= 1'b0; m_we <= 1'b0; m_addr <= 21'd0; m_wdata <= 32'd0; m_be <= 4'd0;
        dc_v <= 1'b0; dc_rd <= 1'b0; dc_a <= 21'd0; dc_d <= 32'd0; dc_dirty <= 4'd0;
        sc_v <= 1'b0; sc_a <= 21'd0; sc_d <= 32'd0;
        o_bpb <= 3'd1; o_w <= 16'd0; o_h <= 16'd0;
        o_scl <= 16'd0; o_scr <= 16'd0; o_sct <= 16'd0; o_scb <= 16'd0;
        o_mf <= 4'd0; o_mb <= 4'd0; o_frgd <= 32'd0; o_bkgd <= 32'd0;
        o_wmask <= 32'd0; o_wm_on <= 1'b0; o_xr <= 1'b1; o_yinc <= 1'b1;
        o_dpb <= 32'd0; o_spb <= 32'd0;
        o_x0 <= 18'd0; o_sx0 <= 18'd0; o_sy0 <= 18'd0; o_sxs <= 18'd0; o_sys <= 18'd0;
        o_sw1 <= 16'd0; o_sh1 <= 16'd0; o_sw2 <= 16'd0; o_sh2 <= 16'd0;
        o_spat <= 1'b0; o_srot <= 1'b0; o_slin <= 1'b0;
        o_fsel <= 3'd0; o_bsel <= 3'd0; o_msel <= 2'd0; o_hmode <= 2'd0;
        o_pat0 <= 32'd0; o_pat1 <= 32'd0; o_patc <= 3'd0;
        o_msb <= 1'b1; o_halign <= 1'b0; o_hbe <= 1'b0;
        r <= 16'd0; c <= 16'd0; dx <= 18'd0; dy <= 18'd0; sx <= 18'd0; sy <= 18'd0;
        xcnt <= 16'd0; ycnt <= 16'd0;
        drow <= 32'd0; srow <= 32'd0; daddr <= 32'd0; saddr <= 32'd0; slin <= 32'd0;
        hw <= 32'd0; hb <= 6'd0; s_val <= 32'd0; res <= 32'd0; p_mix <= 4'd0;
        k_op <= K_GETS; k_ch <= 1'b0; k_addr <= 32'd0; k_val <= 32'd0;
        wb_pend <= 1'b0;
    end else if (abort && st == S_HWAIT) begin
        st <= S_IDLE;
    end else begin
        if (wb_pend && m_done) begin m_req <= 1'b0; wb_pend <= 1'b0; end
        case (st)
        S_IDLE: if (start) begin
            o_bpb <= bpb; o_w <= w; o_h <= h;
            o_scl <= sc_l; o_scr <= sc_r; o_sct <= sc_t; o_scb <= sc_b;
            o_mf <= mix_f; o_mb <= mix_b; o_frgd <= frgd; o_bkgd <= bkgd;
            o_wmask <= (wmask == 32'd0) ? 32'hFFFFFFFF : wmask;
            o_wm_on <= (wmask != 32'hFFFFFFFF) && (wmask != 32'd0);
            o_dpb <= times_bpb({5'b0, dst_pitch_px}, bpb);
            o_spb <= times_bpb({5'b0, src_pitch_px}, bpb);
            o_xr <= x_inc; o_yinc <= y_inc;
            o_x0 <= {2'b0, dst_x}; o_sx0 <= {2'b0, src_x}; o_sy0 <= {2'b0, src_y};
            o_sxs <= {2'b0, src_xs}; o_sys <= {2'b0, src_ys};
            o_sw1 <= src_w1; o_sh1 <= src_h1; o_sw2 <= src_w2; o_sh2 <= src_h2;
            o_spat <= src_patt; o_srot <= src_rot; o_slin <= src_lin;
            o_fsel <= fsel; o_bsel <= bsel; o_msel <= msel;
            o_hmode <= (msel == 2'd2) ? 2'd1 : (fsel == 3'd2 || bsel == 3'd2) ? 2'd2 : 2'd0;
            o_pat0 <= pat0; o_pat1 <= pat1; o_patc <= pat_cntl;
            o_msb <= msb_first; o_halign <= host_align; o_hbe <= host_be;
            dy <= {2'b0, dst_y}; sy <= {2'b0, src_y}; ycnt <= src_h1;
            r <= 16'd0;
            hb <= 6'd32;                                  /* host data: first word needed */
            dc_v <= 1'b0; sc_v <= 1'b0;
            st <= S_INIT;
        end

        S_INIT: begin
            drow <= dst_base_q + mul18x16(dy, o_dpb[15:0]);
            slin <= src_base_q;
            /* word path: 1/2/4-byte pixels, one colour source for every
             * pixel (mono source 1), no host data, no pattern colour, a
             * plain blit source; x never wraps below 0 */
            o_blit <= (o_fsel == 3'd3);
            o_ud   <= uses_dst(o_mf) || o_wm_on;
            o_cw   <= rep_px((o_fsel == 3'd0) ? o_bkgd : (o_fsel == 3'd1) ? o_frgd : 32'd0, o_bpb);
            o_wmr  <= rep_px(o_wmask, o_bpb);
            o_wok  <= (o_bpb != 3'd3) && (o_hmode == 2'd0) && (o_msel == 2'd0 || o_msel == 2'd3) &&
                      (o_fsel != 3'd4) &&
                      (o_xr || o_x0 + 18'd1 >= {2'b0, o_w}) &&
                      (o_fsel != 3'd3 || !o_slin);
            st <= S_ROW;
        end

        S_ROW: begin                                      /* source row (y may have wrapped) */
            srow <= src_base_q + mul18x16(sy, o_spb[15:0]);
            st <= S_ROW2;
        end
        S_ROW2: begin
            c     <= 16'd0;
            dx    <= o_x0;
            sx    <= o_sx0;
            xcnt  <= o_sw1;
            daddr <= drow + times_bpb(o_x0, o_bpb);
            w_c   <= 16'd0;
            w_sst <= o_sx0;
            w_xn  <= o_sw1;
            st <= o_wok ? S_W0 : S_PIX;
        end

        /* ---- word path: segment = the rest of the row, or (tiled blit
         * source) one source span ---- */
        S_W0: begin : w0
            reg [15:0] rem, sl;
            rem = o_w - w_c;
            sl  = (w_xn <= 16'd1) ? 16'd1 : w_xn;
            w_len <= (o_blit && o_spat && sl < rem) ? sl : rem;
            w_ds  <= o_xr ? o_x0 + {2'b0, w_c} : o_x0 - {2'b0, w_c};
            st <= S_W0B;
        end
        S_W0B: begin
            w_dmin  <= o_xr ? w_ds : w_ds - {2'b0, w_len} + 18'd1;
            w_dmax  <= o_xr ? w_ds + {2'b0, w_len} - 18'd1 : w_ds;
            w_sxoff <= w_sst - w_ds;
            w_da    <= drow + times_bpb(w_ds, o_bpb);
            st <= S_W1;
        end
        S_WSEG: begin                                     /* next segment */
            w_c   <= w_c + w_len;
            w_sst <= o_srot ? o_sxs : o_sx0;
            w_xn  <= o_srot ? o_sw2 : o_sw1;
            st <= (w_c + w_len >= o_w) ? S_WEND : S_W0;
        end

        /* ---- word path: row set-up ---- */
        S_W1: begin
            w_pxl <= (w_dmin > {2'b0, o_scl}) ? w_dmin : {2'b0, o_scl};
            w_pxh <= (w_dmax < {2'b0, o_scr}) ? w_dmax : {2'b0, o_scr};
            st <= (dy >= {2'b0, o_sct} && dy <= {2'b0, o_scb}) ? S_W2 : S_WEND;
        end
        S_W2: begin
            w_lo  <= {2'b0, drow} + {2'b0, times_bpb(w_pxl, o_bpb)};
            w_hi  <= {2'b0, drow} + {2'b0, times_bpb(w_pxh, o_bpb)} + {31'b0, o_bpb} - 34'd1;
            w_slo <= {2'b0, srow} + {2'b0, times_bpb(w_pxl + w_sxoff, o_bpb)};
            w_shi <= {2'b0, srow} + {2'b0, times_bpb(w_pxh + w_sxoff, o_bpb)} + {31'b0, o_bpb} - 34'd1;
            st <= (w_pxl > w_pxh) ? S_WSEG : S_W3;
        end
        S_W3: begin : w3
            reg [33:0] dl;
            reg        ok, ov;
            dl = w_slo - w_lo;
            ov = (w_slo <= w_hi) && (w_lo <= w_shi);
            ok = (w_hi < {2'b0, VSZ}) &&
                 (!o_blit || ((o_xr || w_sst + 18'd1 >= {2'b0, w_len}) &&     /* source x >= 0 */
                              (w_shi[33:2] + 32'd1) < VWORDS &&
                              !(ov && (o_xr ? (w_slo < w_lo) : (w_slo > w_lo)))));
            w_q  <= dl[22:2];
            w_sh <= dl[1:0];
            w_wl <= w_lo[22:2];
            w_wh <= w_hi[22:2];
            w_cur <= o_xr ? w_lo[22:2] : w_hi[22:2];
            if (!ok) begin                                /* rest of the row pixel by pixel */
                c     <= w_c;
                dx    <= w_ds;
                sx    <= w_sst;
                xcnt  <= w_xn;
                daddr <= w_da;
                st <= S_PIX;
            end
            else if (dc_v || sc_v) begin fl_ret <= S_WC; st <= S_FLUSH; end
            else st <= S_WC;
        end

        /* ---- word path: chunks of up to 16 words ---- */
        S_WC: begin
            w_cn   <= wc_n1;
            w_clo  <= o_xr ? w_cur : w_cur - {17'b0, wc_n1};
            w_cur  <= o_xr ? w_cur + {17'b0, wc_n1} + 21'd1 : w_cur - {17'b0, wc_n1} - 21'd1;
            w_last <= (wc_rem <= 21'd15);
            st <= o_blit ? S_WSR : o_ud ? S_WDR : S_WW0;
        end
        S_WSR: if (!wb_pend) begin                        /* source words w_clo+q .. +cn+1 */
            m_req <= 1'b1; m_we <= 1'b0; m_addr <= w_clo + w_q; m_len <= {2'b0, w_cn} + 6'd2;
            w_bi <= 5'd0;
            st <= S_WSR2;
        end
        S_WSR2: begin
            if (m_rvalid) w_bi <= w_bi + 5'd1;
            if (m_done) begin
                m_req <= 1'b0; m_len <= 6'd1;
                st <= o_ud ? S_WDR : S_WW0;
            end
        end
        S_WDR: if (!wb_pend) begin                        /* destination words */
            m_req <= 1'b1; m_we <= 1'b0; m_addr <= w_clo; m_len <= {2'b0, w_cn} + 6'd1;
            w_bi <= 5'd0;
            st <= S_WDR2;
        end
        S_WDR2: begin
            if (m_rvalid) w_bi <= w_bi + 5'd1;
            if (m_done) begin
                m_req <= 1'b0; m_len <= 6'd1;
                st <= S_WW0;
            end
        end
        S_WW0: begin s_ra <= 5'd0; d_ra <= 5'd0; w_i <= 5'd0; st <= S_WW1; end
        S_WW1: begin s_ra <= 5'd1; st <= S_WW2; end       /* buffers read word 0 */
        S_WW2: begin s_prev <= sb_q; st <= S_WWC; end     /* sb_q = word 1 next */
        S_WWC, S_WWW: begin                               /* one write per word, back to back */
            if (ww_go) begin
                m_req <= 1'b1; m_we <= 1'b1; m_addr <= ww_a; m_wdata <= ww_res; m_be <= ww_be;
                s_prev <= sb_q;
                s_ra <= w_i + 5'd2;
                d_ra <= w_i + 5'd1;
                w_i  <= w_i + 5'd1;
                st <= S_WWW;
            end else if (m_done) begin                    /* chunk written */
                m_req <= 1'b0;
                st <= w_last ? S_WSEG : S_WC;
            end
        end
        S_WEND: begin                                     /* row end, as S_NEXT */
            if (o_spat && ycnt <= 16'd1) begin
                sy   <= o_srot ? o_sys : o_sy0;
                ycnt <= o_srot ? o_sh2 : o_sh1;
            end else begin
                sy   <= o_yinc ? sy + 18'd1 : sy - 18'd1;
                ycnt <= ycnt - 16'd1;
            end
            if (r + 16'd1 < o_h) begin
                r    <= r + 16'd1;
                dy   <= o_yinc ? dy + 18'd1 : dy - 18'd1;
                drow <= o_yinc ? drow + o_dpb : drow - o_dpb;
                st <= S_ROW;
            end else begin
                fl_ret <= S_IDLE;
                st <= S_FLUSH;
            end
        end

        S_PIX: begin
            if (h_need) begin                             /* host data: need a word */
                fl_ret <= S_HWAIT;
                st <= S_FLUSH;
            end else begin
                s_val <= px_val;
                p_mix <= px_m ? o_mf : o_mb;
                saddr <= o_slin ? slin : srow + times_bpb(sx, o_bpb);
                if (!clip_in) st <= S_NEXT;
                else if (px_sel == 3'd3) st <= S_GETS;
                else st <= S_GETD;
            end
        end

        S_GETS: begin                                     /* blit source pixel */
            if (pix_in(saddr, o_bpb)) begin
                k_op <= K_GETS; k_ch <= 1'b0; k_addr <= saddr; k_val <= 32'd0;
                k_ret <= S_SV; st <= S_K;
            end else begin
                s_val <= 32'd0;
                st <= S_GETD;
            end
        end
        S_SV: begin s_val <= k_val; st <= S_GETD; end
        S_GETD: begin
            k_op <= K_GETD;
            if (!pix_in(daddr, o_bpb))
                next_px;                                  /* outside VRAM: no write */
            else if (fp_fit && (!fp_nd || (fp_hit && dc_rd))) begin
                if (fp_hit) begin
                    dc_d <= fp_dcw; dc_dirty <= dc_dirty | fp_lm;
                    if (fp_sch) sc_d <= fp_scw;
                    next_px;
                end else if (!dc_v || dc_dirty == 4'd0 || (!m_req && !wb_pend)) begin
                    if (dc_v && dc_dirty != 4'd0) begin   /* write the old word back */
                        m_req <= 1'b1; m_we <= 1'b1; m_addr <= dc_a; m_wdata <= dc_d; m_be <= dc_dirty;
                        wb_pend <= 1'b1;
                    end
                    dc_v <= 1'b1; dc_a <= daddr[22:2]; dc_rd <= 1'b0;
                    dc_d <= fp_dcw; dc_dirty <= fp_lm;
                    if (fp_sch) sc_d <= fp_scw;
                    next_px;
                end                                       /* else wait for the write-back */
            end else if (uses_dst(p_mix) || o_wm_on) begin
                k_ch <= 1'b0; k_addr <= daddr; k_val <= 32'd0;
                k_ret <= S_CALC; st <= S_K;
            end else begin
                k_val <= 32'd0;
                k_ret <= S_CALC;                          /* d_val = 0 */
                st <= S_CALC;
            end
        end
        S_CALC: begin
            res <= (rop(p_mix, s_val, k_val) & o_wmask) | (k_val & ~o_wmask);
            st <= S_PUT;
        end
        S_PUT: begin
            if (pix_in(daddr, o_bpb)) begin
                k_op <= K_PUT; k_ch <= 1'b0; k_addr <= daddr; k_val <= res;
                k_ret <= S_NEXT; st <= S_K;
            end else
                st <= S_NEXT;
        end

        S_NEXT: next_px;

        S_HWAIT: if (hd_stb) begin
            hw <= hd_word;
            hb <= 6'd0;
            st <= S_PIX;
        end

        /* write back and drop the caches */
        S_FLUSH: if (!wb_pend) begin
            sc_v <= 1'b0;
            if (dc_v && dc_dirty != 4'd0) begin
                m_req <= 1'b1; m_we <= 1'b1; m_addr <= dc_a; m_wdata <= dc_d; m_be <= dc_dirty;
                st <= S_FLUSH2;
            end else begin
                dc_v <= 1'b0;
                st <= fl_ret;
            end
        end
        S_FLUSH2: if (m_done) begin
            m_req <= 1'b0;
            dc_v <= 1'b0; dc_dirty <= 4'd0;
            st <= fl_ret;
        end

        /* ---- cache op on chunk k_ch of the pixel at k_addr ---- */
        S_K: if (!wb_pend) begin
            if (k_ch && k_n1 == 3'd0) st <= k_ret;        /* no second chunk */
            else case (k_op)
            K_GETD, K_GETS: begin
                if (dc_hit || (k_op == K_GETD)) begin
                    if (dc_hit && dc_rd) begin
                        k_val <= put_bytes(k_val, dc_d, k_lane, k_n, k_off);
                        if (k_ch) st <= k_ret; else k_ch <= 1'b1;
                    end else if (dc_hit) begin
                        m_req <= 1'b1; m_we <= 1'b0; m_addr <= dc_a; st <= S_KFD;
                    end else if (dc_v && dc_dirty != 4'd0) begin
                        m_req <= 1'b1; m_we <= 1'b1; m_addr <= dc_a; m_wdata <= dc_d; m_be <= dc_dirty;
                        st <= S_KWB;
                    end else begin
                        dc_v <= 1'b1; dc_a <= k_w; dc_rd <= 1'b0; dc_dirty <= 4'd0;
                        m_req <= 1'b1; m_we <= 1'b0; m_addr <= k_w; st <= S_KFD;
                    end
                end else if (sc_hit) begin
                    k_val <= put_bytes(k_val, sc_d, k_lane, k_n, k_off);
                    if (k_ch) st <= k_ret; else k_ch <= 1'b1;
                end else begin
                    m_req <= 1'b1; m_we <= 1'b0; m_addr <= k_w; st <= S_KFS;
                end
            end
            default: begin                                 /* K_PUT */
                if (dc_hit) begin : put
                    reg [31:0] nw;
                    nw = word_bytes(dc_d, k_val, k_lane, k_n, k_off);
                    dc_d <= nw;
                    dc_dirty <= dc_dirty | k_lm;
                    if (sc_hit) sc_d <= word_bytes(sc_d, k_val, k_lane, k_n, k_off);
                    if (k_ch) st <= k_ret; else k_ch <= 1'b1;
                end else if (dc_v && dc_dirty != 4'd0) begin
                    m_req <= 1'b1; m_we <= 1'b1; m_addr <= dc_a; m_wdata <= dc_d; m_be <= dc_dirty;
                    st <= S_KWB;
                end else begin
                    dc_v <= 1'b1; dc_a <= k_w; dc_rd <= 1'b0; dc_dirty <= 4'd0;
                end
            end
            endcase
        end
        S_KWB: if (m_done) begin                            /* write-back done: take the new word */
            m_req <= 1'b0;
            dc_v <= 1'b1; dc_a <= k_w; dc_rd <= 1'b0; dc_dirty <= 4'd0;
            st <= S_K;
        end
        S_KFD: if (m_done) begin                            /* fill: keep dirty bytes */
            m_req <= 1'b0;
            dc_d  <= (m_rdata & ~mk) | (dc_d & mk);
            dc_rd <= 1'b1;
            st <= S_K;
        end
        S_KFS: if (m_done) begin
            m_req <= 1'b0;
            sc_v <= 1'b1; sc_a <= k_w; sc_d <= m_rdata;
            st <= S_K;
        end
        default: st <= S_IDLE;
        endcase
    end
end

/* bases are only needed in S_INIT; keep the latched copies */
always @(posedge clk) if (st == S_IDLE && start) begin dst_base_q <= dst_base; src_base_q <= src_base; end

endmodule
