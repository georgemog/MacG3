/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro_2d.cc
 *
 * 2D engine: rectangles through the mach64 pixel data path (3D RAGE LT PRO
 * Register Reference, ch. 5), the reference for rtl/ragepro_2d.v.
 *
 * Per pixel: a mono bit m from DP_MONO_SRC (1, the 8x8 pattern, host data;
 * a blit mono source is taken as 1), the colour from DP_FRGD_SRC when m = 1
 * else DP_BKGD_SRC (BKGD_CLR, FRGD_CLR, host data, blit source, colour
 * pattern; others 0), the mix DP_MIX[19:16] when m = 1 else [3:0] (the 16
 * mach64 codes), then DP_WRITE_MASK (0 is taken as all ones, the reset
 * value). Pixels outside SC_LEFT..SC_RIGHT x SC_TOP..SC_BOTTOM are skipped;
 * sources still advance.
 *
 * Trajectory: DST_X/DST_Y is the first pixel; DST_CNTL bit 0 = left to
 * right (else right to left), bit 1 = top to bottom. The blit source starts
 * at SRC_X/SRC_Y and moves the same way. SRC_CNTL: bit 0 SRC_PATT_EN - each
 * row restarts at SRC_X; after SRC_WIDTH1 pixels x goes back to SRC_X
 * (SRC_X_START with bit 1 SRC_PATT_ROT_EN) for SRC_WIDTH1 (SRC_WIDTH2)
 * pixels, and so on; y the same with SRC_Y, SRC_HEIGHT1/2, SRC_Y_START.
 * A zero span counts as one pixel. Bit 2 SRC_LINEAR_EN: the source is read
 * linearly from SRC_OFFSET, row after row. Without SRC_PATT_EN the source
 * is unbounded.
 *
 * Patterns: mono 8x8, row y & 7 in byte (y & 3) of PAT_REG0 (rows 0-3) or
 * PAT_REG1 (rows 4-7), pixel x & 7 at bit 7 - (x & 7) (bit x & 7 with
 * DP_BYTE_PIX_ORDER), screen aligned. Colour (8 bpp entries, zero
 * extended): PAT_CNTL bit 2 8x1, pixel x & 7 = byte x & 7 of PAT_REG1:0;
 * bit 1 4x2, byte (y & 1) * 4 + (x & 3); neither: 0.
 *
 * Host data (HOST_DATA0-15, LE dwords, byte 0 first): mono when
 * DP_MONO_SRC = host - a bit stream, byte k of a word, bits MSB first
 * (LSB first with DP_BYTE_PIX_ORDER), packed across rows unless
 * HOST_BYTE_ALIGN (then each row starts on a byte); else colour when either
 * colour source is host - pixels of the destination width packed LSB first
 * (one pixel a word at 24 bpp), HOST_BIG_ENDIAN_EN swaps the bytes of each
 * 16-bit pixel / reverses a 32-bit one. The operation runs once all its
 * words have arrived; a new trigger drops an unfinished one.
 *
 * Pixel size: DP_DST_PIX_WIDTH (2 = 8, 3/4 = 15/16, 5 = 24, 6 = 32 bpp);
 * other values fall back to the display depth. Pitch: DST/SRC_OFF_PITCH,
 * 0 = the display width (SRC 0 = the destination pitch). Pixel byte
 * address offset + y * pitch * bytes + x * bytes in 32-bit arithmetic; a
 * pixel not wholly inside VRAM reads 0 and is not written.
 *
 * Not modelled: lines/trapezoids/polygons, DST_X/Y_TILE side effects,
 * colour compare, mono blit source, 4 bpp/mono destinations, the 3D engine.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

#include "ragepro.h"
#include <cstring>

