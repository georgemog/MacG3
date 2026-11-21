/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro_2d.cc
 *
 * 2D graphics engine: solid fill, screen-to-screen blit + ROP,
 * host-data expand (mono and colour), clipping (SC_*).
 *
 * Operations supported (driven by Mac OS ATI driver traces):
 *   Fill:      DP_FRGD_SRC == FRGD_CLR and DP_BKGD_SRC == BKGD_CLR
 *   Blit:      DP_FRGD_SRC == BLIT (screen→screen copy)
 *   HostData:  DP_FRGD_SRC == HOST (CPU supplies pixel data via HOST_DATA*)
 *
 * 3D engine absent (Phase 5b).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

#include "ragepro.h"
#include <cstring>

/* ---- ROP (Mix) lookup ---- */
/* mach64 mix codes (MIX_SRC=0x07 is the common case: destination = source) */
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
    case 0x7: return src;           /* copy — most common */
    case 0x8: return ~(src & dst);
    case 0x9: return ~src | dst;
    case 0xA: return src | ~dst;
    case 0xB: return src | dst;
    case 0xC: return src & dst;
    case 0xD: return src & ~dst;
    case 0xE: return ~src & dst;
    case 0xF: return ~(src | dst);
    default:  return src;
    }
}

/* ---- Clip check ---- */
bool RagePro::clip_ok(int32_t x, int32_t y) const
{
    return x >= (int32_t)m_eng.sc_left  &&
           x <= (int32_t)m_eng.sc_right &&
           y >= (int32_t)m_eng.sc_top   &&
           y <= (int32_t)m_eng.sc_bottom;
}

/* ---- Pixel access ---- */
/* Colors are in native (host) byte order; bpp = bits per pixel */

void RagePro::vram_put_pixel(int32_t x, int32_t y, uint32_t color, uint32_t bpp)
{
    if (!clip_ok(x, y)) return;
    uint32_t pitch_bytes = m_eng.dst_pitch * ((bpp + 7u) / 8u);
    uint32_t off = m_eng.dst_offset + (uint32_t)y * pitch_bytes + (uint32_t)x * ((bpp + 7u) / 8u);
    if (off + (bpp + 7u) / 8u > m_vram_sz) return;
    switch (bpp) {
    case  8: m_vram[off] = (uint8_t)(color & 0xFF); break;
    case 15:
    case 16: m_vram[off]   = (uint8_t)(color & 0xFF);
             m_vram[off+1] = (uint8_t)(color >> 8);  break;
    case 24: m_vram[off]   = (uint8_t)(color & 0xFF);
             m_vram[off+1] = (uint8_t)(color >> 8);
             m_vram[off+2] = (uint8_t)(color >> 16); break;
    case 32: m_vram[off]   = (uint8_t)(color & 0xFF);
             m_vram[off+1] = (uint8_t)(color >> 8);
             m_vram[off+2] = (uint8_t)(color >> 16);
             m_vram[off+3] = (uint8_t)(color >> 24); break;
    }
}

static uint32_t get_px(const uint8_t *vram, uint32_t vram_sz, uint32_t base, uint32_t pitch,
                       int32_t x, int32_t y, uint32_t bpp);

uint32_t RagePro::vram_get_pixel(int32_t x, int32_t y, uint32_t bpp) const
{
    return get_px(m_vram, m_vram_sz, m_eng.src_offset, m_eng.src_pitch, x, y, bpp);
}

uint32_t RagePro::vram_get_dst_pixel(int32_t x, int32_t y, uint32_t bpp) const
{
    return get_px(m_vram, m_vram_sz, m_eng.dst_offset, m_eng.dst_pitch, x, y, bpp);
}

