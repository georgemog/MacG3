/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro_fb.cc
 *
 * Framebuffer dump utilities — PPM (no external dependencies) and raw binary.
 * Used for visual verification and RTL comparison.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

#include "ragepro.h"
#include <cstdio>
#include <cstring>

/*
 * dump_ppm — write framebuffer as PPM P6 (binary RGB24).
 * Reads display width/height from CRTC, bpp from CRTC_GEN_CNTL.
 * Palette is applied for 8-bpp modes. Black while the CRTC is off
 * (CRTC_EN clear or CRTC_DISPLAY_DIS set). The hardware cursor
 * (GEN_TEST_CNTL GEN_CUR_EN) is drawn on top: 64x64, 2 bits per pixel,
 * 16 bytes a row at CUR_OFFSET*8, pixel n in bits [2n+1:2n] of the row
 * (LSB first); 0 = CUR_CLR0, 1 = CUR_CLR1, 2 = transparent, 3 = inverted;
 * CUR_CLRn[31:8] = R,G,B; CUR_HORZ_VERT_POSN = top-left on the screen,
 * CUR_HORZ_VERT_OFF = x: pixels skipped at the start of each row, y: rows
 * cut off the height (the driver advances CUR_OFFSET itself to clip at the
 * top). Same rules as rtl/ragepro_crtc.v.
 */
bool RagePro::dump_ppm(const char *path) const
{
    uint32_t w   = disp_width();
    uint32_t h   = disp_height();
    uint32_t bpp = disp_bpp();

    if (w == 0 || h == 0 || bpp == 0) {
        fprintf(stderr, "ragepro: dump_ppm: CRTC not configured (w=%u h=%u bpp=%u)\n",
                w, h, bpp);
        return false;
    }

    FILE *fp = fopen(path, "wb");
    if (!fp) {
        perror(path);
        return false;
    }

    fprintf(fp, "P6\n%u %u\n255\n", w, h);

    uint32_t bytes_pp = (bpp + 7u) / 8u;
    uint32_t dst_op   = m_reg[R_CRTC_OFF_PITCH >> 2];
    uint32_t pitch    = ((dst_op >> 22) & 0x3FFu) * 8u;     /* pixels, units of 8 */
    uint32_t offset   = (dst_op & 0xFFFFFu) * 8u;           /* bytes, units of 8 */
    if (pitch == 0) pitch = w;
    /* DAC_CNTL bit 8: 8-bit DAC; otherwise 6-bit palette entries */
    unsigned dac_shift = (m_reg[R_DAC_CNTL >> 2] & 0x100u) ? 0u : 2u;

    for (uint32_t y = 0; y < h; y++) {
        for (uint32_t x = 0; x < w; x++) {
            uint32_t off = offset + y * pitch * bytes_pp + x * bytes_pp;
            uint8_t  r, g, b;

            if (off + bytes_pp > m_vram_sz) {
                r = g = b = 0;
            } else {
                uint32_t pix = 0;
                for (uint32_t i = 0; i < bytes_pp; i++)
                    pix |= (uint32_t)m_vram[off + i] << (i * 8u);

                switch (bpp) {
                case 8: {
                    uint8_t i = (uint8_t)(pix & m_dac_mask);
                    r = (uint8_t)(m_dac_rgb[i][0] << dac_shift);
                    g = (uint8_t)(m_dac_rgb[i][1] << dac_shift);
                    b = (uint8_t)(m_dac_rgb[i][2] << dac_shift);
                    break;
                }
                case 15:
                    r = (uint8_t)(((pix >> 10) & 0x1Fu) << 3);
                    g = (uint8_t)(((pix >>  5) & 0x1Fu) << 3);
                    b = (uint8_t)(((pix >>  0) & 0x1Fu) << 3);
                    break;
                case 16:
                    r = (uint8_t)(((pix >> 11) & 0x1Fu) << 3);
                    g = (uint8_t)(((pix >>  5) & 0x3Fu) << 2);
                    b = (uint8_t)(((pix >>  0) & 0x1Fu) << 3);
                    break;
                case 24:
                case 32:
                    b = (uint8_t)((pix >>  0) & 0xFFu);
                    g = (uint8_t)((pix >>  8) & 0xFFu);
                    r = (uint8_t)((pix >> 16) & 0xFFu);
                    break;
                default:
                    r = g = b = 0;
                    break;
                }
            }

            /* hardware cursor */
            uint32_t gt = m_reg[R_GEN_TEST_CNTL >> 2];
            if (gt & GEN_CUR_EN) {
                uint32_t posn = m_reg[R_CUR_HORZ_VERT_POSN >> 2];
                uint32_t hvo  = m_reg[R_CUR_HORZ_VERT_OFF >> 2];
                uint32_t cx = posn & 0x7FF, cy = (posn >> 16) & 0x7FF;
                uint32_t hx = hvo & 0x3F,   vy = (hvo >> 16) & 0x3F;
                if (x >= cx && x - cx < 64u - hx && y >= cy && y - cy < 64u - vy) {
                    uint32_t ix = x - cx + hx, iy = y - cy;
                    uint32_t row = (m_reg[R_CUR_OFFSET >> 2] & 0xFFFFFu) * 8u + iy * 16u;
                    unsigned code = 2;
                    if (row + 16u <= m_vram_sz)
                        code = (m_vram[row + ix / 4u] >> (2u * (ix & 3u))) & 3u;
                    uint32_t clr = m_reg[(code ? R_CUR_CLR1 : R_CUR_CLR0) >> 2];
                    if (code <= 1) { r = (uint8_t)(clr >> 24); g = (uint8_t)(clr >> 16); b = (uint8_t)(clr >> 8); }
                    else if (code == 3) { r = (uint8_t)~r; g = (uint8_t)~g; b = (uint8_t)~b; }
                }
            }
            uint32_t gc = m_reg[R_CRTC_GEN_CNTL >> 2];
            if (!(gc & CRTC_EN) || (gc & CRTC_DISPLAY_DIS)) r = g = b = 0;

            uint8_t px[3] = {r, g, b};
            fwrite(px, 1, 3, fp);
        }
    }

    fclose(fp);
    return true;
}

/*
 * dump_raw — write the raw VRAM contents to a file.
 * Useful for bit-exact RTL comparison.
 */
bool RagePro::dump_raw(const char *path) const
{
    FILE *fp = fopen(path, "wb");
    if (!fp) {
        perror(path);
        return false;
    }
    bool ok = (fwrite(m_vram, 1, m_vram_sz, fp) == m_vram_sz);
    fclose(fp);
    return ok;
}