/* ---- ROP (Mix) lookup ---- */
uint32_t RagePro::apply_rop(uint32_t mix, uint32_t src, uint32_t dst)
{
    switch (mix & 0xF) {
    case 0x0: return ~dst;
    case 0x1: return 0;
    case 0x2: return ~0u;
    case 0x3: return dst;
    case 0x4: return ~src;
    case 0x5: return src ^ dst;
    case 0x6: return ~(src ^ dst);
    case 0x7: return src;
    case 0x8: return ~(src & dst);
    case 0x9: return ~src | dst;
    case 0xA: return src | ~dst;
    case 0xB: return src | dst;
    case 0xC: return src & dst;
    case 0xD: return src & ~dst;
    case 0xE: return ~src & dst;
    default:  return ~(src | dst);
    }
}

bool RagePro::clip_ok(int32_t x, int32_t y) const
{
    return x >= (int32_t)m_eng.sc_left  && x <= (int32_t)m_eng.sc_right &&
           y >= (int32_t)m_eng.sc_top   && y <= (int32_t)m_eng.sc_bottom;
}

static bool px_in(uint32_t a, uint32_t b, uint32_t sz) { return a <= sz - b; }

static uint32_t rd_px(const uint8_t *v, uint32_t sz, uint32_t a, uint32_t b)
{
    if (!px_in(a, b, sz)) return 0;
    uint32_t x = 0;
    for (uint32_t i = 0; i < b; ++i) x |= (uint32_t)v[a + i] << (8 * i);
    return x;
}

static void wr_px(uint8_t *v, uint32_t sz, uint32_t a, uint32_t b, uint32_t x)
{
    if (!px_in(a, b, sz)) return;
    for (uint32_t i = 0; i < b; ++i) v[a + i] = (uint8_t)(x >> (8 * i));
}

static bool uses_dst(uint32_t m) { return !(m == 1 || m == 2 || m == 4 || m == 7); }

uint32_t RagePro::engine_bpb() const
{
    switch (m_reg[R_DP_PIX_WIDTH >> 2] & 0xFu) {
    case 2: return 1;
    case 3: case 4: return 2;
    case 5: return 3;
    case 6: return 4;
    default: return (disp_bpp() + 7u) / 8u;
    }
}

/* ======================================================================
 * Trigger: latch the operation, run it (or wait for its host data)
 * ====================================================================== */