static uint32_t get_px(const uint8_t *m_vram, uint32_t m_vram_sz, uint32_t base, uint32_t pitch,
                       int32_t x, int32_t y, uint32_t bpp)
{
    uint32_t pitch_bytes = pitch * ((bpp + 7u) / 8u);
    uint32_t off = base + (uint32_t)y * pitch_bytes + (uint32_t)x * ((bpp + 7u) / 8u);
    if (off + (bpp + 7u) / 8u > m_vram_sz) return 0;
    uint32_t v = 0;
    switch (bpp) {
    case  8: v = m_vram[off]; break;
    case 15:
    case 16: v = m_vram[off] | ((uint32_t)m_vram[off+1] << 8); break;
    case 24: v = m_vram[off] | ((uint32_t)m_vram[off+1] << 8) |
                               ((uint32_t)m_vram[off+2] << 16); break;
    case 32: v = m_vram[off] | ((uint32_t)m_vram[off+1] << 8) |
                               ((uint32_t)m_vram[off+2] << 16) |
                               ((uint32_t)m_vram[off+3] << 24); break;
    }
    return v;
}

/* ======================================================================
 * Engine trigger — snapshot register state, then dispatch
 * ====================================================================== */

void RagePro::engine_trigger(uint32_t w, uint32_t h)
{
    /* Snapshot the registers we need (a zero-sized trigger does nothing) */
    Engine2D &e = m_eng;
    if ((w & 0xFFFFu) == 0 || (h & 0xFFFFu) == 0) return;
    /* a new operation abandons a host-data operation still waiting for words */
    e.hd_active = false;
    e.bpp = disp_bpp();

    e.dst_x     = (int32_t)(m_reg[R_DST_X     >> 2] & 0xFFFFu);
    e.dst_y     = (int32_t)(m_reg[R_DST_Y     >> 2] & 0xFFFFu);
    e.dst_w     = (int32_t)(w & 0xFFFFu);
    e.dst_h     = (int32_t)(h & 0xFFFFu);

    e.src_x     = (int32_t)(m_reg[R_SRC_X     >> 2] & 0xFFFFu);
    e.src_y     = (int32_t)(m_reg[R_SRC_Y     >> 2] & 0xFFFFu);

    e.dp_src    = m_reg[R_DP_SRC          >> 2];
    e.dp_mix    = m_reg[R_DP_MIX          >> 2];
    e.dp_pix_width = m_reg[R_DP_PIX_WIDTH >> 2];
    e.dp_frgd_clr  = m_reg[R_DP_FRGD_CLR >> 2];
    e.dp_bkgd_clr  = m_reg[R_DP_BKGD_CLR >> 2];

    e.sc_left   = m_reg[R_SC_LEFT   >> 2] & 0xFFFFu;
    e.sc_right  = m_reg[R_SC_RIGHT  >> 2] & 0xFFFFu;
    e.sc_top    = m_reg[R_SC_TOP    >> 2] & 0xFFFFu;
    e.sc_bottom = m_reg[R_SC_BOTTOM >> 2] & 0xFFFFu;

    /* DST_OFF_PITCH bits[31:22] = pitch (in units of 8 pixels),
     * bits[19:0] = offset (in units of 8 bytes) */
    uint32_t dst_op = m_reg[R_DST_OFF_PITCH >> 2];
    e.dst_pitch  = ((dst_op >> 22) & 0x3FFu) * 8u;
    e.dst_offset = (dst_op & 0xFFFFFu) * 8u;

    uint32_t src_op = m_reg[R_SRC_OFF_PITCH >> 2];
    e.src_pitch  = ((src_op >> 22) & 0x3FFu) * 8u;
    e.src_offset = (src_op & 0xFFFFFu) * 8u;

    /* Fallback: if pitch == 0, use the display pitch from CRTC */
    if (e.dst_pitch == 0) {
        uint32_t gcntl = m_reg[R_CRTC_GEN_CNTL >> 2];
        uint32_t bpp = 8u;
        switch (gcntl & CRTC_PIX_WIDTH_MASK) {
        case CRTC_PIX_WIDTH_16BPP: bpp = 16; break;
        case CRTC_PIX_WIDTH_32BPP: bpp = 32; break;
        default: break;
        }
        e.dst_pitch = disp_width();
        (void)bpp;
    }
    if (e.src_pitch == 0)
        e.src_pitch = e.dst_pitch;

    uint32_t frgd_src = DP_FRGD_SRC(e.dp_src);

    if (frgd_src == DP_SRC_HOST) {
        /* Host-data blit: accumulate HOST_DATA writes. Words consumed:
         * mono expand, each row starts on a new word: h * ceil(w / 32);
         * colour, 4 / bytes-per-pixel pixels a word (one at 24 bpp), no
         * row padding: ceil(w * h / pixels-per-word). */
        uint32_t bpb = (e.bpp + 7u) / 8u;
        bool mono = DP_BKGD_SRC(e.dp_src) != DP_SRC_HOST;
        uint64_t need;
        if (mono) need = (uint64_t)e.dst_h * (((uint32_t)e.dst_w + 31u) / 32u);
        else {
            uint32_t ppw = 4u / bpb;
            need = ((uint64_t)e.dst_w * (uint64_t)e.dst_h + ppw - 1u) / ppw;
        }
        e.hd_needed = (int)need;
        e.hd_count  = 0;
        e.hd_buf.clear();
        e.hd_active = true;
    } else if (frgd_src == DP_SRC_BLIT) {
        engine_do_blit();
    } else {
        /* Solid fill (foreground or background colour) */
        engine_do_fill();
    }
}

