/*
 * ragepro_2d.v -- ATI Rage Pro 2D engine (Phase 5a), the operations of the
 * C++ model (sim/ragepro/ragepro_2d.cc), pixel for pixel:
 *
 *   mode 0  solid fill: fill_clr, foreground mix, DP_WRITE_MASK (when it is
 *           neither 0 nor all ones), rows top-down, columns left-right
 *   mode 1  screen-to-screen blit: foreground mix; DST_CNTL bit 0 = left to
 *           right, bit 1 = top to bottom (0 = the other way)
 *   mode 2  host data, mono expand: one bit per pixel, MSB first, each row
 *           starts on a new word; 1 = DP_FRGD_CLR with the foreground mix,
 *           0 = DP_BKGD_CLR with the background mix
 *   mode 3  host data, colour: pixels packed LSB first, 4/bytes-per-pixel per
 *           word (one for 24 bpp), no row padding; foreground mix
 *
 * Mixes are the model's 16 codes (DP_MIX[19:16] foreground, [3:0]
 * background). Pixels outside SC_LEFT..SC_RIGHT x SC_TOP..SC_BOTTOM are
 * skipped (host data still consumed). A pixel at byte offset
 * base + y*pitch*bytes + x*bytes (32-bit arithmetic, as the model) that does
 * not fit in VRAM_SIZE reads as 0 and is not written. Pitch in pixels.
 *
 * Memory: one write-back word cache for the destination (dirty byte mask,
 * filled from VRAM only when a pixel needs the old value) and one read
 * cache for the source; a source read of the word held in the destination
 * cache uses that cache, and destination writes update the source cache,
 * so overlapping blits give the model's sequential result in either
 * direction. Both are written back and dropped at the end of an operation
 * and before waiting for host data.
 *
 * Host data: after start in mode 2/3 the engine waits (hd_wait) for
 * hd_stb/hd_word, processes the word (busy), and waits again until the
 * last pixel is done. abort drops an open host-data operation.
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
    input  wire [1:0]  mode,
    input  wire [2:0]  bpb,
    input  wire [15:0] dst_x, dst_y, w, h, src_x, src_y,
    input  wire [31:0] dst_base,
    input  wire [12:0] dst_pitch_px,
    input  wire [31:0] src_base,
    input  wire [12:0] src_pitch_px,
    input  wire [15:0] sc_l, sc_r, sc_t, sc_b,
    input  wire [3:0]  mix_f, mix_b,
    input  wire [31:0] frgd, bkgd, fill_clr, wmask,
    input  wire        x_right, y_down,

    output wire        busy,
    output wire        hd_wait,
    input  wire        hd_stb,
    input  wire [31:0] hd_word,

    output reg         m_req,
    output reg         m_we,
    output reg  [20:0] m_addr,
    output reg  [31:0] m_wdata,
    output reg  [3:0]  m_be,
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
reg [1:0]  o_mode;
reg [2:0]  o_bpb;
reg [15:0] o_w, o_h;
reg [15:0] o_scl, o_scr, o_sct, o_scb;
reg [3:0]  o_mf, o_mb;
reg [31:0] o_frgd, o_bkgd, o_fill, o_wmask;
reg        o_wm_on, o_xr;
reg [31:0] o_dpb, o_spb;          /* pitch in bytes */
reg [17:0] o_x0, o_sx0;           /* first column of a row */
reg        o_yinc;

/* ---- iteration ---- */
reg [15:0] r, c;
reg [17:0] dx, dy, sx, sy;
reg [31:0] drow, srow, daddr, saddr;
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
localparam S_IDLE = 5'd0, S_INIT = 5'd1, S_ROW = 5'd2, S_PIX = 5'd3, S_GETS = 5'd4,
           S_GETD = 5'd5, S_CALC = 5'd6, S_PUT = 5'd7, S_NEXT = 5'd8, S_HWAIT = 5'd9,
           S_FLUSH = 5'd10, S_K = 5'd11, S_KWB = 5'd12, S_KFD = 5'd13, S_KFS = 5'd14,
           S_FLUSH2 = 5'd15, S_SV = 5'd16;
reg [4:0]  st, k_ret;
reg        fl_wait;               /* flush: then wait for host data (1) or finish (0) */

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

wire [31:0] mk = {{8{dc_dirty[3]}}, {8{dc_dirty[2]}}, {8{dc_dirty[1]}}, {8{dc_dirty[0]}}};

