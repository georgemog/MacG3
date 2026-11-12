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
 * Palette is applied for 8-bpp modes.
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
    uint32_t pitch    = ((dst_op >> 22) & 0x3FFu) * 64u;
    uint32_t offset   = (dst_op & 0x3FFFFFu) * 8u;
    if (pitch == 0) pitch = w;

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
                case 8:
                    r = m_dac_rgb[pix & 0xFFu][0];
                    g = m_dac_rgb[pix & 0xFFu][1];
                    b = m_dac_rgb[pix & 0xFFu][2];
                    break;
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