/* ======================================================================
 * Solid fill
 * ====================================================================== */

void RagePro::engine_do_fill()
{
    Engine2D &e = m_eng;
    uint32_t bpp = e.bpp;
    uint32_t frgd_src = DP_FRGD_SRC(e.dp_src);
    uint32_t mix_frgd = (e.dp_mix >> 16) & 0xFu;  /* bits[19:16] */

    uint32_t fill_color = (frgd_src == DP_SRC_FRGD_CLR) ? e.dp_frgd_clr : e.dp_bkgd_clr;

    for (int32_t row = 0; row < e.dst_h; row++) {
        int32_t y = e.dst_y + row;
        for (int32_t col = 0; col < e.dst_w; col++) {
            int32_t x = e.dst_x + col;
            if (!clip_ok(x, y)) continue;
            uint32_t dst = vram_get_dst_pixel(x, y, bpp);
            uint32_t pix = apply_rop(mix_frgd, fill_color, dst);
            /* Apply write mask */
            uint32_t wmask = m_reg[R_DP_WRITE_MASK >> 2];
            if (wmask != 0xFFFFFFFFu && wmask != 0)
                pix = (pix & wmask) | (dst & ~wmask);
            vram_put_pixel(x, y, pix, bpp);
        }
    }
}

/* ======================================================================
 * Screen-to-screen blit
 * ====================================================================== */

void RagePro::engine_do_blit()
{
    Engine2D &e = m_eng;
    uint32_t bpp = e.bpp;
    uint32_t mix_frgd = (e.dp_mix >> 16) & 0xFu;

    /* Direction bits from DST_CNTL */
    uint32_t dst_cntl = m_reg[R_DST_CNTL >> 2];
    bool x_right = (dst_cntl & 1u) != 0;
    bool y_down  = (dst_cntl & 2u) != 0;

    for (int32_t row = 0; row < e.dst_h; row++) {
        int32_t dy = y_down ? (e.dst_y + row) : (e.dst_y + e.dst_h - 1 - row);
        int32_t sy = e.src_y + (y_down ? row : (e.dst_h - 1 - row));
        for (int32_t col = 0; col < e.dst_w; col++) {
            int32_t dx = x_right ? (e.dst_x + col) : (e.dst_x + e.dst_w - 1 - col);
            int32_t sx = e.src_x + (x_right ? col : (e.dst_w - 1 - col));
            if (!clip_ok(dx, dy)) continue;
            uint32_t src = vram_get_pixel(sx, sy, bpp);
            uint32_t dst = vram_get_dst_pixel(dx, dy, bpp);
            vram_put_pixel(dx, dy, apply_rop(mix_frgd, src, dst), bpp);
        }
    }
}