/* host pixel source */
wire        h_bit   = hw[5'd31 - hb[4:0]];
wire [31:0] h_cpix  = (o_bpb == 3'd1) ? {24'b0, hw[hb[1:0]*8 +: 8]} :
                      (o_bpb == 3'd2) ? {16'b0, hw[hb[0]*16 +: 16]} :
                      (o_bpb == 3'd3) ? {8'b0, hw[23:0]} : hw;
wire [5:0]  h_ppw   = (o_bpb == 3'd1) ? 6'd4 : (o_bpb == 3'd2) ? 6'd2 : 6'd1;

wire        clip_in = (dx >= {2'b0, o_scl}) && (dx <= {2'b0, o_scr}) &&
                      (dy >= {2'b0, o_sct}) && (dy <= {2'b0, o_scb});

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        st <= S_IDLE; k_ret <= S_IDLE; fl_wait <= 1'b0;
        m_req <= 1'b0; m_we <= 1'b0; m_addr <= 21'd0; m_wdata <= 32'd0; m_be <= 4'd0;
        dc_v <= 1'b0; dc_rd <= 1'b0; dc_a <= 21'd0; dc_d <= 32'd0; dc_dirty <= 4'd0;
        sc_v <= 1'b0; sc_a <= 21'd0; sc_d <= 32'd0;
        o_mode <= 2'd0; o_bpb <= 3'd1; o_w <= 16'd0; o_h <= 16'd0;
        o_scl <= 16'd0; o_scr <= 16'd0; o_sct <= 16'd0; o_scb <= 16'd0;
        o_mf <= 4'd0; o_mb <= 4'd0; o_frgd <= 32'd0; o_bkgd <= 32'd0; o_fill <= 32'd0;
        o_wmask <= 32'd0; o_wm_on <= 1'b0; o_xr <= 1'b0; o_dpb <= 32'd0; o_spb <= 32'd0;
        o_x0 <= 18'd0; o_sx0 <= 18'd0; o_yinc <= 1'b1;
        r <= 16'd0; c <= 16'd0; dx <= 18'd0; dy <= 18'd0; sx <= 18'd0; sy <= 18'd0;
        drow <= 32'd0; srow <= 32'd0; daddr <= 32'd0; saddr <= 32'd0;
        hw <= 32'd0; hb <= 6'd0; s_val <= 32'd0; res <= 32'd0; p_mix <= 4'd0;
        k_op <= K_GETS; k_ch <= 1'b0; k_addr <= 32'd0; k_val <= 32'd0;
    end else if (abort && st == S_HWAIT) begin
        st <= S_IDLE;
    end else begin
        case (st)
        S_IDLE: if (start) begin
            o_mode <= mode; o_bpb <= bpb; o_w <= w; o_h <= h;
            o_scl <= sc_l; o_scr <= sc_r; o_sct <= sc_t; o_scb <= sc_b;
            o_mf <= mix_f; o_mb <= mix_b; o_frgd <= frgd; o_bkgd <= bkgd; o_fill <= fill_clr;
            o_wmask <= wmask; o_wm_on <= (wmask != 32'hFFFFFFFF) && (wmask != 32'd0);
            o_dpb <= times_bpb({5'b0, dst_pitch_px}, bpb);
            o_spb <= times_bpb({5'b0, src_pitch_px}, bpb);
            if (mode == 2'd1) begin
                o_xr   <= x_right;
                o_yinc <= y_down;
                o_x0   <= x_right ? {2'b0, dst_x} : {2'b0, dst_x} + {2'b0, w} - 18'd1;
                o_sx0  <= x_right ? {2'b0, src_x} : {2'b0, src_x} + {2'b0, w} - 18'd1;
                dy     <= y_down  ? {2'b0, dst_y} : {2'b0, dst_y} + {2'b0, h} - 18'd1;
                sy     <= y_down  ? {2'b0, src_y} : {2'b0, src_y} + {2'b0, h} - 18'd1;
            end else begin
                o_xr <= 1'b1; o_yinc <= 1'b1;
                o_x0 <= {2'b0, dst_x}; o_sx0 <= {2'b0, src_x};
                dy <= {2'b0, dst_y}; sy <= {2'b0, src_y};
            end
            r <= 16'd0;
            dc_v <= 1'b0; sc_v <= 1'b0;
            st <= S_INIT;
        end

        S_INIT: begin
            drow <= dst_base_q + mul18x16(dy, o_dpb[15:0]);
            srow <= src_base_q + mul18x16(sy, o_spb[15:0]);
            if (o_mode[1]) begin hb <= 6'd32; fl_wait <= 1'b1; st <= S_ROW; end
            else st <= S_ROW;
        end

        S_ROW: begin
            c     <= 16'd0;
            dx    <= o_x0;
            sx    <= o_sx0;
            daddr <= drow + times_bpb(o_x0, o_bpb);
            saddr <= srow + times_bpb(o_sx0, o_bpb);
            if (o_mode == 2'd2) hb <= 6'd32;              /* mono: rows start on a new word */
            st <= S_PIX;
        end

        S_PIX: begin
            /* host data: need a word? */
            if (o_mode[1] && ((o_mode == 2'd2) ? (hb >= 6'd32) : (hb >= h_ppw))) begin
                fl_wait <= 1'b1;
                st <= S_FLUSH;
            end else begin
                case (o_mode)
                2'd2: begin
                    s_val <= h_bit ? o_frgd : o_bkgd;
                    p_mix <= h_bit ? o_mf : o_mb;
                end
                2'd3: begin s_val <= h_cpix; p_mix <= o_mf; end
                default: begin s_val <= o_fill; p_mix <= o_mf; end
                endcase
                if (!clip_in) st <= S_NEXT;
                else if (o_mode == 2'd1) st <= S_GETS;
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
            if (pix_in(daddr, o_bpb) && (uses_dst(p_mix) || (o_mode == 2'd0 && o_wm_on))) begin
                k_ch <= 1'b0; k_addr <= daddr; k_val <= 32'd0;
                k_ret <= S_CALC; st <= S_K;
            end else begin
                k_val <= 32'd0;
                k_ret <= S_CALC;                          /* d_val = 0 */
                st <= S_CALC;
            end
        end
        S_CALC: begin : calc
            reg [31:0] v;
            v = rop(p_mix, s_val, k_val);
            if (o_mode == 2'd0 && o_wm_on) v = (v & o_wmask) | (k_val & ~o_wmask);
            res <= v;
            st <= S_PUT;
        end
        S_PUT: begin
            if (pix_in(daddr, o_bpb)) begin
                k_op <= K_PUT; k_ch <= 1'b0; k_addr <= daddr; k_val <= res;
                k_ret <= S_NEXT; st <= S_K;
            end else
                st <= S_NEXT;
        end

        S_NEXT: begin
            if (o_mode[1]) hb <= hb + 6'd1;
            if (c + 16'd1 < o_w) begin
                c     <= c + 16'd1;
                dx    <= o_xr ? dx + 18'd1 : dx - 18'd1;
                sx    <= o_xr ? sx + 18'd1 : sx - 18'd1;
                daddr <= o_xr ? daddr + {29'b0, o_bpb} : daddr - {29'b0, o_bpb};
                saddr <= o_xr ? saddr + {29'b0, o_bpb} : saddr - {29'b0, o_bpb};
                st <= S_PIX;
            end else if (r + 16'd1 < o_h) begin
                r    <= r + 16'd1;
                dy   <= o_yinc ? dy + 18'd1 : dy - 18'd1;
                sy   <= o_yinc ? sy + 18'd1 : sy - 18'd1;
                drow <= o_yinc ? drow + o_dpb : drow - o_dpb;
                srow <= o_yinc ? srow + o_spb : srow - o_spb;
                st <= S_ROW;
            end else begin
                fl_wait <= 1'b0;
                st <= S_FLUSH;
            end
        end

        S_HWAIT: if (hd_stb) begin
            hw <= hd_word;
            hb <= 6'd0;
            st <= S_PIX;
        end

        /* write back and drop the caches */
        S_FLUSH: begin
            sc_v <= 1'b0;
            if (dc_v && dc_dirty != 4'd0) begin
                m_req <= 1'b1; m_we <= 1'b1; m_addr <= dc_a; m_wdata <= dc_d; m_be <= dc_dirty;
                st <= S_FLUSH2;
            end else begin
                dc_v <= 1'b0;
                st <= fl_wait ? S_HWAIT : S_IDLE;
            end
        end
        S_FLUSH2: if (m_done) begin
            m_req <= 1'b0;
            dc_v <= 1'b0; dc_dirty <= 4'd0;
            st <= fl_wait ? S_HWAIT : S_IDLE;
        end

        /* ---- cache op on chunk k_ch of the pixel at k_addr ---- */
        S_K: begin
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