void RagePro::engine_trigger(uint32_t w, uint32_t h)
{
    Engine2D &e = m_eng;
    if ((w & 0xFFFFu) == 0 || (h & 0xFFFFu) == 0) return;
    e.hd_active = false;                    /* a new operation drops an open host-data one */
    auto R = [this](uint32_t o) { return m_reg[o >> 2]; };

    e.bpb   = engine_bpb();
    e.dst_x = (int32_t)(R(R_DST_X) & 0xFFFFu);
    e.dst_y = (int32_t)(R(R_DST_Y) & 0xFFFFu);
    e.dst_w = (int32_t)(w & 0xFFFFu);
    e.dst_h = (int32_t)(h & 0xFFFFu);
    uint32_t dc = R(R_DST_CNTL), sc = R(R_SRC_CNTL);
    e.x_inc = dc & 1u; e.y_inc = (dc >> 1) & 1u;
    e.src_x  = (int32_t)(R(R_SRC_X) & 0xFFFFu);
    e.src_y  = (int32_t)(R(R_SRC_Y) & 0xFFFFu);
    e.src_xs = (int32_t)(R(R_SRC_X_START) & 0xFFFFu);
    e.src_ys = (int32_t)(R(R_SRC_Y_START) & 0xFFFFu);
    e.src_w1 = R(R_SRC_WIDTH1) & 0xFFFFu;  e.src_h1 = R(R_SRC_HEIGHT1) & 0xFFFFu;
    e.src_w2 = R(R_SRC_WIDTH2) & 0xFFFFu;  e.src_h2 = R(R_SRC_HEIGHT2) & 0xFFFFu;
    e.src_patt = sc & 1u; e.src_rot = (sc >> 1) & 1u; e.src_lin = (sc >> 2) & 1u;

    uint32_t ds = R(R_DP_SRC), dm = R(R_DP_MIX);
    e.fsel = DP_FRGD_SRC(ds); e.bsel = DP_BKGD_SRC(ds); e.msel = DP_MONO_SRC(ds);
    e.mix_f = (dm >> 16) & 0xFu; e.mix_b = dm & 0xFu;
    e.frgd = R(R_DP_FRGD_CLR); e.bkgd = R(R_DP_BKGD_CLR);
    e.wmask = R(R_DP_WRITE_MASK) ? R(R_DP_WRITE_MASK) : 0xFFFFFFFFu;
    e.pat0 = R(R_PAT_REG0); e.pat1 = R(R_PAT_REG1); e.pat_cntl = R(R_PAT_CNTL) & 7u;
    e.msb_first = !(R(R_DP_PIX_WIDTH) & 0x01000000u);
    uint32_t hc = R(R_HOST_CNTL);
    e.host_align = hc & 1u; e.host_be = (hc >> 1) & 1u;
    e.host_mode = e.msel == 2 ? 1u : (e.fsel == 2 || e.bsel == 2) ? 2u : 0u;

    e.sc_left   = R(R_SC_LEFT)   & 0xFFFFu;  e.sc_right  = R(R_SC_RIGHT)  & 0xFFFFu;
    e.sc_top    = R(R_SC_TOP)    & 0xFFFFu;  e.sc_bottom = R(R_SC_BOTTOM) & 0xFFFFu;

    /* DST/SRC_OFF_PITCH: [31:22] pitch / 8 pixels, [19:0] offset / 8 bytes */
    uint32_t dop = R(R_DST_OFF_PITCH), sop = R(R_SRC_OFF_PITCH);
    e.dst_pitch  = ((dop >> 22) & 0x3FFu) * 8u;
    e.dst_offset = (dop & 0xFFFFFu) * 8u;
    e.src_pitch  = ((sop >> 22) & 0x3FFu) * 8u;
    e.src_offset = (sop & 0xFFFFFu) * 8u;
    if (e.dst_pitch == 0) e.dst_pitch = disp_width();
    if (e.src_pitch == 0) e.src_pitch = e.dst_pitch;

    if (e.host_mode) {
        uint64_t need;
        if (e.host_mode == 1) {
            uint64_t bits = 0;
            for (int32_t r = 0; r < e.dst_h; ++r) {
                bits += (uint32_t)e.dst_w;
                if (e.host_align) bits = (bits + 7u) & ~(uint64_t)7u;
            }
            need = (bits + 31u) / 32u;
        } else {
            uint32_t ppw = e.bpb == 3 ? 1u : 4u / e.bpb;
            need = ((uint64_t)e.dst_w * (uint64_t)e.dst_h + ppw - 1u) / ppw;
        }
        e.hd_needed = (int)need;
        e.hd_count  = 0;
        e.hd_buf.clear();
        e.hd_active = true;
    } else
        engine_run();
}

void RagePro::engine_do_hostdata_word(uint32_t word)
{
    if (!m_eng.hd_active) return;
    m_eng.hd_buf.push_back(word);
    if (++m_eng.hd_count >= m_eng.hd_needed) engine_flush_hostdata();
}

void RagePro::engine_flush_hostdata()
{
    if (!m_eng.hd_active) return;
    m_eng.hd_active = false;
    engine_run();
}

/* ======================================================================
 * The rectangle
 * ====================================================================== */