/* ======================================================================
 * Host-data blit (CPU writes words via HOST_DATA registers)
 * ====================================================================== */

void RagePro::engine_do_hostdata_word(uint32_t word)
{
    if (!m_eng.hd_active) return;
    m_eng.hd_buf.push_back(word);
    m_eng.hd_count++;
    if (m_eng.hd_count >= m_eng.hd_needed)
        engine_flush_hostdata();
}

void RagePro::engine_flush_hostdata()
{
    Engine2D &e = m_eng;
    if (!e.hd_active) return;
    e.hd_active = false;

    uint32_t bpp = e.bpp;
    uint32_t frgd_clr = e.dp_frgd_clr;
    uint32_t bkgd_clr = e.dp_bkgd_clr;
    uint32_t mix_frgd = (e.dp_mix >> 16) & 0xFu;
    uint32_t mix_bkgd = (e.dp_mix >> 0 ) & 0xFu;

    /* DP_SRC_HOST with mono source: each bit in host data = one pixel
     * (foreground = 1, background = 0) */
    bool mono_expand = (DP_FRGD_SRC(e.dp_src) == DP_SRC_HOST) &&
                       (DP_BKGD_SRC(e.dp_src) != DP_SRC_HOST);

    if (mono_expand) {
        uint32_t bit = 0;
        for (int32_t row = 0; row < e.dst_h; row++) {
            int32_t y = e.dst_y + row;
            for (int32_t col = 0; col < e.dst_w; col++) {
                int32_t x = e.dst_x + col;
                uint32_t widx  = bit / 32u;
                uint32_t bshift = 31u - (bit % 32u);  /* MSB first */
                uint32_t pixel_bit = (widx < (uint32_t)e.hd_count) ?
                    ((e.hd_buf[widx] >> bshift) & 1u) : 0u;
                bit++;
                if (!clip_ok(x, y)) continue;
                uint32_t src = pixel_bit ? frgd_clr : bkgd_clr;
                uint32_t dst = vram_get_dst_pixel(x, y, bpp);
                uint32_t mix = pixel_bit ? mix_frgd : mix_bkgd;
                vram_put_pixel(x, y, apply_rop(mix, src, dst), bpp);
            }
            /* Align to next 32-bit boundary at end of each row */
            bit = (bit + 31u) & ~31u;
        }
    } else {
        /* Colour host-data: each word contains packed pixels */
        uint32_t bytes_per_pix = (bpp + 7u) / 8u;
        uint32_t pix_per_word  = 4u / bytes_per_pix;
        uint32_t widx = 0;
        uint32_t pix_in_word = 0;
        uint32_t cur_word = (widx < (uint32_t)e.hd_count) ? e.hd_buf[widx] : 0u;

        for (int32_t row = 0; row < e.dst_h; row++) {
            int32_t y = e.dst_y + row;
            for (int32_t col = 0; col < e.dst_w; col++) {
                int32_t x = e.dst_x + col;
                uint32_t shift = pix_in_word * bytes_per_pix * 8u;
                uint32_t mask  = bytes_per_pix >= 4u ? 0xFFFFFFFFu : (1u << (bytes_per_pix * 8u)) - 1u;
                uint32_t src   = (cur_word >> shift) & mask;
                pix_in_word++;
                if (pix_in_word >= pix_per_word) {
                    pix_in_word = 0;
                    widx++;
                    cur_word = (widx < (uint32_t)e.hd_count) ? e.hd_buf[widx] : 0u;
                }
                if (!clip_ok(x, y)) continue;
                uint32_t dst = vram_get_dst_pixel(x, y, bpp);
                vram_put_pixel(x, y, apply_rop(mix_frgd, src, dst), bpp);
            }
        }
    }
}