void RagePro::engine_run()
{
    Engine2D &e = m_eng;
    const uint32_t b = e.bpb;
    const int32_t xs = e.x_inc ? 1 : -1, ys = e.y_inc ? 1 : -1;
    const uint32_t spb = e.src_pitch * b, dpb = e.dst_pitch * b;
    const uint32_t pmask = b >= 4 ? 0xFFFFFFFFu : (1u << (8 * b)) - 1u;
    uint64_t hbit = 0;                      /* mono host: bit position in the stream */
    uint64_t hpix = 0;                      /* colour host: pixel number */
    uint32_t slin = e.src_offset;           /* linear source address */

    auto hword = [&](uint64_t i) -> uint32_t {
        return i < e.hd_buf.size() ? e.hd_buf[(size_t)i] : 0u;
    };

    int32_t sy = e.src_y;
    uint32_t ycnt = e.src_h1;
    for (int32_t r = 0; r < e.dst_h; ++r) {
        int32_t dy = e.dst_y + ys * r;
        int32_t sx = e.src_x;
        uint32_t xcnt = e.src_w1;
        for (int32_t c = 0; c < e.dst_w; ++c) {
            int32_t dx = e.dst_x + xs * c;

            /* sources of this pixel */
            uint32_t hb = 0, hc = 0;
            if (e.host_mode == 1) {
                uint32_t wd = hword(hbit >> 5);
                uint32_t k = (uint32_t)(hbit & 31u);
                uint32_t bit = e.msb_first ? 7u - (k & 7u) : (k & 7u);
                hb = (wd >> ((k & ~7u) + bit)) & 1u;
                hbit++;
            } else if (e.host_mode == 2) {
                uint32_t ppw = b == 3 ? 1u : 4u / b;
                uint32_t wd = hword(hpix / ppw);
                hc = (wd >> (8u * b * (uint32_t)(hpix % ppw))) & pmask;
                if (e.host_be) {
                    if (b == 2) hc = ((hc & 0xFFu) << 8) | (hc >> 8);
                    else if (b == 4) hc = bswap32(hc);
                }
                hpix++;
            }
            uint32_t prow = (dy & 4) ? e.pat1 : e.pat0;
            uint32_t pbyte = (prow >> (8 * (dy & 3))) & 0xFFu;
            uint32_t pb = (pbyte >> (e.msb_first ? 7 - (dx & 7) : (dx & 7))) & 1u;
            uint32_t pc = 0;
            if (e.pat_cntl & 4u) pc = (((dx & 4) ? e.pat1 : e.pat0) >> (8 * (dx & 3))) & 0xFFu;
            else if (e.pat_cntl & 2u) pc = (((dy & 1) ? e.pat1 : e.pat0) >> (8 * (dx & 3))) & 0xFFu;

            uint32_t m = e.msel == 1 ? pb : e.msel == 2 ? hb : 1u;
            uint32_t sel = m ? e.fsel : e.bsel;
            uint32_t mix = m ? e.mix_f : e.mix_b;
            uint32_t saddr = e.src_lin ? slin
                           : e.src_offset + (uint32_t)sy * spb + (uint32_t)sx * b;

            if (clip_ok(dx, dy)) {
                uint32_t s;
                switch (sel) {
                case 0:  s = e.bkgd; break;
                case 1:  s = e.frgd; break;
                case 2:  s = hc; break;
                case 3:  s = rd_px(m_vram, m_vram_sz, saddr, b); break;
                case 4:  s = pc; break;
                default: s = 0; break;
                }
                uint32_t daddr = e.dst_offset + (uint32_t)dy * dpb + (uint32_t)dx * b;
                uint32_t d = (uses_dst(mix) || e.wmask != 0xFFFFFFFFu) ? rd_px(m_vram, m_vram_sz, daddr, b) : 0;
                uint32_t v = apply_rop(mix, s, d);
                v = (v & e.wmask) | (d & ~e.wmask);
                wr_px(m_vram, m_vram_sz, daddr, b, v & pmask);
            }

            /* advance the source */
            slin += b;
            if (e.src_patt && xcnt <= 1u) {
                sx = e.src_rot ? e.src_xs : e.src_x;
                xcnt = e.src_rot ? e.src_w2 : e.src_w1;
            } else {
                sx += xs;
                xcnt--;
            }
        }
        if (e.host_mode == 1 && e.host_align) hbit = (hbit + 7u) & ~(uint64_t)7u;
        if (e.src_patt && ycnt <= 1u) {
            sy = e.src_rot ? e.src_ys : e.src_y;
            ycnt = e.src_rot ? e.src_h2 : e.src_h1;
        } else {
            sy += ys;
            ycnt--;
        }
    }
}
